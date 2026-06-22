// ============================================================================
//  pins.h  -  Bản đồ chân ESP32 LuaNode32 38-pin
//  ĐÃ ĐỐI CHIẾU 100% với Hardware/DANH_SACH_CHAN_ESP32_38PIN.md (mạch đã hàn).
//  KHÔNG sửa nếu chưa hàn lại mạch.
//
//  Hệ thống có 2 XI LANH ĐỘC LẬP trái (L) và phải (R), mỗi cái gồm:
//     BTS7960 (RPWM + LPWM + EN), POT hành trình, ACS712 đo dòng,
//     Solenoid khóa, cảm biến khóa cơ khí.
// ============================================================================
#pragma once

#include <stdint.h>

namespace pins {

// ---- I2C bus chính: MPU6050 (0x68), OLED SSD1309 (0x3C), TCA9548A (0x70) ----
// 2x VL53L0X (0x29) đặt SAU TCA9548A trên kênh 0 và 1.
constexpr uint8_t kI2cSda = 21;
constexpr uint8_t kI2cScl = 22;

// ---- BTS7960 - Xi lanh TRÁI ----
constexpr uint8_t kCylLRpwm = 13;   // LEDC ch0 - chiều duỗi
constexpr uint8_t kCylLLpwm = 14;   // LEDC ch1 - chiều rút
constexpr uint8_t kCylLEn   = 23;   // R_EN + L_EN nối chung, HIGH = enable

// ---- BTS7960 - Xi lanh PHẢI ----
constexpr uint8_t kCylRRpwm = 18;   // LEDC ch2 - chiều duỗi
constexpr uint8_t kCylRLpwm = 19;   // LEDC ch3 - chiều rút
constexpr uint8_t kCylREn   = 4;    // HIGH = enable (cần pulldown 100k ngoài)

// ---- Solenoid relay (HIGH = mở chốt, LOW = giữ khóa - fail-safe) ----
constexpr uint8_t kSolL = 27;
constexpr uint8_t kSolR = 26;

// ---- Cảm biến khóa cơ khí (INPUT_PULLUP, LOW = đã khóa đúng) ----
constexpr uint8_t kLockL = 16;   // RX2
constexpr uint8_t kLockR = 17;   // TX2

// ---- Digital inputs khác ----
constexpr uint8_t kHallSpeed   = 32;   // cảm biến tốc độ Hall (ngắt ngoài)
constexpr uint8_t kShutdownSw  = 25;   // nút dừng khẩn - INPUT_PULLUP, LOW = shutdown

// ---- Analog inputs (chỉ dùng ADC1 - không xung đột Wi-Fi/BT) ----
constexpr uint8_t kPotL       = 34;   // ADC1_CH6 - biến trở hành trình trái
constexpr uint8_t kPotR       = 35;   // ADC1_CH7 - biến trở hành trình phải
constexpr uint8_t kBatMonitor = 36;   // ADC1_CH0 (VP) - chia áp 10k/2.7k
constexpr uint8_t kCurrentL   = 39;   // ADC1_CH3 (VN) - ACS712 trái
constexpr uint8_t kCurrentR   = 33;   // ADC1_CH5 - ACS712 phải

// ---- GHI CHÚ BOOTSTRAP / CẤM DÙNG ----
//   GPIO 6-11      : flash nội - cấm.
//   GPIO 0,2,12,15 : bootstrap - không treo tải lúc boot.
//   GPIO 34-39     : input-only, không có pull-up nội.
//   GPIO 1/3       : UART0 - giữ cho debug Serial.

// ---- I2C addresses ----
constexpr uint8_t kAddrMpu6050  = 0x68;
constexpr uint8_t kAddrTca9548a = 0x70;
constexpr uint8_t kAddrVl53l0x  = 0x29;   // mặc định cho cả 2 cảm biến
constexpr uint8_t kAddrOledSsd  = 0x3C;   // có module dùng 0x3D

// Kênh TCA9548A cho 2 cảm biến ToF.
// ⚠️ HOÁN ĐỔI: 2 VL53L0X lắp NGƯỢC bên nhau → Side::Left thật nằm ở kênh 1,
// Side::Right ở kênh 0 (đổi cho khớp với motor/POT đã hoán đổi).
constexpr uint8_t kTcaChToFL = 1;
constexpr uint8_t kTcaChToFR = 0;

}  // namespace pins
