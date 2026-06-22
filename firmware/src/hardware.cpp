// ============================================================================
//  hardware.cpp  -  Port GỘP toàn bộ driver đã chạy tốt của ESP32_Ce.
//  Giữ NGUYÊN mọi hoán đổi chân/chiều (xem ghi chú từng khối).
// ============================================================================
#include "hardware.h"

#include <Arduino.h>
#include <SSD1306AsciiWire.h>
#include <driver/adc.h>
#include <esp_chip_info.h>
#include <esp_system.h>
#include <freertos/FreeRTOS.h>
#include <freertos/semphr.h>
#include <cstdarg>
#include <cstring>
#include <math.h>

#include "config.h"
#include "log.h"
#include "pins.h"

namespace hw {

// ============================== I2C bus + mutex =============================
namespace {
SemaphoreHandle_t g_i2c_mutex = nullptr;
bool g_i2c_bus_ok = true;

bool i2c_lines_idle() {
    return digitalRead(pins::kI2cSda) == HIGH && digitalRead(pins::kI2cScl) == HIGH;
}

bool i2c_check_bus(const char* where) {
    const bool idle = i2c_lines_idle();
    if (!idle) {
        g_i2c_bus_ok = false;
        Serial.printf("[i2c] %s: bus stuck (SDA=%u SCL=%u) - skip I2C devices\n",
                      where, (unsigned)digitalRead(pins::kI2cSda),
                      (unsigned)digitalRead(pins::kI2cScl));
    }
    return idle;
}

// ADC ----------------------------------------------------------------------
bool adc1_channel_for_pin(uint8_t pin, adc1_channel_t& ch) {
    switch (pin) {
        case 36: ch = ADC1_CHANNEL_0; return true;
        case 39: ch = ADC1_CHANNEL_3; return true;
        case 33: ch = ADC1_CHANNEL_5; return true;
        case 34: ch = ADC1_CHANNEL_6; return true;
        case 35: ch = ADC1_CHANNEL_7; return true;
        default: return false;
    }
}

bool adc_init() {
    adc1_config_width(ADC_WIDTH_BIT_12);       // 0..4095
    const uint8_t apins[] = { pins::kPotL, pins::kPotR, pins::kBatMonitor,
                              pins::kCurrentL, pins::kCurrentR };
    for (uint8_t p : apins) {
        pinMode(p, INPUT);
        adc1_channel_t ch;
        if (adc1_channel_for_pin(p, ch)) adc1_config_channel_atten(ch, ADC_ATTEN_DB_12);
        else LOG_W("adc", "GPIO%u khong phai ADC1", p);
    }
    return true;
}
inline uint16_t adc_raw(uint8_t pin) {
    adc1_channel_t ch;
    if (!adc1_channel_for_pin(pin, ch)) return 0;
    const int raw = adc1_get_raw(ch);
    if (raw < 0) return 0;
    return (uint16_t)raw;
}
inline uint32_t adc_mv(uint8_t pin) {
    // Tránh analogReadMilliVolts() trong loop 100Hz: framework từng panic IllegalInstruction
    // khi tự calibrate/attach ADC lúc xe đang chạy, làm ESP32 reset và rớt Bluetooth.
    return (uint32_t)((float)adc_raw(pin) * (3300.0f / app_config::kAdcMaxRaw) + 0.5f);
}

bool i2c_init() {
    if (g_i2c_mutex == nullptr) {
        g_i2c_mutex = xSemaphoreCreateRecursiveMutex();   // recursive: lock lồng nhau OK
        if (g_i2c_mutex == nullptr) { Serial.println(F("[i2c] mutex FAIL")); return false; }
    }
    const bool ok = Wire.begin(pins::kI2cSda, pins::kI2cScl, app_config::kI2cBusHz);
    Wire.setTimeOut(app_config::kI2cTransactionTimeoutMs);
    g_i2c_bus_ok = ok && i2c_check_bus("init");
    if (!ok) Serial.println(F("[i2c] Wire.begin FAIL"));
    return ok;
}

const char* reset_reason_name(esp_reset_reason_t r) {
    switch (r) {
        case ESP_RST_POWERON:  return "POWERON";
        case ESP_RST_SW:       return "SW";
        case ESP_RST_PANIC:    return "PANIC";
        case ESP_RST_TASK_WDT: return "TASK_WDT";
        case ESP_RST_INT_WDT:  return "INT_WDT";
        case ESP_RST_BROWNOUT: return "BROWNOUT";
        default:               return "OTHER";
    }
}
}  // namespace

TwoWire& i2c() { return Wire; }
bool i2c_lock(uint32_t ms) {
    if (g_i2c_mutex == nullptr) return true;
    return xSemaphoreTakeRecursive(g_i2c_mutex, pdMS_TO_TICKS(ms)) == pdTRUE;
}
void i2c_unlock() { if (g_i2c_mutex) xSemaphoreGiveRecursive(g_i2c_mutex); }
bool i2c_bus_ready() {
    // KHÔNG kiểm tra mức SDA/SCL mỗi lần đọc nữa: khi động cơ chạy, nhiễu làm 1 lần đọc chân xuống
    // thấp là LATCH g_i2c_bus_ok=false → giết toàn bộ I2C (MPU+ToF) → báo NO_ATTITUDE/TOF_LOST sai.
    // Mỗi giao dịch đã tự nối tiếp qua mutex (I2cGuard). Bus KẸT THẬT sẽ làm transaction fail liên tục
    // → đếm lỗi MPU/ToF → i2c_bus_recover() (đập 9 xung SCL) xử lý. Ở đây chỉ trả cờ tổng.
    return g_i2c_bus_ok;
}

// PHỤC HỒI BUS I2C khi 1 slave ghim SDA thấp (kẹt cứng do brownout/EMI giữa giao dịch):
//  đập tối đa 9 xung SCL (1 byte=8bit+ACK) tới khi slave nhả SDA → phát STOP → khởi động lại Wire.
//  Cũng GỠ LATCH g_i2c_bus_ok (trước đây 1 lần kẹt là chết I2C tới khi reboot). Trả true nếu bus rảnh.
//  Gọi trên Core 1 khi nghi bus kẹt (mọi giao dịch fail). Chiếm bus <0.2ms — có lấy mutex.
bool i2c_bus_recover() {
    if (g_i2c_mutex != nullptr &&
        xSemaphoreTakeRecursive(g_i2c_mutex, pdMS_TO_TICKS(50)) != pdTRUE) {
        return false;  // không khoá được bus → để lần sau
    }
    Wire.end();
    pinMode(pins::kI2cSda, INPUT_PULLUP);
    pinMode(pins::kI2cScl, OUTPUT);
    digitalWrite(pins::kI2cScl, HIGH);
    delayMicroseconds(10);
    bool sda_released = (digitalRead(pins::kI2cSda) == HIGH);
    for (uint8_t i = 0; i < 9 && !sda_released; ++i) {           // xả nốt byte slave đang giữ
        digitalWrite(pins::kI2cScl, LOW);  delayMicroseconds(8);
        digitalWrite(pins::kI2cScl, HIGH); delayMicroseconds(8);
        sda_released = (digitalRead(pins::kI2cSda) == HIGH);
    }
    // Phát STOP: SDA thấp → SCL cao → SDA cao (đưa slave về trạng thái rảnh).
    pinMode(pins::kI2cSda, OUTPUT);
    digitalWrite(pins::kI2cSda, LOW);  delayMicroseconds(8);
    digitalWrite(pins::kI2cScl, HIGH); delayMicroseconds(8);
    digitalWrite(pins::kI2cSda, HIGH); delayMicroseconds(8);
    // Trả chân về INPUT_PULLUP + khởi động lại Wire.
    pinMode(pins::kI2cSda, INPUT_PULLUP);
    pinMode(pins::kI2cScl, INPUT_PULLUP);
    Wire.begin(pins::kI2cSda, pins::kI2cScl, app_config::kI2cBusHz);
    Wire.setTimeOut(app_config::kI2cTransactionTimeoutMs);
    const bool idle = i2c_lines_idle();
    if (idle) g_i2c_bus_ok = true;                               // GỠ latch → cho I2C chạy lại
    if (g_i2c_mutex) xSemaphoreGiveRecursive(g_i2c_mutex);
    LOG_W("i2c", "bus-recover: SDA nha=%d, bus r-anh=%d -> %s",
          sda_released ? 1 : 0, idle ? 1 : 0, idle ? "OK" : "VAN KET");
    return idle;
}

void i2c_scan() {
    Serial.println(F("[i2c] scanning 0x03..0x77 ..."));
    if (!i2c_bus_ready()) {
        Serial.println(F("[i2c] scan skipped - bus not idle"));
        return;
    }
    uint8_t found = 0;
    for (uint8_t a = 0x03; a <= 0x77; ++a) {
        I2cGuard lock(20);
        if (!lock.ok()) continue;
        Wire.beginTransmission(a);
        if (Wire.endTransmission() == 0) { Serial.printf("  - device at 0x%02X\n", a); ++found; }
    }
    Serial.printf("[i2c] scan done, %u device(s)\n", found);
}

bool board_init() {
    Serial.begin(115200);
    delay(50);
    bool ok = true;
    ok &= i2c_init();
    ok &= adc_init();
    return ok;
}
void board_info() {
    esp_chip_info_t info{};
    esp_chip_info(&info);
    Serial.println();
    Serial.println(F("=============================================="));
    Serial.printf("  %s  v%s\n", app_config::kFwName, app_config::kFwVersion);
    Serial.println(F("=============================================="));
    Serial.printf("  Chip      : ESP32, %d cores, rev %d\n", info.cores, info.revision);
    Serial.printf("  Flash     : %u MB\n", (unsigned)(ESP.getFlashChipSize() / (1024 * 1024)));
    Serial.printf("  Free heap : %u bytes\n", (unsigned)ESP.getFreeHeap());
    Serial.printf("  Reset     : %s\n", reset_reason_name(esp_reset_reason()));
    Serial.printf("  SDK       : %s\n", ESP.getSdkVersion());
    Serial.println(F("----------------------------------------------"));
}

// ================================ MPU6050 ===================================
namespace {
constexpr uint8_t MPU_PWR_MGMT_1   = 0x6B;
constexpr uint8_t MPU_CONFIG       = 0x1A;
constexpr uint8_t MPU_GYRO_CONFIG  = 0x1B;
constexpr uint8_t MPU_ACCEL_CONFIG = 0x1C;
constexpr uint8_t MPU_ACCEL_XOUT_H = 0x3B;
constexpr float   kAccelLsbPerG    = 16384.0f;   // ±2g
constexpr float   kGyroLsbPerDps   = 131.0f;     // ±250 dps
constexpr float   kCompAlpha       = 0.98f;
// EMA lọc ĐẦU RA roll/pitch (dẹp jitter còn sót sau DLPF). alpha cao = mượt hơn nhưng trễ hơn.
// τ ≈ alpha*dt/(1-alpha); 0.85 @100Hz ≈ 57ms (đủ mượt, trễ không đáng kể khi đỗ).
constexpr float   kOutEmaAlpha     = 0.85f;
// "Đã ổn định": |roll_rate| (dps) dưới mức này = xe không rung/lắc → an toàn để CHỐT mục tiêu cân bằng.
constexpr float   kSettleRateDps   = 1.5f;

struct ImuState {
    float gx_bias = 0, gy_bias = 0, gz_bias = 0;
    float roll = 0, pitch = 0, roll_zero = 0, pitch_zero = 0;
    float roll_out = 0, pitch_out = 0, roll_rate = 0, yaw_rate = 0;
    float roll_filt = 0, pitch_filt = 0;   // đầu ra đã EMA (dùng cho điều khiển/telemetry)
    bool  filt_seeded = false;
    uint32_t last_ms = 0;
    uint8_t miss = 0;        // số lần đọc HỤT liên tiếp (debounce: tránh báo "chết" do nhiễu thoáng qua)
    bool ok = false;
} g_imu;
// Chỉ coi MPU "chết" sau ngần này lần đọc hụt LIÊN TIẾP (~80ms @100Hz). 1-2 lần hụt do nhiễu khi
// động cơ chạy là BÌNH THƯỜNG → giữ ok + dùng giá trị roll/pitch gần nhất, KHÔNG báo lỗi lập bập.
constexpr uint8_t kImuMaxMiss = 8;

bool mpu_write(uint8_t reg, uint8_t val) {
    if (!i2c_bus_ready()) return false;
    I2cGuard lock;
    if (!lock.ok()) return false;
    Wire.beginTransmission(pins::kAddrMpu6050);
    Wire.write(reg); Wire.write(val);
    return Wire.endTransmission() == 0;
}
struct MpuRaw { int16_t ax, ay, az, gx, gy, gz; };
bool mpu_read(MpuRaw& o) {
    if (!i2c_bus_ready()) return false;
    I2cGuard lock;
    if (!lock.ok()) return false;
    Wire.beginTransmission(pins::kAddrMpu6050);
    Wire.write(MPU_ACCEL_XOUT_H);
    if (Wire.endTransmission(false) != 0) return false;
    if (Wire.requestFrom(pins::kAddrMpu6050, (uint8_t)14) != 14) return false;
    auto r16 = [&]() -> int16_t { uint8_t h = Wire.read(), l = Wire.read(); return (int16_t)((h << 8) | l); };
    o.ax = r16(); o.ay = r16(); o.az = r16();
    (void)r16();                       // temp - bỏ
    o.gx = r16(); o.gy = r16(); o.gz = r16();
    return true;
}
inline float a_g(int16_t r)  { return (float)r / kAccelLsbPerG; }
inline float g_dps(int16_t r){ return (float)r / kGyroLsbPerDps; }

void imu_seed_and_zero() {
    // seed attitude từ accel + đặt zero (xe đứng yên lúc boot)
    double sx = 0, sy = 0, sz = 0; uint16_t got = 0;
    for (uint8_t i = 0; i < 16; ++i) { MpuRaw s; if (mpu_read(s)) { sx += a_g(s.ax); sy += a_g(s.ay); sz += a_g(s.az); ++got; } delay(2); }
    if (got) {
        const float ax = sx / got, ay = sy / got, az = sz / got;
        const float aroll  = atan2f(ay, sqrtf(ax*ax + az*az)) * 57.29578f;
        const float apitch = atan2f(-ax, sqrtf(ay*ay + az*az)) * 57.29578f;
        g_imu.roll = apitch; g_imu.pitch = aroll;   // MPU gá xoay 90° → swap
    }
    g_imu.roll_zero = g_imu.roll; g_imu.pitch_zero = g_imu.pitch;
    g_imu.filt_seeded = false;   // EMA seed lại theo zero mới (tránh giật sau CAL)
    LOG_I("imu", "angle zero set: roll0=%.2f pitch0=%.2f", g_imu.roll_zero, g_imu.pitch_zero);
}
}  // namespace

bool imu_init() {
    if (!i2c_bus_ready()) { LOG_E("mpu", "I2C bus kẹt - bỏ qua MPU6050"); g_imu.ok = false; return false; }
    I2cGuard ping;
    bool present = false;
    if (ping.ok()) { Wire.beginTransmission(pins::kAddrMpu6050); present = (Wire.endTransmission() == 0); }
    if (!present) { LOG_E("mpu", "không thấy 0x%02X", pins::kAddrMpu6050); g_imu.ok = false; return false; }
    bool ok = true;
    ok &= mpu_write(MPU_PWR_MGMT_1, 0x01);    // wake, clock PLL gyro-X
    ok &= mpu_write(MPU_CONFIG,       0x06);  // DLPF ~5Hz - lọc MẠNH rung động cơ (đỗ xe chậm, trễ ~19ms vô hại)
    ok &= mpu_write(MPU_GYRO_CONFIG,  0x00);  // ±250 dps
    ok &= mpu_write(MPU_ACCEL_CONFIG, 0x00);  // ±2g
    if (!ok) { LOG_E("mpu", "config FAIL"); g_imu.ok = false; return false; }
    LOG_I("mpu", "ready (±2g, ±250 dps, DLPF 5Hz)");
    imu_recalibrate();
    g_imu.ok = true; g_imu.last_ms = millis();
    return true;
}

void imu_recalibrate() {
    LOG_I("imu", "calibrating %u samples, giữ xe đứng yên...", app_config::kMpuBootCalibSamples);
    double sx = 0, sy = 0, sz = 0; uint16_t got = 0;
    for (uint16_t i = 0; i < app_config::kMpuBootCalibSamples; ++i) {
        MpuRaw s; if (mpu_read(s)) { sx += g_dps(s.gx); sy += g_dps(s.gy); sz += g_dps(s.gz); ++got; } delay(2);
    }
    if (got) {
        g_imu.gx_bias = sx / got; g_imu.gy_bias = sy / got; g_imu.gz_bias = sz / got;
        imu_seed_and_zero(); g_imu.last_ms = millis();
        LOG_I("imu", "bias gyro: %.3f / %.3f / %.3f dps", g_imu.gx_bias, g_imu.gy_bias, g_imu.gz_bias);
    }
}

namespace {
void imu_update() {
    MpuRaw s;
    if (!mpu_read(s)) {
        // Đọc hụt 1 lần (nhiễu I2C khi motor chạy) → GIỮ ok + roll/pitch cũ; chỉ "chết" sau nhiều lần liên tiếp.
        if (g_imu.miss < 255) g_imu.miss++;
        if (g_imu.miss >= kImuMaxMiss) g_imu.ok = false;
        return;
    }
    g_imu.miss = 0;
    const float ax = a_g(s.ax), ay = a_g(s.ay), az = a_g(s.az);
    const float gx = g_dps(s.gx) - g_imu.gx_bias;
    const float gy = g_dps(s.gy) - g_imu.gy_bias;
    const float gz = g_dps(s.gz) - g_imu.gz_bias;
    const uint32_t now = millis();
    const float dt = (g_imu.last_ms == 0) ? 0.01f : (float)(now - g_imu.last_ms) / 1000.0f;
    g_imu.last_ms = now;
    const float aroll  = atan2f(ay, sqrtf(ax*ax + az*az)) * 57.29578f;
    const float apitch = atan2f(-ax, sqrtf(ay*ay + az*az)) * 57.29578f;
    const float roll_a = apitch, pitch_a = aroll;   // swap 90°
    g_imu.roll  = kCompAlpha * (g_imu.roll  + gy * dt) + (1 - kCompAlpha) * roll_a;
    g_imu.pitch = kCompAlpha * (g_imu.pitch + gx * dt) + (1 - kCompAlpha) * pitch_a;
    g_imu.roll_out  = g_imu.roll  - g_imu.roll_zero;
    g_imu.pitch_out = g_imu.pitch - g_imu.pitch_zero;
    g_imu.roll_rate = gy; g_imu.yaw_rate = gz;
    // Lớp 2: EMA lọc đầu ra (seed lần đầu để khỏi ramp từ 0).
    if (!g_imu.filt_seeded) {
        g_imu.roll_filt = g_imu.roll_out; g_imu.pitch_filt = g_imu.pitch_out; g_imu.filt_seeded = true;
    } else {
        g_imu.roll_filt  = kOutEmaAlpha * g_imu.roll_filt  + (1 - kOutEmaAlpha) * g_imu.roll_out;
        g_imu.pitch_filt = kOutEmaAlpha * g_imu.pitch_filt + (1 - kOutEmaAlpha) * g_imu.pitch_out;
    }
    g_imu.ok = true;
}
}  // namespace
float imu_roll()      { return g_imu.roll_filt; }   // đã EMA (mượt) - dùng cho điều khiển/telemetry
float imu_pitch()     { return g_imu.pitch_filt; }
float imu_pitch_raw() { return g_imu.pitch_out; }   // raw before output EMA, for pitch observer
float imu_roll_raw()  { return g_imu.roll_out; }    // thô (chưa EMA) - nếu cần phản ứng nhanh
float imu_roll_rate() { return g_imu.roll_rate; }
float imu_yaw_rate()  { return g_imu.yaw_rate; }
bool  imu_settled()   { return fabsf(g_imu.roll_rate) < kSettleRateDps; }  // xe đứng yên, không rung/lắc
bool  imu_ok()        { return g_imu.ok; }
// MỐC 0 tư thế (roll_zero/pitch_zero) — để LƯU/KHÔI PHỤC qua NVS, giữ chuẩn góc lái khi reboot.
void  imu_zero_here() { g_imu.roll_zero = g_imu.roll; g_imu.pitch_zero = g_imu.pitch; g_imu.filt_seeded = false; }
void  imu_set_zero(float roll_z, float pitch_z) { g_imu.roll_zero = roll_z; g_imu.pitch_zero = pitch_z; g_imu.filt_seeded = false; }
void  imu_get_zero(float& roll_z, float& pitch_z) { roll_z = g_imu.roll_zero; pitch_z = g_imu.pitch_zero; }

// ============================ POT hành trình ================================
//  ⚠️ HOÁN ĐỔI: Side::Left đọc GPIO35 (kPotR), Side::Right đọc GPIO34 (kPotL).
namespace {
struct PotCh { uint8_t pin; uint16_t raw_filt; float mm; };
PotCh g_pot[sys::kSideCount] = { { pins::kPotR, 0, 0 }, { pins::kPotL, 0, 0 } };

void pot_calib(sys::Side s, uint16_t& lo, uint16_t& hi) {
    const auto& c = cfg::get();
    if (s == sys::Side::Left) { lo = c.pot_l_min; hi = c.pot_l_max; }
    else                      { lo = c.pot_r_min; hi = c.pot_r_max; }
}
float map_mm(uint16_t raw, uint16_t lo, uint16_t hi) {
    if (hi <= lo || raw <= lo) return 0.0f;
    if (raw >= hi) return app_config::kCylStrokeMm;
    return (float)(raw - lo) / (hi - lo) * app_config::kCylStrokeMm;
}
uint16_t adc_avg(uint8_t pin) {
    uint32_t sum = 0;
    adc_raw(pin); delayMicroseconds(50); // bỏ mẫu đầu sau khi mux ADC đổi kênh
    for (uint8_t i = 0; i < 8; ++i) { sum += adc_raw(pin); delayMicroseconds(150); }
    return (uint16_t)(sum / 8);
}
// Trung bình milivolt qua NHIỀU mẫu trải > 1 chu kỳ PWM (5kHz=200µs) → KHỬ ripple dòng do PWM
// băm (nguyên nhân "dòng gập ghềnh" khi jog). 24 mẫu × ~15µs ≈ 360µs span (>1 chu kỳ).
uint32_t adc_mv_avg(uint8_t pin, uint8_t n = 24) {
    uint32_t sum = 0;
    adc_raw(pin); delayMicroseconds(20);
    adc_raw(pin); delayMicroseconds(20);
    for (uint8_t i = 0; i < n; ++i) { sum += adc_mv(pin); delayMicroseconds(5); }
    return sum / n;
}
void pot_update() {
    for (uint8_t i = 0; i < sys::kSideCount; ++i) {
        const uint16_t r = adc_avg(g_pot[i].pin);
        g_pot[i].raw_filt = (uint16_t)(0.7f * g_pot[i].raw_filt + 0.3f * r);
        uint16_t lo, hi; pot_calib((sys::Side)i, lo, hi);
        g_pot[i].mm = map_mm(g_pot[i].raw_filt, lo, hi);
    }
}
}  // namespace
bool pot_init() { for (auto& c : g_pot) c.raw_filt = adc_avg(c.pin); return true; }
float    pos_mm(sys::Side s)  { return g_pot[sys::idx(s)].mm; }
uint16_t pot_raw(sys::Side s) { return g_pot[sys::idx(s)].raw_filt; }

// ============================== ACS712 dòng =================================
//  SWAP để khớp motor đấu chéo: Side::Left = GPIO33, Side::Right = GPIO39.
namespace {
struct CurCh { uint8_t pin; float scale; float zero_mv; float amp; bool over; uint32_t over_since; uint32_t idle_since; };
CurCh g_cur[sys::kSideCount] = {
    // ⚠️ SWAP để khớp motor đấu chéo (xác nhận khi test: jog trái → dòng ở GPIO33).
    { pins::kCurrentR, app_config::kAcsDividerRatio, 1650.0f, 0, false, 0, 0 },  // Side::Left  → GPIO33
    { pins::kCurrentL, app_config::kAcsDividerRatio, 1650.0f, 0, false, 0, 0 },  // Side::Right → GPIO39
};
float choose_scale(float gpio_zero_mv) {
    const float direct_err  = fabsf(gpio_zero_mv - 2500.0f);
    const float divider_err = fabsf(gpio_zero_mv * app_config::kAcsDividerRatio - 2500.0f);
    if (gpio_zero_mv > 2100.0f && direct_err < divider_err) return 1.0f;
    return app_config::kAcsDividerRatio;
}
void current_update() {
    const uint32_t now = millis();
    for (uint8_t i = 0; i < sys::kSideCount; ++i) {
        CurCh& c = g_cur[i];
        const float mv  = (float)adc_mv_avg(c.pin, 32) * c.scale;   // TB 32 mẫu → khử ripple PWM/sag lúc chạy
        // AUTO-ZERO chống trôi: motor bên này TẮT đủ lâu → kéo CHẬM zero_mv về mv hiện
        // tại (lúc nghỉ đọc ~0A, tự bù trôi nhiệt/áp ACS712). Motor CHẠY → đóng băng zero
        // (giữ nguyên dòng thật, kể cả đỉnh lúc khởi động và lúc tới hết hành trình).
        if (cyl_duty((sys::Side)i) == 0) {
            if (c.idle_since == 0) c.idle_since = now;
            if (now - c.idle_since >= app_config::kAcsAutoZeroDelayMs &&
                fabsf(mv - c.zero_mv) < app_config::kAcsAutoZeroMaxAmp * app_config::kAcsMvPerAmp) {
                c.zero_mv += app_config::kAcsAutoZeroAlpha * (mv - c.zero_mv);
            }
        } else {
            c.idle_since = 0;
        }
        float amp = (mv - c.zero_mv) / app_config::kAcsMvPerAmp;
        if (fabsf(amp) < app_config::kAcsDeadbandAmp) amp = 0.0f;   // vùng chết: lúc rảnh = 0A
        c.amp = 0.6f * c.amp + 0.4f * amp;
        if (fabsf(c.amp) > app_config::kAcsOverCurrentAmp) {
            if (c.over_since == 0) c.over_since = now;
            if (now - c.over_since > app_config::kAcsOverCurrentMs) c.over = true;
        } else { c.over_since = 0; c.over = false; }
    }
}
}  // namespace
bool current_init() {
    for (auto& c : g_cur) {
        double sum = 0;
        for (uint16_t i = 0; i < app_config::kAcsCalibSamples; ++i) {
            sum += (float)adc_mv_avg(c.pin, 12);
            delay(1);
        }
        const float gpio_zero = sum / app_config::kAcsCalibSamples;
        c.scale = choose_scale(gpio_zero);
        c.zero_mv = gpio_zero * c.scale;
        c.amp = 0.0f;
        LOG_I("acs", "pin=%u zero=%.0f mV scale=%.2f", c.pin, c.zero_mv, c.scale);
    }
    return true;
}
float current_a(sys::Side s)     { return g_cur[sys::idx(s)].amp; }
bool  over_current(sys::Side s)  { return g_cur[sys::idx(s)].over; }

// ================================ Battery ===================================
namespace { float g_batt = 0;
void battery_update() {
    const float vpin = (float)adc_mv_avg(pins::kBatMonitor, 8) / 1000.0f;
    g_batt = 0.8f * g_batt + 0.2f * (vpin * app_config::kBatDividerRatio);
}}
bool  battery_init() { battery_update(); return true; }
float battery_v()    { return g_batt; }

// =============================== Hall speed =================================
namespace {
volatile uint32_t g_pulses = 0;
volatile uint32_t g_last_edge_us = 0;
uint32_t g_last_calc_ms = 0, g_last_pulses = 0;
float    g_kmh = 0;
void IRAM_ATTR hall_isr() {
    const uint32_t now = micros();
    if (now - g_last_edge_us >= app_config::kHallDebounceUs) { g_pulses++; g_last_edge_us = now; }
}
void speed_update() {
    const uint32_t now = millis();
    const uint32_t dt = now - g_last_calc_ms;
    if (dt < 50) return;
    noInterrupts(); const uint32_t p = g_pulses; interrupts();
    const uint32_t dp = p - g_last_pulses;
    g_last_pulses = p; g_last_calc_ms = now;
    const float circ = app_config::kWheelDiameterM * 3.14159265f;
    const float rev  = (float)dp / app_config::kHallMagnets;
    const float v_kmh = (dt > 0) ? (rev * circ * 1000.0f / dt) * 3.6f : 0.0f;
    g_kmh = 0.7f * g_kmh + 0.3f * v_kmh;
}}
bool  speed_init() {
    pinMode(pins::kHallSpeed, INPUT);
    attachInterrupt(digitalPinToInterrupt(pins::kHallSpeed), hall_isr, FALLING);
    g_last_calc_ms = millis();
    LOG_I("speed", "Hall pin %u, %u nam châm/vòng", pins::kHallSpeed, app_config::kHallMagnets);
    return true;
}
float speed_kmh() { return g_kmh; }

// ====================== Digital inputs (lock + shutdown) ====================
//  KHÔNG hoán: Side::Left = kLockL (GPIO16), Side::Right = kLockR (GPIO17).
namespace {
struct DebIn { uint8_t pin; bool stable; uint32_t t_ms; };
DebIn g_shut = { pins::kShutdownSw, false, 0 };
DebIn g_lock[sys::kSideCount] = { { pins::kLockL, false, 0 }, { pins::kLockR, false, 0 } };
void deb(DebIn& d) {           // active LOW
    const bool active = (digitalRead(d.pin) == LOW);
    if (active != d.stable) { if (millis() - d.t_ms >= app_config::kLockDebounceMs) { d.stable = active; d.t_ms = millis(); } }
    else d.t_ms = millis();
}
void inputs_update() { deb(g_shut); deb(g_lock[0]); deb(g_lock[1]); }
}  // namespace
bool inputs_init() {
    pinMode(g_shut.pin, INPUT_PULLUP);
    for (auto& l : g_lock) pinMode(l.pin, INPUT_PULLUP);
    return true;
}
bool lock_closed(sys::Side s)  { return g_lock[sys::idx(s)].stable; }
bool shutdown_pressed()        { return g_shut.stable; }

// ============================= BTS7960 xi lanh ==============================
//  ⚠️ HOÁN ĐỔI Trái↔Phải: Side::Left dùng chân "R" của pin_map, Side::Right
//  dùng chân "L" (motor đấu chéo). kInvertDuty khớp chiều POT đã test: +pwm hệ thống = duỗi.
namespace {
struct CylCh { uint8_t rpwm, lpwm, en, ch_r, ch_l; bool enabled; int16_t last; };
CylCh g_cyl[sys::kSideCount] = {
    { pins::kCylRRpwm, pins::kCylRLpwm, pins::kCylREn, app_config::kPwmChCylRR, app_config::kPwmChCylRL, false, 0 },
    { pins::kCylLRpwm, pins::kCylLLpwm, pins::kCylLEn, app_config::kPwmChCylLR, app_config::kPwmChCylLL, false, 0 },
};
constexpr bool kInvertDuty[sys::kSideCount] = { true, false };  // Side::Right ĐẢO: dây motor phải mắc ngược +/-
void cyl_write_raw(CylCh& c, int16_t duty) {
    if (!c.enabled) { ledcWrite(c.ch_r, 0); ledcWrite(c.ch_l, 0); c.last = 0; return; }
    if (duty >  (int16_t)app_config::kPwmMax) duty =  app_config::kPwmMax;
    if (duty < -(int16_t)app_config::kPwmMax) duty = -app_config::kPwmMax;
    if (duty >= 0) { ledcWrite(c.ch_l, 0); ledcWrite(c.ch_r, (uint32_t)duty); }
    else           { ledcWrite(c.ch_r, 0); ledcWrite(c.ch_l, (uint32_t)(-duty)); }
    c.last = duty;
}
}  // namespace
bool cyl_init() {
    for (auto& c : g_cyl) {
        pinMode(c.en, OUTPUT); digitalWrite(c.en, LOW);
        ledcSetup(c.ch_r, app_config::kPwmFreqHz, app_config::kPwmBits);
        ledcSetup(c.ch_l, app_config::kPwmFreqHz, app_config::kPwmBits);
        ledcAttachPin(c.rpwm, c.ch_r);
        ledcAttachPin(c.lpwm, c.ch_l);
        ledcWrite(c.ch_r, 0); ledcWrite(c.ch_l, 0);
        c.enabled = false; c.last = 0;
    }
    LOG_I("cyl", "ready (2x BTS7960 LEDC 5kHz)");
    return true;
}
void cyl_enable(sys::Side s, bool en) {
    auto& c = g_cyl[sys::idx(s)];
    if (!en) { ledcWrite(c.ch_r, 0); ledcWrite(c.ch_l, 0); c.last = 0; }
    digitalWrite(c.en, en ? HIGH : LOW);
    c.enabled = en;
}
void cyl_enable_all(bool en) { cyl_enable(sys::Side::Left, en); cyl_enable(sys::Side::Right, en); }
void cyl_drive(sys::Side s, int16_t pwm) {
    if (kInvertDuty[sys::idx(s)]) pwm = -pwm;            // căn chiều vs POT
    if (pwm != 0) {                                       // ngưỡng tối thiểu (dead-band)
        const int16_t sign = (pwm > 0) ? 1 : -1;
        const int16_t mag  = (pwm > 0) ? pwm : -pwm;
        pwm = (mag < (int16_t)app_config::kPwmMinDuty) ? 0 : (int16_t)(sign * mag);
    }
    cyl_write_raw(g_cyl[sys::idx(s)], pwm);
}
void cyl_stop_all() { for (auto& c : g_cyl) cyl_write_raw(c, 0); }
int16_t cyl_duty(sys::Side s) { return g_cyl[sys::idx(s)].last; }

// =============================== Solenoid khóa ==============================
//  KHÔNG hoán: Side::Left = kSolL (GPIO27), Side::Right = kSolR (GPIO26).
//  State-machine chống nóng: kích mở tối đa 1s; muốn khóa = nghỉ hẳn (fail-safe).
namespace {
// active = đang trong chu kỳ kích (latch). t0 = lúc bắt đầu kích. open_since = lúc cảm biến
// bắt đầu báo HỞ liên tục (0 = đang đóng). Trái/Phải mỗi bên 1 SolCh độc lập.
struct SolCh { uint8_t pin; bool active; uint32_t t0; uint32_t open_since; };
SolCh g_sol[sys::kSideCount] = { { pins::kSolL, false, 0, 0 }, { pins::kSolR, false, 0, 0 } };
constexpr uint32_t kSolMaxEnergizeMs = 5000;   // trần nhiệt: kích tối đa 5s/chu kỳ (cứu cuộn dây)
}  // namespace
bool sol_init() {
    for (auto& c : g_sol) { pinMode(c.pin, OUTPUT); digitalWrite(c.pin, LOW); c.active = false; c.t0 = millis(); c.open_since = 0; }
    return true;
}
// open=true  : NÚT MỞ → khởi động kích, NHƯNG chỉ khi cảm biến khóa bên đó đang ĐÓNG
//              (khóa đã hở sẵn thì không cần kích). Latch tự duy trì trong update_lock().
// open=false : NÚT KHÓA → hủy kích thủ công.
void sol_request(sys::Side s, bool open) {
    auto& c = g_sol[sys::idx(s)];
    if (open) {
        if (c.active) return;                       // đang kích rồi, bỏ qua nhấn lặp
        if (lock_closed(s)) {                        // CHỈ kích khi khóa đang ĐÓNG
            c.active = true; c.t0 = millis(); c.open_since = 0;
            LOG_I("lock", "side=%u UNLOCK start (kich den khi khoa mo)", sys::idx(s));
        } else {
            LOG_I("lock", "side=%u khoa da HO san -> bo qua, khong kich", sys::idx(s));
        }
    } else {
        if (c.active) { c.active = false; LOG_I("lock", "side=%u CANCEL kich (nut KHOA)", sys::idx(s)); }
    }
}
bool sol_is_open(sys::Side s) { return g_sol[sys::idx(s)].active; }
void update_lock() {
    const uint32_t now = millis();
    for (uint8_t i = 0; i < sys::kSideCount; ++i) {
        auto& c = g_sol[i];
        if (!c.active) { digitalWrite(c.pin, LOW); continue; }

        // Duy trì kích đến khi cảm biến khóa bên này báo MỞ. Solenoid kích gây NHIỄU làm
        // cảm biến đọc 'hở' giả tích tắc → CHỈ coi là đã mở khi đọc HỞ LIÊN TỤC >= confirm.
        const bool open_now = !lock_closed((sys::Side)i);
        if (open_now) { if (c.open_since == 0) c.open_since = now; }
        else          { c.open_since = 0; }
        const bool confirmed_open = (c.open_since != 0)
                                    && (now - c.open_since >= app_config::kLockReleaseConfirmMs);

        if (confirmed_open) {                        // khóa đã MỞ → nhiệm vụ xong, ngừng kích
            c.active = false; digitalWrite(c.pin, LOW);
            LOG_I("lock", "side=%u khoa da MO -> ngung kich", i);
        } else if ((now - c.t0) >= kSolMaxEnergizeMs) {  // trần nhiệt → ngừng cứu cuộn dây
            c.active = false; digitalWrite(c.pin, LOW);
            LOG_W("lock", "side=%u TRAN NHIET %lums -> ngung (khoa van chua mo!)", i, (unsigned long)kSolMaxEnergizeMs);
        } else {
            digitalWrite(c.pin, HIGH);               // tiếp tục kích
        }
    }
}

// ================================== OLED ====================================
namespace {
SSD1306AsciiWire g_oled;
bool g_oled_ready = false;
bool oled_ping(uint8_t a) {
    if (!i2c_bus_ready()) return false;
    I2cGuard lock;
    if (!lock.ok()) return false;
    Wire.beginTransmission(a);
    return Wire.endTransmission() == 0;
}
}  // namespace
bool oled_init() {
    if (!i2c_bus_ready()) { LOG_W("oled", "I2C bus kẹt - bỏ qua OLED"); return false; }
    const uint8_t addr = oled_ping(pins::kAddrOledSsd) ? pins::kAddrOledSsd : 0x3D;
    if (!oled_ping(addr)) { LOG_W("oled", "không thấy (0x3C/0x3D)"); return false; }
    I2cGuard lock(200);
    if (!lock.ok()) return false;
    g_oled.begin(&Adafruit128x64, addr);
    g_oled.setFont(System5x7);
    g_oled.clear();
    // Splash (2026-06-21): BỎ "The_End" (nghe không ổn) → "SMART" 2X (5×12=60px) + "MOTORBIKE" 1X.
    g_oled.set2X(); g_oled.println(F("SMART"));
    g_oled.set1X(); g_oled.println(F("MOTORBIKE"));
    g_oled.println(); g_oled.println(F("booting..."));
    g_oled_ready = true;
    LOG_I("oled", "SSD1309 ready @ 0x%02X", addr);
    return true;
}
// Vẽ tối đa 8 dòng font 1X (cao 8px) ở hàng 0..7, single-space, mỗi dòng clearToEOL để KHÔNG
// dính vệt (kể cả nửa dưới của splash 2X). count<8 thì các hàng còn lại được xóa trống.
void oled_render(const char* const* lines, uint8_t count) {
    if (!g_oled_ready) return;
    if (count > 8) count = 8;
    I2cGuard lock(50);
    if (!lock.ok()) return;
    g_oled.set1X();
    for (uint8_t row = 0; row < 8; ++row) {
        g_oled.setCursor(0, row);
        g_oled.clearToEOL();
        if (row < count && lines[row]) g_oled.print(lines[row]);
    }
}

// Chép src vào dst rồi ĐỆM khoảng trắng tới đúng width ký tự (vẽ đè cả dòng → KHÔNG cần clearToEOL).
namespace {
void oled_pad(char* dst, const char* src, uint8_t width) {
    uint8_t j = 0;
    for (; src && src[j] && j < width; ++j) dst[j] = src[j];
    for (; j < width; ++j) dst[j] = ' ';
    dst[width] = '\0';
}
const char* oled_steer_label(int8_t side) {
    return side == 0 ? "TRAI" : side == 1 ? "PHAI" : "GIUA";
}
}  // namespace

// MÀN HÌNH NGƯỜI DÙNG: trạng thái LỚN (2X) + thước bọt nước nghiêng + pin + tốc độ + chân + cảnh báo.
// CHỐNG NHÁY: thư viện ghi thẳng GDDRAM (không buffer). Trước đây clearToEOL từng dòng mỗi khung →
// có khoảng TRẮNG giữa xóa & vẽ → nháy. Giờ: chỉ vẽ lại dòng nào ĐỔI nội dung, và vẽ ĐÈ bằng chuỗi
// đã đệm đủ rộng (21 ký tự @1X) trong 1 lần print → ghi đè trực tiếp, không có gap trắng.
void oled_status(const OledStatus& s) {
    if (!g_oled_ready) return;
    I2cGuard lock(15);              // chờ ngắn thôi — bận thì BỎ KHUNG này (MPU/ToF ưu tiên hơn màn)
    if (!lock.ok()) return;

    constexpr uint8_t W = 21;                 // 21 ký tự × 6px = 126px (≤128)
    static bool s_init = false;
    static char s_title[12] = {0};            // 10 ký tự @2X
    static char s_row[6][W + 1] = {{0}};      // cache hàng 2..7
    static bool s_warn_inv = false;

    if (!s_init) {                            // lần đầu: xóa splash 1 lần rồi vào chế độ vẽ-khi-đổi
        g_oled.setInvertMode(0);
        g_oled.clear();
        s_init = true;
    }

    // --- Hàng 0-1 (2X): trạng thái, căn giữa trong khung 10 ký tự. Chỉ vẽ khi ĐỔI ---
    char title[12];
    {
        const char* t = s.title ? s.title : "";
        int n = (int)strlen(t); if (n > 10) n = 10;
        const int pad = (10 - n) / 2;
        int i = 0;
        for (; i < pad; ++i) title[i] = ' ';
        for (int k = 0; k < n; ++k) title[i++] = t[k];
        for (; i < 10; ++i) title[i] = ' ';
        title[10] = '\0';
    }
    if (strcmp(title, s_title) != 0) {
        strcpy(s_title, title);
        g_oled.set2X();
        g_oled.setCursor(0, 0);
        g_oled.print(title);
        g_oled.set1X();
    }

    char r[6][W + 1];
    char tmp[24];

    // LƯỢNG TỬ HÓA nghiêng 0.2°/nấc: số nhảy 0.05° không làm vẽ lại dòng mỗi khung (đỡ tải I2C + đỡ nháy).
    const float lean_q = roundf(s.lean_deg * 5.0f) / 5.0f;

    // Hàng 2: mức nghiêng thân
    {
        const float m = fabsf(lean_q);
        if (m < 0.5f) oled_pad(r[0], "Than xe: THANG", W);
        else {
            snprintf(tmp, sizeof(tmp), "Nghieng %.1f do %s", m, lean_q > 0 ? "PHAI" : "TRAI");
            oled_pad(r[0], tmp, W);
        }
    }
    // Hàng 3: thước bọt nước
    {
        const int N = 13, c = 6;
        float cl = lean_q; if (cl > 10) cl = 10; if (cl < -10) cl = -10;
        int pos = c + (int)lroundf(cl / 10.0f * 6.0f);
        if (pos < 0) pos = 0;
        if (pos > N - 1) pos = N - 1;
        char g[16];
        for (int i = 0; i < N; ++i) g[i] = (i == c) ? '|' : '.';
        g[pos] = 'o';
        g[N] = '\0';
        snprintf(tmp, sizeof(tmp), "[%s]", g);
        oled_pad(r[1], tmp, W);
    }
    // Hàng 4: pin (số + thanh 6 ô)
    {
        const float lo = app_config::kBatGaugeEmptyV, hi = app_config::kBatGaugeFullV;
        float pct = (hi > lo) ? (s.battery_v - lo) / (hi - lo) : 0.0f;
        if (pct < 0) pct = 0;
        if (pct > 1) pct = 1;
        const int cells = (int)lroundf(pct * 6.0f);
        char bar[8];
        for (int i = 0; i < 6; ++i) bar[i] = (i < cells) ? '#' : '-';
        bar[6] = '\0';
        snprintf(tmp, sizeof(tmp), "Pin %.1fV [%s]", s.battery_v, bar);
        oled_pad(r[2], tmp, W);
    }
    // Hàng 5: tốc độ
    snprintf(tmp, sizeof(tmp), "Toc %.1f Lai:%s", s.speed_kmh, oled_steer_label(s.steer_side));
    oled_pad(r[3], tmp, W);
    // Hàng 6: chân chống. AUTO có thể truyền text thật hơn: ha/cham/thu.
    if (s.foot_line && s.foot_line[0]) snprintf(tmp, sizeof(tmp), "%s", s.foot_line);
    else snprintf(tmp, sizeof(tmp), "Chan  T:%-5s P:%-5s",
                  s.leg_l_down ? "chong" : "len", s.leg_r_down ? "chong" : "len");
    oled_pad(r[4], tmp, W);
    // Hàng 7: cảnh báo / kết nối
    const bool want_inv = (s.warn && s.warn[0]);
    if (want_inv)              snprintf(tmp, sizeof(tmp), " %s", s.warn);
    else if (s.info_line && s.info_line[0]) snprintf(tmp, sizeof(tmp), "%s", s.info_line);
    else                       snprintf(tmp, sizeof(tmp), "%s",
                                        s.bt_connected ? "BT da ket noi" : "BT: cho dien thoai");
    oled_pad(r[5], tmp, W);

    // Vẽ hàng 2..6 — chỉ khi nội dung ĐỔI.
    for (uint8_t i = 0; i < 5; ++i) {
        if (strcmp(r[i], s_row[i]) != 0) {
            strcpy(s_row[i], r[i]);
            g_oled.setCursor(0, i + 2);
            g_oled.print(r[i]);
        }
    }
    // Hàng 7 — đổi nội dung HOẶC đổi chế độ đảo màu thì vẽ lại.
    if (strcmp(r[5], s_row[5]) != 0 || want_inv != s_warn_inv) {
        strcpy(s_row[5], r[5]);
        s_warn_inv = want_inv;
        g_oled.setCursor(0, 7);
        if (want_inv) g_oled.setInvertMode(1);
        g_oled.print(r[5]);
        if (want_inv) g_oled.setInvertMode(0);
    }
}

// =========================== Cập nhật định kỳ ===============================
void update_sensors() {
    imu_update();
    pot_update();
    current_update();
    battery_update();
    speed_update();
    inputs_update();
}

}  // namespace hw
