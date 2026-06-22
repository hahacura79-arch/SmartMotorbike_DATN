// ============================================================================
//  config.h  -  Cấu hình hệ thống
//    * app_config::  = hằng số compile-time (chu kỳ task, PWM, scaling...).
//    * cfg::Config   = tham số CHỈNH ĐƯỢC lúc chạy (PID, calib POT...), lưu NVS,
//                       App gửi qua BT (CMD:KEY:VALUE). Đáp lại bằng "CFG,...".
// ============================================================================
#pragma once

#include <stdint.h>
#include "types.h"

namespace app_config {

// ---- Firmware identity ----
#ifndef FW_NAME
#define FW_NAME "SmartMotorbike_TheEnd"
#endif
#ifndef FW_VERSION
#define FW_VERSION "1.0.0"
#endif
constexpr const char* kFwName       = FW_NAME;
constexpr const char* kFwVersion    = FW_VERSION;
// GIỮ NGUYÊN tên này để App_v2 scan/pair không phải sửa.
constexpr const char* kBtDeviceName = "SmartMotorbike";

// ---- FreeRTOS tasks ----
// Core 1 = điều khiển (sensor+control+actuator). Core 0 = comms (BT) + UI (OLED).
constexpr uint32_t kControlTaskPeriodMs = 10;   // 100 Hz - Core 1
constexpr uint32_t kCommsTaskPeriodMs   = 50;   //  20 Hz - Core 0

constexpr uint8_t kPrioControl = 4;
constexpr uint8_t kPrioComms   = 2;

constexpr uint32_t kStackControl = 8192;   // sensor + tof + control
constexpr uint32_t kStackComms   = 8192;   // BT write ~1KB DIAG + telemetry

constexpr uint8_t kCoreControl = 1;
constexpr uint8_t kCoreComms   = 0;

constexpr uint32_t kWdtTimeoutSec = 5;

// ---- IMU boot calibration ----
constexpr uint16_t kMpuBootCalibSamples = 300;  // ~600ms, xe đứng yên lúc bật nguồn

// ---- I2C ----
constexpr uint32_t kI2cBusHz = 400000;        // 400 kHz fast-mode
constexpr uint16_t kI2cTransactionTimeoutMs = 30;  // tránh kẹt boot khi SDA/SCL bị giữ thấp

// ---- PWM (LEDC) cho BTS7960 ----
constexpr uint32_t kPwmFreqHz   = 5000;       // 5 kHz - êm cho động cơ DC
constexpr uint8_t  kPwmBits     = 8;          // 0..255
constexpr uint16_t kPwmMax      = 255;
constexpr uint16_t kPwmMinDuty  = 90;         // dưới ngưỡng này động cơ không nhúc nhích
constexpr uint8_t  kPwmChCylLR  = 0;          // LEDC channels
constexpr uint8_t  kPwmChCylLL  = 1;
constexpr uint8_t  kPwmChCylRR  = 2;
constexpr uint8_t  kPwmChCylRL  = 3;

// ---- Cơ học xi lanh ----
constexpr float kCylStrokeMm = 100.0f;        // 0..100 mm

// ---- Hall tốc độ ----
constexpr uint8_t  kHallMagnets    = 36;
constexpr float    kWheelDiameterM = 0.6f;
constexpr uint32_t kHallDebounceUs = 800;

// ---- ADC scaling ----
constexpr float kAdcMaxRaw         = 4095.0f;
constexpr float kBatDividerRatio   = (10.0f + 2.7f) / 2.7f;   // 10k/2.7k
constexpr float kAcsDividerRatio   = (10.0f + 20.0f) / 20.0f; // nếu ACS OUT qua cầu chia áp 10k/20k
constexpr float kAcsMvPerAmp       = 100.0f;                  // ACS712-20A
constexpr uint16_t kAcsCalibSamples = 200;
constexpr float kAcsOverCurrentAmp = 7.0f;
constexpr float kAcsDeadbandAmp    = 0.15f;  // |dòng| < ngần này → coi như 0A (auto-zero giữ idle ~0 nên hạ được, thấy dòng thật rõ hơn)
constexpr uint32_t kAcsOverCurrentMs = 300;
// AUTO-ZERO ACS712: zero của ACS712 TRÔI theo nhiệt độ + điện áp nguồn → đo 1 lần lúc boot
// không đủ, chạy vài phút nghỉ vẫn đọc ~0.3A. Khi motor bên đó TẮT đủ lâu, kéo CHẬM zero về
// mức đọc hiện tại → lúc nghỉ luôn ~0A. Motor CHẠY thì ĐÓNG BĂNG zero (giữ dòng thật).
constexpr uint32_t kAcsAutoZeroDelayMs = 250;   // motor tắt ≥ ngần này mới auto-zero (cho inrush/decay lắng)
constexpr float    kAcsAutoZeroAlpha   = 0.02f; // LPF chậm (τ≈0.5s) — không giật zero
constexpr float    kAcsAutoZeroMaxAmp  = 1.5f;  // chỉ auto-zero khi đọc lệch < ngần này so zero (tránh cân nhầm khi còn dòng dư)

// ---- Cảm biến khóa cơ khí ----
constexpr uint32_t kLockDebounceMs       = 40;
constexpr uint32_t kLockReleaseConfirmMs = 200;  // sensor đọc HỞ liên tục >= ngần này mới coi đã nhả (lọc nhiễu solenoid)
// TỰ MỞ KHÓA khi NÂNG (RÚT) lên: đang rút + khóa còn đóng + vị trí <= ngưỡng này → kích solenoid
// SỚM để mở khóa TRƯỚC khi xi lanh chạm/ép chốt (lúc ép thì solenoid không đủ lực). Vùng rộng để
// chắc ăn. CHỈ áp dụng khi RÚT lên — KHÔNG bao giờ khi HẠ xuống (để còn gài được khóa). Nhả ~1.3-1.8mm.
// Ngưỡng RIÊNG mỗi bên (sai số cơ khí khác nhau): [Trái, Phải]. Chốt tự bắt ~2-6mm (L) / ~6-10mm (R)
// → Phải rộng hơn để mở sớm trước khi ép chốt. Index theo sys::idx(side) (0=L,1=R).
// Hiệu chỉnh 2026-06 từ số liệu thật (đọc serial khi jog tay): khóa TỰ ĐÓNG ở Trái ~41-42mm,
// Phải ~45-53mm. Ngưỡng phải đặt TRÊN vùng khóa + biên để khi RÚT lên, vừa chạm vùng khóa là
// solenoid kích NGAY (khóa còn đóng) → giữ mở, xi lanh kéo qua KHÔNG kẹt. (Trị cũ {10,20} quá thấp.)
// TRÁI nâng 50→57 (2026-06-14, đo thực): chốt gài ~47-48mm; kích ở 50 chỉ cách ~2mm
// → chốt bị ép → mở chậm 1-1.7s (kẹt). Kích ở 57 (cách ~10mm) → mở sớm ~90ms, hết kẹt.
constexpr float kAutoUnlockMm[2] = { 57.0f, 58.0f };   // [Trái, Phải]

// ---- ToF VL53L0X (xem tof.cpp cho cơ chế chống chập chờn) ----
constexpr uint16_t kTofValidMinMm        = 30;
constexpr uint16_t kTofValidMaxMm        = 1200;
constexpr uint16_t kTofI2cTimeoutMs      = 30;
constexpr uint32_t kTofPollPeriodMs      = 50;     // nhịp đọc mỗi tick (luân phiên L/R)
constexpr uint32_t kTofMeasBudgetUs      = 50000;  // timing budget cao hơn để giảm nhiễu raw (~20Hz/sensor)
constexpr uint32_t kTofStaleMs           = 1500;   // quá hạn này không có mẫu mới → báo NOT-OK
constexpr uint32_t kTofReinitBackoffMs   = 1500;   // tối thiểu giữa 2 lần re-init 1 bên (hồi nhanh hơn; debounce đã chặn reinit oan)
// Loc ToF tai nguon (tof::get tra ve gia tri da loc): median dap spike, deadband giu phang khi xe dung yen,
// track nhanh khi thay doi that keo dai vai mau. Don vi mm, moi ben co mau moi khoang 40-60ms.
constexpr uint8_t  kTofFilterMedianN      = 5;
constexpr float    kTofFilterDeadMm       = 3.0f;   // nhieu nho hon nguong nay -> giu nguyen, app thay phang
constexpr float    kTofFilterTrackMm      = 8.0f;   // lech dai hon nguong nay vai mau -> mo filter nhanh
constexpr uint8_t  kTofFilterTrackCount   = 3;
constexpr float    kTofFilterHoldAlpha    = 0.015f; // trong deadband van tro ve median rat cham, khong bi ket lech
constexpr float    kTofFilterHoldStepMm   = 0.25f;
constexpr float    kTofFilterSlowAlpha    = 0.06f;  // dung yen: rat cham
constexpr float    kTofFilterFastAlpha    = 0.38f;  // co thay doi that: bam nhanh hon de dieu khien van kip
constexpr float    kTofFilterSlowStepMm   = 1.2f;   // gioi han doi moi mau khi dung yen
constexpr float    kTofFilterFastStepMm   = 10.0f;  // gioi han doi moi mau khi dang bam thay doi that

// ---- Tham số điều khiển mặc định (App/NVS có thể override) ----
// Balance hiện dùng servo vận tốc trực tiếp: Kp theo độ lệch roll, Kd phanh theo roll_rate.
// Ki vẫn giữ trong CFG/app để không lệch giao thức, nhưng hiện không tham gia sinh PWM.
// Chỉnh LIVE được qua app (PID) hoặc serial kp/ki/kd — giá trị NVS (nếu đã 'sav') sẽ ĐÈ mấy số này;
// gửi rst:1 để về default mới.
constexpr float kDefaultKp        = 3.6f;   // mm / độ nghiêng
constexpr float kDefaultKi        = 0.06f;  // giữ tương thích CFG/app; balance hiện chưa dùng I
constexpr float kDefaultKd        = 0.55f;  // mm / (độ/giây)
constexpr float kDefaultVDownKmh  = 5.0f;
constexpr float kDefaultVUpKmh    = 8.0f;
// AUTO — ngưỡng tốc độ NẤC (stance ladder), chỉnh LIVE từ app (vst/vls/vle/vlo), lưu NVS.
constexpr float kDefaultStandKmh      = 3.0f;   // ≤ đây: chống đầy        — ranh nấc 0↔1
constexpr float kDefaultLiftStartKmh  = 7.0f;   // TĂNG tốc: bắt đầu nâng  — ranh nấc 1↔2
constexpr float kDefaultLiftEndKmh    = 10.0f;  // TĂNG tốc: nâng lên hết (home, nấc 5)
constexpr float kDefaultLowerStartKmh = 20.0f;  // GIẢM tốc: bắt đầu hạ    — nấc 5→4 (2026-06-21: 14→20)
// AUTO — độ nhạy cua/chân trong StowFollow, chỉnh LIVE từ app, lưu NVS.
constexpr float kDefaultSteerCenterAngleDeg = 10.0f;  // |steer| dưới mức này vẫn coi là GIỮA
constexpr float kDefaultTurnAngleDeadDeg    = 5.0f;   // |steer| dưới mức này chưa nhấc/đẩy chân
constexpr float kDefaultTurnLiftGainMmDeg   = 1.3f;   // mm nhấc chân trong / độ lái
constexpr float kDefaultTurnLiftMaxMm       = 40.0f;  // trần nhấc chân trong
constexpr float kDefaultTurnPushGainMmDeg   = 0.9f;   // mm đẩy chân ngoài / độ lái
constexpr float kDefaultTurnPushMaxMm       = 20.0f;  // trần đẩy chân ngoài
constexpr float kDefaultTurnAssistMaxKmh    = 12.0f;  // chỉ trợ cua khi speed_filt dưới mức này
constexpr float kDefaultRollMax   = 12.0f;   // độ
constexpr float kDefaultPitchMax  = 10.0f;
constexpr float kDefaultParkPos   = 80.0f;   // mm
constexpr float kDefaultDeadband  = 2.0f;
constexpr float kDefaultKRoll     = 1.5f;
constexpr float kDefaultLockPosL  = 42.0f;   // vị trí khóa gài (đo thật 2026-06) — chỉ hiển thị app
constexpr float kDefaultLockPosR  = 50.0f;

// ---- Safety / battery ----
constexpr float    kBatLimpV      = 9.0f;     // < mức này = BAT_LOW -> LIMP (hạ từ 10.5 để khỏi LIMP giả lúc test)
// Thanh pin OLED (rough gauge, SỐ vôn mới là chuẩn): map tuyến tính [empty..full] → 0..6 ô. Chỉnh theo
// loại pin thật (3S Li-ion ~12.6V đầy / 4S LiFePO4 ~13.2V; đặt empty NGAY TRÊN ngưỡng LIMP để cảnh báo sớm).
constexpr float    kBatGaugeEmptyV = 10.0f;
constexpr float    kBatGaugeFullV  = 13.0f;

// ---- Logging: 0=OFF 1=ERR 2=WARN 3=INFO 4=DEBUG 5=TRACE ----
constexpr uint8_t kLogLevel = 3;

// ---- Telemetry ----
constexpr uint32_t kTelemetryAutoMs   = 40;   // ~25 Hz: góc lái/mô phỏng phản hồi nhanh hơn

// ---- ƯỚC LƯỢNG NGHIÊNG THÂN (estimator) — fusion ToF+MPU, dùng cho AUTO + gửi app mô phỏng ----
//  MPU đặt trên CỔ LÁI nên roll bị nhiễm góc lái. ToF gắn KHUNG (2 bên) miễn nhiễm lái → dùng làm
//  "nghiêng thân thật". Tách góc lái = roll_MPU − nghiêng_thân. Bê công thức từ app sim sang firmware
//  để vòng điều khiển AUTO chạy trên CÙNG giá trị mà app hiển thị (1 nguồn chân lý).
//  Hiệu chỉnh ToF→độ từ SỐ LIỆU THẬT (corr 0.993): (tofL−tofR) = slope·roll + offset.
constexpr float kEstTofSlopeMmPerDeg   = 8.25f;
constexpr float kEstTofOffsetMm        = -13.36f;  // mm khi thân THẲNG (lệch lắp đặt)
constexpr float kEstTofMinMm           = 150.0f;   // ngoài [min,max] hoặc !ok = ToF che/lỗi
constexpr float kEstTofMaxMm           = 700.0f;
constexpr float kEstTofFilterTauMs     = 520.0f;   // ToF nhiễu: lọc lean_tof thật chậm trước khi dùng
constexpr float kEstTofFilterMaxDps    = 10.0f;    // giới hạn tốc độ lean_tof đổi vì ToF (chống nhấp nháy)
constexpr float kEstBodyRollTauMs      = 320.0f;   // ToF hop le la nguon chinh cua body_roll, bam nhanh vua du
constexpr float kEstBodyRollMaxDps     = 14.0f;    // gioi han correction ToF vao body_roll de AUTO khong giat
constexpr float kEstBodyRollDeadbandDeg = 0.08f;   // deadband nho de tra ve 0 sau khi nghieng/nhun
constexpr float kEstBodyRollNoTofTauMs  = 500.0f;  // ToF chet: keo body_roll bam roll MPU (chong troi gyro)
constexpr float kEstLeanZeroSnapDeg    = 0.65f;    // sai lech ToF nho hon muc nay = nhieu/ve can bang -> snap 0
constexpr float kEstSteerBodyGain      = 1.00f;    // hệ số bodyRoll->roll_MPU, lưu NVS nếu chỉnh bằng sbg
constexpr float kEstSteerNegGain       = 4.35f;    // map proxy(âm/dương) → ∓45°/±45° sau test hết lái ~30° -> scale lên 45°
constexpr float kEstSteerPosGain       = 4.55f;
constexpr float kEstPitchSteerDeadbandDeg = 5.0f;  // vung quanh tam lai: khong bu pitch de tranh tu tao loi 0.x do
constexpr float kEstPitchSteerNegGain   = -0.170f; // steer<0: pitch_gia ~= gain*(|steer|-deadband)
constexpr float kEstPitchSteerPosGain   = -0.100f; // steer>0: du lieu thuc te nho hon nhanh am
constexpr float kEstPitchSteerMaxCorrDeg = 7.0f;   // gioi han bu pitch khi xoay het lai
constexpr float kEstPitchSteerHoldDeg   = 7.0f;    // |steer| lon hon muc nay: giu bodyPitch, khong tin pitch MPU
constexpr uint32_t kEstPitchReleaseMs   = 900;     // sau khi het xoay lai, doi MPU/pitch gia het lag moi cho hoc tiep
constexpr float kEstPitchUpdateTauMs    = 70.0f;   // khong xoay lai: bodyPitch bam MPU da bu nhanh
constexpr float kEstSpuriousDeg        = 5.0f;     // |lean_tof−body| vọt mà MPU không động = ToF nhiễu/che

}  // namespace app_config

// ----------------------------------------------------------------------------
//  Tham số runtime (NVS) - khớp 17 trường của gói "CFG,..." gửi App.
// ----------------------------------------------------------------------------
namespace cfg {

struct Config {
    // PID
    float kp, ki, kd;
    // Speed thresholds (km/h)
    float v_down_kmh, v_up_kmh;
    // AUTO stance-ladder speed thresholds (km/h) — chỉnh live app (vst/vls/vle/vlo), lưu NVS
    float stand_kmh, lift_start_kmh, lift_end_kmh, lower_start_kmh;
    // AUTO turn sensitivity — chỉnh live app, lưu NVS
    float steer_center_angle_deg, turn_angle_dead_deg;
    float turn_lift_gain_mm_deg, turn_lift_max_mm;
    float turn_push_gain_mm_deg, turn_push_max_mm, turn_assist_max_kmh;
    // Geometry (mm)
    float park_pos_mm, lock_pos_l_mm, lock_pos_r_mm;
    // Balance limits
    float roll_max_deg, pitch_max_deg, k_roll, deadband_deg;
    // POT calibration (raw ADC)
    uint16_t pot_l_min, pot_l_max, pot_r_min, pot_r_max;
    // PWM
    uint16_t cyl_max_pwm;
};

bool begin();                       // load NVS, thiếu key → default
const Config& get();                // đọc snapshot
bool save();                        // ghi toàn bộ xuống NVS
void reset_to_defaults();           // reset in-memory + NVS

// Set 1 tham số theo key (lowercase từ command_parser). Keys:
//   kp ki kd vd vu pp rl ph kr db sp(=cyl_max_pwm) ll(=lock_pos_l) lr(=lock_pos_r) cw
//   vst vls vle vlo sca tad tlg tlm tpg tpm tam
bool set_float(const char* key, float value);
bool set_pot_min(sys::Side s, uint16_t raw);
bool set_pot_max(sys::Side s, uint16_t raw);

}  // namespace cfg
