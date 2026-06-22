// ============================================================================
//  comms.h  -  Giao thức Bluetooth (GỘP: bluetooth + command_parser + telemetry)
//
//  THUẦN protocol/serialization, KHÔNG chứa logic điều khiển.
//  - bt_*           : BluetoothSerial Classic SPP.
//  - parser_feed    : ghép byte → 1 dòng "CMD:VALUE" → struct Command.
//  - TelemetrySnapshot + capture()/format() : build gói "DATA,..." (62 trường: 0..61, APPEND-ONLY).
//  - format_cfg()   : build gói "CFG,..." (28 tham số, APPEND-ONLY) đáp lệnh GET:1.
//
//  ⚠️ Format DATA/CFG PHẢI khớp SmartMotorbike app (lib/models/telemetry.dart). KHÔNG đổi thứ tự.
// ============================================================================
#pragma once

#include <cstddef>
#include <cstdint>
#include "types.h"

namespace comms {

// ---------------------------------------------------------------- Bluetooth ---
bool   bt_init();
bool   bt_is_connected();
size_t bt_available();
int    bt_read();
size_t bt_write(const uint8_t* data, size_t len);
size_t bt_print(const char* s);
size_t bt_println(const char* s);

// ------------------------------------------------------------ Command parser ---
enum class CmdKind : uint8_t {
    Unknown = 0,
    SetParam,         // kp/ki/kd/vd/vu/pp/kr/rl/ph/sp/db/cw
    PotCalibLMin, PotCalibLMax, PotCalibRMin, PotCalibRMax,   // PLm/PLM/PRm/PRM (CASE!)
    LockCmd,          // ll/lr
    ArmCmd,           // arm:1/0
    GetConfig,        // get:1
    Diagnostic,       // dia/chk
    ModeCmd,          // mod:1(auto)/0(manual)
    JogCylLUp, JogCylLDown, JogCylRUp, JogCylRDown,   // clu/cld/cru/crd :1=chạy :0=dừng
    CylTargetL, CylTargetR,                            // cpl/cpr :<mm>
    SolenoidLOpen, SolenoidLClose, SolenoidROpen, SolenoidRClose,  // mlo/mlc/mro/mrc
    SaveCfg,          // sav:1
    CalibImu,         // cal:1
    ResetCfg,         // rst:1
    ForceArm,         // force_arm:1 (DEV bypass)
    TofCalibrate,     // tofcal:1
    AngleZero,        // azer:1  - zero nghiêng thân + góc lái + pitch tại tư thế nghỉ (lưu NVS)
    SteerCenter,      // asm/scm:1 - set moc giua lai tai vi tri co lai hien tai (luu NVS)
    SteerCalLeft,     // asl:1   - bắt mốc góc lái khi xoay HẾT TRÁI
    SteerCalRight,    // asr:1   - bắt mốc góc lái khi xoay HẾT PHẢI (tính gain + lưu NVS)
    SteerBodyGain,    // sbg:<k> - chỉnh hệ số bodyRoll trừ khỏi roll_MPU khi tính góc lái
    SteerGainLeft,    // sgl:<k> - set gain nhánh proxy âm và lưu NVS
    SteerGainRight,   // sgr:<k> - set gain nhánh proxy dương và lưu NVS
};

struct Command {
    CmdKind kind = CmdKind::Unknown;
    char    key[8] = {0};       // GIỮ NGUYÊN case như user gửi
    float   value  = 0.0f;
    bool    has_value = false;
};

bool parser_feed(char c, Command& out);   // đủ 1 dòng → true + điền out
void parser_reset();                       // gọi khi BT disconnect

// --------------------------------------------------------------- Telemetry ---
struct TelemetrySnapshot {
    // Cảm biến
    float speed_kmh = 0;
    float roll_deg = 0, pitch_deg = 0, yaw_deg = 0, roll_rate = 0;
    float pos_l_mm = 0, pos_r_mm = 0;
    bool  sol_l_open = false, sol_r_open = false;
    bool  lock_l_closed = false, lock_r_closed = false;
    sys::ControlState state = sys::ControlState::SafeBoot;
    bool  shutdown_pressed = false;
    float battery_v = 0;
    float target_l_mm = 0, target_r_mm = 0;
    float current_amp_max = 0;                   // max(|L|,|R|)
    float current_l_amp = 0, current_r_amp = 0;
    uint16_t pot_l_raw = 0, pot_r_raw = 0;
    int16_t motor_l_duty = 0, motor_r_duty = 0;
    bool  cyl_fault_l = false, cyl_fault_r = false;
    bool  armed = false, auto_ok = false, mpu_ok = false;
    bool  over_l = false, over_r = false;
    bool  diag_block = true;
    // ToF
    uint16_t tof_l_mm = 0, tof_r_mm = 0;
    bool  tof_ok_l = false, tof_ok_r = false, tca_ok = false;
    uint8_t tof_fault = 0;                        // bit0=L fail, bit1=R fail
    // Mức lỗi tổng + lý do
    sys::FaultLevel fault_level = sys::FaultLevel::Ok;
    const char* fault_reason = "OK";
    static constexpr uint8_t kick = 0;
    // Wave-4 (auto) - THE_END để 0/neutral để giữ format DATA tương thích app
    uint8_t  ai_kind = 0;
    float    slope_pitch_deg = 0;
    bool     slope_warn = false;
    float    yaw_rate_dps = 0;
    bool     cornering = false;
    uint16_t ground_l_mm = 0, ground_r_mm = 0;
    float    park_target_l_mm = 0, park_target_r_mm = 0;
    // Estimator (fields 50..53) — nghiêng THÂN thật + góc lái tách từ ToF+MPU.
    // AUTO dùng body_roll để cân bằng; app mô phỏng vẽ thẳng từ đây (1 nguồn chân lý).
    float    body_roll_deg = 0;   // nghiêng THÂN (fusion ToF+MPU, miễn nhiễm lái)
    float    steer_deg     = 0;   // góc lái (roll_MPU − body_roll)
    float    lean_tof_deg  = 0;   // nghiêng từ ToF đã lọc/rate-limit
    bool     steering      = false;
    // Field 54 (APPEND-ONLY): NHẢ-QUẸO đang chạy — 0=không, 1=nhấc chân TRÁI, 2=nhấc chân PHẢI.
    uint8_t  turn_assist   = 0;
    // Fields 55..61 (APPEND-ONLY, 2026-06-13) — phục vụ THU THẬP DỮ LIỆU app + tối ưu BT:
    uint32_t fw_ms         = 0;   // 55: mốc thời gian firmware (ms) — trục thời gian CHÍNH XÁC, miễn nhiễm giật BT
    uint32_t seq           = 0;   // 56: số thứ tự gói — app phát hiện gói rớt
    float    speed_filt_kmh = 0;  // 57: tốc độ ĐÃ LỌC EMA (dùng chung OLED + nấc + app hiển thị)
    uint8_t  sf_pct        = 100; // 58: % chống chân theo nấc (100=chống hết, 0=home)
    float    turn_lift_mm  = 0;   // 59: lượng nhấc chân bên cua (nhả-quẹo / follow)
    uint8_t  auto_cmd      = 0;   // 60: 0=Hold,1=Deploy,2=Stow,3=TurnRelease,4=StowFollow
    bool     brake_fast    = false; // 61: đang trong cửa sổ PHANH GẤP
};

void   capture(const TelemetrySnapshot& s);   // Core 1 ghi (portMUX)
size_t format(char* out, size_t cap);          // Core 0 build "DATA,...\n"
size_t format_cfg(char* out, size_t cap);      // build "CFG,...\n"

}  // namespace comms
