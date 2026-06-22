// ============================================================================
//  main.cpp  -  Entry point THE_END.
//    setup(): init phần cứng + 2 task FreeRTOS rồi rời loop().
//      Core 1 (control): đọc cảm biến + FSM/manual + actuator + telemetry @100Hz.
//      Core 0 (comms):   nhận lệnh BT + gửi telemetry + cập nhật OLED.
// ============================================================================
#include <Arduino.h>
#include <freertos/FreeRTOS.h>
#include <freertos/task.h>
#include <esp_task_wdt.h>
#include "soc/soc.h"
#include "soc/rtc_cntl_reg.h"

#include "comms.h"
#include "config.h"
#include "control.h"
#include "hardware.h"
#include "log.h"
#include "tof.h"

namespace {

// Trạng thái → CHỮ LỚN tiếng Việt (không dấu) cho người dùng. Ưu tiên: rẽ > trạng thái FSM.
const char* user_title(sys::ControlState s, bool armed, uint8_t turn) {
    if (turn == 1) return "RE TRAI";
    if (turn == 2) return "RE PHAI";
    switch (s) {
        case sys::ControlState::BalancingActive: return "CAN BANG";
        case sys::ControlState::ParkingAssist:   return "HA CHAN";
        case sys::ControlState::Homing:          return "THU CHAN";
        case sys::ControlState::Standby:         return "SAN SANG";
        case sys::ControlState::Riding:          return "DANG CHAY";
        case sys::ControlState::Manual:          return "DIEU KHIEN";
        case sys::ControlState::Shutdown:        return "DA TAT";
        case sys::ControlState::Fault:           return "LOI!";
        case sys::ControlState::SafeBoot:        return armed ? "SAN SANG" : "CHO LENH";
        default:                                 return "...";
    }
}

// Lý do lỗi (mã firmware) → CẢNH BÁO tiếng Việt cho người dùng. nullptr = không cảnh báo.
const char* user_warn(sys::FaultLevel lvl, const char* reason) {
    if (lvl < sys::FaultLevel::Limp) return nullptr;     // OK/Degraded: không làm người dùng lo
    if (!reason) return "LOI HE THONG";
    if (strstr(reason, "BAT"))  return "PIN YEU - SAC NGAY";
    if (strstr(reason, "MPU") || strstr(reason, "ATTITUDE")) return "MAT CB NGHIENG";
    if (strstr(reason, "OVERCUR")) return "QUA DONG XILANH";
    return reason;
}

const char* steer_side_label(int8_t side) {
    return side == 0 ? "TRAI" : side == 1 ? "PHAI" : "GIUA";
}

const char* steer_side_short(int8_t side) {
    return side == 0 ? "L" : side == 1 ? "R" : "-";
}

const char* turn_gate_label(uint8_t gate) {
    switch (gate) {
        case 0: return "SAN RE";
        case 1: return "TAT NHA";
        case 2: return "CHO CAN";
        case 3: return "CHO ONDINH";
        case 4: return "QUA TOC";
        case 5: return "SW TAT";
        case 6: return "MAT MPU";
        case 7: return "COOLDOWN";
        default: return "CHO";
    }
}

void init_all() {
    LOG_I("boot", "=== %s v%s ===", app_config::kFwName, app_config::kFwVersion);
    LOG_I("init", "============ HARDWARE INIT ============");
    LOG_I("init", "OLED SSD1309    : %s", hw::oled_init()    ? "OK" : "FAIL");
    LOG_I("init", "MPU6050         : %s", hw::imu_init()     ? "OK" : "FAIL");
    LOG_I("init", "POT L/R         : %s", hw::pot_init()     ? "OK" : "FAIL");
    LOG_I("init", "ACS712 L/R      : %s", hw::current_init() ? "OK" : "FAIL");
    LOG_I("init", "Battery monitor : %s", hw::battery_init() ? "OK" : "FAIL");
    LOG_I("init", "Hall speed (ISR): %s", hw::speed_init()   ? "OK" : "FAIL");
    LOG_I("init", "Digital inputs  : %s", hw::inputs_init()  ? "OK" : "FAIL");
    LOG_I("init", "Config (NVS)    : %s", cfg::begin()       ? "OK" : "FAIL");
    LOG_I("init", "BTS7960 L+R     : %s", hw::cyl_init()     ? "OK" : "FAIL");
    hw::cyl_enable_all(false);
    LOG_I("init", "Solenoid + lock : %s", hw::sol_init()     ? "OK" : "FAIL");
    LOG_I("init", "VL53L0X + TCA   : %s", tof::init() ? "OK" : "FAIL (hệ thống vẫn chạy)");
    control::init();
    LOG_I("init", "BluetoothSPP    : %s ('%s')", comms::bt_init() ? "OK" : "FAIL", app_config::kBtDeviceName);
    LOG_I("init", "Control FSM     : ready (SAFE_BOOT)");
    LOG_I("init", "=======================================");
    LOG_I("boot", "▶ App gửi 'DIA' để chẩn đoán, 'ARM:1' (hoặc 'FORCE_ARM:1') để vào MANUAL");
}

// ----------------------------- Core 1: control -----------------------------
void core1_control_task(void*) {
    esp_task_wdt_add(nullptr);            // canh task này: kẹt >5s (kWdtTimeoutSec) → ESP32 tự reset
    TickType_t last = xTaskGetTickCount();
    for (;;) {
        esp_task_wdt_reset();             // "còn sống" — phải gọi mỗi vòng, nếu task treo sẽ ngừng gọi
        control::tick(millis());
        vTaskDelayUntil(&last, pdMS_TO_TICKS(app_config::kControlTaskPeriodMs));
    }
}

// -------------------------- Core 0: comms + OLED ----------------------------
void core0_comms_task(void*) {
    esp_task_wdt_add(nullptr);            // canh task BT+OLED: treo (BT write/I2C kẹt) >5s → ESP32 tự reset
                                          // → khỏi treo vĩnh viễn (đã thấy thật: Core0 đơ, Core1 vẫn chạy).
    static char buf[512];
    uint32_t last_tlm = 0, last_ui = 0;
    comms::Command cmd;
    for (;;) {
        esp_task_wdt_reset();
        // 1) Nhận lệnh BT.
        while (comms::bt_available() > 0) {
            const int ch = comms::bt_read();
            if (ch < 0) break;
            if (comms::parser_feed((char)ch, cmd)) control::handle_command(cmd);
        }
        // 1b) Cầu lệnh qua USB-Serial (debug trên bàn KHÔNG cần điện thoại): cùng parser như BT.
        while (Serial.available() > 0) {
            const int ch = Serial.read();
            if (ch < 0) break;
            if (comms::parser_feed((char)ch, cmd)) control::handle_command(cmd);
        }
        const uint32_t now = millis();

        // 2) Gửi telemetry DATA.
        if (comms::bt_is_connected() && now - last_tlm >= app_config::kTelemetryAutoMs) {
            last_tlm = now;
            const size_t n = comms::format(buf, sizeof(buf));
            comms::bt_write(reinterpret_cast<const uint8_t*>(buf), n);
        }

        // 3) Cập nhật OLED — MÀN HÌNH NGƯỜI DÙNG: chỉ hiện cái cần cho người lái (trạng thái LỚN,
        //    mức nghiêng + thước bọt nước, pin, tốc độ, chân chống, cảnh báo). Bỏ các số debug
        //    (POT raw, dòng A, ToF mm, từng khóa/solenoid) — quan sát kỹ thuật dùng serial autodbg.
        // 5Hz là đủ cho mắt người — 10Hz cũ chiếm bus I2C gấp đôi vô ích (MPU/ToF cần bus hơn).
        if (now - last_ui >= 200) {
            last_ui = now;
            if (control::steer_check_mode()) {
                const control::SteerDebug sd = control::steer_debug();
                static char row[8][22];
                const char* lines[8] = {
                    row[0], row[1], row[2], row[3],
                    row[4], row[5], row[6], row[7],
                };
                snprintf(row[0], sizeof(row[0]), "TEST LAI - NO AUTO");
                snprintf(row[1], sizeof(row[1]), "DIR:%s", steer_side_label(sd.side));
                snprintf(row[2], sizeof(row[2]), "gzRaw:%+6.1f", sd.gz_raw_dps);
                snprintf(row[3], sizeof(row[3]), "gzMap:%+6.1f", sd.gz_mapped_dps);
                snprintf(row[4], sizeof(row[4]), "steer:%+5.1f", sd.steer_deg);
                snprintf(row[5], sizeof(row[5]), "sMap:%+6.1f", sd.steer_mapped_deg);
                snprintf(row[6], sizeof(row[6]), "body:%+4.1f thA:%4.1f",
                         sd.body_roll_deg, sd.angle_threshold_deg);
                snprintf(row[7], sizeof(row[7]), "r:%s a:%s thR:%4.1f",
                         steer_side_short(sd.rate_side),
                         steer_side_short(sd.angle_side),
                         sd.rate_threshold_dps);
                hw::oled_render(lines, 8);
                vTaskDelay(pdMS_TO_TICKS(app_config::kCommsTaskPeriodMs));
                continue;
            }
            const sys::FaultLevel fl = control::fault_level();
            const uint8_t turn = control::turn_assist();
            const control::AutoDebug ad = control::auto_debug();
            const control::SteerDebug sd = control::steer_debug();
            // chân coi là "đang chống" khi đã hạ quá ~10mm (gần home = đang ở trên).
            const float posL = hw::pos_mm(sys::Side::Left);
            const float posR = hw::pos_mm(sys::Side::Right);
            char foot_line[24] = {0};
            char info_line[24] = {0};

            hw::OledStatus st;
            st.title        = user_title(control::state(), control::armed(), turn);
            st.lean_deg     = control::body_roll_deg();
            st.battery_v    = hw::battery_v();
            st.speed_kmh    = control::speed_filt_kmh();   // tốc độ ĐÃ LỌC EMA (mượt, hết giật Hall)
            st.steer_side   = sd.side;
            st.leg_l_down   = ad.auto_mode ? ad.grounded_l : (posL > 10.0f);
            st.leg_r_down   = ad.auto_mode ? ad.grounded_r : (posR > 10.0f);
            st.bt_connected = comms::bt_is_connected();
            if (ad.auto_mode) {
                const char* ltxt = ad.grounded_l ? "cham" : (ad.stow ? "thu" : (ad.follow ? "nac" : "ha"));
                const char* rtxt = ad.grounded_r ? "cham" : (ad.stow ? "thu" : (ad.follow ? "nac" : "ha"));
                snprintf(foot_line, sizeof(foot_line), "Chan T:%-4s P:%-4s", ltxt, rtxt);
                const char* phase =
                    ad.slope_block  ? "CHO DOC" :
                    ad.stow         ? "THU CHAN" :
                    ad.follow       ? "BAM NAC" :
                    ad.turn_release ? "NHA QUEO" :
                    ad.balance      ? (ad.hold ? "CAN HOLD" : "CAN BANG") :
                    ad.deploy       ? "HA CHAN" : "CHO LENH";
                const auto& c = cfg::get();
                const float vdown = c.v_down_kmh > 0.5f ? c.v_down_kmh : 0.5f;
                const float vup = c.v_up_kmh > vdown ? c.v_up_kmh : vdown;
                if (ad.follow) {
                    // BƯỚC 7: đang bám nấc theo tốc độ — báo % chống + cảnh báo phanh gấp.
                    snprintf(info_line, sizeof(info_line), "AUTO: NAC %u%%%s",
                             (unsigned)ad.sf_pct, ad.brake_fast ? " PHANH" : "");
                } else if (ad.turn_release && turn == 1) {
                    snprintf(info_line, sizeof(info_line), "AUTO: RE TRAI");
                } else if (ad.turn_release && turn == 2) {
                    snprintf(info_line, sizeof(info_line), "AUTO: RE PHAI");
                } else if (!ad.stow && st.speed_kmh < vup && sd.side >= 0 && !ad.turn_ready) {
                    snprintf(info_line, sizeof(info_line), "AUTO: %s", turn_gate_label(ad.turn_gate));
                } else if (!ad.stow && st.speed_kmh < vup && sd.side >= 0 && ad.turn_ready) {
                    snprintf(info_line, sizeof(info_line), "AUTO: SAN RE %s", steer_side_short(sd.side));
                } else if (!ad.stow && st.speed_kmh < vup) {
                    snprintf(info_line, sizeof(info_line), "AUTO: LAI %s", steer_side_label(sd.side));
                } else {
                    snprintf(info_line, sizeof(info_line), "AUTO: %s", phase);
                }
                st.foot_line = foot_line;
                st.info_line = info_line;
            }
            // Cảnh báo: ưu tiên công tắc dừng khẩn, rồi tới lỗi hệ thống (Limp/Fault).
            if (hw::shutdown_pressed()) st.warn = "DA GAT CONG TAC TAT";
            else                        st.warn = user_warn(fl, control::fault_reason());
            hw::oled_status(st);
        }

        vTaskDelay(pdMS_TO_TICKS(app_config::kCommsTaskPeriodMs));
    }
}

}  // namespace

void setup() {
    // ---- TẮT HẲN BROWNOUT DETECTOR (chống ESP32 tự reset → rớt BT) ----
    // Board dev/nguồn yếu: burst radio BT + kích solenoid/động cơ làm 3V3 tụt gai tức thời →
    // brownout trip → SW_CPU_RESET → rớt Bluetooth. Hạ ngưỡng (2.43V) VẪN còn trip → TẮT HẲN:
    // ghi 0 vào RTC_CNTL_BROWN_OUT_REG (clear cả ENA + RST_ENA). ⚠️ Khi tắt, nếu nguồn sụt SÂU
    // thật thì chip không tự bảo vệ → BẮT BUỘC kèm phần cứng tốt (tụ 1000µF ở 3V3-GND, GND chắc).
    WRITE_PERI_REG(RTC_CNTL_BROWN_OUT_REG, 0);

    if (!hw::board_init()) {
        Serial.println(F("[main] board_init FAIL - dừng"));
        for (;;) delay(1000);
    }
    hw::board_info();
    hw::i2c_scan();
    init_all();

    xTaskCreatePinnedToCore(core1_control_task, "control",
                            app_config::kStackControl, nullptr,
                            app_config::kPrioControl, nullptr, app_config::kCoreControl);
    xTaskCreatePinnedToCore(core0_comms_task, "comms",
                            app_config::kStackComms, nullptr,
                            app_config::kPrioComms, nullptr, app_config::kCoreComms);

    LOG_I("boot", "tasks started, leaving loop()");
}

void loop() {
    vTaskDelay(pdMS_TO_TICKS(1000));
}
