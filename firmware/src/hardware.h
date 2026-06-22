// ============================================================================
//  hardware.h  -  TOÀN BỘ phần cứng cấp thấp gom 1 chỗ (namespace hw).
//    I2C bus + mutex | MPU6050 | POT | ACS712 | Hall | lock | shutdown | OLED
//    | BTS7960 (xi lanh) | Solenoid.
//
//  Quy ước: chỉ Core 1 (control) gọi đọc cảm biến / ghi actuator.
//  Mỗi tick: gọi update_sensors() + update_lock(). I2C có mutex riêng nên OLED
//  (Core 0) và MPU/ToF (Core 1) không đụng nhau.
//
//  ⚠️ HOÁN ĐỔI quan trọng (giữ y hệt bản đã chạy tốt — xem AGENTS.md mục 3):
//    - Motor + POT: Side::Left dùng chân "R" của pin_map, đọc POT GPIO35.
//    - Dòng ACS712: SWAP theo test thật (Left -> GPIO33, Right -> GPIO39).
//    - Solenoid / cảm biến khóa: KHÔNG hoán (Left = SolL/LockL).
// ============================================================================
#pragma once

#include <Wire.h>
#include <cstdint>
#include "types.h"

namespace hw {

// ----- Board / I2C -----
bool board_init();    // Serial + I2C + ADC
void board_info();    // in info chip ra Serial
TwoWire& i2c();
bool i2c_lock(uint32_t timeout_ms);
void i2c_unlock();
bool i2c_bus_ready();
bool i2c_bus_recover();   // đập 9 xung SCL gỡ bus kẹt + gỡ latch + Wire.begin lại (true=bus rảnh)
void i2c_scan();
struct I2cGuard {
    bool locked;
    explicit I2cGuard(uint32_t ms = 50) : locked(i2c_lock(ms)) {}
    ~I2cGuard() { if (locked) i2c_unlock(); }
    bool ok() const { return locked; }
};

// ----- Init từng khối (gọi 1 lần lúc boot) -----
bool imu_init();
bool pot_init();
bool current_init();
bool battery_init();
bool speed_init();
bool inputs_init();
bool cyl_init();
bool sol_init();
bool oled_init();

// ----- Cập nhật định kỳ (Core 1, mỗi control tick) -----
void update_sensors();   // MPU + POT + ACS712 + battery + Hall + inputs
void update_lock();      // state-machine solenoid (chống nóng) - phải gọi đều

// ----- MPU6050 -----
float imu_roll();         // độ (đã trừ zero lúc calib, ĐÃ EMA mượt)
float imu_pitch();
float imu_pitch_raw();    // pitch raw, before output EMA
float imu_roll_raw();     // độ - roll THÔ (chưa EMA) nếu cần phản ứng nhanh
float imu_yaw_rate();     // độ/giây (gz)
float imu_roll_rate();    // độ/giây (gy)
bool  imu_settled();      // true = xe đứng yên/không rung (|roll_rate| nhỏ) → an toàn chốt mục tiêu
void  imu_zero_here();    // đặt mốc 0 tư thế tại vị trí HIỆN TẠI (roll/pitch_out → 0)
void  imu_set_zero(float roll_z, float pitch_z);   // khôi phục mốc 0 đã lưu (NVS) lúc boot
void  imu_get_zero(float& roll_z, float& pitch_z); // đọc mốc 0 hiện tại (để lưu NVS)
bool  imu_ok();
void  imu_recalibrate();  // lệnh CAL:1

// ----- POT hành trình -----
float    pos_mm(sys::Side s);    // 0..100 mm
uint16_t pot_raw(sys::Side s);   // raw ADC

// ----- ACS712 dòng -----
float current_a(sys::Side s);    // ampe có dấu
bool  over_current(sys::Side s); // quá dòng kéo dài kAcsOverCurrentMs

// ----- Battery / speed / inputs -----
float battery_v();
float speed_kmh();
bool  lock_closed(sys::Side s);  // cảm biến: chốt đã đóng thật
bool  shutdown_pressed();

// ----- BTS7960 (xi lanh) -----
// pwm có dấu theo quy ước HỆ THỐNG: +pwm = DUỖI (mm tăng), -pwm = RÚT (mm giảm).
// hw tự áp kInvertDuty + ngưỡng tối thiểu kPwmMinDuty.
void    cyl_drive(sys::Side s, int16_t pwm);
void    cyl_enable(sys::Side s, bool en);
void    cyl_enable_all(bool en);
void    cyl_stop_all();
int16_t cyl_duty(sys::Side s);   // duty thực đang xuất (cho telemetry motorL/R)

// ----- Solenoid khóa -----
void sol_request(sys::Side s, bool open);  // true = mở chốt, false = giữ khóa
bool sol_is_open(sys::Side s);             // lệnh hiện tại (không phải cảm biến)

// ----- OLED -----
void oled_render(const char* const* lines, uint8_t count);  // vẽ tối đa 8 dòng (single-space), xóa sạch mỗi dòng

// MÀN HÌNH NGƯỜI DÙNG (thiết kế lại): chỉ hiện cái cần cho người lái — trạng thái LỚN, mức nghiêng
// (thước bọt nước), pin, tốc độ, chân chống, cảnh báo. main.cpp dịch trạng thái→chữ + cảnh báo rồi
// truyền struct; hardware lo bố cục pixel (chữ 2X, thước, thanh pin).
struct OledStatus {
    const char* title       = "";     // dòng LỚN 2X (<=10 ký tự ASCII): CAN BANG / HA CHAN / RE TRAI...
    float       lean_deg    = 0.0f;   // nghiêng THÂN (độ), >0 = nghiêng PHẢI
    float       battery_v   = 0.0f;
    float       speed_kmh   = 0.0f;
    int8_t      steer_side  = -1;    // -1=GIUA, 0=TRAI, 1=PHAI
    bool        leg_l_down  = false;  // chân TRÁI đang chống (đã hạ) ?
    bool        leg_r_down  = false;
    bool        bt_connected = false;
    const char* foot_line   = nullptr; // nếu có, ghi đè dòng chân chống mặc định
    const char* info_line   = nullptr; // nếu có, ghi dòng trạng thái phụ khi không cảnh báo
    const char* warn        = nullptr; // cảnh báo (nullptr/"" = không) — hiện đảo màu nổi bật
};
void oled_status(const OledStatus& s);

}  // namespace hw
