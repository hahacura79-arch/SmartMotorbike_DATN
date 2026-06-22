// ============================================================================
//  tof.cpp  -  VL53L0X x2 sau TCA9548A. Bản FIX non-blocking + hold-last-value.
// ============================================================================
#include "tof.h"

#include <Arduino.h>
#include <VL53L0X.h>

#include "config.h"
#include "hardware.h"   // hw::i2c(), hw::i2c_lock(), hw::i2c_unlock()
#include "log.h"
#include "pins.h"

namespace tof {

namespace {
// --- VL53L0X register (giá trị literal cho chắc, không phụ thuộc enum lib) ---
constexpr uint8_t kRegIntStatus   = 0x13;   // RESULT_INTERRUPT_STATUS
constexpr uint8_t kRegRangeStatus  = 0x14;  // RESULT_RANGE_STATUS (range 16-bit @ +10)
constexpr uint8_t kRegIntClear    = 0x0B;   // SYSTEM_INTERRUPT_CLEAR

VL53L0X  g_dev[sys::kSideCount];
bool     g_ready[sys::kSideCount]      = {false, false};
bool     g_have[sys::kSideCount]       = {false, false};
uint16_t g_last_mm[sys::kSideCount]    = {0, 0};
uint32_t g_last_ok_ms[sys::kSideCount] = {0, 0};
uint32_t g_last_reinit[sys::kSideCount]= {0, 0};
uint8_t  g_io_miss[sys::kSideCount]    = {0, 0};   // số lần lỗi I/O liên tiếp (debounce nhiễu motor)
uint8_t  g_reinit_fail[sys::kSideCount]= {0, 0};   // số lần reinit FAIL liên tiếp (→ hard-recover)
uint8_t  g_turn = 0;   // luân phiên L/R mỗi tick
uint32_t g_last_poll_ms[sys::kSideCount]= {0, 0};
float    g_filt_mm[sys::kSideCount]    = {0, 0};
bool     g_filt_seed[sys::kSideCount]  = {false, false};
uint16_t g_med_buf[sys::kSideCount][app_config::kTofFilterMedianN] = {};
uint8_t  g_med_pos[sys::kSideCount]    = {0, 0};
uint8_t  g_med_count[sys::kSideCount]  = {0, 0};
uint8_t  g_track_count[sys::kSideCount]= {0, 0};
// 1 lần lỗi I/O thoáng qua (nhiễu khi motor chạy) KHÔNG hạ sensor; chỉ reinit sau ngần này lần LIÊN TIẾP.
constexpr uint8_t kTofMaxIoMiss = 5;   // mỗi bên đọc ~20ms → ~100ms lỗi liên tục mới reinit
// Sensor TREO CỨNG (init fail mãi, vd VL53L0X giữ SDA) → sau ngần này lần fail, ĐẬP 9 xung SCL trên
// kênh TCA của nó để gỡ (thay vì phải cúp nguồn tay — thiết kế không có XSHUT).
constexpr uint8_t kTofHardRecoverFails = 3;   // 3×1.5s ≈ 4.5s treo → hard-recover

uint8_t channel_for(sys::Side s) {
    return (s == sys::Side::Left) ? pins::kTcaChToFL : pins::kTcaChToFR;
}

// Giả định CALLER đã giữ lock I2C. Chọn kênh TCA.
bool tca_select_locked(uint8_t ch) {
    if (ch > 7) return false;
    auto& w = hw::i2c();
    w.beginTransmission(pins::kAddrTca9548a);
    w.write((uint8_t)(1 << ch));
    return w.endTransmission() == 0;
}
void tca_disable_locked() {
    auto& w = hw::i2c();
    w.beginTransmission(pins::kAddrTca9548a);
    w.write((uint8_t)0x00);
    w.endTransmission();
}

float limit_step(float v, float max_abs) {
    if (v >  max_abs) return  max_abs;
    if (v < -max_abs) return -max_abs;
    return v;
}

void filter_reset(uint8_t i) {
    g_filt_seed[i] = false;
    g_med_pos[i] = 0;
    g_med_count[i] = 0;
    g_track_count[i] = 0;
}

void mark_stale_if_needed(uint8_t i, uint32_t now_ms) {
    if (now_ms - g_last_ok_ms[i] > app_config::kTofStaleMs) {
        if (g_ready[i]) {
            LOG_W("tof", "side=%u stale %lums -> reinit", i,
                  (unsigned long)(now_ms - g_last_ok_ms[i]));
        }
        g_ready[i] = false;
        g_io_miss[i] = 0;
    }
}

uint16_t median_push(uint8_t i, uint16_t raw) {
    using namespace app_config;
    g_med_buf[i][g_med_pos[i]] = raw;
    g_med_pos[i] = (uint8_t)((g_med_pos[i] + 1) % kTofFilterMedianN);
    if (g_med_count[i] < kTofFilterMedianN) g_med_count[i]++;

    uint16_t tmp[kTofFilterMedianN];
    for (uint8_t n = 0; n < g_med_count[i]; ++n) tmp[n] = g_med_buf[i][n];
    for (uint8_t a = 1; a < g_med_count[i]; ++a) {
        const uint16_t x = tmp[a];
        int b = (int)a - 1;
        while (b >= 0 && tmp[b] > x) {
            tmp[b + 1] = tmp[b];
            --b;
        }
        tmp[b + 1] = x;
    }
    return tmp[g_med_count[i] / 2];
}

void accept_sample(uint8_t i, uint16_t raw, uint32_t now_ms) {
    using namespace app_config;
    const uint16_t med = median_push(i, raw);

    if (!g_filt_seed[i]) {
        g_filt_mm[i] = (float)med;
        g_filt_seed[i] = true;
    } else {
        const float err = (float)med - g_filt_mm[i];
        const float ae = fabsf(err);

        if (ae <= kTofFilterDeadMm) {
            // Xe dung yen: bam ve median rat cham. Cach nay van dap rung vai mm, nhung khong bi "giu
            // sai" sau khi nghieng xe roi tra ve can bang.
            g_track_count[i] = 0;
            g_filt_mm[i] += limit_step(err * kTofFilterHoldAlpha, kTofFilterHoldStepMm);
        } else {
            if (ae >= kTofFilterTrackMm) {
                if (g_track_count[i] < 255) g_track_count[i]++;
            } else {
                g_track_count[i] = 0;
            }
            const bool fast = g_track_count[i] >= kTofFilterTrackCount;
            const float alpha = fast ? kTofFilterFastAlpha : kTofFilterSlowAlpha;
            const float max_step = fast ? kTofFilterFastStepMm : kTofFilterSlowStepMm;
            g_filt_mm[i] += limit_step(err * alpha, max_step);
        }
    }

    if (g_filt_mm[i] < 0.0f) g_filt_mm[i] = 0.0f;
    g_last_mm[i]    = (uint16_t)(g_filt_mm[i] + 0.5f);
    g_last_ok_ms[i] = now_ms;
    g_have[i]       = true;
}

// HARD-RECOVER 1 sensor TREO CỨNG (không có XSHUT): chọn kênh TCA của nó để đưa lên bus, rồi đập
// 9 xung SCL (gỡ nếu sensor đang giữ SDA thấp) + STOP + Wire.begin lại. Tương đương "cúp nguồn" ở
// mức I2C cho sensor đang treo — để hệ TỰ HỒI, không cần cúp nguồn tay.
void tof_hard_recover(sys::Side s) {
    LOG_W("tof", "side=%u TREO -> HARD-RECOVER (chon kenh + dap 9 xung SCL)", sys::idx(s));
    if (!hw::i2c_lock(120)) return;
    tca_select_locked(channel_for(s));   // đưa sensor treo lên bus (TCA giữ kênh kể cả khi Wire.end)
    hw::i2c_bus_recover();               // Wire.end + 9 xung SCL + STOP + Wire.begin (recursive lock OK)
    tca_disable_locked();               // gỡ chọn kênh
    hw::i2c_unlock();
}

// Init lại 1 bên (giữ lock xuyên suốt - init gọi nhiều giao dịch I2C).
void reinit_one(sys::Side s, uint32_t now) {
    const uint8_t i = sys::idx(s);
    g_last_reinit[i] = now;
    if (!hw::i2c_bus_ready()) { g_ready[i] = false; return; }
    if (!hw::i2c_lock(80)) return;

    bool ok = false;
    if (tca_select_locked(channel_for(s))) {
        auto& w = hw::i2c();
        w.beginTransmission(pins::kAddrVl53l0x);
        if (w.endTransmission() == 0) {            // sensor có mặt sau mux
            auto& d = g_dev[i];
            d.setBus(&hw::i2c());
            d.setTimeout(app_config::kTofI2cTimeoutMs);
            if (d.init()) {
                d.setMeasurementTimingBudget(app_config::kTofMeasBudgetUs);
                d.startContinuous(0);              // 0 = back-to-back (nhanh nhất)
                ok = true;
            }
        }
    }
    tca_disable_locked();
    hw::i2c_unlock();

    g_ready[i] = ok;
    g_io_miss[i] = 0;
    if (ok) {
        g_reinit_fail[i] = 0;
        g_last_poll_ms[i] = 0;
        g_last_ok_ms[i] = now;
        filter_reset(i);
        LOG_I("tof", "side=%u ready", i);
    } else {
        if (g_reinit_fail[i] < 255) g_reinit_fail[i]++;
        LOG_W("tof", "side=%u init FAIL #%u (thu lai sau %lums)", i, g_reinit_fail[i],
              (unsigned long)app_config::kTofReinitBackoffMs);
        if (g_reinit_fail[i] >= kTofHardRecoverFails) {   // treo cứng → gỡ bằng 9 xung SCL trên kênh
            g_reinit_fail[i] = 0;
            tof_hard_recover(s);
        }
    }
}
}  // namespace

bool tca_present() {
    if (!hw::i2c_bus_ready()) return false;
    if (!hw::i2c_lock(20)) return false;
    auto& w = hw::i2c();
    w.beginTransmission(pins::kAddrTca9548a);
    const bool ok = (w.endTransmission() == 0);
    hw::i2c_unlock();
    return ok;
}

bool init() {
    if (!tca_present()) {
        LOG_E("tof", "TCA9548A 0x70 KHÔNG thấy - ToF tắt (hệ thống vẫn chạy)");
        return false;
    }
    const uint32_t now = millis();
    reinit_one(sys::Side::Left,  now);
    reinit_one(sys::Side::Right, now);
    return g_ready[0] || g_ready[1];
}

void tick(uint32_t now_ms) {
    if (!hw::i2c_bus_ready()) return;
    const sys::Side s = (g_turn ^= 1) ? sys::Side::Right : sys::Side::Left;
    const uint8_t i = sys::idx(s);

    // Chưa sẵn sàng → thử re-init với backoff (không init storm).
    if (!g_ready[i]) {
        if (now_ms - g_last_reinit[i] >= app_config::kTofReinitBackoffMs) {
            reinit_one(s, now_ms);
        }
        return;
    }

    // Timing budget dang 50ms. Hoi day hon chi tao them traffic TCA/VL53 ma thuong chua co mau moi.
    if (g_last_poll_ms[i] != 0 &&
        now_ms - g_last_poll_ms[i] < app_config::kTofPollPeriodMs) {
        mark_stale_if_needed(i, now_ms);
        return;
    }
    g_last_poll_ms[i] = now_ms;

    // Đọc NON-BLOCKING: chỉ vài thanh ghi, giữ bus rất ngắn.
    if (!hw::i2c_lock(app_config::kTofI2cTimeoutMs)) {
        mark_stale_if_needed(i, now_ms);
        return;   // bus bận → bỏ tick này
    }
    const bool selected = tca_select_locked(channel_for(s));
    bool io_ok = selected;
    if (io_ok) {
        auto& d = g_dev[i];
        const uint8_t st = d.readReg(kRegIntStatus);
        if (st & 0x07) {                                   // data-ready
            const uint16_t mm = d.readReg16Bit(kRegRangeStatus + 10);
            d.writeReg(kRegIntClear, 0x01);                // clear interrupt
            if (mm >= app_config::kTofValidMinMm && mm <= app_config::kTofValidMaxMm) {
                accept_sample(i, mm, now_ms);
            }
        }
        if (d.last_status != 0) io_ok = false;             // có lỗi I2C khi đọc
    }
    // Co lap VL53L0X khoi bus chinh sau moi giao dich. Neu de kenh TCA mo, mot ToF nhieu/treo
    // co the giu SDA/SCL va keo chet ca MPU + OLED tren bus chinh.
    if (selected) tca_disable_locked();
    hw::i2c_unlock();

    // DEBOUNCE: 1 lần lỗi I/O thoáng qua (nhiễu khi motor chạy) KHÔNG hạ sensor — vẫn giữ giá trị tốt
    // gần nhất. Chỉ reinit khi lỗi LIÊN TIẾP đủ nhiều, HOẶC quá hạn thật không có mẫu mới (stale).
    if (io_ok) {
        g_io_miss[i] = 0;
    } else if (g_io_miss[i] < 255) {
        g_io_miss[i]++;
    }
    if (g_io_miss[i] >= kTofMaxIoMiss ||
        (now_ms - g_last_ok_ms[i] > app_config::kTofStaleMs)) {
        g_ready[i] = false;
        g_io_miss[i] = 0;
    }
}

Reading get(sys::Side s) {
    const uint8_t i = sys::idx(s);
    Reading r;
    r.mm = g_last_mm[i];   // luôn trả giá trị tốt gần nhất (App thấy ổn định)
    r.ok = g_have[i] && (millis() - g_last_ok_ms[i] <= app_config::kTofStaleMs);
    return r;
}

uint8_t fault_mask() {
    uint8_t m = 0;
    if (!get(sys::Side::Left).ok)  m |= 0x01;
    if (!get(sys::Side::Right).ok) m |= 0x02;
    return m;
}

}  // namespace tof
