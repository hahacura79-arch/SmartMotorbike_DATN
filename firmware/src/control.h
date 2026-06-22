// ============================================================================
//  control.h  -  Não điều khiển. THE_END: SafeBoot + Manual + AUTO triển khai từng bước.
//    - tick()            : chạy trên Core 1 mỗi kControlTaskPeriodMs (đọc cảm
//                          biến → FSM/manual → actuator → capture telemetry).
//    - handle_command()  : chạy trên Core 0 (comms task) khi nhận 1 lệnh BT.
//    - AUTO step 1: DEPLOY (hạ chân/chạm đất) + BALANCE (giữ thân bằng bodyRoll).
// ============================================================================
#pragma once

#include <cstdint>
#include "comms.h"
#include "types.h"

namespace control {

void init();
void tick(uint32_t now_ms);                       // Core 1
void handle_command(const comms::Command& c);     // Core 0 (thread-safe)

// Trạng thái cho UI/OLED (đọc an toàn từ Core 0).
sys::ControlState state();
bool armed();
sys::FaultLevel fault_level();   // mức lỗi hiện tại (OK/DEGRADED/LIMP/FAULT)
const char* fault_reason();      // lý do mức lỗi (chuỗi tĩnh: "MPU_LOST"...)
uint16_t tof_display_mm(sys::Side s);  // ToF đã bù offset cơ khí chỉ để UI/telemetry/report
float pitch_deg();                     // pitch than xe da bu sai lech khi xoay co lai
float body_roll_deg();                 // nghiêng THÂN thật (estimator) — cho OLED người dùng
float speed_filt_kmh();                // tốc độ đã lọc EMA — OLED + telemetry hiển thị (mượt, hết giật Hall)
uint8_t turn_assist();                 // UI: 0=khong, 1=huong re TRAI, 2=huong re PHAI

struct AutoDebug {
    bool auto_mode = false;
    bool deploy = false;
    bool balance = false;
    bool stow = false;
    bool turn_release = false;
    bool grounded_l = false;
    bool grounded_r = false;
    bool hold = false;
    bool slope_block = false;
    bool turn_ready = false;
    uint8_t turn_gate = 0;      // 0=ready, 1=disabled, 2=not balance, 3=not settled, 4=speed, 5=shutdown, 6=imu, 7=cooldown
    bool follow = false;        // BƯỚC 7: đang StowFollow (chân bám nấc theo tốc độ)
    bool brake_fast = false;    // BƯỚC 7: đang trong cửa sổ PHANH GẤP (sf ép về 1)
    uint8_t sf_pct = 100;       // BƯỚC 7: sf hiện tại theo % (100=chống hết, 0=home)
    float spd_f_kmh = 0.0f;     // BƯỚC 7: tốc độ đã lọc EMA
    float target_l_mm = 0.0f;
    float target_r_mm = 0.0f;
    int16_t req_l = 0;
    int16_t req_r = 0;
};
AutoDebug auto_debug();                 // trạng thái AUTO gọn cho OLED/test trên bàn

struct SteerDebug {
    float imu_roll_deg = 0.0f;          // roll MPU tren co lai
    float body_roll_deg = 0.0f;         // nghieng than tu estimator
    float lean_tof_deg = 0.0f;          // nghieng than tu ToF da loc
    float steer_deg = 0.0f;             // goc lai estimator goc
    float steer_mapped_deg = 0.0f;      // steer sau khi ap dau trai/phai cua turn assist
    float gz_raw_dps = 0.0f;            // gz da tru bias, chua ap dau
    float gz_mapped_dps = 0.0f;         // gz sau khi ap dau trai/phai cua turn assist
    float angle_threshold_deg = 0.0f;   // nguong nhan trai/phai theo steer, da tang theo body roll
    float rate_threshold_dps = 0.0f;    // nguong nhan trai/phai theo gz, da tang theo body roll
    int8_t rate_side = -1;              // -1=giua, 0=trai, 1=phai tu gz
    int8_t angle_side = -1;             // -1=giua, 0=trai, 1=phai tu steer
    int8_t side = -1;                   // huong hien thi uu tien rate roi angle
    bool moving = false;
    bool steering = false;
    bool imu_ok = false;
    bool tof_l_ok = false;
    bool tof_r_ok = false;
};
SteerDebug steer_debug();               // man test dau lai/OLED + serial
bool steer_check_mode();                // true = build tam thoi chan AUTO de test dau lai

}  // namespace control
