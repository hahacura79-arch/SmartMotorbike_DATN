// ============================================================================
//  control.cpp  -  FSM SafeBoot + Manual + AUTO deploy/balance/stow/turn-release.
//  Triết lý THE_END: manual phải cứu được xe; AUTO chỉ chạy khi armed+auto
//  và vẫn giữ safety tối giản (quá dòng, end-stop, nút dừng khẩn).
// ============================================================================
#include "control.h"

#include <Arduino.h>
#include <Preferences.h>
#include <cstdio>
#include <cstring>
#include <math.h>

#include "config.h"
#include "hardware.h"
#include "log.h"
#include "tof.h"

namespace control {

namespace {
// ---- Tham số manual ----
constexpr int16_t kJogPwm   = 255;     // tốc độ jog TỐI ĐA (|pwm|)
constexpr float   kPosKp    = 14.0f;   // P-gain điều khiển vị trí (pwm/mm)
constexpr float   kPosDeadMm = 1.5f;   // sai số coi như tới nơi

// AUTO STEP 1 (2026-06-11 tối): tắt màn test lái để quay lại AUTO, nhưng vẫn giữ test có kiểm soát.
// BẬT NGUỒN → tự ARM + vào AUTO luôn (app chỉ để quan sát, không cần bấm tay).
// Logic ở mục 2b: chờ calib IMU ~2.5s, self-test OK + fault Ok/Degraded + shutdown OFF
// thì tự ARM+AUTO; thử lại mỗi tick; user gửi ARM/DISARM tay thì nhường (ngừng auto).
// ⚠️ Khi bật bench nhớ kê xe chắc — xi-lanh sẽ TỰ HẠ chân ngay sau ~2.5s.
constexpr bool    kSteerCheckMode = false;  // chạy thật: OLED vẫn hiện hướng lái, AUTO được phép dùng nó
constexpr bool    kSteerRuntimeLogEnabled = true; // log lai khi chay AUTO de bat nham trai/phai ngoai test-mode
constexpr bool    kBootAutoArmEnabled = true;
constexpr bool    kAutoStep1TurnAssistEnabled = false;  // TẮT (2026-06-15 theo yêu cầu): khi xe giảm tốc về
                                                        //  ≤3km/h (nấc 0, đứng yên) CHỈ CÂN BẰNG — bẻ lái
                                                        //  trái/phải KHÔNG nhấc xilanh (đứng yên nhấc 1 chân =
                                                        //  mất thế chống → đổ). TURN_RELEASE chỉ chạy ở nấc 0
                                                        //  nên tắt cờ này = bỏ hẳn nhả-quẹo đứng yên. Cua lúc
                                                        //  CHẠY (StowFollow 3-7km/h) độc lập, KHÔNG bị ảnh hưởng.

// STEER CENTER: mo rong vung GIUA va tang nguong khi than xe dang nghieng.
// BodyRoll lon co the lam MPU tren dau xe sinh steer gia; luc do chi tin lai neu gz/steer ro hon.
constexpr float   kSteerCenterAngleFallbackDeg = app_config::kDefaultSteerCenterAngleDeg; // NVS/app key sca
constexpr float   kSteerCenterRateDps  = 16.0f;  // yaw-rate must be clearer than normal balance wobble (12->16)
constexpr float   kSteerCommitMaxRateDps = 10.0f; // chi chot TRAI/PHAI khi tay lai da bot xoay nhanh
constexpr float   kSteerBodySoftDeg    = 0.8f;
constexpr float   kSteerBodyHardDeg    = 4.0f;
constexpr float   kSteerAnglePerBody   = 10.0f;  // lean contaminates steerDeg strongly: raise angle gate fast
constexpr float   kSteerRatePerBody    = 4.0f;
constexpr float   kSteerAngleMaxDeg    = 32.0f;
constexpr float   kSteerRateMaxDps     = 30.0f;

// ---- Chia sẻ giữa Core 0 (lệnh) và Core 1 (điều khiển) ----
portMUX_TYPE g_mux = portMUX_INITIALIZER_UNLOCKED;
struct Shared {
    bool    jog_on[2]   = {false, false};
    int8_t  jog_dir[2]  = {0, 0};        // -1 rút, +1 duỗi
    bool    tgt_on[2]   = {false, false};
    float   tgt_mm[2]   = {0, 0};
    bool    auto_mode   = false;         // false = MANUAL, true = AUTO (tự hạ chân + cân bằng)
    uint8_t arm_req     = 0;             // 0 none, 1 arm, 2 force, 3 disarm
    bool    req_calib   = false;
    // status (Core1 → Core0)
    sys::ControlState state = sys::ControlState::SafeBoot;
    bool    armed       = false;
    bool    diag_block  = true;
    sys::FaultLevel fault_level = sys::FaultLevel::Ok;   // để OLED/Core0 hiển thị
    const char* fault_reason = "OK";
} g_sh;

// ---- Nội bộ Core 1 ----
int16_t g_req[2]  = {0, 0};     // pwm hệ-thống đã tính (cho autodbg/telemetry)
bool    g_cyl_fault[2] = {false, false};
uint32_t g_last_dbg_ms = 0;
bool    g_prev_auto = false;    // phát hiện cạnh bật/tắt AUTO để reset

// ---- THU THẬP vị trí cơ cấu khóa + BẢO VỆ KẸT (giai đoạn thu data) ----
// In sự kiện đúng thời điểm đổi trạng thái → bắt CHÍNH XÁC vị trí (gài/nhả khóa, kích sol).
bool     g_prev_lock[2] = {false, false};
bool     g_prev_sol[2]  = {false, false};
// Bảo vệ kẹt: đang jog mà |dòng| cao liên tục → auto-stop bên đó + latch tới khi thả nút.
uint32_t g_stall_t0[2]  = {0, 0};
bool     g_stalled[2]   = {false, false};
constexpr float    kStallAmp = 4.0f;   // |dòng| coi là KẸT (chạy trơn ~0.2-0.5A, đảo chiều ~2A; hard-stop quá dòng vẫn còn ~7A)
constexpr uint32_t kStallMs  = 200;    // dòng cao liên tục ngần này → dừng bảo vệ khóa

inline void to_lower(const char* in, char* out, size_t n) {
    size_t i = 0;
    for (; in[i] && i < n - 1; ++i) out[i] = (char)tolower((unsigned char)in[i]);
    out[i] = '\0';
}

// ---------- AUTO: tự hạ 2 chân chống tới khi chạm đất + cân bằng roll ----------
//  Yêu cầu chủ dự án: bật AUTO → 2 xi lanh HẠ (duỗi) CÙNG LÚC tới khi DÒNG TĂNG ĐỘT
//  NGỘT (chạm đất) thì dừng NGAY bên đó; khi cả 2 chạm đất, nếu xe NGHIÊNG (roll≠0)
//  thì RÚT bên cao lại để kéo roll → 0°. (Giai đoạn 1 — sẽ tinh chỉnh qua test thật.)
enum class AutoPhase : uint8_t { Lower = 0, Balance = 1 };
AutoPhase g_auto_phase  = AutoPhase::Lower;
bool      g_grounded[2] = { false, false };
uint32_t  g_move_armed_t[2] = { 0, 0 };    // startup timestamp for contact-current arming
float     g_pos_ref[2]  = { 0, 0 };       // vị trí mốc gần nhất còn TIẾN
uint32_t  g_pos_ref_t[2]= { 0, 0 };       // thời điểm mốc đó
bool      g_move_armed[2]={ false, false };// đã nhúc nhích qua startup chưa (mới giám sát kẹt)
uint32_t  g_cur_t0[2]   = { 0, 0 };       // thời điểm dòng vượt ngưỡng chạm
float     g_i_base[2]   = { 0.0f, 0.0f }; // NỀN dòng tự-học khi chạy trơn (bắt chạm bằng "vượt nền")
bool      g_i_base_ok[2]= { false, false };
bool      g_grounded_by_cur[2] = { false, false }; // chạm phát hiện bằng DÒNG (ép) → lùi tí khi cân bằng
uint32_t  g_tilt_t0     = 0;              // thời điểm bắt đầu nghiêng quá ngưỡng (lọc nhiễu)
float     g_bal_base[2] = { 0, 0 };        // vị trí chống ban đầu khi chuyển sang BALANCE
float     g_bal_base0[2] = { 0, 0 };       // mốc chạm đất GỐC (chụp 1 lần) — NEO chống trôi base
float     g_bal_target[2] = { 0, 0 };      // target stance hiện tại để debug/tuning
bool      g_bal_base_ok = false;
uint32_t  g_bal_hold_t0 = 0;               // thời điểm vào hold (chờ dwell rồi mới re-center)
bool      g_bal_recenter = false;          // đang kéo 1 chân dạt xa về mốc trong hold
bool      g_bal_hold    = false;           // đã cân bằng đủ gần -> giữ yên xi lanh, không đuổi target cũ
uint32_t  g_bal_quiet_t0 = 0;
uint32_t  g_auto_dbg_ms = 0;

// ---- CHẨN ĐOÁN LỖI + AN TOÀN (mỗi tick, BẢO THỦ — không để kẹt cứng) ----
sys::FaultLevel g_fault_level  = sys::FaultLevel::Ok;
const char*     g_fault_reason = "OK";
uint16_t        g_imu_bad_count = 0;       // số tick MPU lỗi liên tiếp (để tự init lại)
uint32_t        g_imu_reinit_ms = 0;
uint32_t        g_imu_backoff_ms = 3000;   // backoff lũy tiến giữa các lần cứu MPU (3s→30s)
bool            g_slope_block   = false;   // đang CHẶN hạ chân vì quá dốc/nghiêng
uint32_t        g_slope_dbg_ms  = 0;
uint32_t        g_stuck_warn_ms[2] = { 0, 0 };  // rate-limit log "kẹt nhưng không nâng khung" (nghi side-load)
// ---- BƯỚC 7: thu/thả chân TỈ LỆ theo tốc độ (xem khối hằng kStow*/kSpdEma*/kBrake*) ----
float    g_spd_f = 0.0f;            // tốc độ lọc EMA (km/h) — TẦNG 1
uint32_t g_spd_f_ms = 0;            // tick trước của bộ lọc (0 = chưa seed)
uint8_t  g_sf_level = 0;            // nấc hiện tại 0..kStowStepCount (0=sf1.0 chống, max=sf0 home) — DẪN XUẤT từ g_stow_sf
float    g_stow_sf  = 1.0f;         // sf LIÊN TỤC 0..1 (1=chống hẳn, 0=home) — directional, nguồn chân lý cho follow+telemetry
int8_t   g_stow_dir = -1;           // chiều tốc độ đã CHỐT: +1 tăng tốc, -1 giảm tốc (mặc định -1 ưu tiên hạ)
float    g_spdf_hist[10] = {0};     // ring spd_f mỗi 50ms (~500ms) — phát hiện phanh gấp
uint8_t  g_spdf_hist_i = 0;
uint32_t g_spdf_hist_ms = 0;
bool     g_spdf_hist_full = false;
uint32_t g_brake_until = 0;         // !=0 & chưa quá hạn = đang coi là PHANH GẤP (sf ép về 1)
float    g_stance_mm   = 0.0f;      // STANCE đối xứng theo tốc độ (mm) — LỚP 1, nguồn cho StowFollow
float    g_stow_peak   = 0.0f;      // đỉnh spd_f (khóa chiều: chỉ lật TĂNG→GIẢM khi tụt >= kStowDirHyKmh)
float    g_stow_trough = 0.0f;      // đáy spd_f  (khóa chiều: chỉ lật GIẢM→TĂNG khi tăng >= kStowDirHyKmh)
float    g_follow_tgt[2] = {0, 0};  // target đã slew của StowFollow (TẦNG 3)
bool     g_follow_seed = false;     // false = vào StowFollow lần đầu → seed target = pos hiện tại
uint32_t g_follow_last_ms = 0;
uint32_t g_follow_dbg_ms = 0;
float    g_turn_lift_mm = 0.0f;     // lượng nhấc chân bên cua hiện tại (nhả-quẹo/follow) — cho telemetry
uint32_t g_telem_seq = 0;           // số thứ tự gói telemetry (app phát hiện rớt gói)
bool            g_boot_checked  = false;   // đã auto-ARM xong / user can thiệp → ngừng thử
uint32_t        g_boot_wait_dbg_ms = 0;    // log "đang chờ đủ điều kiện" mỗi 3s, khỏi spam
constexpr uint16_t kImuBadReinit        = 30;     // ~0.3s mất MPU liên tiếp → thử init lại
constexpr uint32_t kImuReinitBackoffMs  = 3000;
constexpr int16_t  kLimpPwmCap          = 180;    // LIMP: hạ trần PWM cho an toàn
constexpr uint32_t kBootAutoArmMs       = 2500;   // sau boot + calib IMU, tự ARM+AUTO nếu an toàn

// ---- ToF CROSS-SLOPE: nhận biết độ dốc/hụt/che-khuất + phát hiện chạm bằng "khung nâng" ----
//  ToF gắn 2 bên (cùng cao, vuông góc đất, KHÔNG đổi khi xi lanh duỗi). Chân chạm đất → đẩy khung
//  bên đó LÊN → khoảng cách ToF bên đó TĂNG => dùng làm phát hiện chạm (độc lập dòng).
enum class TofClass : uint8_t { Valid = 0, Void = 1, Blocked = 2, Unknown = 3 };
float     g_tof_base[2]    = { 0, 0 };       // mốc khoảng cách lúc bắt đầu hạ (xe đứng yên)
bool      g_tof_base_ok[2] = { false, false };
TofClass  g_tof_class[2]   = { TofClass::Unknown, TofClass::Unknown };
uint32_t  g_tof_lift_t0[2] = { 0, 0 };       // thời điểm gap bắt đầu vượt mốc (debounce chạm)
bool      g_terrain_logged = false;
constexpr uint16_t kTofGroundMinMm = 60;     // < mức này = vật cản/che khuất ngay dưới sensor
constexpr uint16_t kTofGroundMaxMm = 700;    // > mức này (hoặc !ok) = hụt/không thấy đất (void)
constexpr float    kTofLiftMm      = 25.0f;  // gap TĂNG ≥ ngần này so mốc = chân đã chạm & nhấc khung
constexpr uint32_t kTofLiftMs      = 80;     // giữ ngần này mới chắc (lọc nhiễu ToF)
constexpr float    kSlopeFlatMm    = 20.0f;  // |gapL-gapR| < ngần này coi như PHẲNG

// ---- AUTO master: speed hysteresis.
//      STOW khi speed >= vUp; DEPLOY khi speed <= vDown; giữa vDown..vUp giữ lệnh trước đó.
enum class AutoCmd : uint8_t { Hold = 0, Deploy = 1, Stow = 2, TurnRelease = 3, StowFollow = 4 };
AutoCmd   g_auto_cmd    = AutoCmd::Hold;
// ---- NHẢ-QUẸO (turn assist, VIẾT LẠI 2026-06-10): đứng/đi chậm muốn rẽ → nhả chốt + nhấc xilanh BÊN QUẸO ----
//  Trigger lấy cùng nguồn với OLED: `steer_debug_side()` kết hợp gz đã map dấu + góc lái đã lọc.
//  Chỉ arm khi hai chân đang chống, Balance đã hold đủ lâu, spd < vUp, không shutdown.
constexpr float    kTurnFastGzDps     = 18.0f;  // |gz| >= mức này = đang chủ động xoay lái nhanh
constexpr float    kTurnInitialYawDeg  = 8.0f;   // seed góc tạm lúc vừa phát hiện xoay lái
// CHỐNG KÍCH NHẦM do dao động cân bằng (2026-06-11): chỉ arm khi đứng yên hold đủ lâu + góc xoay
// theo bảng test-mode ổn định đủ lâu.
constexpr uint32_t kTurnNeedHoldMs     = 400;    // hold yên ngần này mới nhận tín hiệu rẽ
constexpr uint32_t kTurnAngleHoldMs    = 160;    // giữ TRAI/PHAI ổn định ngần này cũng cho kích cua chậm
constexpr uint32_t kTurnRateHoldMs     = 40;     // đang XOAY (bảng test-mode báo bên bằng rate) → chốt nhanh
constexpr uint32_t kTurnMinHoldMs      = 250;    // giữ nhả tối thiểu, tránh vừa kích đã thoát
constexpr uint32_t kTurnMaxHoldMs      = 8000;   // backstop: kẹt quá lâu (vd MPU trôi) thì hạ chân lại cho an toàn
constexpr uint32_t kTurnCooldownMs      = 450;    // vừa hạ lại xong thì chờ chút, tránh nhấp nhả
constexpr float    kTurnBlockRollDeg  = 2.0f;   // xe đang lệch quá mức này → khoan nhả (cân bằng trước)
// HỦY NHẢ THEO TỐC ĐỘ (2026-06-11): đứng yên mà nghiêng 6° = sắp đổ → chống lại; nhưng ĐANG LĂN
// BÁNH thì nghiêng vào cua là BÌNH THƯỜNG → chỉ hủy khi nghiêng tới mức ngã thật (12°).
constexpr float    kTurnStillKmh      = 3.0f;   // dưới mức này coi như đứng yên
constexpr float    kTurnMovingKmh     = 2.0f;   // BƯỚC 6: từ mức này coi là ĐANG CHẠY → nới cổng rẽ (bỏ đòi hold)
constexpr float    kTurnAbortRollDeg  = 6.0f;   // đứng yên: nghiêng tới đây → bỏ nhả, chống lại NGAY
constexpr float    kTurnAbortRollMovingDeg = 12.0f; // đang chạy: nghiêng vào cua OK tới mức này
// ===== NHẢ-QUẸO TỈ LỆ (proportional, 2026-06-12) =====
//  Dưới vUp: lượng NHẤC chân bên rẽ TỈ LỆ với GÓC LÁI hiện tại (xoay nhiều→nhấc cao→cua dễ; trả
//  lái→xilanh tự HẠ lại theo, mượt về cân bằng). Tay lái "điều khiển" xilanh lên/xuống real-time.
//  lift_mm = clamp((|steer| − tad)·tlg, 0, tlm). target = base − lift. Servo vị trí
//  CẢ 2 chiều: |steer| tăng→rút lên; |steer| giảm→duỗi xuống. Chân bên kia GIỮ NGUYÊN chống.
constexpr float    kTurnRetractFallbackMm = app_config::kDefaultTurnLiftMaxMm;       // NVS/app key tlm
constexpr float    kTurnLiftDeadFallbackDeg = app_config::kDefaultTurnAngleDeadDeg;  // NVS/app key tad
constexpr float    kTurnLiftFallbackPerDeg  = app_config::kDefaultTurnLiftGainMmDeg; // NVS/app key tlg
constexpr float    kTurnLiftMinPos  = 2.0f;      // không cho target xuống dưới đây (an toàn cơ khí)
// ĐẨY chân NGOÀI ra khi cua (MỚI 2026-06-15): chân đối diện bên rẽ DUỖI thêm để xe ngả vào cua dễ hơn.
//  push_mm = clamp((|steer| − tad)·tpg, 0, tpm). Chỉ khi chân còn chống (spdF < tam).
constexpr float    kTurnPushOutFallbackMm   = app_config::kDefaultTurnPushMaxMm;       // NVS/app key tpm
constexpr float    kTurnPushFallbackPerDeg  = app_config::kDefaultTurnPushGainMmDeg;   // NVS/app key tpg
constexpr float    kTurnAssistFallbackMaxKmh= app_config::kDefaultTurnAssistMaxKmh;    // NVS/app key tam
constexpr float    kTurnReleaseDeadMm = 1.5f;
constexpr int16_t  kTurnReleaseMinPwm = 160;
constexpr int16_t  kTurnReleaseCapPwm = 255;    // nhấc nhanh hết cỡ (230 cũ chậm hơn ~10%)
// ===== BẢNG DẤU RẼ TỪ TEST-MODE (nguồn duy nhất cho OLED + AUTO + chân nhấc) =====
//  Không suy diễn bằng nhiều lớp dấu cũ nữa. Test-mode cho thấy tín hiệu dương/âm phải được
//  chốt theo bảng này; sau khi map, side=0 là TRÁI, side=1 là PHẢI.
constexpr float    kTurnSteerSign     = +1.0f;  // giữ raw estimator/gz như test-mode; bảng dưới quyết định bên
constexpr int8_t   kTurnRatePositiveSide  = 1;  // gzMap dương -> PHẢI theo bảng test-mode mới
constexpr int8_t   kTurnAnglePositiveSide = 1;  // sMap/steer dương -> PHẢI theo bảng test-mode mới
constexpr int16_t  kTurnRetractPwmSign    = -1; // rút = pos giảm về target; +pwm là duỗi nên ở 100mm sẽ chỉ ép/rung
constexpr bool     kTurnReleaseSwapCylSide = false; // OLED/test side đúng: TRAI kéo xi lanh TRAI, PHAI kéo xi lanh PHAI
int8_t    g_turn_side      = -1;     // 0=L 1=R — bên sẽ nhấc (lái trái steer<0 → nhấc TRÁI)
bool      g_turn_active    = false;
uint32_t  g_turn_intent_t0 = 0;
bool      g_turn_seed      = false;
float     g_turn_target    = 0.0f;
float     g_turn_start_pos = 0.0f;
uint32_t  g_turn_dbg_ms    = 0;
int8_t    g_turn_pre_side  = -1;     // hướng đang tích lũy: 0=L, 1=R; đổi hướng thì reset ngay
float     g_turn_yaw_int   = 0.0f;    // tích phân gz riêng cho nhả-quẹo; nhanh hơn estimator góc lái
uint32_t  g_turn_start_ms  = 0;
uint32_t  g_turn_last_ms   = 0;
uint32_t  g_turn_cooldown_until = 0;
uint32_t  g_steer_dbg_ms = 0;
uint32_t  g_turn_settled_t0 = 0;
uint8_t   g_turn_gate_reason = 2;  // 0=ready, xem AutoDebug::turn_gate
uint32_t  g_turn_gate_dbg_ms = 0;

// ---- THU VỀ HOME (con của AUTO khi STOW) ----
bool      g_home_done[2] = { false, false };
uint32_t  g_home_t0      = 0;             // mốc thời gian bắt đầu thu (timeout an toàn)
uint32_t  g_home_ref_t[2]= { 0, 0 };      // thời điểm gần nhất pos còn TRÊN vùng chết (>kHomeReachedMm)
constexpr int16_t  kHomePwm            = 255;   // tốc độ rút về home (max — thu nhanh)
constexpr int16_t  kHomeSlowPwm        = 175;   // FIX 2026-06-15: rút CHẬM trong vùng chốt (đỡ ép → solenoid mở kịp)
constexpr float    kStowUnlockMarginMm = 8.0f;  //   vùng chốt khi thu = pos <= kAutoUnlockMm + lề này
constexpr float    kHomeReachedMm      = 1.0f;  // pos <= đây = ĐÃ VỀ HOME (B10K tuyến tính đọc tới home thật)
constexpr uint32_t kHomeConfirmMs      = 150;   // giữ pos<=reached ngần này để xác nhận (lọc nhiễu) — KHÔNG còn vùng chết
constexpr float    kHomeStallAmp       = 3.0f;  // backstop: nếu gồng dòng cao (đụng cứng) thì cũng dừng
constexpr uint32_t kHomeTimeoutMs      = 8000;  // an toàn: quá lâu chưa về thì dừng

constexpr int16_t  kAutoLowerPwm  = 255;  // full-speed deploy; one-foot support now holds the first foot
// PHÁT HIỆN CHẠM ĐẤT/VẬT CẢN bằng VỊ TRÍ KẸT (đáng tin, KHÔNG phụ thuộc tải): đang hạ mà vị trí
// KHÔNG tiến thêm >= kAdvanceEps trong kStuckMs => bị cản => dừng NGAY. Chỉ giám sát SAU khi chân
// đã nhúc nhích qua kMoveArmMm (bỏ qua lúc khởi động: trái ì ~3s mới chạy). + backstop dòng cao.
constexpr float    kMoveArmMm     = 6.0f; // qua mốc này mới bật giám sát kẹt
constexpr float    kAdvanceEps    = 1.5f; // tiến < ngần này (mm) trong cửa sổ = coi như ĐỨNG
constexpr uint32_t kStuckMs       = 350;  // đứng yên ngần này khi đang hạ = nghi CHẠM/CẢN (cần xác nhận)
// CHỐNG KẸT-GIẢ do side-load khi xe NGHIÊNG: lúc nghiêng, xilanh bị lực ngang → ma sát/khựng (pos đứng,
// dòng cũng nhích) DÙ chân còn trên-không → "kẹt vị trí" + "dòng tăng" đều có thể GIẢ. Dấu hiệu chạm THẬT
// phân biệt được = ToF thấy KHUNG ĐƯỢC NÂNG (chạm đất đẩy khung lên; bind-trên-không thì KHÔNG nâng khung).
constexpr float    kStuckConfirmTofMm = 12.0f; // kẹt-vị-trí chỉ chốt chạm khi ToF thấy khung nâng ≥ ngần này
constexpr float    kStuckConfirmAmp   = 0.15f; // (khi KHÔNG có mốc ToF bên này) cần dòng nhích ≥ ngần này mới cho kẹt chốt
constexpr float    kHardStallAmp  = 3.0f; // backstop: dòng vọt cao đột biến cũng dừng
constexpr uint32_t kCurMs         = 60;   // dòng cao giữ ngần này = chạm chắc
// CHẠM theo DÒNG VƯỢT NỀN (thích ứng) — SỐ LIỆU THẬT 2026-06-09 (bench, chêm đá):
//   nền chạy-trơn TRÁI≈0A, PHẢI≈0.30A (phẳng) và nền TRÁI còn TĂNG dần khi duỗi sâu (~1A ở 80mm)
//   → ngưỡng tuyệt đối cố định KHÔNG dùng được. Bắt bằng "dòng vượt NỀN tự-học một lượng Δ":
//   chạm TRÁI ~+0.2A (19mm), chạm PHẢI ~+0.32A (15mm) → Δ=0.25A bắt SỚM, không trip nhiễu (~0.05A).
constexpr float    kContactDeltaAmp = 0.25f; // |dòng| vượt nền ≥ ngần này = CHẠM
constexpr float    kIBaseAlpha      = 0.05f; // tốc độ học nền (chậm ~τ200ms; KHÔNG đuổi theo lúc chạm)
constexpr float    kContactBackoffMm= 2.0f;  // chạm bằng dòng (ép) → lùi ngần này khi sang cân bằng ("vừa chạm")
constexpr float    kLevelStopDeg  = 3.0f; // debounce tilt before one-foot assist/slope handling
constexpr uint32_t kLevelMs       = 80;   // nghiêng giữ ngần này mới dừng (lọc nhiễu roll)
constexpr float    kRollDeadDeg   = 1.8f;  // |roll| <= ngưỡng này = coi như CÂN BẰNG, đứng yên xi lanh.
                                           //  Nâng 0.8→1.8 (2026-06-15): đường gồ ghề → 2 ToF đo chênh →
                                           //  nghiêng-thân GIẢ dù thân thẳng. Deadband rộng bỏ qua nhiễu này.
constexpr float    kRollResumeDeg = 2.40f; // ra khỏi ngưỡng này mới cân tiếp (hysteresis chống rung).
                                           //  PHẢI > kRollDeadDeg(1.8): vào hold <1.8, ra hold >2.4 → dải
                                           //  1.8-2.4 giữ nguyên trạng thái → KHÔNG hunt quanh mép deadband.
// NHẢ HOLD SỚM THEO TỐC ĐỘ NGHIÊNG: lệch còn nhỏ (>= kRollDeadDeg) nhưng đang ĐỔ nhanh hơn mức
// này thì cân NGAY — không chờ tới kRollResumeDeg ("ngã rồi mới phản ứng" là do chờ 1.8° cũ).
constexpr float    kRollResumeRateDps = 1.5f;
// BƯỚC 4: chỉ cứu-đổ bằng MPU khi MPU lệch RẤT LỚN + body gần phẳng (body estimator sai/ToF che 1 bên).
constexpr float    kBalanceMpuRescueDeg   = 6.0f; // MPU phải >= mức này mới được phép cứu (bỏ qua nhiễu lái nhỏ)
constexpr float    kBalanceMpuRescueGapDeg = 4.0f;// và phải lớn hơn body ngần này (lệch rõ ràng)
constexpr float    kBalanceSettleRateDps = 1.2f;   // thân gần như không còn xoay mới khóa yên
constexpr uint32_t kBalanceHoldEnterMs = 120;       // phải yên liên tục mới HOLD, tránh nhấp nhả do 1 tick nhiễu
constexpr float    kBalanceSupportMinMm = 8.0f;    // nếu đã chống > ngưỡng này thì không rút xuống dưới ngưỡng
constexpr float    kBalancePosKp = 16.0f;          // pwm/mm cho giữ target stance (tăng 12→16: chân bám
                                                    // target nhanh hơn, bớt creep gần đích)
constexpr int16_t  kBalancePosMinPwm = 160;        // sàn PWM: xilanh nặng, cần đẩy dứt khoát hơn khi cứu nghiêng
constexpr int16_t  kDeployCatchupPwm = 255;        // one side touched: drive the other side down first
constexpr int16_t  kDeployAssistPwm  = 170;        // SÀN assist 1-chân (nghiêng nhỏ)
constexpr int16_t  kDeployAssistMaxPwm = 220;      // TRẦN assist 1-chân: GIỮ < catchup(255) để chân kia THẮNG
                                                    // cuộc đua chạm đất → có thế 2-chân nhanh, tránh lật-1-chân
constexpr float    kDeployAssistKp   = 5.0f;       // +pwm mỗi ĐỘ nghiêng vượt kDeployAssistDeg (nghiêng lớn → mạnh)
constexpr float    kDeployAssistKd   = 1.5f;       // +pwm mỗi (độ/s) đang ĐỔ THÊM về bên thấp (đổ nhanh → cứu mạnh)
constexpr float    kDeployAssistDeg  = 6.0f;       // assist before both feet support only when lean is large
constexpr uint32_t kContactArmMs     = 250;        // ignore adaptive-current contact during breakaway/inrush
// ===== BƯỚC 7 (plan docs/THUAT_TOAN_AUTO_TONG_THE.docx): THU/THẢ CHÂN TỈ LỆ THEO TỐC ĐỘ =====
//  sf = clamp((vUp − spd_f)/(vUp − vDown), 0, 1): spd_f<=vDown → sf=1 (Deploy/chống đầy đủ);
//  spd_f>=vUp → sf=0 (Stow/home); ở giữa → StowFollow bám target = sf×mốc_chống − nhấc_quẹo.
//  3 TẦNG CHỐNG NHẤP NHẢ (Hall giật → không để xilanh rung): (1) EMA tốc độ; (2) sf theo NẤC
//  + hysteresis; (3) deadband + slew vị trí. PHANH GẤP đi đường tắt: bỏ nấc, sf=1 hạ ngay.
constexpr float    kSpdEmaTauMs    = 800.0f; // TẦNG 1: τ lọc EMA tốc độ Hall
// TẦNG 2 — BẬC THANG STANCE THEO TỐC ĐỘ (viết lại 2026-06-15): 6 mức nấc 0..5.
//   nấc 0 = chống đầy (base, Deploy + cân bằng); 1 = cruise 75mm; 2..4 = nâng dần; 5 = home 0mm.
//   TĂNG tốc: nâng 7→10 km/h (nấc 1→5).  GIẢM tốc: hạ 14→7 km/h (nấc 5→1) — dải rộng hơn (thoai thoải).
//   Khóa chiều (đỉnh/đáy) ±kStowDirHyKmh: dao động nhỏ KHÔNG lật chiều → không nhấp nháy nấc.
constexpr uint8_t  kStowStepCount     = 5;      // nấc cao nhất (= home). Tổng 6 mức 0..5
// NGƯỠNG TỐC ĐỘ NẤC (stand / liftStart / liftEnd / lowerStart) GIỜ CHỈNH LIVE TỪ APP qua cfg::
//   (lệnh vst/vls/vle/vlo, lưu NVS). Mặc định 3/7/10/14 ở app_config::kDefault*Kmh (config.h).
//   stow_speed_update() đọc cfg::get() mỗi tick + ép thứ tự tăng dần để công thức nấc không vỡ.
constexpr float    kStanceCruiseMm    = 75.0f;  // 3–7 km/h: stance rút về 75mm (nấc 1)
constexpr float    kStanceStandMaxMm  = 95.0f;  // TRẦN stance cruise/lift — không bao giờ ram tới 100
constexpr float    kStowDirHyKmh      = 1.5f;   // khóa chiều: spd_f đảo ≥ đây mới lật TĂNG↔GIẢM
constexpr float    kStowNacHyKmh      = 0.6f;   // đệm mỗi ranh giới nấc — lượn trong ±đây KHÔNG đổi nấc.
                                                //  Chọn 0.6 (>biên dao động tốc độ đã lọc τ=0.8s) → mô phỏng
                                                //  C4 dao động ±2km/h KHÔNG nhấp nháy nấc (chân giữ yên 1 bậc).
constexpr float    kStowDeadbandMm = 3.0f;   // TẦNG 3: |target−pos| <= đây → xilanh NẰM IM
constexpr float    kStowSlewMmS    = 28.0f;  //   target trượt ≈ tốc xilanh thật (đổi nấc không giật)
constexpr float    kBrakeDropKmh   = 4.0f;   // PHANH GẤP: spd_f tụt >= đây trong ~500ms (10 slot × 50ms)...
constexpr uint32_t kBrakeHoldMs    = 1500;   //   ...→ ép NẤC 0 hạ NGAY; giữ cờ ngần này chống nhấp nhả cờ
constexpr float    kStowFallbackBaseMm = 85.0f; // CHƯA có mốc chạm (chưa từng Deploy) → nội suy tạm tới đây
constexpr float    kFollowBalMmPerDeg  = 2.0f;  // cân bằng MỜ ×sf: duỗi thêm chân thấp (mm mỗi độ roll)
constexpr float    kFollowBalMaxMm     = 10.0f; //   trần thành phần cân bằng trong vùng chuyển tiếp
constexpr int16_t  kFollowMinPwm       = 150;   // sàn PWM bám target (thắng ma sát xilanh)
constexpr int16_t  kBalancePosCap = 240;           // giới hạn lực cân bằng thường; >2° sẽ hard-push 255
constexpr float    kBalanceVelToPwm = 24.0f;       // direct velocity servo: cfg PID effort -> PWM
constexpr float    kBalanceBrakeKeepFrac = 0.65f;  // D chỉ phanh bớt lực, không được triệt hết P gây nhấp nhả
constexpr float    kBalanceHardPushDeg = 2.3f;     // ngưỡng bắt đầu hard-push cứu nghiêng (>deadband 1.8)
constexpr float    kBalanceHardPushEarlyDeg = 1.8f;// đang ĐỔ NHANH thì cứu sớm từ mức này (= deadband)
constexpr float    kBalanceRescueDeg   = 5.0f;     // CHỈ bang-bang khi lệch RẤT LỚN (sắp lật) HOẶC đang đổ
                                                    // nhanh. Nghiêng TĨNH 2-5° để PID servo kéo MƯỢT (không
                                                    // vọt lố/dao động → trước đây bang-bang gây "cân bằng lâu").
constexpr int16_t  kBalanceHardPushPwm = 255;      // PWM tối đa cho chân bên thấp khi cần nâng xe
// CHỐNG BÃO HÒA/TRÔI THẾ CHÂN: mọi lần "chụp lại mốc" đều bị KẸP quanh
// mốc chạm đất GỐC base0 → base KHÔNG còn trôi lên 100mm.
constexpr float    kBaseDriftDownMm   = 5.0f;      // base được phép thấp hơn base0 tối đa ngần này
constexpr float    kBaseDriftUpMm     = 12.0f;     // base được phép cao hơn base0 tối đa ngần này
constexpr float    kBalanceCeilMarginMm = 1.0f;    // chừa sát end-stop thật; Balance không còn rút bên cao
constexpr float    kBalanceOppRetractDeg = 2.0f;   // chỉ rút chân cao khi lệch đủ lớn; tránh creep quanh 0 độ
// FIX 2026-06-15 (test thật: solenoid chatter + kẹt trần 100):
constexpr float    kBalanceSolMarginMm  = 5.0f;    // chỉ kích solenoid khi chân ở TRONG kAutoUnlockMm+lề này
                                                   //  (cao hơn thì cảm biến khóa nhiễu cũng KHÔNG kích → hết chatter)
constexpr float    kBalanceBaseMaxMm    = 92.0f;   // TRẦN mốc chống lúc chạm: chừa ≥8mm headroom để cân bằng còn
                                                   //  quyền điều khiển (tránh base trôi tới 100 → kẹt, hết lực chỉnh)
constexpr float    kBalanceOppRetractLowKmh = 3.0f;// dưới tốc độ này, giữ thế chống rộng, không rút sâu chân cao
constexpr float    kBalanceOppRetractLowMaxMm = 15.0f; // đứng/chậm: chân cao chỉ được rút tối đa ~15mm khỏi mốc chống
constexpr float    kBalMinPos     = 3.0f; // bên cao phải > ngần này mới rút được (đã ở home thì thôi, tránh quay vô ích)
constexpr float    kBalanceSign   = +1.0f;// ĐẢO (=-1) nếu test thấy cân bằng SAI chiều

// ===================== ƯỚC LƯỢNG NGHIÊNG THÂN (estimator) =====================
//  Tách "nghiêng THÂN thật" khỏi "góc lái": ToF(khung, miễn nhiễm lái) cho nghiêng thân,
//  roll_MPU(cổ lái) − nghiêng_thân = góc lái. Chạy MỖI tick Core1. AUTO Balance dùng
//  g_body_roll (thay roll thô); cả 3 giá trị + cờ steering gửi app mô phỏng (1 nguồn chân lý).
float    g_body_roll      = 0.0f;   // độ — nghiêng THÂN (fusion ToF+MPU)
float    g_body_pitch     = 0.0f;   // do - pitch THAN da khu sai lech do xoay co lai
float    g_steer_deg      = 0.0f;   // độ — góc lái hiển thị (roll_MPU − body)
float    g_lean_tof       = 0.0f;   // độ — nghiêng từ ToF thuần
bool     g_steering       = false;  // đang bẻ lái?
bool     g_steer_moving   = false;  // cổ lái đang XOAY thật sự (dùng để tạm khóa cân bằng)
int8_t   g_steer_dir      = 0;      // -1 trái / +1 phải
float    g_gz_bias        = 0.0f;   // bias gz trôi chậm
float    g_steer_proxy    = 0.0f;   // mốc tuyệt đối lái = roll_raw − lean_tof (đã deadband) — asl/asr bắt từ đây
bool     g_steer_seed     = false;  // đã seed góc lái lúc boot từ mốc tuyệt đối chưa (lưu qua nguồn)
bool     g_est_seed       = false;
bool     g_tof_seed       = false;  // đã có lean_tof đã lọc từ ToF?
bool     g_pitch_seed     = false;
uint32_t g_est_last_ms    = 0;
uint32_t g_steer_motion_until_ms = 0;
uint32_t g_steer_idle_t0  = 0;      // gz lặng từ lúc nào (idle re-zero góc lái)
uint32_t g_pitch_hold_until_ms = 0;

// ===== GÓC LÁI v2 (VIẾT LẠI TỪ ĐẦU) — complementary filter: gz (yaw-rate) NHANH + mốc roll−ToF TUYỆT ĐỐI =====
//  gz MIỄN NHIỄM nghiêng thân (lăn thân → gx, gần như KHÔNG tạo gz) → tách lái khỏi nghiêng KHÔNG cần
//  gating mong manh như bản cũ. gz lo phản ứng nhanh; mốc (roll_MPU − nghiêng_ToF) lo tuyệt đối/chống trôi.
constexpr float    kSteerGzGain           = 1.00f;   // gz(°/s) → steer_rate(°/s); mốc tuyệt đối lo biên độ nên ~1 là đủ
constexpr float    kSteerProxyDeadbandDeg = 0.15f;   // deadband proxy = roll_raw − lean_tof (triệt rung nền)
constexpr float    kSteerAnchorTauStillMs = 180.0f;  // ĐỨNG YÊN: kéo về mốc tuyệt đối nhanh (bám chắc, chống trôi)
constexpr float    kSteerAnchorTauMoveMs  = 450.0f;  // ĐANG CHẠY: kéo chậm hơn (gz lo transient, ToF lo cua dài)
constexpr float    kSteerAnchorMaxDps     = 400.0f;  // rate-limit kéo về mốc (chống giật do ToF spike)
constexpr float    kSteerZeroSnapDeg      = 0.80f;   // |mốc| nhỏ + đứng yên + gz≈0 → snap góc lái về 0
constexpr float    kSteerZeroSnapRateDps  = 3.0f;
constexpr float    kSteerZeroSnapTauMs    = 250.0f;
constexpr float    kSteerCenterTrackTauMs = 1600.0f; // trim rat cham quanh moc giua, khong hoc khi dang re
constexpr float    kSteerStillSpeedKmh    = 1.0f;    // dưới mức này coi là ĐỨNG YÊN (anchor mạnh + cho snap)
constexpr float    kSteerMovingGzDps      = 18.0f;   // |gz| > mức này = cổ lái XOAY thật (gate body_roll). Cao
                                                     // hơn gz nhiễu lúc xe NGHIÊNG (~10) để khỏi gate nhầm → body_roll bám nhanh
constexpr uint32_t kSteerMovingHoldMs     = 220;     // giữ cờ moving sau khi gz tụt (qua điểm 0 lúc xoay)
// IDLE RE-ZERO (2026-06-11): đứng yên + gz LẶNG đủ lâu + không đang nhả-quẹo → kéo góc lái về 0.
// Chống "kẹt hiển thị xoay phải": ToF/MPU chập chờn làm mốc tuyệt đối trôi → góc lái đứng ở giá
// trị rác; gz lặng 4s ở 0km/h thì chắc chắn người lái KHÔNG đang bẻ lái → 0 là mốc an toàn.
constexpr uint32_t kSteerIdleRezeroMs     = 4000;    // gz lặng liên tục ngần này mới re-zero
constexpr float    kSteerIdleGzDps        = 2.0f;    // |gz| dưới mức này = lặng
constexpr float    kSteerIdleTauMs        = 1500.0f; // tốc độ kéo về 0 (êm, không giật hiển thị)

// ---- HIỆU CHỈNH GÓC CHUẨN (lưu NVS "estcal", tự nạp lúc boot) ----
//  Zero tại tư thế nghỉ: nghiêng thân + góc lái + pitch = 0 (bù sai lệch lắp đặt).
//  Vì lái = roll_MPU − nghiêng_thân, nên zero ToF offset sửa CẢ nghiêng thân LẪN góc lái.
//  Mốc lái trái/phải (xoay tối đa) → tính gain để map đối xứng ±45°.
struct EstCal {
    float tof_off   = app_config::kEstTofOffsetMm;   // mm — (tofL−tofR) khi thân THẲNG
    float pitch_off = 0.0f;                          // độ — pitch khi xe NGANG
    float steer_gl  = app_config::kEstSteerNegGain;  // gain nhánh proxy<0
    float steer_gr  = app_config::kEstSteerPosGain;  // gain nhánh proxy>0
    float steer_body_k = app_config::kEstSteerBodyGain; // hệ số bodyRoll->roll_MPU khi trừ lái
    float steer_mid = 0.0f;                         // raw proxy tai diem giua co lai
    float gz_bias   = 0.0f;                          // bias gz lúc đứng yên (seed boot, azer đo+lưu)
    // MỐC 0 TUYỆT ĐỐI của MPU tại tâm calib — khôi phục lúc boot để góc lái KHÔNG trôi theo
    // vị trí ghi-đông lúc bật nguồn (lỗi: boot khi đang xoay lái → mốc lái sai).
    float imu_roll0 = 0.0f, imu_pitch0 = 0.0f;
    bool  imu_zero_valid = false;                    // đã calib mốc MPU chưa (false=dùng zero boot)
} g_cal;
float g_steer_capL = 0.0f;        // proxy bắt ở 1 đầu xoay (tạm, để tính gain khi bắt đầu kia)
bool  g_steer_capL_ok = false;
float g_steer_mid_live = 0.0f;    // runtime trim around saved steering center
bool  g_steer_mid_seed = false;

void estcal_load() {
    Preferences p;
    if (p.begin("estcal", true)) {
        g_cal.tof_off   = p.getFloat("tof", g_cal.tof_off);
        g_cal.pitch_off = p.getFloat("pit", g_cal.pitch_off);
        g_cal.steer_gl  = p.getFloat("sgl", g_cal.steer_gl);
        g_cal.steer_gr  = p.getFloat("sgr", g_cal.steer_gr);
        g_cal.steer_body_k = p.getFloat("sbk", g_cal.steer_body_k);
        g_cal.steer_mid = p.getFloat("sm0", g_cal.steer_mid);
        g_cal.gz_bias   = p.getFloat("gzb", g_cal.gz_bias);
        g_cal.imu_roll0 = p.getFloat("ir0", g_cal.imu_roll0);
        g_cal.imu_pitch0= p.getFloat("ip0", g_cal.imu_pitch0);
        g_cal.imu_zero_valid = p.getBool("izv", false);
        p.end();
    }
    // KHÔI PHỤC mốc 0 MPU đã calib → góc lái KHÔNG trôi theo vị trí ghi-đông lúc bật nguồn.
    if (g_cal.imu_zero_valid) hw::imu_set_zero(g_cal.imu_roll0, g_cal.imu_pitch0);
    g_gz_bias = g_cal.gz_bias;   // seed bias gz đã lưu → góc lái chuẩn ngay sau boot, khỏi chờ hội tụ
    g_steer_mid_live = g_cal.steer_mid;
    g_steer_mid_seed = true;
    LOG_I("estcal", "load: tof=%.1f pit=%.2f sgl=%.2f sgr=%.2f mid=%.2f sbk=%.2f imu0(%.2f,%.2f) valid=%d",
          g_cal.tof_off, g_cal.pitch_off, g_cal.steer_gl, g_cal.steer_gr, g_cal.steer_mid, g_cal.steer_body_k,
          g_cal.imu_roll0, g_cal.imu_pitch0, g_cal.imu_zero_valid ? 1 : 0);
}
void estcal_save() {
    Preferences p;
    if (p.begin("estcal", false)) {
        p.putFloat("tof", g_cal.tof_off);
        p.putFloat("pit", g_cal.pitch_off);
        p.putFloat("sgl", g_cal.steer_gl);
        p.putFloat("sgr", g_cal.steer_gr);
        p.putFloat("sbk", g_cal.steer_body_k);
        p.putFloat("sm0", g_cal.steer_mid);
        p.putFloat("gzb", g_cal.gz_bias);
        p.putFloat("ir0", g_cal.imu_roll0);
        p.putFloat("ip0", g_cal.imu_pitch0);
        p.putBool ("izv", g_cal.imu_zero_valid);
        p.end();
    }
}

inline float est_deadband(float v, float band) {
    if (fabsf(v) <= band) return 0.0f;
    return v > 0 ? v - band : v + band;
}
// alpha theo HẰNG-THỜI-GIAN (độc lập nhịp tick): 1 − exp(−dt/tau).
inline float est_alpha(float dt_s, float tau_ms) {
    const float tau_s = tau_ms * 0.001f;
    if (tau_s <= 1e-4f) return 1.0f;
    return 1.0f - expf(-dt_s / tau_s);
}
inline float est_limit(float v, float max_abs) {
    if (v >  max_abs) return  max_abs;
    if (v < -max_abs) return -max_abs;
    return v;
}
inline float est_approach(float cur, float target, float alpha, float max_delta) {
    const float step = est_limit((target - cur) * alpha, max_delta);
    return cur + step;
}
float steer_angle_threshold();
float steer_rate_threshold();
int8_t steer_debug_side(float gz_mapped, float steer_mapped,
                        int8_t* rate_side, int8_t* angle_side,
                        float* rate_th, float* angle_th);
float pitch_observed_from_mpu() {
    const float raw = hw::imu_pitch_raw() - g_cal.pitch_off;
    const float steer_mag =
        fmaxf(0.0f, fabsf(g_steer_deg) - app_config::kEstPitchSteerDeadbandDeg);
    const float gain = (g_steer_deg < 0.0f)
                     ? app_config::kEstPitchSteerNegGain
                     : app_config::kEstPitchSteerPosGain;
    float steer_err = gain * steer_mag;
    steer_err = est_limit(steer_err, app_config::kEstPitchSteerMaxCorrDeg);
    return raw - steer_err;
}
float median_float(float* xs, uint8_t n) {
    for (uint8_t a = 1; a < n; ++a) {
        const float x = xs[a];
        int b = (int)a - 1;
        while (b >= 0 && xs[b] > x) {
            xs[b + 1] = xs[b];
            --b;
        }
        xs[b + 1] = x;
    }
    return n ? xs[n / 2] : 0.0f;
}

bool sample_tof_zero_offset(float& out_mm) {
    using namespace app_config;
    // Lay nhieu mau da loc trong ~1.2s de zero co khi khong bi chot nham mot mau ToF gap ghenh.
    constexpr uint8_t kMaxSamples = 25;
    float diffs[kMaxSamples];
    uint8_t n = 0;
    const uint32_t t0 = millis();
    while (millis() - t0 < 1200 && n < kMaxSamples) {
        const tof::Reading l = tof::get(sys::Side::Left);
        const tof::Reading r = tof::get(sys::Side::Right);
        const bool ok = l.ok && r.ok
                     && (float)l.mm >= kEstTofMinMm && (float)l.mm <= kEstTofMaxMm
                     && (float)r.mm >= kEstTofMinMm && (float)r.mm <= kEstTofMaxMm;
        if (ok) diffs[n++] = (float)l.mm - (float)r.mm;
        delay(50);
    }
    if (n == 0) return false;
    out_mm = median_float(diffs, n);
    return true;
}

void estimate_reset() {
    g_est_seed = false;
    g_tof_seed = false;
    g_pitch_seed = false;
    g_est_last_ms = 0;
    g_gz_bias = 0.0f;
    g_steer_proxy = 0.0f;
    g_steer_deg = 0.0f;
    g_steer_seed = false;
    g_steer_mid_live = g_cal.steer_mid;
    g_steer_mid_seed = true;
    g_steering = false;
    g_steer_moving = false;
    g_steer_motion_until_ms = 0;
    g_steer_idle_t0 = 0;
    g_pitch_hold_until_ms = 0;
    g_lean_tof = 0.0f;
    g_body_pitch = 0.0f;
}

// Bắt ZERO tại tư thế nghỉ HIỆN TẠI: nghiêng thân + góc lái + pitch = 0. Lưu NVS + tự nạp boot.
void estcal_zero() {
    // 1) MỐC 0 MPU = tư thế HIỆN TẠI (roll/pitch_out → 0) + LƯU để khôi phục lúc boot.
    hw::imu_zero_here();
    hw::imu_get_zero(g_cal.imu_roll0, g_cal.imu_pitch0);
    g_cal.imu_zero_valid = true;
    // 2) Mốc 0 nghiêng thân theo ToF (sửa cả body_roll lẫn góc lái). Lấy median nhiều mẫu,
    // vì ToF có thể gập ghềnh vài mm dù xe đứng yên; cơ khí offset thì phải lưu ổn định.
    float tof_off = g_cal.tof_off;
    if (sample_tof_zero_offset(tof_off)) g_cal.tof_off = tof_off;  // → lean_tof = 0 tại đây
    else LOG_W("estcal", "ZERO: khong du mau ToF hop le, giu tof_off cu=%.1f", g_cal.tof_off);
    g_cal.pitch_off = hw::imu_pitch_raw();                        // ~0 sau imu_zero_here, khong doi EMA bat kip
    g_cal.steer_mid = 0.0f;                                       // sau ZERO, co lai hien tai la moc giua
    g_steer_mid_live = g_cal.steer_mid;
    g_steer_mid_seed = true;
    g_cal.gz_bias   = g_gz_bias;                                  // chốt bias gz (đã hội tụ lúc đứng yên) → lưu
    estcal_save();
    estimate_reset();                                            // seed lại để body_roll/lái hội tụ về 0
    LOG_I("estcal", "ZERO xong: tof_off=%.1f imu0(%.2f,%.2f) (than/lai/pitch -> 0, da luu boot-restore)",
          g_cal.tof_off, g_cal.imu_roll0, g_cal.imu_pitch0);
}

void estcal_steer_center() {
    const float raw_proxy = hw::imu_roll_raw() - g_lean_tof;
    g_cal.steer_mid = raw_proxy;
    g_steer_mid_live = raw_proxy;
    g_steer_mid_seed = true;
    g_steer_proxy = 0.0f;
    g_steer_deg = 0.0f;
    g_steer_seed = true;
    g_steering = false;
    g_steer_dir = 0;
    estcal_save();
    LOG_I("estcal", "STEER CENTER saved: raw_proxy=%.2f (gui ASM khi co lai dang o giua)", raw_proxy);
}
// Bắt mốc góc lái ở 1 đầu (xoay HẾT TRÁI). Lưu proxy tạm; gọi asr sau khi xoay hết phải.
void estcal_steer_left() {
    g_steer_capL = g_steer_proxy; g_steer_capL_ok = true;
    LOG_I("estcal", "MOC LAI #1 (xoay het): proxy=%.2f -> gio xoay het BEN KIA roi goi asr", g_steer_capL);
}
// Bắt mốc đầu kia (xoay HẾT PHẢI) → tính gain đối xứng ±45° theo DẤU proxy. Lưu NVS.
void estcal_steer_right() {
    const float a = g_steer_capL, b = g_steer_proxy;
    if (!g_steer_capL_ok || fabsf(a) < 1.0f || fabsf(b) < 1.0f) {
        LOG_W("estcal", "MOC LAI LOI: chua bat dau #1 (asl) hoac proxy qua nho (a=%.2f b=%.2f)", a, b);
        return;
    }
    const float pneg = (a < b) ? a : b;     // proxy âm nhất (1 chiều)
    const float ppos = (a < b) ? b : a;     // proxy dương nhất (chiều kia)
    g_cal.steer_gl = 45.0f / fabsf(pneg);   // nhánh proxy<0 → −45°
    g_cal.steer_gr = 45.0f / fabsf(ppos);   // nhánh proxy>0 → +45°
    estcal_save();
    LOG_I("estcal", "MOC LAI xong: pneg=%.2f gl=%.2f | ppos=%.2f gr=%.2f", pneg, g_cal.steer_gl, ppos, g_cal.steer_gr);
}

void estcal_set_body_gain(float k) {
    if (k < 0.50f) k = 0.50f;
    if (k > 1.80f) k = 1.80f;
    g_cal.steer_body_k = k;
    estcal_save();
    estimate_reset();
    LOG_I("estcal", "STEER body gain set/save: sbg=%.3f", g_cal.steer_body_k);
}

void estcal_set_steer_gain(bool neg_side, float k) {
    if (k < 1.0f) k = 1.0f;
    if (k > 8.0f) k = 8.0f;
    if (neg_side) g_cal.steer_gl = k;
    else          g_cal.steer_gr = k;
    estcal_save();
    LOG_I("estcal", "STEER gain set/save: sgl=%.3f sgr=%.3f", g_cal.steer_gl, g_cal.steer_gr);
}

void estimate_update(uint32_t now) {
    using namespace app_config;
    float dt = (g_est_last_ms == 0) ? 0.01f : (now - g_est_last_ms) * 0.001f;
    g_est_last_ms = now;
    if (dt <= 0.0f) dt = 0.001f;
    if (dt > 0.1f)  dt = 0.1f;                    // chống nhảy lớn (treo/khởi động)

    const float rollFast = hw::imu_roll_raw();    // roll MPU raw - dung rieng cho goc lai de khong tre
    const float rollRate = hw::imu_roll_rate();

    // gz (yaw-rate) trừ bias trôi chậm. Dùng để nhận biết đang bẻ lái và lọc ToF nhảy giả.
    const float gzRaw = hw::imu_yaw_rate();
    if (fabsf(gzRaw - g_gz_bias) < 35.0f && fabsf(rollRate) < 5.0f)
        g_gz_bias += 0.015f * (gzRaw - g_gz_bias);
    const float gz = gzRaw - g_gz_bias;

    // ToF mỗi bên hợp lệ? (ngoài vùng / !ok = che/lỗi)
    const tof::Reading l = tof::get(sys::Side::Left);
    const tof::Reading r = tof::get(sys::Side::Right);
    const bool lOk = l.ok && (float)l.mm >= kEstTofMinMm && (float)l.mm <= kEstTofMaxMm;
    const bool rOk = r.ok && (float)r.mm >= kEstTofMinMm && (float)r.mm <= kEstTofMaxMm;
    bool  haveLeanRaw = false;
    float leanToFRaw  = 0.0f;
    if (lOk && rOk) {
        leanToFRaw = (((float)l.mm - (float)r.mm) - g_cal.tof_off) / kEstTofSlopeMmPerDeg;
        if (fabsf(leanToFRaw) <= kEstLeanZeroSnapDeg &&
            fabsf(rollRate) < 2.0f && fabsf(gz) < 3.0f) {
            leanToFRaw = 0.0f;
        }
        haveLeanRaw = true;
    }

    // ToF nhiễu/che: raw ToF nhảy xa body trong khi MPU/yaw-rate gần như đứng yên -> bỏ mẫu đó.
    const bool tofSpurious = haveLeanRaw && g_tof_seed
                             && fabsf(leanToFRaw - g_body_roll) > kEstSpuriousDeg
                             && fabsf(rollRate) < 3.0f && fabsf(gz) < 3.0f;

    // Lọc ToF thành một "mốc nghiêng thân" chậm và bị giới hạn tốc độ. Đây là lớp chống nhấp nháy chính.
    const bool tofUsable = haveLeanRaw && !tofSpurious;
    if (tofUsable) {
        if (!g_tof_seed) {
            g_lean_tof = leanToFRaw;
            g_tof_seed = true;
        } else {
            g_lean_tof = est_approach(g_lean_tof, leanToFRaw,
                                      est_alpha(dt, kEstTofFilterTauMs),
                                      kEstTofFilterMaxDps * dt);
        }
        if (fabsf(g_lean_tof) <= kEstLeanZeroSnapDeg &&
            fabsf(leanToFRaw) <= kEstLeanZeroSnapDeg &&
            fabsf(rollRate) < 2.0f && fabsf(gz) < 3.0f) {
            g_lean_tof = 0.0f;
        }
    }

    if (!g_est_seed) {
        // KHÔNG seed từ roll MPU (nhiễm lái!) — nếu boot lúc ghi-đông đang xoay, roll MPU lớn sẽ làm
        // body_roll sai → góc lái về 0 sai. Có ToF → dùng lean_tof; chưa có ToF → 0 (giả định thân thẳng).
        g_body_roll = g_tof_seed ? g_lean_tof : 0.0f;
        g_est_seed = true;
    }

    // ============================ GÓC LÁI v2 (VIẾT LẠI TỪ ĐẦU) ============================
    //  Complementary filter: gz (yaw-rate) MIỄN NHIỄM nghiêng thân → bám tay lái NHANH; mốc TUYỆT ĐỐI
    //  (roll_MPU_raw − nghiêng_thân ToF) chống trôi + cho góc lái ĐÚNG NGAY lúc boot. Bỏ toàn bộ gating cũ.
    const float steerRate = gz * kSteerGzGain;          // °/s lái (gz đã trừ bias; lăn thân→gx nên gz sạch lái)

    // Mốc TUYỆT ĐỐI hình học (chỉ khi ToF dùng được). g_steer_proxy lộ ra để asl/asr bắt khi calib.
    bool  haveSteerAbs = false;
    float steerAbs     = g_steer_deg;
    float steerRawProxy = 0.0f;
    float steerCenteredProxy = 0.0f;
    if (!g_steer_mid_seed) {
        g_steer_mid_live = g_cal.steer_mid;
        g_steer_mid_seed = true;
    }
    if (tofUsable) {
        steerRawProxy = rollFast - g_lean_tof;
        steerCenteredProxy = steerRawProxy - g_steer_mid_live;
        g_steer_proxy = est_deadband(steerCenteredProxy, kSteerProxyDeadbandDeg);
        const float gain = g_steer_proxy < 0.0f ? g_cal.steer_gl : g_cal.steer_gr;
        steerAbs = est_limit(g_steer_proxy * gain, 45.0f);
        haveSteerAbs = true;
    }

    // SEED lúc BOOT từ mốc tuyệt đối (ghi-đông xoay sẵn lúc bật nguồn → góc lái ĐÚNG ngay, không khởi từ 0).
    if (!g_steer_seed) {
        g_steer_deg  = haveSteerAbs ? steerAbs : 0.0f;
        g_steer_seed = true;
    }

    // (a) NHANH: tích phân gz → phản ứng tức thì khi bẻ lái (kể cả lúc thân đang nghiêng).
    g_steer_deg += steerRate * dt;

    // (b) CHỐNG TRÔI: kéo về mốc tuyệt đối. Đứng yên kéo nhanh (bám chắc); chạy kéo chậm (ToF lo cua dài).
    const float steerSpeedKmh = hw::speed_kmh();
    const bool  steerStill    = steerSpeedKmh < kSteerStillSpeedKmh;
    if (haveSteerAbs) {
        const float tau = steerStill ? kSteerAnchorTauStillMs : kSteerAnchorTauMoveMs;
        g_steer_deg = est_approach(g_steer_deg, steerAbs,
                                   est_alpha(dt, tau), kSteerAnchorMaxDps * dt);
        // (c) SNAP 0: đứng yên + ghi-đông giữa (mốc nhỏ) + gz≈0 → triệt nhiễu nền quanh tâm lái.
        if (steerStill && fabsf(steerAbs) < kSteerZeroSnapDeg && fabsf(gz) < kSteerZeroSnapRateDps) {
            g_steer_deg += (0.0f - g_steer_deg) * est_alpha(dt, kSteerZeroSnapTauMs);
        }
        const bool can_trim_center =
            steerStill && !g_turn_active && !g_steer_moving &&
            fabsf(gz) < 1.5f && fabsf(rollRate) < 1.5f &&
            fabsf(g_steer_deg) < 1.0f && fabsf(steerCenteredProxy) < 0.45f;
        if (can_trim_center) {
            g_steer_mid_live += (steerRawProxy - g_steer_mid_live) *
                                est_alpha(dt, kSteerCenterTrackTauMs);
        }
    }
    g_steer_deg = est_limit(g_steer_deg, 45.0f);

    // IDLE RE-ZERO: đứng yên + gz lặng 4s + không đang nhả-quẹo → kéo góc lái về 0 (chống kẹt
    // hiển thị/false-trigger khi mốc tuyệt đối trôi vì ToF/MPU chập chờn).
    if (steerStill && fabsf(gz) < kSteerIdleGzDps && fabsf(rollRate) < 2.0f && !g_turn_active) {
        if (g_steer_idle_t0 == 0) g_steer_idle_t0 = now;
        else if (now - g_steer_idle_t0 >= kSteerIdleRezeroMs)
            g_steer_deg += (0.0f - g_steer_deg) * est_alpha(dt, kSteerIdleTauMs);
    } else {
        g_steer_idle_t0 = 0;
    }

    // Cờ phụ: moving (để GATE complementary-filter body_roll: !steer mới tích phân gyro), steering, dir.
    if (fabsf(gz) > kSteerMovingGzDps) g_steer_motion_until_ms = now + kSteerMovingHoldMs;
    g_steer_moving = (g_steer_motion_until_ms != 0) && ((int32_t)(g_steer_motion_until_ms - now) > 0);
    {
        const float steer_map = g_steer_deg * kTurnSteerSign;
        const float gz_map = gz * kTurnSteerSign;
        int8_t rs = -1, as = -1;
        const int8_t side = steer_debug_side(gz_map, steer_map, &rs, &as, nullptr, nullptr);
        g_steering = side >= 0;
        g_steer_dir = (side == 0) ? -1 : (side == 1 ? 1 : 0);
    }

    // OLED/debug đọc cùng bộ phân loại steer_debug_side(), không còn tầng hint riêng.

    const float pitchObs = pitch_observed_from_mpu();
    const bool pitchMayBeFakeNow =
        g_steer_moving || fabsf(gz) > 2.0f || fabsf(g_steer_deg) > kEstPitchSteerHoldDeg;
    if (pitchMayBeFakeNow) {
        g_pitch_hold_until_ms = now + kEstPitchReleaseMs;
    }
    const bool pitchContaminatedBySteer =
        (g_pitch_hold_until_ms != 0) && ((int32_t)(g_pitch_hold_until_ms - now) > 0);
    if (!g_pitch_seed) {
        if (!pitchContaminatedBySteer) {
            g_body_pitch = pitchObs;
            g_pitch_seed = true;
        }
    } else {
        if (!pitchContaminatedBySteer) {
            g_body_pitch += est_alpha(dt, kEstPitchUpdateTauMs) * (pitchObs - g_body_pitch);
            if (fabsf(g_body_pitch) < 0.15f) g_body_pitch = 0.0f;
        }
    }

    // FUSION nghiêng thân = COMPLEMENTARY FILTER (cho AUTO phản ứng NHANH + vẽ):
    //  - phần NHANH: LUÔN tích phân gyro roll-rate khi KHÔNG bẻ lái → body_roll bám nghiêng TỨC THÌ
    //    (trước đây chỉ tích phân khi ToF hỏng → body_roll trễ kép theo ToF chậm → "ngã rồi mới phản ứng").
    //  - phần CHẬM: ToF đã lọc kéo body_roll về (khử TRÔI gyro) — deadband 0.08° + rate-limit.
    //  Khi bẻ lái (gz lớn) thì BỎ gyro (MPU ở cổ lái bị nhiễm), chỉ dựa ToF.
    if (!g_steer_moving) {
        g_body_roll += rollRate * dt;
    }
    if (g_tof_seed && tofUsable) {
        float err = g_lean_tof - g_body_roll;
        if (fabsf(err) > kEstBodyRollDeadbandDeg) {
            err = err > 0 ? err - kEstBodyRollDeadbandDeg : err + kEstBodyRollDeadbandDeg;
            const float corr = est_limit(est_alpha(dt, kEstBodyRollTauMs) * err,
                                         kEstBodyRollMaxDps * dt);
            g_body_roll += corr;
        }
    } else if (!g_steer_moving) {
        // ToF KHÔNG dùng được (vd VL53L0X TRÁI hay chết) → KHÔNG có mốc tuyệt đối → tích phân gyro
        // TRÔI TỰ DO (đã thấy thật: body=-27° khi xe thẳng roll≈0 → cân bằng sẽ "cứu" nghiêng GIẢ →
        // lao xilanh làm ĐỔ xe). Khử trôi: kéo body_roll bám về roll MPU (mốc TRỌNG LỰC, không trôi;
        // khi KHÔNG bẻ lái thì cổ lái & thân lăn cùng nhau nên roll MPU = nghiêng thân thật).
        g_body_roll += est_alpha(dt, kEstBodyRollNoTofTauMs) * (hw::imu_roll() - g_body_roll);
    }
    if (g_body_roll >  45.0f) g_body_roll =  45.0f;
    if (g_body_roll < -45.0f) g_body_roll = -45.0f;
}

// Mọi lần chụp lại mốc chống đều đi qua đây: KẸP quanh mốc chạm đất GỐC base0 để base không
// trôi theo các đợt cứu nghiêng (nguồn bão hòa 100mm cũ).
float bal_anchor_clamp(uint8_t i, float pos) {
    const float lo = fmaxf(kBalMinPos, g_bal_base0[i] - kBaseDriftDownMm);
    const float hi = fminf(app_config::kCylStrokeMm, g_bal_base0[i] + kBaseDriftUpMm);
    if (pos < lo) return lo;
    if (pos > hi) return hi;
    return pos;
}

float balance_opp_retract_floor(uint8_t i, float spd_kmh) {
    float floor_mm = kBalanceSupportMinMm + kBalanceCeilMarginMm;
    if (spd_kmh < kBalanceOppRetractLowKmh) {
        // FIX 2026-06-15: đứng yên cân bằng → chân cao KHÔNG rút xuống vùng chốt (kAutoUnlockMm) →
        //  giữ thế chống + khỏi kích solenoid. (Cua thì dùng hàm khác, không qua đây nên vẫn tự do.)
        floor_mm = fmaxf(floor_mm, app_config::kAutoUnlockMm[i] + kBalanceSolMarginMm);
        if (g_bal_base0[i] > kBalanceOppRetractLowMaxMm)
            floor_mm = fmaxf(floor_mm, g_bal_base0[i] - kBalanceOppRetractLowMaxMm);
    }
    return floor_mm;
}

int8_t low_side_from_roll(float roll, float threshold_deg) {
    const float hs = roll * kBalanceSign;
    if (hs >  threshold_deg) return 1;  // left high -> right is low/support side
    if (hs < -threshold_deg) return 0;  // right high -> left is low/support side
    return -1;
}

// BƯỚC 4 (viết lại 2026-06-11): bodyRoll (fusion ToF+gyro, MIỄN NHIỄM lái) là NGUỒN CHÍNH cho cân
//  bằng. MPU gắn CỔ LÁI nên roll bị nhiễm góc lái (vd lái lệch 1.7° → imu lệch 1.8° dù THÂN phẳng).
//  Fallback MPU cũ kích ở 1° → xe không bao giờ đứng yên (hold), cổng nhả-quẹo không mở. body_roll
//  đã tự lo trường hợp ToF chết (bám MPU qua kEstBodyRollNoTofTauMs) nên KHÔNG cần fallback ở góc nhỏ.
//  CHỈ cứu bằng MPU khi LỆCH RẤT LỚN + body gần phẳng (dấu hiệu body estimator sai/ToF che 1 bên →
//  xe đổ thật mà body chưa thấy).
float balance_control_roll() {
    const float body = g_body_roll;
    const float imu  = hw::imu_roll();
    const float yaw_rate = hw::imu_yaw_rate() - g_gz_bias;

    // ONE roll selector for balance:
    // - primary = bodyRoll (ToF+gyro estimator, immune to steering because MPU is on the front end)
    // - rescue = MPU only when NOT steering/turn-release and MPU sees a much larger real lean.
    // This avoids the old double-fallback path: auto_balance_roll() then balance_control_roll().
    const bool quiet_no_turn =
        !g_turn_active && !g_steer_moving && !g_steering &&
        fabsf(g_steer_deg) < 3.0f && fabsf(yaw_rate) < 12.0f;
    if (quiet_no_turn &&
        fabsf(imu) >= kBalanceMpuRescueDeg &&
        fabsf(imu) >= fabsf(body) + kBalanceMpuRescueGapDeg) {
        return imu;
    }
    return body;
}

float auto_balance_roll() {
    return balance_control_roll();
}

void auto_reset() {
    g_auto_phase = AutoPhase::Lower;
    g_grounded[0] = g_grounded[1] = false;
    g_pos_ref[0] = g_pos_ref[1] = 0;
    g_pos_ref_t[0] = g_pos_ref_t[1] = 0;
    g_move_armed[0] = g_move_armed[1] = false;
    g_move_armed_t[0] = g_move_armed_t[1] = 0;
    g_cur_t0[0] = g_cur_t0[1] = 0;
    g_i_base_ok[0] = g_i_base_ok[1] = false;
    g_i_base[0] = g_i_base[1] = 0.0f;
    g_grounded_by_cur[0] = g_grounded_by_cur[1] = false;
    g_tilt_t0 = 0;
    g_tof_base_ok[0] = g_tof_base_ok[1] = false;
    g_tof_lift_t0[0] = g_tof_lift_t0[1] = 0;
    g_tof_class[0] = g_tof_class[1] = TofClass::Unknown;
    g_terrain_logged = false;
    g_bal_base_ok = false;
    g_bal_base[0] = g_bal_base[1] = 0.0f;
    g_bal_base0[0] = g_bal_base0[1] = 0.0f;
    g_bal_target[0] = g_bal_target[1] = 0.0f;
    g_bal_hold = false; g_bal_quiet_t0 = 0;
    g_bal_hold_t0 = 0; g_bal_recenter = false;
    g_turn_side = -1;
    g_turn_active = false;
    g_turn_intent_t0 = 0;
    g_turn_seed = false;
    g_turn_target = 0.0f;
    g_turn_start_pos = 0.0f;
    g_turn_yaw_int = 0.0f;
    g_turn_pre_side = -1;
    g_turn_start_ms = 0;
    g_turn_last_ms = 0;
    g_turn_cooldown_until = 0;
    g_turn_settled_t0 = 0;
    g_turn_gate_reason = 2;
    g_turn_gate_dbg_ms = 0;
    // BƯỚC 7: làm lại chu trình → StowFollow phải seed lại target từ pos thật khi vào lần sau.
    // KHÔNG reset g_spd_f/g_sf_level (bộ lọc tốc độ + nấc sống xuyên suốt, tự tính lại mỗi tick).
    g_follow_seed = false;
    g_follow_last_ms = 0;
}

// Quay về CHỐNG sau NHẢ-QUẸO: chỉ hạ LẠI chân vừa nhấc (chân kia VẪN đang chống) — không làm
// lại cả chu trình LOWER từ đầu (đỡ ~1s trễ + không đụng chân đang đỡ xe). Chạm lại xong cả 2
// → Balance chụp mốc stance mới như thường.
void deploy_replant(uint8_t i, uint32_t now) {
    (void)now;
    g_auto_phase = AutoPhase::Lower;
    g_grounded[i] = false;
    g_grounded_by_cur[i] = false;
    g_move_armed[i] = false;
    g_move_armed_t[i] = 0;
    g_pos_ref[i] = 0.0f; g_pos_ref_t[i] = 0;
    g_cur_t0[i] = 0;
    g_i_base_ok[i] = false; g_i_base[i] = 0.0f;
    g_tof_lift_t0[i] = 0;
    g_tof_base_ok[i] = false;          // khung có thể đã dịch lúc nhấc → mốc ToF cũ hết tin được
    g_grounded[1 - i] = true;          // chân kia giữ nguyên đang chống
    g_tilt_t0 = 0;
    g_bal_base_ok = false;             // chạm lại xong chụp mốc stance mới
    g_bal_hold = false; g_bal_quiet_t0 = 0; g_bal_hold_t0 = 0; g_bal_recenter = false;
    g_turn_seed = false;
    g_turn_start_pos = 0.0f;
    g_turn_pre_side = -1;
    g_turn_yaw_int = 0.0f;
    g_turn_start_ms = 0;
    g_turn_last_ms = 0;
    g_turn_side = -1;
    g_turn_settled_t0 = 0;
    g_turn_gate_reason = 2;
    g_turn_gate_dbg_ms = 0;
}

// Phân loại địa hình 1 bên từ ToF: Void (hụt/không thấy đất), Blocked (vật cản ngay dưới),
// Valid (đất trong tầm hợp lệ), Unknown (cảm biến stale/chưa có mẫu).
TofClass tof_classify(sys::Side s) {
    const tof::Reading r = tof::get(s);
    // ToF CHẾT/MẤT TÍN HIỆU (!r.ok) ≠ "hụt": KHÔNG được chặn hạ chân (VL53L0X trái hay mất tín hiệu).
    // Trả Unknown → hạ chân BÌNH THƯỜNG + bắt chạm bằng DÒNG/VỊ TRÍ (đáng tin). Chỉ chặn khi ToF SỐNG.
    if (!r.ok)                  return TofClass::Unknown;
    if (r.mm > kTofGroundMaxMm) return TofClass::Void;     // ToF sống nhưng đo XA = hụt/mép thật
    if (r.mm < kTofGroundMinMm) return TofClass::Blocked;  // ToF sống nhưng đo GẦN = vật cản thật
    return TofClass::Valid;
}
const char* tof_class_str(TofClass c) {
    switch (c) { case TofClass::Valid: return "OK"; case TofClass::Void: return "HUT";
                 case TofClass::Blocked: return "CHEKHUAT"; default: return "?"; }
}

// HẠ + CÂN BẰNG (con của AUTO). Trả pwm hệ-thống mỗi bên (+ = duỗi/hạ, - = rút/nâng).
void run_deploy(int16_t& pwmL, int16_t& pwmR, uint32_t now) {
    pwmL = pwmR = 0;
    // Goc dieu khien AUTO: bodyRoll/ToF la chinh, nhung khi khong xoay lai va MPU bao
    // nghieng lon hon nhieu thi dung MPU de cuu do (ToF co the doc thieu mot chieu).
    const float roll = balance_control_roll();

    if (g_auto_phase == AutoPhase::Lower) {
        // CHỤP MỐC ToF + phân loại địa hình (1 lần, khi xe ĐỨNG YÊN để mốc sạch).
        if (!g_terrain_logged && hw::imu_settled()) {
            for (uint8_t i = 0; i < sys::kSideCount; ++i) {
                const sys::Side s = (sys::Side)i;
                g_tof_class[i] = tof_classify(s);
                const tof::Reading r = tof::get(s);
                if (g_tof_class[i] == TofClass::Valid) { g_tof_base[i] = (float)r.mm; g_tof_base_ok[i] = true; }
            }
            const float gL = (float)tof::get(sys::Side::Left).mm;
            const float gR = (float)tof::get(sys::Side::Right).mm;
            const float diff = gL - gR;
            const char* slope = (fabsf(diff) < kSlopeFlatMm) ? "PHANG"
                              : (diff > 0 ? "DOC-TRAI-THAP" : "DOC-PHAI-THAP");
            LOG_I("AUTO", "TERRAIN gapL=%.0f(%s) gapR=%.0f(%s) diff=%.0f -> %s",
                  gL, tof_class_str(g_tof_class[0]), gR, tof_class_str(g_tof_class[1]), diff, slope);
            g_terrain_logged = true;
        }

        // Đánh giá NGHIÊNG (1 lần/tick): xe nghiêng quá ngưỡng đủ lâu → sẽ dừng bên đang bị nâng cao.
        const bool tilted = fabsf(roll) > kLevelStopDeg;
        if (tilted) { if (g_tilt_t0 == 0) g_tilt_t0 = now; }
        else        { g_tilt_t0 = 0; }
        const bool tilt_confirmed = (g_tilt_t0 != 0) && (now - g_tilt_t0 >= kLevelMs);

        // CỔNG AN TOÀN: lúc chưa có chân nào chạm, nếu xe QUÁ DỐC DỌC (pitch) hoặc QUÁ NGHIÊNG
        // (body_roll) thì KHÔNG hạ chân (chống lật) — chỉ chờ, KHÔNG kẹt cứng (xi lanh đứng yên,
        // tự hạ lại khi về mức an toàn). Đã có 1 chân chạm thì cho hoàn tất.
        if (!g_grounded[0] && !g_grounded[1]) {
            const auto& cc = cfg::get();
            const float pitch = pitch_deg();
            if (fabsf(pitch) > cc.pitch_max_deg || fabsf(roll) > cc.roll_max_deg) {
                g_slope_block = true;
                if (now - g_slope_dbg_ms >= 800) {
                    g_slope_dbg_ms = now;
                    LOG_W("AUTO", "QUA DOC/NGHIENG (pitch=%.1f roll=%.1f, max %.0f/%.0f) -> CHO, khong ha chan",
                          pitch, roll, cc.pitch_max_deg, cc.roll_max_deg);
                }
                return;   // pwm 0 — đứng yên chờ
            }
            g_slope_block = false;
        }

        int16_t* out[2] = { &pwmL, &pwmR };
        const int8_t assist_side = low_side_from_roll(roll, kDeployAssistDeg);
        for (uint8_t i = 0; i < sys::kSideCount; ++i) {
            const sys::Side s = (sys::Side)i;
            if (g_grounded[i]) {
                // One-foot support phase: hold the first foot and let the other side catch up.
                // Assist bên thấp TỈ LỆ theo độ nghiêng + tốc độ đổ (nghiêng lớn / đổ nhanh → đẩy mạnh hơn),
                // nhưng KẸP < catchup(255) để chân kia vẫn THẮNG cuộc đua chạm đất (tránh lật-1-chân). Lực
                // cân bằng FULL thật sự nằm ở pha Balance (sau khi đã có thế 2 chân).
                const float pos = hw::pos_mm(s);
                const bool other_grounded = g_grounded[1 - i];
                if (!other_grounded && tilt_confirmed &&
                    (int8_t)i == assist_side && pos < app_config::kCylStrokeMm - 0.5f) {
                    const float lean_excess = fabsf(roll) - kDeployAssistDeg;
                    const float rr = hw::imu_roll_rate();
                    const float falling = (roll * rr > 0.0f) ? fabsf(rr) : 0.0f;  // đang ĐỔ THÊM về bên thấp
                    float mag = (float)kDeployAssistPwm
                              + kDeployAssistKp * fmaxf(0.0f, lean_excess)
                              + kDeployAssistKd * falling;
                    if (mag > (float)kDeployAssistMaxPwm) mag = (float)kDeployAssistMaxPwm;
                    *out[i] = (int16_t)mag;
                }
                continue;
            }
            const float pos = hw::pos_mm(s);
            const float ia  = fabsf(hw::current_a(s));

            // (V) CHẶN HỤT: ToF báo không có đất bên này (void/edge) → KHÔNG hạ chân vào khoảng không.
            if (g_tof_class[i] == TofClass::Void) {
                g_grounded[i] = true;
                LOG_W("AUTO", "side=%c HUT/khong thay dat (ToF) -> KHONG ha chan", i ? 'R' : 'L');
                continue;
            }
            // (B) VẬT CẢN ngay dưới chân (ToF quá gần) → DỪNG SỚM, không đâm xuống vật cản.
            if (g_tof_class[i] == TofClass::Blocked) {
                g_grounded[i] = true;
                LOG_W("AUTO", "side=%c VAT CAN ngay duoi (ToF<%umm) -> dung som", i ? 'R' : 'L', kTofGroundMinMm);
                continue;
            }

            if (pos >= app_config::kCylStrokeMm - 0.5f) {                 // duỗi hết hành trình
                g_grounded[i] = true;
                LOG_I("AUTO", "side=%c HET HANH TRINH @%.0fmm -> dung", i ? 'R' : 'L', pos);
                continue;
            }

            // (T) CHẠM theo ToF "KHUNG NÂNG": chân chạm đất → đẩy khung lên → gap bên đó TĂNG so mốc.
            //     Độc lập dòng VÀ vị trí (POT trái chết đáy vẫn bắt được). Cần mốc hợp lệ + giữ kTofLiftMs.
            if (g_tof_base_ok[i]) {
                const tof::Reading r = tof::get(s);
                if (r.ok && (float)r.mm >= g_tof_base[i] + kTofLiftMm) {
                    if (g_tof_lift_t0[i] == 0) g_tof_lift_t0[i] = now;
                    else if (now - g_tof_lift_t0[i] >= kTofLiftMs) {
                        g_grounded[i] = true;
                        LOG_I("AUTO", "side=%c CHAM (ToF nang khung %.0f->%d mm) @%.0fmm -> DUNG",
                              i ? 'R' : 'L', g_tof_base[i], r.mm, pos);
                        continue;
                    }
                } else {
                    g_tof_lift_t0[i] = 0;
                }
            }

            // One-foot support catch-up: do not freeze the high side here.
            // The first grounded foot holds/assists; the other foot keeps extending until it can support.

            // (1) PHÁT HIỆN KẸT theo VỊ TRÍ: chân đang hạ mà không tiến thêm = bị cản/chạm.
            if (!g_move_armed[i]) {                                        // chờ qua startup
                if (pos >= kMoveArmMm) {
                    g_move_armed[i] = true;
                    g_move_armed_t[i] = now;
                    g_pos_ref[i] = pos;
                    g_pos_ref_t[i] = now;
                }
            } else if (pos >= g_pos_ref[i] + kAdvanceEps) {               // còn tiến → cập nhật mốc
                g_pos_ref[i] = pos; g_pos_ref_t[i] = now;
            } else if (now - g_pos_ref_t[i] >= kStuckMs) {               // đứng yên quá lâu = NGHI chạm/cản
                // Kẹt-vị-trí KHÔNG đủ kết luận chạm khi xe nghiêng (side-load làm khựng dù còn trên-không).
                // Chốt chạm khi ToF thấy KHUNG ĐƯỢC NÂNG (dấu hiệu chạm-đất thật, miễn nhiễm góc nghiêng).
                bool confirm = false; const char* via = "";
                if (g_tof_base_ok[i]) {
                    const tof::Reading rc = tof::get(s);
                    if (rc.ok && (float)rc.mm >= g_tof_base[i] + kStuckConfirmTofMm) { confirm = true; via = "ToF-nang"; }
                    // ToF có mốc nhưng KHÔNG nâng khung → nghi side-load → KHÔNG chốt (để current-delta/hard-stall lo).
                } else {
                    // Không có mốc ToF bên này → không phân biệt được; giữ hành vi cũ nhưng cần dòng nhích tối thiểu.
                    if (!g_i_base_ok[i] || ia >= g_i_base[i] + kStuckConfirmAmp) { confirm = true; via = "ket(noToF)"; }
                }
                if (confirm) {
                    g_grounded[i] = true;
                    LOG_I("AUTO", "side=%c CHAM/KET @%.0fmm i=%.2fA (%s) -> DUNG NGAY", i ? 'R' : 'L', pos, ia, via);
                    continue;
                }
                g_pos_ref[i] = pos; g_pos_ref_t[i] = now;       // nới mốc, chờ thêm bằng chứng chạm thật
                if (now - g_stuck_warn_ms[i] >= 700) {
                    g_stuck_warn_ms[i] = now;
                    LOG_W("AUTO", "side=%c KET @%.0fmm KHONG nang khung (i=%.2f) -> nghi side-load, CHUA chot", i ? 'R' : 'L', pos, ia);
                }
            }

            // (1b) CHẠM theo DÒNG VƯỢT NỀN (thích ứng) — bắt SỚM cả 2 bên (số liệu thật: trái/phải đều
            //      vọt ~+0.25A khi chạm). Nền tự học khi chạy trơn (chỉ học khi CHƯA vọt → không đuổi
            //      theo lúc chạm); nền cũng tự bám theo đà tăng tự nhiên khi duỗi sâu. Chỉ xét sau startup.
            const bool current_contact_armed =
                g_move_armed[i] && g_move_armed_t[i] != 0 && (now - g_move_armed_t[i] >= kContactArmMs);
            if (current_contact_armed) {
                if (!g_i_base_ok[i]) { g_i_base[i] = ia; g_i_base_ok[i] = true; }
                else if (ia < g_i_base[i] + kContactDeltaAmp * 0.5f)
                    g_i_base[i] += kIBaseAlpha * (ia - g_i_base[i]);   // học nền (chậm)
                if (ia >= g_i_base[i] + kContactDeltaAmp) {
                    if (g_cur_t0[i] == 0) g_cur_t0[i] = now;
                    else if (now - g_cur_t0[i] >= kCurMs) {
                        g_grounded[i] = true; g_grounded_by_cur[i] = true;
                        LOG_I("AUTO", "side=%c CHAM (dong %.2fA vuot nen %.2f +%.2f) @%.0fmm -> DUNG NGAY",
                              i ? 'R' : 'L', ia, g_i_base[i], kContactDeltaAmp, pos);
                        continue;
                    }
                } else {
                    g_cur_t0[i] = 0;
                }
            } else {
                g_cur_t0[i] = 0;
            }

            // (2) backstop dòng vọt cao đột biến (khi có tải nặng chạm cứng).
            if (ia >= kHardStallAmp) {
                g_grounded[i] = true;
                LOG_I("AUTO", "side=%c CHAM (dong %.2fA cao) @%.0fmm -> DUNG NGAY", i ? 'R' : 'L', ia, pos);
                continue;
            }

            const bool other_grounded_now = g_grounded[1 - i];
            *out[i] = other_grounded_now ? kDeployCatchupPwm : kAutoLowerPwm;
        }
        if (g_grounded[0] && g_grounded[1]) {
            for (uint8_t i = 0; i < sys::kSideCount; ++i) {
                float b = hw::pos_mm((sys::Side)i);
                // Chạm bằng DÒNG = đã ép vào đất → LÙI lại 1 tí cho "vừa chạm" (đỡ over-press).
                if (g_grounded_by_cur[i]) b = fmaxf(0.0f, b - kContactBackoffMm);
                if (b > kBalanceBaseMaxMm) b = kBalanceBaseMaxMm;   // FIX: chừa headroom, base không bao giờ ~100
                g_bal_base[i] = b; g_bal_base0[i] = b; g_bal_target[i] = b;
            }
            g_bal_base_ok = true;
            g_auto_phase = AutoPhase::Balance;
            LOG_I("AUTO", "2 ben da CHAM DAT -> sang CAN BANG (roll=%.1f baseL=%.1f baseR=%.1f curL=%d curR=%d)",
                  roll, g_bal_base[0], g_bal_base[1], g_grounded_by_cur[0] ? 1 : 0, g_grounded_by_cur[1] ? 1 : 0);
        }
    } else {                                                             // Balance: giữ stance 2 chân + kéo roll → 0
        if (!g_bal_base_ok) {
            g_bal_base[0] = hw::pos_mm(sys::Side::Left);
            g_bal_base[1] = hw::pos_mm(sys::Side::Right);
            g_bal_base0[0] = g_bal_base[0];
            g_bal_base0[1] = g_bal_base[1];
            g_bal_base_ok = true;
        }

        // ===== CÂN BẰNG (VIẾT LẠI 2026-06-10): PHẢN XẠ NHANH + THẾ CHÂN GỌN, CHỐNG BÃO HÒA =====
        //  Lỗi cũ gây "ngã rồi mới phản ứng": (a) hold chỉ nhả khi |roll| >= 1.8°; (b) slew target
        //  0.2mm/tick (20mm/s) CHẬM hơn cả xilanh; (c) hard-push đẩy tới FULL-STROKE rồi quiet-
        //  recapture base=pos → base trôi lên 100mm → thế chân lệch hẳn (100/38) → đổi chiều
        //  nghiêng là chống không kịp. Sửa: nhả hold theo CẢ tốc độ nghiêng (đang đổ là cân ngay
        //  từ ~0.5°); hard-push sớm (2° hoặc 1.2° khi đổ nhanh) nhưng CHỈ TỚI TRẦN stance
        //  (base0 + kBalanceMaxExtendMm); mọi recapture base đều KẸP quanh mốc chạm GỐC base0;
        //  trong hold RE-CENTER chân dạt xa về mốc → 2 chân luôn sẵn thế đỡ cả 2 chiều.
        //  (Cân bằng LUÔN chạy — không gate theo steerMove; body_roll đã miễn nhiễm lái.)
        {
            const float abs_roll = fabsf(roll);
            const float err_s    = roll * kBalanceSign;
            const float rate_s   = hw::imu_roll_rate() * kBalanceSign;
            // "Đang đổ thêm": tốc độ nghiêng CÙNG hướng với phía đang lệch (vd lệch phải + còn đổ phải).
            const bool falling_outward =
                (err_s >  0.05f && rate_s >  kRollResumeRateDps) ||
                (err_s < -0.05f && rate_s < -kRollResumeRateDps);
            const bool quiet_now = (abs_roll <= kRollDeadDeg) && (fabsf(rate_s) <= kBalanceSettleRateDps);
            // Cần cân lại: lệch quá ngưỡng resume, HOẶC lệch còn nhỏ nhưng đang ĐỔ nhanh (bắt sớm).
            const bool need_balance = (abs_roll >= kRollResumeDeg) ||
                                      (abs_roll >= kRollDeadDeg && falling_outward);

            if (g_bal_hold) {
                if (need_balance) {
                    g_bal_hold = false;
                    g_bal_quiet_t0 = 0;
                    g_bal_recenter = false;
                    // Mốc mới = vị trí hiện tại nhưng KẸP quanh mốc chạm GỐC (chống trôi).
                    g_bal_base[0] = bal_anchor_clamp(0, hw::pos_mm(sys::Side::Left));
                    g_bal_base[1] = bal_anchor_clamp(1, hw::pos_mm(sys::Side::Right));
                }
            } else if (quiet_now) {
                if (g_bal_quiet_t0 == 0) g_bal_quiet_t0 = now;
                if (now - g_bal_quiet_t0 >= kBalanceHoldEnterMs) {
                    g_bal_hold = true;
                    g_bal_hold_t0 = now;
                }
            } else {
                g_bal_quiet_t0 = 0;
            }

            if (g_bal_hold) {
                // Da can: giu nguyen vi tri co khi hien tai. Khong recenter, khong chup lai moc,
                // khong keo chan ben cao; neu khong se mat the chong khi xe do nguoc lai.
                pwmL = 0;
                pwmR = 0;
                g_bal_recenter = false;
                g_bal_target[0] = hw::pos_mm(sys::Side::Left);
                g_bal_target[1] = hw::pos_mm(sys::Side::Right);
            } else if (quiet_now) {
                // Đã vào vùng cân bằng nhưng chưa đủ thời gian xác nhận HOLD: đứng yên,
                // tránh min-PWM làm xi lanh nhấp một nhịp rồi lại HOLD.
                pwmL = 0;
                pwmR = 0;
            } else {
            // ===== SERVO VẬN TỐC TRỰC TIẾP roll→0 (VIẾT LẠI 2026-06-11) =====
            // Lỗi cũ (target = mốc + delta): "mốc" g_bal_base trôi → có lúc target THẤP HƠN vị trí
            // chân bên THẤP → balance_pos_pwm RÚT nhầm (đẩy SAI hướng) → xe KẸT nhấp nhả ở ~4° không
            // về 0 (đúng hiện tượng chủ dự án thấy). Giờ bỏ hẳn mốc: lệch bên nào → ĐẨY (duỗi) chân
            // bên ĐÓ với PWM ∝ |lệch| cho tới khi roll=0 — bản thân CƠ CẤU là khâu tích phân nên
            // KHÔNG có sai số tĩnh, không cần I số. Chân thấp chạm TRẦN stance → RÚT chân cao để hạ
            // tiếp (đảm bảo về được 0 cả khi nền lệch). Chân cao tự giữ (xilanh tự khóa ở pwm 0).
            const auto& cc = cfg::get();
            const float err  = err_s;                 // >0 phải thấp, <0 trái thấp; muốn → 0
            const float rate = rate_s;                // khâu D (gyro đã lọc): phanh trước khi vọt lố
            const bool hard_push = (fabsf(err) >= kBalanceHardPushDeg) ||
                                   (fabsf(err) >= kBalanceHardPushEarlyDeg && falling_outward);
            const bool rescue = (fabsf(err) >= kBalanceRescueDeg) || hard_push;
            const int16_t cap = rescue ? kBalanceHardPushPwm : kBalancePosCap;

            const float outward_rate = (err >= 0.0f) ? rate : -rate; // + = dang do them, - = dang quay ve 0
            const float p_effort = cc.kp * fabsf(err);
            float effort = p_effort + cc.kd * outward_rate;
            const float min_effort = p_effort * kBalanceBrakeKeepFrac;
            if (effort < min_effort) effort = min_effort; // D phanh bớt, không tắt lực P gây nhấp nhả

            int16_t mag = 0;
            if (hard_push) {
                mag = cap;
            } else if (effort > 0.05f) {
                mag = (int16_t)(effort * kBalanceVelToPwm);
                if (mag < kBalancePosMinPwm) mag = kBalancePosMinPwm;
                if (mag > cap)               mag = cap;
            }

            const float posL = hw::pos_mm(sys::Side::Left);
            const float posR = hw::pos_mm(sys::Side::Right);
            const float ceilL  = app_config::kCylStrokeMm;
            const float ceilR  = app_config::kCylStrokeMm;

            const float spd_now = hw::speed_kmh();
            const float retractFloorL = balance_opp_retract_floor(0, spd_now);
            const float retractFloorR = balance_opp_retract_floor(1, spd_now);
            const bool allow_opp_retract = fabsf(err) >= kBalanceOppRetractDeg;
            if (err < 0.0f) {                         // TRÁI thấp → DUỖI trái nâng trái lên
                if (posL < ceilL - kBalanceCeilMarginMm) {
                    pwmL = mag;
                } else if (allow_opp_retract && posR > retractFloorR) {
                    // Low side is already at the ceiling; only then, and only for a real lean,
                    // retract the high side. At walking speed, keep it near the stance base so
                    // the bike still has support if the lean reverses.
                    pwmR = -mag;                       // (đảm bảo về 0 cả khi thế chân lệch/nền không đều)
                    if (hw::lock_closed(sys::Side::Right) &&
                        posR <= app_config::kAutoUnlockMm[1] + kBalanceSolMarginMm)
                        hw::sol_request(sys::Side::Right, true);   // FIX: chỉ kích khi GẦN chốt (hết chatter)
                }
            } else {                                  // PHẢI thấp → DUỖI phải
                if (posR < ceilR - kBalanceCeilMarginMm) {
                    pwmR = mag;
                } else if (allow_opp_retract && posL > retractFloorL) {
                    // Same guard on the other side: do not retract the opposite leg near level.
                    pwmL = -mag;
                    if (hw::lock_closed(sys::Side::Left) &&
                        posL <= app_config::kAutoUnlockMm[0] + kBalanceSolMarginMm)
                        hw::sol_request(sys::Side::Left, true);   // FIX: chỉ kích khi GẦN chốt (hết chatter)
                }
            }
            g_bal_target[0] = posL; g_bal_target[1] = posR;
            }
        }
    }

    // Backstop quá dòng cứng (ACS712 ~7A).
    if (hw::over_current(sys::Side::Left))  pwmL = 0;
    if (hw::over_current(sys::Side::Right)) pwmR = 0;

    // Log AUTO ~300ms để Claude đọc serial phân tích & chỉnh tham số.
    if (now - g_auto_dbg_ms >= 300) {
        g_auto_dbg_ms = now;
        LOG_I("AUTO", "ph=%s gndL=%d gndR=%d roll=%.1f body=%.1f imu=%.1f hold=%d rc=%d b0L=%.0f b0R=%.0f posL=%.1f posR=%.1f tgtL=%.1f tgtR=%.1f gapL=%d gapR=%d iL=%.2f iR=%.2f pwmL=%d pwmR=%d",
              g_auto_phase == AutoPhase::Lower ? "LOWER" : "BAL",
              g_grounded[0] ? 1 : 0, g_grounded[1] ? 1 : 0, roll, g_body_roll, hw::imu_roll(),
              g_bal_hold ? 1 : 0, g_bal_recenter ? 1 : 0, g_bal_base0[0], g_bal_base0[1],
              hw::pos_mm(sys::Side::Left), hw::pos_mm(sys::Side::Right),
              g_bal_target[0], g_bal_target[1],
              (int)tof::get(sys::Side::Left).mm, (int)tof::get(sys::Side::Right).mm,
              hw::current_a(sys::Side::Left), hw::current_a(sys::Side::Right), pwmL, pwmR);
    }
}

// ---------- THU VỀ HOME: shutdown trong AUTO → rút 2 xilanh hết cỡ ----------
//  TUÂN LUẬT KHÓA: đang RÚT (nâng) → nếu khóa còn đóng & ở vùng mở khóa → kích solenoid mở
//  chốt (khỏi kẹt). Home = POT đọc pos <= kHomeReachedMm (B10K tuyến tính ĐÃ tin được tới home,
//  hết vùng chết) giữ kHomeConfirmMs. Backstop dòng cao + timeout an toàn. Chỉ nhận khi chốt MỞ.
void home_reset(uint32_t now) {
    g_home_done[0] = g_home_done[1] = false;
    g_home_ref_t[0] = g_home_ref_t[1] = now;
    g_home_t0 = now;
}
// THU VỀ HOME + giữ chân lên (con của AUTO khi STOW).
void run_stow(int16_t& pwmL, int16_t& pwmR, uint32_t now) {
    pwmL = pwmR = 0;
    int16_t* out[2] = { &pwmL, &pwmR };
    for (uint8_t i = 0; i < sys::kSideCount; ++i) {
        const sys::Side s = (sys::Side)i;
        if (g_home_done[i]) continue;
        const float pos = hw::pos_mm(s);
        const float ia  = fabsf(hw::current_a(s));

        // LUẬT KHÓA (FIX 2026-06-15): vào vùng chốt → GIỮ solenoid bật MỖI TICK (chống nhả sớm do cảm
        //  biến khóa nhiễu). sol_request tự kiểm tra lock_closed nên chỉ thực sự kích khi chốt đang gài.
        const bool in_unlock_zone = (pos <= app_config::kAutoUnlockMm[i] + kStowUnlockMarginMm) &&
                                    (pos > kHomeReachedMm);
        if (in_unlock_zone) hw::sol_request(s, true);

        // HOME = POT đọc pos<=kHomeReachedMm (B10K tuyến tính đọc tới home thật) giữ kHomeConfirmMs.
        if (pos > kHomeReachedMm) {
            g_home_ref_t[i] = now;                        // chưa tới home → reset đếm xác nhận
        } else if ((now - g_home_ref_t[i] >= kHomeConfirmMs) && !hw::lock_closed(s)) {
            g_home_done[i] = true;
            LOG_I("AUTO", "side=%c VE HOME @%.1fmm -> dung", i ? 'R' : 'L', pos);
            continue;
        }
        // Backstop: nếu có gồng dòng cao (chạm cứng) cũng dừng.
        if (ia >= kHomeStallAmp && !hw::lock_closed(s)) {
            g_home_done[i] = true;
            LOG_I("AUTO", "side=%c VE HOME (dong %.2fA) -> dung", i ? 'R' : 'L', ia);
            continue;
        }
        // Timeout an toàn (kẹt/không về được) → dừng bên đó.
        if (now - g_home_t0 >= kHomeTimeoutMs) {
            g_home_done[i] = true;
            LOG_W("AUTO", "side=%c THU timeout @%.0fmm -> dung", i ? 'R' : 'L', pos);
            continue;
        }
        // CHẬM lại trong vùng chốt; chốt CÒN GÀI (lock_closed) thì NGỪNG ép (pwm 0) cho solenoid đủ lực
        //  đẩy chốt lên (đang ép thì solenoid yếu → kẹt như chân phải @33mm). Chốt mở rồi mới rút chậm qua.
        if (in_unlock_zone && hw::lock_closed(s)) *out[i] = 0;
        else if (in_unlock_zone)                  *out[i] = -kHomeSlowPwm;
        else                                      *out[i] = -kHomePwm;            // ngoài vùng → rút full
    }
}

const char* turn_side_name(int8_t side) {
    return side == 0 ? "L" : side == 1 ? "R" : "-";
}

int8_t side_from_test_signal(float v, float threshold, int8_t positive_side) {
    const int8_t negative_side = (positive_side == 0) ? 1 : 0;
    if (v >=  threshold) return positive_side;
    if (v <= -threshold) return negative_side;
    return -1;
}

uint8_t turn_release_actuator_index(int8_t display_side) {
    if (display_side < 0 || display_side >= (int8_t)sys::kSideCount) return 0;
    const uint8_t i = (uint8_t)display_side;
    return kTurnReleaseSwapCylSide ? (uint8_t)(1 - i) : i;
}

float clampf_cfg(float v, float lo, float hi, float fallback) {
    if (!isfinite(v)) v = fallback;
    if (v < lo) return lo;
    if (v > hi) return hi;
    return v;
}

float turn_center_angle_deg() {
    return clampf_cfg(cfg::get().steer_center_angle_deg, 3.0f, 30.0f,
                      kSteerCenterAngleFallbackDeg);
}

float turn_angle_dead_deg() {
    return clampf_cfg(cfg::get().turn_angle_dead_deg, 0.0f, 20.0f,
                      kTurnLiftDeadFallbackDeg);
}

float turn_lift_gain_mm_deg() {
    return clampf_cfg(cfg::get().turn_lift_gain_mm_deg, 0.0f, 4.0f,
                      kTurnLiftFallbackPerDeg);
}

float turn_lift_max_mm() {
    return clampf_cfg(cfg::get().turn_lift_max_mm, 0.0f, 60.0f,
                      kTurnRetractFallbackMm);
}

float turn_push_gain_mm_deg() {
    return clampf_cfg(cfg::get().turn_push_gain_mm_deg, 0.0f, 3.0f,
                      kTurnPushFallbackPerDeg);
}

float turn_push_max_mm() {
    return clampf_cfg(cfg::get().turn_push_max_mm, 0.0f, 40.0f,
                      kTurnPushOutFallbackMm);
}

float turn_assist_max_kmh() {
    return clampf_cfg(cfg::get().turn_assist_max_kmh, 0.0f, 20.0f,
                      kTurnAssistFallbackMaxKmh);
}

float steer_body_extra() {
    const float body_abs = fabsf(g_body_roll);
    if (body_abs <= kSteerBodySoftDeg) return 0.0f;
    return fminf(body_abs - kSteerBodySoftDeg, kSteerBodyHardDeg - kSteerBodySoftDeg);
}

float steer_angle_threshold() {
    return fminf(turn_center_angle_deg() + steer_body_extra() * kSteerAnglePerBody,
                 kSteerAngleMaxDeg);
}

float steer_rate_threshold() {
    return fminf(kSteerCenterRateDps + steer_body_extra() * kSteerRatePerBody,
                 kSteerRateMaxDps);
}

int8_t steer_debug_side(float gz_mapped, float steer_mapped,
                        int8_t* rate_side, int8_t* angle_side,
                        float* rate_th, float* angle_th) {
    const float rth = steer_rate_threshold();
    const float ath = steer_angle_threshold();
    const int8_t rs = side_from_test_signal(gz_mapped, rth, kTurnRatePositiveSide);
    const int8_t as = side_from_test_signal(steer_mapped, ath, kTurnAnglePositiveSide);
    if (rate_side) *rate_side = rs;
    if (angle_side) *angle_side = as;
    if (rate_th) *rate_th = rth;
    if (angle_th) *angle_th = ath;
    // Chot huong hien thi/AUTO bang GOC LAI da loc, nhung chi khi toc do xoay da nho.
    // Luc bat dau xoay, gz co the day steer tam thoi sang ben nguoc; giu GIUA den khi huong da on.
    return (as >= 0 && fabsf(gz_mapped) <= kSteerCommitMaxRateDps) ? as : -1;
}

// NHẢ-QUẸO: NHẢ CHỐT TRƯỚC (đúng luật solenoid: chỉ kích khi đang RÚT lên), đợi hết ép chốt
// rồi mới RÚT xilanh bên quẹo theo ngưỡng `tlm` để xe nghiêng vào cua được. Chân bên kia GIỮ
// NGUYÊN chống (bánh phụ có bánh xe — lăn theo lúc lấy đà). Lỗi cũ: vừa kích chốt vừa rút cùng
// lúc → xilanh ép chốt (solenoid không thắng nổi) → dòng vọt → PWM bị cắt → "không nâng lên".
void run_turn_release(int16_t& pwmL, int16_t& pwmR, uint32_t now) {
    pwmL = pwmR = 0;
    if (g_turn_side < 0 || g_turn_side >= (int8_t)sys::kSideCount) return;

    const uint8_t i = turn_release_actuator_index(g_turn_side);
    const sys::Side s = (sys::Side)i;
    const float pos = hw::pos_mm(s);
    const float ia  = fabsf(hw::current_a(s));

    if (!g_turn_seed) {
        g_turn_start_pos = pos;        // MỐC base = vị trí chống lúc bắt đầu rẽ (lift tính từ đây)
        g_turn_seed = true;
        LOG_I("AUTO", "TURN_RELEASE seed side=%s act=%s spd=%.1f base=%.1f pos=%.1f lock=%d sign=%d swap=%d",
              turn_side_name(g_turn_side), turn_side_name((int8_t)i), hw::speed_kmh(),
              g_turn_start_pos, pos, hw::lock_closed(s) ? 1 : 0, (int)kTurnRetractPwmSign,
              kTurnReleaseSwapCylSide ? 1 : 0);
    }

    // 1) NHẢ CHỐT TRƯỚC: khóa còn đóng là kích ngay (latch tự duy trì tới khi cảm biến báo MỞ).
    if (hw::lock_closed(s)) hw::sol_request(s, true);
    // 2) Khi nào được phép RÚT qua vùng chốt: khóa ĐÃ MỞ, hoặc còn ở TRÊN vùng chốt.
    const bool clear_of_pin = !hw::lock_closed(s) || pos > app_config::kAutoUnlockMm[i] + 1.0f;

    // 3) LƯỢNG NHẤC TỈ LỆ với GÓC LÁI hiện tại: xoay nhiều → nhấc cao (cua dễ); trả lái → tự hạ lại.
    const float steer_mag = fabsf(g_steer_deg);   // độ lớn góc lái (bên đã khóa = g_turn_side)
    const float turn_dead = turn_angle_dead_deg();
    float lift = (steer_mag - turn_dead) * turn_lift_gain_mm_deg();
    if (lift < 0.0f)           lift = 0.0f;
    const float lift_max = turn_lift_max_mm();
    if (lift > lift_max) lift = lift_max;
    g_turn_lift_mm = lift;                                             // telemetry
    g_turn_target = fmaxf(kTurnLiftMinPos, g_turn_start_pos - lift);   // base − lift

    // 4) SERVO VỊ TRÍ 2 CHIỀU: pos>target → RÚT lên (pwm âm); pos<target → DUỖI xuống (pwm dương,
    //    đưa chân về chống khi trả lái → cân bằng nhanh). Chân bên kia GIỮ NGUYÊN (pwm 0).
    const float err = g_turn_target - pos;        // >0: cần duỗi xuống; <0: cần rút lên
    int16_t pwm = 0;
    const bool retracting = err < -kTurnReleaseDeadMm;
    const bool extending  = err >  kTurnReleaseDeadMm;
    if (((retracting && clear_of_pin) || extending) &&
        ia < kHomeStallAmp && !hw::over_current(s)) {
        float mag = fabsf(err) * kBalancePosKp;
        if (mag < kTurnReleaseMinPwm) mag = kTurnReleaseMinPwm;
        if (mag > kTurnReleaseCapPwm) mag = kTurnReleaseCapPwm;
        pwm = (int16_t)((err < 0.0f) ? -mag : +mag);   // âm=rút lên, dương=duỗi xuống
    }
    if (s == sys::Side::Left) pwmL = pwm; else pwmR = pwm;

    // 5) CHÂN ĐỐI DIỆN — ĐẨY RA để xe ngả vào cua (MỚI): duỗi thêm theo góc lái, quanh mốc chống.
    //    Trả lái (steer→0) → push→0 → chân về mốc (re-plant nhanh). Solenoid KHÔNG đụng (đang duỗi).
    const uint8_t j = (uint8_t)(1 - i);
    const sys::Side sj = (sys::Side)j;
    const float posj = hw::pos_mm(sj);
    const float basej = g_bal_base_ok ? g_bal_base[j] : kStowFallbackBaseMm;
    float push = (steer_mag - turn_dead) * turn_push_gain_mm_deg();
    if (push < 0.0f)           push = 0.0f;
    const float push_max = turn_push_max_mm();
    if (push > push_max) push = push_max;
    float tgtj = basej + push;
    if (tgtj > app_config::kCylStrokeMm) tgtj = app_config::kCylStrokeMm;
    const float errj = tgtj - posj;                 // >0: cần duỗi xuống (đẩy ra); <0: rút nhẹ về mốc
    if (fabsf(errj) > kTurnReleaseDeadMm &&
        fabsf(hw::current_a(sj)) < kHomeStallAmp && !hw::over_current(sj)) {
        float magj = fabsf(errj) * kBalancePosKp;
        if (magj < kTurnReleaseMinPwm) magj = kTurnReleaseMinPwm;
        if (magj > kTurnReleaseCapPwm) magj = kTurnReleaseCapPwm;
        const int16_t pwmj = (int16_t)((errj < 0.0f) ? -magj : +magj);
        if (sj == sys::Side::Left) pwmL = pwmj; else pwmR = pwmj;
    }

    if (now - g_turn_dbg_ms >= 250) {
        g_turn_dbg_ms = now;
        LOG_I("AUTO", "TURN_RELEASE side=%s act=%s steer=%.1f lift=%.1f spd=%.1f base=%.1f tgt=%.1f pos=%.1f lock=%d sol=%d pwm=%d",
              turn_side_name(g_turn_side), turn_side_name((int8_t)i), g_steer_deg, lift,
              hw::speed_kmh(), g_turn_start_pos, g_turn_target, pos,
              hw::lock_closed(s) ? 1 : 0, hw::sol_is_open(s) ? 1 : 0, pwm);
    }
}

// ---------- BƯỚC 7: thu/thả chân TỈ LỆ theo tốc độ ----------
float stow_sf() { return g_stow_sf; }

// TẦNG 1 — LỌC EMA tốc độ Hall, chạy MỖI TICK (kể cả manual) → g_spd_f là tốc độ mượt DÙNG CHUNG
// cho OLED + telemetry (app hiển thị) + logic nấc. Hall giật/lượng tử → g_spd_f mượt.
void speed_filter_tick(uint32_t now) {
    const float spd = hw::speed_kmh();        // tốc độ THÔ từ Hall
    if (g_spd_f_ms == 0) {
        g_spd_f = spd; g_spd_f_ms = now;      // seed lần đầu = tốc độ hiện tại
        return;
    }
    float dt = (now - g_spd_f_ms) * 0.001f;
    g_spd_f_ms = now;
    if (dt <= 0.0f) return;
    if (dt > 0.2f) dt = 0.2f;
    const float a = dt / (kSpdEmaTauMs * 0.001f + dt);
    g_spd_f += a * (spd - g_spd_f);
}

// Cập nhật NẤC + PHANH GẤP (dùng g_spd_f đã lọc sẵn ở speed_filter_tick). Gọi MỖI tick AUTO.
void stow_speed_update(uint32_t now, float spd) {
    // ---- NGƯỠNG NẤC chỉnh LIVE từ app (NVS) — thay hằng compile-time. ÉP thứ tự tăng dần để
    //      công thức U[]/D[] không vỡ nếu app gửi giá trị lộn xộn (vd liftEnd < liftStart). ----
    const auto& cf = cfg::get();
    const float vStand      = cf.stand_kmh;
    const float vLiftStart  = fmaxf(cf.lift_start_kmh,  vStand + 0.5f);
    const float vLiftEnd    = fmaxf(cf.lift_end_kmh,    vLiftStart + 0.5f);
    const float vLowerStart = fmaxf(cf.lower_start_kmh, vLiftStart + 0.5f);
    // ---- PHANH GẤP: so spd_f với mẫu ~500ms trước (ring 10 slot × 50ms). Tụt nhanh khi còn dưới
    //      dải hạ (vLowerStart) → ép NẤC 0 (chống ngay). ----
    if (now - g_spdf_hist_ms >= 50) {
        g_spdf_hist_ms = now;
        g_spdf_hist[g_spdf_hist_i] = g_spd_f;
        g_spdf_hist_i = (uint8_t)((g_spdf_hist_i + 1) % 10);
        if (g_spdf_hist_i == 0) g_spdf_hist_full = true;
    }
    float oldest = g_spd_f;
    if (g_spdf_hist_full) {
        oldest = g_spdf_hist[g_spdf_hist_i];                 // slot sắp ghi đè = cũ nhất (~500ms)
        if (oldest - g_spd_f >= kBrakeDropKmh && g_spd_f < vLowerStart) {
            if (g_brake_until == 0)
                LOG_W("STOW7", "PHANH GAP: spdF %.1f -> %.1f trong ~500ms -> NAC 0, HA CHAN NGAY",
                      oldest, g_spd_f);
            g_brake_until = now + kBrakeHoldMs;
        }
    }
    const bool brake = g_brake_until != 0 && (int32_t)(g_brake_until - now) > 0;
    if (!brake) g_brake_until = 0;

    // ---- KHÓA CHIỀU (đỉnh/đáy): chỉ lật TĂNG↔GIẢM khi spd_f đảo >= kStowDirHyKmh. Lượn nhỏ giữ
    //      nguyên chiều → không nhấp nháy nấc ở đỉnh tăng/giảm. ----
    if (g_stow_dir >= 0) {                          // đang TĂNG
        if (g_spd_f > g_stow_peak) g_stow_peak = g_spd_f;
        if (g_spd_f < g_stow_peak - kStowDirHyKmh) { g_stow_dir = -1; g_stow_trough = g_spd_f; }
    } else {                                         // đang GIẢM
        if (g_spd_f < g_stow_trough) g_stow_trough = g_spd_f;
        if (g_spd_f > g_stow_trough + kStowDirHyKmh) { g_stow_dir = +1; g_stow_peak = g_spd_f; }
    }

    // ---- NGƯỠNG NẤC theo chiều. U[k]/D[k] = ranh giới giữa nấc k và k+1 (k = 0..kStowStepCount-1).
    //      U: nâng (TĂNG) liftStart→liftEnd.  D: hạ (GIẢM) lowerStart→liftStart.
    //      Ranh nấc 0↔1 = vStand cả 2 chiều. (Mặc định 3 / 7→10 / 14→7.) ----
    float U[kStowStepCount], D[kStowStepCount];
    U[0] = D[0] = vStand;
    for (int k = 1; k < (int)kStowStepCount; ++k) {
        const float f = (float)(k - 1) / (float)(kStowStepCount - 2);       // 0..1 (chia 3)
        U[k] = vLiftStart + (vLiftEnd    - vLiftStart) * f;                 // vd 7,8,9,10
        D[k] = vLiftStart + (vLowerStart - vLiftStart) * f;                 // vd 7,9.3,11.7,14
    }

    // ---- CẬP NHẬT NẤC (hysteresis ±kStowNacHyKmh). PHANH GẤP → nấc 0. ----
    uint8_t lvl = g_sf_level;
    if (brake) {
        lvl = 0;
    } else if (g_stow_dir >= 0) {                                                  // TĂNG → U
        while (lvl < kStowStepCount && g_spd_f > U[lvl]     + kStowNacHyKmh) lvl++;
        while (lvl > 0              && g_spd_f < U[lvl - 1] - kStowNacHyKmh) lvl--;
    } else {                                                                       // GIẢM → D
        while (lvl > 0              && g_spd_f < D[lvl - 1] - kStowNacHyKmh) lvl--;
        while (lvl < kStowStepCount && g_spd_f > D[lvl]     + kStowNacHyKmh) lvl++;
    }

    // ---- STANCE (mm) đối xứng cho StowFollow. base = TB mốc chạm 2 bên (trần kStanceStandMaxMm).
    //      nấc 0 = base (chống đầy); 1..5 = cruise·(steps−lvl)/steps → 75,56,37,19,0. ----
    float base_rep = g_bal_base_ok ? 0.5f * (g_bal_base[0] + g_bal_base[1]) : kStowFallbackBaseMm;
    if (base_rep > kStanceStandMaxMm) base_rep = kStanceStandMaxMm;
    const float cruise = fminf(kStanceCruiseMm, base_rep);
    g_stance_mm = (lvl == 0)
                ? base_rep
                : cruise * (float)(kStowStepCount - lvl) / (float)(kStowStepCount - 1);
    g_stow_sf = (base_rep > 1.0f) ? (g_stance_mm / base_rep) : 0.0f;               // % chống (telemetry)
    if (g_stow_sf > 1.0f) g_stow_sf = 1.0f;

    if (lvl != g_sf_level) {
        LOG_I("STOW7", "NAC %u -> %u (dir=%s spdF=%.1f spd=%.1f stance=%.0f base=%.0f)%s",
              (unsigned)g_sf_level, (unsigned)lvl, g_stow_dir >= 0 ? "TANG" : "GIAM",
              g_spd_f, spd, g_stance_mm, base_rep, brake ? " [PHANH GAP]" : "");
        g_sf_level = lvl;
    }
}

// Pha BÁM NẤC (0<sf<1): mỗi chân bám target = max(0, sf×mốc_chống − nhấc_quẹo) + cân bằng mờ ×sf.
// KHÔNG dò chạm ở đây (chân lơ lửng theo tốc độ). Về sf=1 → control_auto chuyển Deploy → LOWER
// dò-chạm lại đoạn cuối (RE-CONTACT: mốc cũ là địa hình cũ, xe đã chạy đi chỗ khác).
// Servo cùng pattern đã test của run_turn_release: Kp vị trí + sàn/trần PWM + luật solenoid khi rút.
void run_stow_follow(int16_t& pwmL, int16_t& pwmR, uint32_t now) {
    pwmL = pwmR = 0;
    int16_t* out[2] = { &pwmL, &pwmR };
    const float sf = stow_sf();

    float dt = (g_follow_last_ms == 0) ? 0.01f : (now - g_follow_last_ms) * 0.001f;
    if (dt < 0.001f) dt = 0.001f;
    if (dt > 0.10f)  dt = 0.10f;
    g_follow_last_ms = now;

    if (!g_follow_seed) {
        g_follow_tgt[0] = hw::pos_mm(sys::Side::Left);
        g_follow_tgt[1] = hw::pos_mm(sys::Side::Right);
        g_follow_seed = true;
        LOG_I("STOW7", "FOLLOW seed sf=%.2f spdF=%.1f posL=%.1f posR=%.1f baseOk=%d baseL=%.1f baseR=%.1f",
              sf, g_spd_f, g_follow_tgt[0], g_follow_tgt[1],
              g_bal_base_ok ? 1 : 0, g_bal_base[0], g_bal_base[1]);
    }

    // CUA (chỉ khi chân còn chống — spd_f < tam): nhấc chân TRONG + ĐẨY chân NGOÀI ra.
    // Cùng bộ nhận bên với OLED/test-mode (steer_debug_side); trả lái → lift,push → 0 → 2 chân tự về.
    const bool corner_ok = g_spd_f < turn_assist_max_kmh();
    const float steerMap = g_steer_deg * kTurnSteerSign;
    const float gzMap = (hw::imu_yaw_rate() - g_gz_bias) * kTurnSteerSign;
    const int8_t turn_side = corner_ok
        ? steer_debug_side(gzMap, steerMap, nullptr, nullptr, nullptr, nullptr) : -1;
    const float turn_dead = turn_angle_dead_deg();
    float lift = (fabsf(g_steer_deg) - turn_dead) * turn_lift_gain_mm_deg();
    if (lift < 0.0f)           lift = 0.0f;
    const float lift_max = turn_lift_max_mm();
    if (lift > lift_max) lift = lift_max;
    float push = (fabsf(g_steer_deg) - turn_dead) * turn_push_gain_mm_deg();
    if (push < 0.0f)            push = 0.0f;
    const float push_max = turn_push_max_mm();
    if (push > push_max) push = push_max;
    const int8_t lift_act = (turn_side >= 0) ? (int8_t)turn_release_actuator_index(turn_side) : -1;
    const int8_t push_act = (lift_act >= 0) ? (int8_t)(1 - lift_act) : -1;   // chân đối diện bên cua
    g_turn_lift_mm = (lift_act >= 0) ? lift : 0.0f;                   // telemetry

    // CÂN BẰNG MỜ ×sf (chốt user): duỗi thêm chân bên thấp một lượng nhỏ theo roll thân.
    const float roll = balance_control_roll();
    const int8_t low_side = low_side_from_roll(roll, kRollDeadDeg);
    const float bal_ext = fminf(fabsf(roll) * kFollowBalMmPerDeg, kFollowBalMaxMm) * sf;

    for (uint8_t i = 0; i < sys::kSideCount; ++i) {
        const sys::Side s = (sys::Side)i;
        const float pos = hw::pos_mm(s);
        const float ia  = fabsf(hw::current_a(s));

        float tgt = g_stance_mm;                      // LỚP 1: stance theo tốc độ (đối xứng 2 bên)
        if ((int8_t)i == lift_act) tgt -= lift;       // LỚP 3a: nhấc chân TRONG (mm tuyệt đối)
        if ((int8_t)i == push_act) tgt += push;       // LỚP 3b: đẩy chân NGOÀI ra
        if ((int8_t)i == low_side) tgt += bal_ext;    // LỚP 2: cân bằng mờ — duỗi thêm bên thấp
        if (tgt < 0.0f) tgt = 0.0f;                                       // max(0, …)
        if (tgt > app_config::kCylStrokeMm) tgt = app_config::kCylStrokeMm;

        // TẦNG 3a — SLEW: target trượt mượt, không nhảy nhanh hơn xilanh thật.
        const float step = kStowSlewMmS * dt;
        float d = tgt - g_follow_tgt[i];
        if (d >  step) d =  step;
        if (d < -step) d = -step;
        g_follow_tgt[i] += d;

        const float err = g_follow_tgt[i] - pos;      // >0: duỗi xuống (+pwm); <0: rút lên (−pwm)
        if (fabsf(err) <= kStowDeadbandMm) continue;  // TẦNG 3b — DEADBAND: nằm im

        // LUẬT KHÓA (như run_turn_release/run_stow): RÚT qua vùng chốt mà khóa còn đóng →
        // kích solenoid TRƯỚC, chờ chốt mở rồi mới rút. Khi DUỖI thì KHÔNG đụng solenoid.
        if (err < 0.0f && hw::lock_closed(s)) {
            if (pos <= app_config::kAutoUnlockMm[i] + 1.0f) {
                hw::sol_request(s, true);
                continue;                              // chờ chốt mở, chưa cấp lực rút
            }
        }
        if (ia >= kHomeStallAmp || hw::over_current(s)) continue;   // gồng bất thường → nhả tick này

        float mag = fabsf(err) * kBalancePosKp;
        if (mag < kFollowMinPwm)       mag = kFollowMinPwm;
        if (mag > kTurnReleaseCapPwm)  mag = kTurnReleaseCapPwm;
        *out[i] = (int16_t)((err < 0.0f) ? -mag : +mag);
    }

    if (now - g_follow_dbg_ms >= 300) {
        g_follow_dbg_ms = now;
        LOG_I("STOW7", "FOLLOW sf=%.2f nac=%u spdF=%.1f stance=%.0f tgtL=%.1f tgtR=%.1f posL=%.1f posR=%.1f lift=%.1f(%s) push=%.1f bal=%.1f pwmL=%d pwmR=%d",
              sf, (unsigned)g_sf_level, g_spd_f, g_stance_mm, g_follow_tgt[0], g_follow_tgt[1],
              hw::pos_mm(sys::Side::Left), hw::pos_mm(sys::Side::Right),
              lift, turn_side_name(turn_side), push, bal_ext, (int)pwmL, (int)pwmR);
    }
}

// ---------- AUTO master: cổng tốc độ vDown/vUp + NHẢ-QUẸO ----------
//  Công tắc shutdown (gạt, giữ trạng thái) = nút chủ: BẬT → thu chân lên + ngừng hạ; TẮT → auto lại.
//  Quyết định lệnh hiện tại:
//    - shutdown BẬT → STOW.
//    - spd >= vUp  → STOW (chạy nhanh → thu/nâng chân).
//    - đang muốn RẼ và đủ điều kiện chống/hold → TURN_RELEASE.
//    - spd <= vDown → DEPLOY/BALANCE (chậm/dừng → hạ chân).
//    - giữa vDown..vUp → giữ lệnh trước để tránh nhấp nháy thu/hạ quanh ngưỡng.
void control_auto(int16_t& pwmL, int16_t& pwmR, uint32_t now) {
    pwmL = pwmR = 0;
    const bool  shutdown_on = hw::shutdown_pressed();   // BẬT = thu lên
    const float spd         = hw::speed_kmh();
    const auto& c            = cfg::get();
    const float v_down       = fmaxf(0.5f, c.v_down_kmh);
    const float v_up         = fmaxf(v_down, c.v_up_kmh);

    // BƯỚC 7: lọc tốc độ + bậc thang nấc stance + phanh gấp — tính TRƯỚC mọi quyết định bên dưới.
    stow_speed_update(now, spd);
    const bool sf_zone_chong = (g_sf_level == 0);   // sf=1: vùng CHỐNG (Deploy/TurnRelease nguyên bản)

    // ---- Ý ĐỊNH RẼ (VIẾT LẠI 2026-06-11, lần 3 — chống KÍCH NHẦM do dao động cân bằng) ----
    //  LỖI THỰC TẾ: lúc cân bằng, xilanh đẩy làm thân lắc → cổ lái bị "đá" theo (roll→steer kick
    //  qua caster) → gz vọt 20-30°/s trong vài chục ms → cửa sổ kích cũ (30ms) tưởng NGƯỜI rẽ →
    //  nhấc 1 chân → xe đổ về bên đó → lại cân → lặp vô tận. Phân biệt RẼ THẬT bằng 2 lớp:
    //   (1) CHỈ ARM khi xe ĐÃ ĐỨNG YÊN CÂN BẰNG (hold >= kTurnNeedHoldMs, không re-center) —
    //       lúc đó xilanh im, thân không lắc → mọi tín hiệu lái là do TAY NGƯỜI xoay;
    //   (2) BẢNG GÓC LÁI TEST-MODE phải báo TRÁI/PHẢI ổn định đủ lâu mới kích.
    const float roll_now = auto_balance_roll();
    const float gzRawTurn = hw::imu_yaw_rate() - g_gz_bias;
    const float gzTurn = gzRawTurn * kTurnSteerSign;
    const bool legs_ready_for_turn =
        (g_auto_cmd == AutoCmd::Deploy && g_auto_phase == AutoPhase::Balance &&
         g_bal_base_ok && g_grounded[0] && g_grounded[1]);
    const bool legs_supporting = legs_ready_for_turn || (g_auto_cmd == AutoCmd::TurnRelease);
    const bool turn_settled_now =
        legs_ready_for_turn && !g_bal_recenter &&
        fabsf(roll_now) < kTurnBlockRollDeg &&
        fabsf(hw::imu_roll_rate()) < (kRollResumeRateDps * 2.0f);
    if (turn_settled_now) {
        if (g_turn_settled_t0 == 0) g_turn_settled_t0 = now;
    } else if (g_auto_cmd != AutoCmd::TurnRelease) {
        g_turn_settled_t0 = 0;
    }
    if (!kAutoStep1TurnAssistEnabled) {
        // STEP 1: chưa test nhả-quẹo. Xóa mọi ý định rẽ để Balance không bị một cú gz/steer chen vào.
        g_turn_active = false;
        g_turn_side = -1;
        g_turn_seed = false;
        g_turn_start_pos = 0.0f;
        g_turn_intent_t0 = 0;
        g_turn_yaw_int = 0.0f;
        g_turn_pre_side = -1;
        g_turn_start_ms = 0;
        g_turn_last_ms = 0;
        g_turn_settled_t0 = 0;
        g_turn_gate_reason = 1;
    } else if (!g_turn_active) {
        // ARM: chân chống xong + ĐỨNG YÊN cân bằng đủ lâu + chậm hơn vUp + MPU sống.
        const bool hold_ready = g_bal_hold && !g_bal_recenter &&
                                g_bal_hold_t0 != 0 && (now - g_bal_hold_t0 >= kTurnNeedHoldMs);
        const bool settled_ready = g_turn_settled_t0 != 0 &&
                                   (now - g_turn_settled_t0 >= kTurnNeedHoldMs);
        // BƯỚC 6: cổng "đứng yên cân bằng 400ms" CHỈ cần khi ĐỨNG YÊN (chống wobble cổ lái do xilanh
        //  đẩy). Khi ĐANG LĂN BÁNH (spd>=kTurnMovingKmh): bẻ lái là chủ đích người lái + bánh quay
        //  có hồi chuyển giảm kick → KHÔNG đòi hold; chỉ cần chân đang chống + không đang re-center.
        //  (Ngưỡng bẻ lái + dwell 40/160ms vẫn lọc nhiễu.) ⚠️ Cần test RIDE thật để chốt kTurnMovingKmh.
        const bool moving = spd >= kTurnMovingKmh;
        const bool quiet_stand = moving ? (legs_ready_for_turn && !g_bal_recenter)
                                        : (hold_ready || settled_ready);
        // BƯỚC 7: TurnRelease nguyên bản CHỈ ở vùng CHỐNG (sf=1). Trong vùng chuyển tiếp,
        // nhấc-quẹo do run_stow_follow lo bằng công thức max() — không vào state này.
        const bool gate_ok = legs_supporting && quiet_stand && sf_zone_chong &&
                             !shutdown_on && hw::imu_ok();
        const bool cooldown_active =
            g_turn_cooldown_until != 0 && (int32_t)(g_turn_cooldown_until - now) > 0;
        g_turn_gate_reason =
            cooldown_active ? 7 :
            !hw::imu_ok() ? 6 :
            shutdown_on ? 5 :
            !sf_zone_chong ? 4 :
            !legs_supporting ? 2 :
            !quiet_stand ? 3 : 0;
        const float steerMapTurn = g_steer_deg * kTurnSteerSign;
        int8_t rate_side = -1, angle_side = -1;
        float rate_th = 0.0f, angle_th = 0.0f;
        const int8_t sample_side =
            steer_debug_side(gzTurn, steerMapTurn, &rate_side, &angle_side, &rate_th, &angle_th);
        if (sample_side >= 0 && (!gate_ok || cooldown_active) && now - g_turn_gate_dbg_ms >= 500) {
            g_turn_gate_dbg_ms = now;
            LOG_I("AUTO", "TURN_GATE block=%u side=%s rSide=%s aSide=%s hold=%d settle=%d legs=%d bal=%d spd=%.1f vUp=%.1f roll=%.1f rate=%.1f shut=%d imu=%d",
                  (unsigned)g_turn_gate_reason, turn_side_name(sample_side),
                  turn_side_name(rate_side), turn_side_name(angle_side),
                  g_bal_hold ? 1 : 0, settled_ready ? 1 : 0,
                  legs_supporting ? 1 : 0, legs_ready_for_turn ? 1 : 0,
                  spd, v_up, roll_now, hw::imu_roll_rate(),
                  shutdown_on ? 1 : 0, hw::imu_ok() ? 1 : 0);
        }
        if (gate_ok && !cooldown_active) {
            // CHỐT BÊN = ĐÚNG kết quả bảng test-mode (steer_debug_side) đang hiện trên OLED — KHÔNG
            // thêm ngưỡng/nhánh song song. (Trước đây fast-path đòi |gz|>=kTurnFastGzDps(18) trong khi
            // bảng nhận rate từ kSteerCenterRateDps(12) → có lúc OLED đã báo bên mà AUTO chưa chốt.)
            // sample_side = bên OLED hiện. Giữ ổn định 1 dwell: NGẮN khi đang XOAY (bảng báo bằng
            // rate → kTurnRateHoldMs), DÀI hơn khi chỉ GIỮ góc lái yên (lọc rung → kTurnAngleHoldMs).
            if (sample_side < 0) {
                g_turn_pre_side = -1;
                g_turn_intent_t0 = 0;
            } else {
                if (sample_side != g_turn_pre_side) {
                    g_turn_pre_side = sample_side;
                    g_turn_intent_t0 = now;
                } else if (g_turn_intent_t0 == 0) {
                    g_turn_intent_t0 = now;
                }
                const uint32_t need = kTurnAngleHoldMs;
                if (g_turn_intent_t0 != 0 && (now - g_turn_intent_t0) >= need) {
                    g_turn_side = sample_side;                 // 0=L, 1=R; ĐÚNG bên OLED/test-mode
                    g_turn_active = true;
                    g_turn_seed = false;
                    float seed = fabsf(steerMapTurn);
                    if (seed < kTurnInitialYawDeg) seed = kTurnInitialYawDeg;
                    g_turn_yaw_int = seed;
                    g_turn_intent_t0 = 0;
                    g_turn_start_ms = now;
                    g_turn_last_ms = now;
                    LOG_I("AUTO", "TURN: muon re %s src=%s seed=%.1f gz=%.0f steer=%.1f map=%.1f rSide=%s aSide=%s thR=%.1f thA=%.1f spd=%.1f",
                          turn_side_name(g_turn_side),
                          "angle",
                          seed, gzTurn, g_steer_deg, steerMapTurn,
                          turn_side_name(rate_side), turn_side_name(angle_side),
                          rate_th, angle_th, spd);
                    g_turn_pre_side = -1;
                }
            }
        } else {
            // chưa đủ điều kiện đứng-yên → không chốt rẽ (chống rác)
            g_turn_pre_side = -1;
            g_turn_intent_t0 = 0;
        }
    } else {
        g_turn_gate_reason = 0;
        // RA nhả-quẹo: trả lái VỀ GIỮA (góc nhỏ + hết xoay) / shutdown / đủ nhanh (thu hẳn) /
        // nghiêng quá ngưỡng — ngưỡng THEO TỐC ĐỘ: đứng yên 6° (sắp đổ → chống lại NGAY);
        // đang lăn bánh 12° (nghiêng vào cua là bình thường, không được nhả chân giữa cua).
        float dt_turn = (g_turn_last_ms == 0) ? 0.01f : (now - g_turn_last_ms) * 0.001f;
        if (dt_turn < 0.001f) dt_turn = 0.001f;
        if (dt_turn > 0.10f)  dt_turn = 0.10f;
        g_turn_last_ms = now;
        g_turn_yaw_int = est_limit(g_turn_yaw_int + fabsf(gzTurn) * dt_turn, 60.0f);

        const bool min_hold_done = g_turn_start_ms != 0 && (now - g_turn_start_ms) >= kTurnMinHoldMs;
        const float steerMapTurn = g_steer_deg * kTurnSteerSign;
        int8_t active_rate_side = -1, active_angle_side = -1;
        float active_rate_th = 0.0f;
        float active_angle_th = 0.0f;
        steer_debug_side(gzTurn, steerMapTurn,
                         &active_rate_side, &active_angle_side,
                         &active_rate_th, &active_angle_th);
        const bool detector_center =
            active_angle_side < 0 && active_rate_side < 0 &&
            fabsf(steerMapTurn) < active_angle_th && fabsf(gzTurn) < active_rate_th &&
            fabsf(roll_now) < kTurnBlockRollDeg;
        const bool opposite_side = active_angle_side >= 0 && active_angle_side != g_turn_side;
        const bool turn_timeout =
            g_turn_start_ms != 0 && (now - g_turn_start_ms) >= kTurnMaxHoldMs;
        const float abort_deg = (spd < kTurnStillKmh) ? kTurnAbortRollDeg
                                                      : kTurnAbortRollMovingDeg;
        const bool likely_steering =
            active_angle_side == g_turn_side || active_rate_side == g_turn_side ||
            fabsf(gzTurn) >= kTurnFastGzDps;
        const bool roll_abort = !likely_steering && fabsf(roll_now) >= abort_deg;
        const bool imu_lost = !hw::imu_ok();   // MPU chết giữa chừng → thoát, hạ chân lại (an toàn)
        if ((min_hold_done && (detector_center || opposite_side)) || turn_timeout || shutdown_on ||
            !sf_zone_chong || roll_abort || imu_lost) {   // BƯỚC 7: rời vùng chống → StowFollow lo tiếp
            const float yaw_exit = g_turn_yaw_int;
            g_turn_active = false;
            g_turn_intent_t0 = 0;
            g_turn_yaw_int = 0.0f;
            g_turn_start_pos = 0.0f;
            g_turn_pre_side = -1;
            g_turn_start_ms = 0;
            g_turn_last_ms = 0;
            g_turn_cooldown_until = now + kTurnCooldownMs;
            LOG_I("AUTO", "TURN: ket thuc side=%s (yawSum=%.1f gz=%.0f raw=%.0f spd=%.1f roll=%.1f center=%d opp=%d timeout=%d)",
                  turn_side_name(g_turn_side), yaw_exit, gzTurn, gzRawTurn, spd, roll_now,
                  detector_center ? 1 : 0, opposite_side ? 1 : 0, turn_timeout ? 1 : 0);
        }
    }

    // BƯỚC 7 — cây lệnh theo NẤC sf (thay hysteresis nhị phân vDown/vUp cũ):
    //   nấc max (sf=0, spd_f nhanh)  → STOW: home + khóa.
    //   nấc 0  (sf=1, vùng CHỐNG)    → DEPLOY/TURN_RELEASE nguyên bản (đường đã test, không đổi).
    //   nấc giữa (0<sf<1)            → STOW_FOLLOW: bám sf×mốc − nhấc_quẹo (chống nhấp nhả 3 tầng).
    AutoCmd cmd;
    if      (shutdown_on)                       cmd = AutoCmd::Stow;
    else if (g_sf_level >= kStowStepCount)      cmd = AutoCmd::Stow;
    else if (kAutoStep1TurnAssistEnabled && g_turn_active && sf_zone_chong)
                                                cmd = AutoCmd::TurnRelease;
    else if (sf_zone_chong)                     cmd = AutoCmd::Deploy;   // chậm/dừng: hạ + cân bằng
    else                                        cmd = AutoCmd::StowFollow;

    if (cmd != g_auto_cmd) {                            // đổi lệnh → reset chu trình con
        if (cmd == AutoCmd::Deploy) {
            // Vừa NHẢ-QUẸO xong → chỉ hạ LẠI chân vừa nhấc (chân kia vẫn chống) — nhanh hơn hẳn
            // làm lại cả chu trình LOWER, và không đụng chân đang đỡ xe.
            if (g_auto_cmd == AutoCmd::TurnRelease && g_turn_side >= 0 && g_bal_base_ok)
                deploy_replant(turn_release_actuator_index(g_turn_side), now);
            else
                auto_reset();   // gồm RE-CONTACT từ StowFollow: LOWER dò-chạm lại địa hình MỚI
        } else if (cmd == AutoCmd::Stow) {
            home_reset(now);
        } else if (cmd == AutoCmd::TurnRelease) {
            g_turn_seed = false;
        } else if (cmd == AutoCmd::StowFollow) {
            g_follow_seed = false;             // seed target = pos hiện tại → vào nấc mượt
            g_follow_last_ms = 0;
        }
        g_auto_cmd = cmd;
        LOG_I("AUTO", "mode -> %s (spd=%.1f spdF=%.1f sf=%.2f VD=%.1f VU=%.1f steer=%.1f turn=%s shutdown=%d)",
              cmd == AutoCmd::Deploy ? "DEPLOY(ha)" :
              cmd == AutoCmd::Stow ? "STOW(thu)" :
              cmd == AutoCmd::TurnRelease ? "TURN_RELEASE" :
              cmd == AutoCmd::StowFollow ? "FOLLOW(nac)" : "HOLD",
              spd, g_spd_f, stow_sf(), v_down, v_up, g_steer_deg, turn_side_name(g_turn_side),
              shutdown_on ? 1 : 0);
    }

    if      (cmd == AutoCmd::Deploy) run_deploy(pwmL, pwmR, now);     // hạ + cân bằng
    else if (cmd == AutoCmd::Stow)   run_stow(pwmL, pwmR, now);       // thu về home + giữ lên
    else if (cmd == AutoCmd::TurnRelease) run_turn_release(pwmL, pwmR, now);
    else if (cmd == AutoCmd::StowFollow)  run_stow_follow(pwmL, pwmR, now);
    // Hold: pwm 0 (giữ nguyên vị trí, chờ đứng yên đủ lâu)
}

// ---------- Manual: tính pwm 1 bên từ jog/target + safety ----------
int16_t manual_pwm(sys::Side s, const Shared& sh) {
    const uint8_t i = sys::idx(s);
    const float pos = hw::pos_mm(s);
    const uint32_t now = millis();
    int16_t pwm = 0;

    // Thả nút jog → xoá latch kẹt (cho phép thử lại lần sau).
    if (!sh.jog_on[i]) { g_stalled[i] = false; g_stall_t0[i] = 0; }

    if (sh.jog_on[i]) {
        pwm = (int16_t)(sh.jog_dir[i] * kJogPwm);
    } else if (sh.tgt_on[i]) {
        const float err = sh.tgt_mm[i] - pos;
        if (fabsf(err) > kPosDeadMm) {
            float p = kPosKp * err;
            const int16_t cap = (int16_t)cfg::get().cyl_max_pwm;
            if (p >  cap) p =  cap;
            if (p < -cap) p = -cap;
            pwm = (int16_t)p;
        }
    }

    // --- End-stop DUỖI theo POT (chỉ chặn khi duỗi hết hành trình trên) ---
    if (pwm > 0 && pos >= app_config::kCylStrokeMm - 0.5f) pwm = 0;   // đã duỗi hết
    // KHÔNG chặn RÚT theo POT: biến trở unit này hỏng ~25mm cuối (đọc 0mm sớm) →
    // cho rút TỚI HARD-STOP thật; quá dòng bên dưới sẽ cắt khi chạm đáy = home 0mm.

    // --- TỰ MỞ KHÓA khi NÂNG (RÚT) lên: mở chốt SỚM trước khi xi lanh ép vào khóa ---
    //   Điều kiện: đang có ý định RÚT lên + vị trí <= kAutoUnlockMm + khóa còn ĐÓNG + chưa kích.
    //   CHỈ khi rút (intent), KHÔNG khi hạ. Solenoid tự duy trì đến khi khóa mở (update_lock).
    const bool intent_up = sh.jog_on[i]   ? (sh.jog_dir[i] < 0)
                         : sh.tgt_on[i]   ? (sh.tgt_mm[i] < pos - kPosDeadMm)
                                          : false;
    if (intent_up && pos <= app_config::kAutoUnlockMm[i]
        && hw::lock_closed(s) && !hw::sol_is_open(s)) {
        hw::sol_request(s, true);   // kích mở khóa tự động (chỉ start khi khóa đang đóng)
    }

    // --- BẢO VỆ KẸT KHÓA (mềm): jog mà |dòng| cao liên tục → dừng + latch + ghi sự kiện.
    //     Bắt cả: nâng xilanh đụng chốt khóa (kẹt), và chạm hard-stop khi rút về home.
    if (sh.jog_on[i] && pwm != 0 && !g_stalled[i]) {
        const float ia = fabsf(hw::current_a(s));
        if (ia >= kStallAmp) {
            if (g_stall_t0[i] == 0) g_stall_t0[i] = now;
            else if (now - g_stall_t0[i] >= kStallMs) {
                g_stalled[i] = true;
                LOG_W("EVT", "STALL side=%c dir=%s pos=%.1fmm i=%.2fA -> AUTO-STOP (bao ve khoa)",
                      i == 0 ? 'L' : 'R', sh.jog_dir[i] < 0 ? "UP/rut" : "DOWN/duoi",
                      pos, hw::current_a(s));
            }
        } else {
            g_stall_t0[i] = 0;   // dòng tụt → reset bộ đếm
        }
    }
    if (g_stalled[i]) pwm = 0;   // giữ dừng tới khi thả nút (xoá latch ở đầu hàm)

    // --- Safety quá dòng (ACS712) hard-stop (backstop ~7A) ---
    if (hw::over_current(s)) { pwm = 0; g_cyl_fault[i] = true; }
    else                       g_cyl_fault[i] = false;

    return pwm;
}

// ---------- Sự kiện THU THẬP: in vị trí CHÍNH XÁC khi đổi trạng thái khóa/solenoid ----------
void collection_events() {
    for (uint8_t i = 0; i < sys::kSideCount; ++i) {
        const sys::Side s = (sys::Side)i;
        const bool lk = hw::lock_closed(s);
        if (lk != g_prev_lock[i]) {
            g_prev_lock[i] = lk;
            LOG_I("EVT", "LOCK side=%c %s @ pos=%.1fmm raw=%u i=%.2fA",
                  i == 0 ? 'L' : 'R', lk ? "DONG (gai khoa)" : "HO (nha khoa)",
                  hw::pos_mm(s), hw::pot_raw(s), hw::current_a(s));
        }
        const bool so = hw::sol_is_open(s);
        if (so != g_prev_sol[i]) {
            g_prev_sol[i] = so;
            LOG_I("EVT", "SOL  side=%c %s @ pos=%.1fmm i=%.2fA",
                  i == 0 ? 'L' : 'R', so ? "KICH (bat dau mo)" : "tat",
                  hw::pos_mm(s), hw::current_a(s));
        }
    }
}

void publish_status(sys::ControlState st, bool armed_, bool block) {
    portENTER_CRITICAL(&g_mux);
    g_sh.state = st; g_sh.armed = armed_; g_sh.diag_block = block;
    g_sh.fault_level = g_fault_level; g_sh.fault_reason = g_fault_reason;
    portEXIT_CRITICAL(&g_mux);
}

// ---------- ARM self-test (chạy trên Core 0). THE_END: dễ ARM ----------
// Chỉ CHẶN khi: nút dừng khẩn đang nhấn, hoặc MPU không phản hồi.
// Trả số reason; điền chuỗi "r1,r2" vào out.
int arm_self_test(char* out, size_t cap) {
    out[0] = '\0';
    int n = 0;
    auto add = [&](const char* r) {
        if (n) strncat(out, ",", cap - strlen(out) - 1);
        strncat(out, r, cap - strlen(out) - 1);
        ++n;
    };
    if (hw::shutdown_pressed()) add("SHUTDOWN_SW_PRESSED");
    if (!hw::imu_ok())          add("MPU_NOT_OK");
    return n;
}

// ---------- DIA: gửi khung DIAG,BEGIN..END (khớp app diagnostic_report.dart) ----------
void send_diag() {
    char b[96];
    comms::bt_println("DIAG,BEGIN");
    snprintf(b, sizeof(b), "DIAG,I2C,MPU6050,0x68,%s", hw::imu_ok() ? "OK" : "FAILED");        comms::bt_println(b);
    snprintf(b, sizeof(b), "DIAG,I2C,TCA9548A,0x70,%s", tof::tca_present() ? "OK" : "FAILED"); comms::bt_println(b);
    snprintf(b, sizeof(b), "DIAG,IMU,ANGLE,roll=%.1f,pitch=%.1f,%s",
             hw::imu_roll(), hw::imu_pitch(), hw::imu_ok() ? "OK" : "DEGRADED");               comms::bt_println(b);
    snprintf(b, sizeof(b), "DIAG,ADC,POT_L,raw=%u,mm=%.1f,OK",
             hw::pot_raw(sys::Side::Left),  hw::pos_mm(sys::Side::Left));                       comms::bt_println(b);
    snprintf(b, sizeof(b), "DIAG,ADC,POT_R,raw=%u,mm=%.1f,OK",
             hw::pot_raw(sys::Side::Right), hw::pos_mm(sys::Side::Right));                      comms::bt_println(b);
    snprintf(b, sizeof(b), "DIAG,ADC,ACS_L,amp=%.2f,%s",
             hw::current_a(sys::Side::Left),  hw::over_current(sys::Side::Left)  ? "FAILED" : "OK"); comms::bt_println(b);
    snprintf(b, sizeof(b), "DIAG,ADC,ACS_R,amp=%.2f,%s",
             hw::current_a(sys::Side::Right), hw::over_current(sys::Side::Right) ? "FAILED" : "OK"); comms::bt_println(b);
    snprintf(b, sizeof(b), "DIAG,ADC,BAT,v=%.2f,%s",
             hw::battery_v(), (hw::battery_v() > 9.0f && hw::battery_v() < 14.8f) ? "OK" : "DEGRADED"); comms::bt_println(b);
    snprintf(b, sizeof(b), "DIAG,DI,SHUTDOWN,%s", hw::shutdown_pressed() ? "PRESSED" : "RELEASED"); comms::bt_println(b);
    snprintf(b, sizeof(b), "DIAG,DI,LOCK_L,%s", hw::lock_closed(sys::Side::Left)  ? "LOCKED" : "OPEN"); comms::bt_println(b);
    snprintf(b, sizeof(b), "DIAG,DI,LOCK_R,%s", hw::lock_closed(sys::Side::Right) ? "LOCKED" : "OPEN"); comms::bt_println(b);
    { tof::Reading l = tof::get(sys::Side::Left), r = tof::get(sys::Side::Right);
      snprintf(b, sizeof(b), "DIAG,TOF,L,mm=%u,%s", l.mm, l.ok ? "OK" : "FAILED"); comms::bt_println(b);
      snprintf(b, sizeof(b), "DIAG,TOF,R,mm=%u,%s", r.mm, r.ok ? "OK" : "FAILED"); comms::bt_println(b); }
    snprintf(b, sizeof(b), "DIAG,STATE,fsm=%u,fault_lvl=0,armed=%d,reason=ok",
             (unsigned)state(), armed() ? 1 : 0);                                              comms::bt_println(b);
    // ARM eligibility
    char reasons[64];
    const int nf = arm_self_test(reasons, sizeof(reasons));
    if (nf == 0) comms::bt_println("DIAG,ARM,OK");
    else { snprintf(b, sizeof(b), "DIAG,ARM,FAIL,count=%d,%s", nf, reasons); comms::bt_println(b); }
    comms::bt_println("DIAG,END");
}

// ---------- CHẨN ĐOÁN MỨC LỖI (mỗi tick) — BẢO THỦ: chỉ báo lỗi RÕ RÀNG, không "thông minh quá" ----------
//  Triết lý: mỗi chức năng tới hạn đã có ≥2 nguồn (dò chạm ToF/POT/dòng; nghiêng ToF/MPU) → mất 1
//  cảm biến KHÔNG làm kẹt hệ thống, chỉ HẠ MỨC + đổi hành vi nhẹ. Chỉ FAULT khi mất hẳn an toàn.
void compute_fault(uint32_t now) {
    const bool  imu  = hw::imu_ok();
    const bool  tofL = tof::get(sys::Side::Left).ok;
    const bool  tofR = tof::get(sys::Side::Right).ok;
    const bool  overL = hw::over_current(sys::Side::Left);
    const bool  overR = hw::over_current(sys::Side::Right);
    const float bat   = hw::battery_v();

    // TỰ PHỤC HỒI I2C (giống ToF): MPU mất liên tiếp đủ lâu → thử cứu, có backoff.
    //  - Nếu BUS kẹt cứng (1 slave ghim SDA thấp do brownout/EMI) → mọi giao dịch fail → đập 9 xung
    //    SCL gỡ bus (cũng gỡ latch g_i2c_bus_ok) TRƯỚC, rồi mới re-init MPU.
    //  - Nếu chỉ MPU chết (bus còn sống) → chỉ cần re-init MPU. ToF tự re-init ở tof::tick.
    if (!imu) {
        if (g_imu_bad_count < 0xFFFF) ++g_imu_bad_count;
        if (g_imu_bad_count >= kImuBadReinit && now - g_imu_reinit_ms >= g_imu_backoff_ms) {
            g_imu_reinit_ms = now;
            // MPU mất LÂU (đã qua debounce imu_ok + đếm 300ms) → gỡ bus (đập 9 xung SCL, vô hại nếu
            // bus đang OK) rồi re-init MPU. BACKOFF LŨY TIẾN: MPU tuột dây hẳn mà cứ 3s đập bus 1 lần
            // sẽ làm ToF/OLED giật theo ("các i2c chập chờn") → giãn dần 3s→30s, MPU sống lại thì reset.
            LOG_W("fault", "MPU mat lau -> bus-recover + re-init MPU (thu lai sau %lums)",
                  (unsigned long)g_imu_backoff_ms);
            hw::i2c_bus_recover();
            hw::imu_init();
            if (g_imu_backoff_ms < 30000) g_imu_backoff_ms *= 2;
        }
    } else {
        g_imu_bad_count = 0;
        g_imu_backoff_ms = kImuReinitBackoffMs;
    }

    sys::FaultLevel lv = sys::FaultLevel::Ok;
    const char* rs = "OK";
    // FAULT — mất hẳn khả năng vận hành an toàn (không tư thế / kẹt cả 2 bên).
    if      (!imu && !(tofL && tofR)) { lv = sys::FaultLevel::Fault; rs = "NO_ATTITUDE"; }
    else if (overL && overR)          { lv = sys::FaultLevel::Fault; rs = "OVERCURRENT"; }
    // LIMP — mất cảm biến tới hạn nhưng còn dự phòng / pin yếu (thu hẹp, vẫn an toàn).
    else if (!imu)                    { lv = sys::FaultLevel::Limp;  rs = "MPU_LOST"; }   // còn ToF cho nghiêng
    else if (bat > 1.0f && bat < app_config::kBatLimpV) { lv = sys::FaultLevel::Limp; rs = "BAT_LOW"; }
    else if (overL || overR)          { lv = sys::FaultLevel::Limp;  rs = overL ? "OVERCUR_L" : "OVERCUR_R"; }
    // DEGRADED — mất dự phòng, vẫn đủ chức năng (dùng đường dự phòng đã có sẵn).
    else if (!tofL && !tofR)          { lv = sys::FaultLevel::Degraded; rs = "TOF_LOST"; }
    else if (!tofL)                   { lv = sys::FaultLevel::Degraded; rs = "TOF_L"; }
    else if (!tofR)                   { lv = sys::FaultLevel::Degraded; rs = "TOF_R"; }

    if (lv != g_fault_level)
        LOG_W("fault", "muc loi -> %u (%s)", (unsigned)lv, rs);
    g_fault_level = lv;
    g_fault_reason = rs;
}
}  // namespace

// ================================ public ===================================
void init() {
    estcal_load();   // nạp hiệu chỉnh góc chuẩn từ NVS (tof_off, pitch_off, gain lái)
    publish_status(sys::ControlState::SafeBoot, false, true);
}

bool steer_check_mode() { return kSteerCheckMode; }

sys::ControlState state() {
    portENTER_CRITICAL(&g_mux); auto s = g_sh.state; portEXIT_CRITICAL(&g_mux); return s;
}
bool armed() {
    portENTER_CRITICAL(&g_mux); bool a = g_sh.armed; portEXIT_CRITICAL(&g_mux); return a;
}
sys::FaultLevel fault_level() {
    portENTER_CRITICAL(&g_mux); auto f = g_sh.fault_level; portEXIT_CRITICAL(&g_mux); return f;
}
const char* fault_reason() {
    portENTER_CRITICAL(&g_mux); const char* r = g_sh.fault_reason; portEXIT_CRITICAL(&g_mux); return r;
}
uint16_t tof_display_mm(sys::Side s) {
    const tof::Reading l = tof::get(sys::Side::Left);
    const tof::Reading r = tof::get(sys::Side::Right);
    const float half = 0.5f * g_cal.tof_off;
    if (l.ok && r.ok) {
        const float left_mm = (float)l.mm - half;
        const float right_mm = (float)r.mm + half;
        if (fabsf(left_mm - right_mm) <= 5.0f) {
            float avg = 0.5f * (left_mm + right_mm);
            if (avg < 0.0f) avg = 0.0f;
            if (avg > 2000.0f) avg = 2000.0f;
            return (uint16_t)(avg + 0.5f);
        }
    }
    const tof::Reading one = (s == sys::Side::Left) ? l : r;
    if (!one.ok) return one.mm;
    // Chi hien thi/bao cao: chia deu offset co khi de L/R bang nhau TAI TU THE ZERO.
    // Khong ep trung binh hai ben, de khi than xe nghieng thi tofL/tofR van tach ra dung thuc te.
    // Dieu khien van dung tof::get() goc + g_cal.tof_off, tranh lam sai terrain/contact logic.
    float mm = (float)one.mm + (s == sys::Side::Left ? -half : half);
    if (mm < 0.0f) mm = 0.0f;
    if (mm > 2000.0f) mm = 2000.0f;
    return (uint16_t)(mm + 0.5f);
}
float pitch_deg() {
    // Khi chua seed duoc mau pitch sach (vi vua zero/reboot ma co lai dang xoay),
    // van tra gia tri dang giu thay vi dua pitch MPU bi nhiem lai ra app/safety.
    return g_body_pitch;
}
float body_roll_deg() { return g_body_roll; }   // nghiêng THÂN cho OLED (đọc float, đủ cho hiển thị)
float speed_filt_kmh() { return g_spd_f; }      // tốc độ đã lọc EMA — OLED + telemetry (public)
SteerDebug steer_debug() {
    SteerDebug d;
    d.imu_roll_deg = hw::imu_roll();
    d.body_roll_deg = g_body_roll;
    d.lean_tof_deg = g_lean_tof;
    d.steer_deg = g_steer_deg;
    d.steer_mapped_deg = g_steer_deg * kTurnSteerSign;
    d.gz_raw_dps = hw::imu_yaw_rate() - g_gz_bias;
    d.gz_mapped_dps = d.gz_raw_dps * kTurnSteerSign;
    d.side = steer_debug_side(d.gz_mapped_dps, d.steer_mapped_deg,
                              &d.rate_side, &d.angle_side,
                              &d.rate_threshold_dps, &d.angle_threshold_deg);
    d.moving = g_steer_moving;
    d.steering = g_steering;
    d.imu_ok = hw::imu_ok();
    d.tof_l_ok = tof::get(sys::Side::Left).ok;
    d.tof_r_ok = tof::get(sys::Side::Right).ok;
    return d;
}
uint8_t turn_assist() {
    // MỘT NGUỒN CHÂN LÝ: OLED/test dùng cùng bộ phân loại steer_debug_side() với AUTO.
    // nó tính riêng từ gz tức thời nên hay LỆCH với chân thật → "hiển thị trái mà rút phải".
    return (g_sh.auto_mode && g_auto_cmd == AutoCmd::TurnRelease && g_turn_side >= 0)
         ? (uint8_t)(g_turn_side + 1) : 0;
}
AutoDebug auto_debug() {
    AutoDebug d;
    portENTER_CRITICAL(&g_mux);
    d.auto_mode = g_sh.auto_mode;
    portEXIT_CRITICAL(&g_mux);
    d.deploy = (g_auto_cmd == AutoCmd::Deploy);
    d.balance = d.deploy && (g_auto_phase == AutoPhase::Balance);
    d.stow = (g_auto_cmd == AutoCmd::Stow);
    d.turn_release = (g_auto_cmd == AutoCmd::TurnRelease);
    d.grounded_l = g_grounded[0];
    d.grounded_r = g_grounded[1];
    d.hold = g_bal_hold;
    d.slope_block = g_slope_block;
    d.turn_ready = (g_turn_gate_reason == 0);
    d.turn_gate = g_turn_gate_reason;
    d.follow = (g_auto_cmd == AutoCmd::StowFollow);
    d.brake_fast = (g_brake_until != 0);
    d.sf_pct = (uint8_t)lroundf(stow_sf() * 100.0f);
    d.spd_f_kmh = g_spd_f;
    d.target_l_mm = g_bal_target[0];
    d.target_r_mm = g_bal_target[1];
    d.req_l = g_req[0];
    d.req_r = g_req[1];
    return d;
}

// ----------------------------- Core 1: tick --------------------------------
void tick(uint32_t now_ms) {
    // 1) Đọc cảm biến + ToF + cập nhật khóa solenoid.
    hw::update_sensors();
    tof::tick(now_ms);
    hw::update_lock();

    // 1a) Ước lượng nghiêng THÂN + góc lái (fusion ToF+MPU) — chạy MỖI tick để AUTO & app
    //     dùng chung 1 giá trị. Chạy cả khi chưa ARM (app mô phỏng vẫn cập nhật).
    estimate_update(now_ms);

    // 1a'') Lọc EMA tốc độ Hall MỖI tick → g_spd_f mượt dùng chung OLED + telemetry + nấc.
    speed_filter_tick(now_ms);

    // 1a') Chẩn đoán mức lỗi (OK/DEGRADED/LIMP/FAULT) + MPU tự phục hồi. Tính TRƯỚC điều khiển
    //      để boot-auto-ARM và xử lý xuống cấp dùng được ngay tick này.
    compute_fault(now_ms);

    // 1b) Thu thập: in sự kiện đổi trạng thái khóa/solenoid kèm vị trí chính xác.
    collection_events();

    // 2) Lấy snapshot request + xử lý arm_req / calib (Core 0 set).
    Shared sh;
    portENTER_CRITICAL(&g_mux);
    sh = g_sh;
    const uint8_t arm_req = g_sh.arm_req; g_sh.arm_req = 0;
    const bool req_calib  = g_sh.req_calib; g_sh.req_calib = false;
    portEXIT_CRITICAL(&g_mux);

    if (kSteerCheckMode && sh.auto_mode) {
        sh.auto_mode = false;
        portENTER_CRITICAL(&g_mux);
        g_sh.auto_mode = false;
        portEXIT_CRITICAL(&g_mux);
    }

    sys::ControlState st = sh.state;
    bool armed_ = sh.armed;

    // Re-calib IMU: CHO PHÉP cả khi đã ARM (user bấm nút CAL trên app). Dừng xi lanh
    // + giữ xe đứng yên ~0.6s để hiệu chuẩn chuẩn (hàm blocking ~600ms).
    if (req_calib) { hw::cyl_stop_all(); hw::imu_recalibrate(); }

    // ARM/DISARM transition (do Core 0 đã self-test xong).
    if (arm_req == 1 || arm_req == 2) {            // arm / force_arm
        st = sys::ControlState::Manual; armed_ = true;
        hw::cyl_enable_all(true);
        LOG_I("fsm", "→ MANUAL (armed%s)", arm_req == 2 ? ", FORCED" : "");
    } else if (arm_req == 3) {                      // disarm
        st = sys::ControlState::SafeBoot; armed_ = false;
        portENTER_CRITICAL(&g_mux); g_sh.auto_mode = false; portEXIT_CRITICAL(&g_mux);
        hw::cyl_stop_all(); hw::cyl_enable_all(false);
        hw::sol_request(sys::Side::Left, false); hw::sol_request(sys::Side::Right, false);
        estimate_reset();   // reset ước lượng → lần ARM sau seed lại nghiêng thân từ cảm biến hiện tại
        LOG_I("fsm", "→ SAFE_BOOT (disarmed)");
    }

    // 2b) BOOT TỰ ĐỘNG: sau khi calib IMU xong (~2.5s), nếu MỌI THỨ AN TOÀN → tự ARM + vào AUTO
    //     luôn (yêu cầu chủ dự án). LỖI THỰC TẾ 2026-06-11: lúc đúng 2.5s pin (EMA từ 0V) và ToF
    //     (chưa có mẫu đầu) CHƯA init xong → fault thoáng qua BAT_LOW/TOF_LOST → bản cũ chỉ thử
    //     1 LẦN rồi bỏ vĩnh viễn → không bao giờ vào AUTO. Sửa: THỬ LẠI MỖI TICK tới khi đủ điều
    //     kiện (cảm biến ổn là vào ngay); user gửi ARM/DISARM tay thì nhường, ngừng tự động.
    if (arm_req != 0) g_boot_checked = true;            // user can thiệp tay → thôi auto-ARM
    if (kBootAutoArmEnabled && !kSteerCheckMode && !g_boot_checked && now_ms >= kBootAutoArmMs && !armed_) {
        char rs[64];
        const int nf = arm_self_test(rs, sizeof(rs));
        // Cho ARM cả khi DEGRADED (vd mất 1 ToF — chuyện thường với VL53L0X trái): dò chạm còn
        // dòng + kẹt vị trí dự phòng, "mất 1 cảm biến KHÔNG kẹt hệ thống". Chỉ chặn LIMP/FAULT.
        const bool fault_ok = g_fault_level == sys::FaultLevel::Ok ||
                              g_fault_level == sys::FaultLevel::Degraded;
        if (nf == 0 && fault_ok && !hw::shutdown_pressed()) {
            g_boot_checked = true;
            st = sys::ControlState::Manual; armed_ = true;
            hw::cyl_enable_all(true);
            portENTER_CRITICAL(&g_mux); g_sh.armed = true; g_sh.auto_mode = true; portEXIT_CRITICAL(&g_mux);
            sh.auto_mode = true;   // để nhánh AUTO chạy NGAY tick này
            LOG_I("fsm", "BOOT: tu dong ARM + vao AUTO (self-test OK, fault OK, t=%lums)",
                  (unsigned long)now_ms);
        } else if (now_ms - g_boot_wait_dbg_ms >= 3000) {
            g_boot_wait_dbg_ms = now_ms;
            LOG_W("fsm", "BOOT: cho du dieu kien auto-ARM (loi='%s' fault=%u(%s) shutdown=%d)...",
                  nf ? rs : "-", (unsigned)g_fault_level, g_fault_reason,
                  hw::shutdown_pressed() ? 1 : 0);
        }
    }

    // 3) Công tắc shutdown (gạt, giữ trạng thái):
    //    - AUTO: KHÔNG xử lý ở đây — control_auto đọc công tắc & tự THU chân khi BẬT (nút chủ thu/thả).
    //    - MANUAL: dừng khẩn (ngắt actuator).
    if (hw::shutdown_pressed() && armed_ && !sh.auto_mode) {
        st = sys::ControlState::Shutdown; armed_ = false;
        hw::cyl_stop_all(); hw::cyl_enable_all(false);
        LOG_W("fsm", "SHUTDOWN: nut dung khan (manual)");
    }

    // 4) Tính & xuất điều khiển.
    g_req[0] = g_req[1] = 0;

    // FAULT → KHÔNG để hệ KẸT CỨNG: tự rời AUTO, nhưng VẪN cho điều khiển TAY (để app rút chân/gỡ lỗi).
    if (g_fault_level == sys::FaultLevel::Fault && armed_ && sh.auto_mode) {
        portENTER_CRITICAL(&g_mux); g_sh.auto_mode = false; portEXIT_CRITICAL(&g_mux);
        sh.auto_mode = false;
    }

    const bool can_run = armed_ && st != sys::ControlState::Shutdown
                                && st != sys::ControlState::SafeBoot;

    // Cạnh bật AUTO → reset chu trình (bắt đầu ở HOLD, chờ xe đứng yên đủ lâu mới hạ).
    if (sh.auto_mode != g_prev_auto) {
        auto_reset(); g_auto_cmd = AutoCmd::Hold;
        g_prev_auto = sh.auto_mode;
    }

    if (can_run && sh.auto_mode) {                 // ===== AUTO (nút chủ shutdown + tốc độ) =====
        int16_t pl, pr; control_auto(pl, pr, now_ms);
        // LIMP → hạ trần PWM cho an toàn (mất 1 cảm biến tới hạn / pin yếu) — vẫn chạy, chỉ chậm/nhẹ hơn.
        if (g_fault_level == sys::FaultLevel::Limp) {
            pl = (int16_t)constrain((int)pl, -(int)kLimpPwmCap, (int)kLimpPwmCap);
            pr = (int16_t)constrain((int)pr, -(int)kLimpPwmCap, (int)kLimpPwmCap);
        }
        g_req[0] = pl; g_req[1] = pr;
        hw::cyl_drive(sys::Side::Left,  pl);
        hw::cyl_drive(sys::Side::Right, pr);
        if (g_auto_cmd == AutoCmd::Deploy)
            st = (g_auto_phase == AutoPhase::Lower) ? sys::ControlState::ParkingAssist
                                                    : sys::ControlState::BalancingActive;
        else if (g_auto_cmd == AutoCmd::TurnRelease)
            st = sys::ControlState::Homing;
        else if (g_auto_cmd == AutoCmd::StowFollow)
            st = sys::ControlState::Riding;            // BƯỚC 7: đang chạy, chân bám nấc theo tốc độ
        else if (g_auto_cmd == AutoCmd::Stow)
            st = (g_home_done[0] && g_home_done[1])
                     ? (hw::speed_kmh() >= cfg::get().v_up_kmh ? sys::ControlState::Riding
                                                                : sys::ControlState::Standby)
                     : sys::ControlState::Homing;
        else st = sys::ControlState::Standby;       // Hold
    } else if (can_run) {                          // ===== MANUAL (kể cả khi FAULT: cho app gỡ chân) =====
        st = (g_fault_level == sys::FaultLevel::Fault) ? sys::ControlState::Fault
                                                       : sys::ControlState::Manual;
        for (uint8_t i = 0; i < sys::kSideCount; ++i) {
            const sys::Side s = (sys::Side)i;
            g_req[i] = manual_pwm(s, sh);
            hw::cyl_drive(s, g_req[i]);
        }
    } else {                                       // chưa ARM / shutdown / safeboot
        hw::cyl_stop_all();
        auto_reset();
        // BƯỚC 7: KHÔNG reset bộ lọc tốc độ (g_spd_f chạy LUÔN cho OLED/app). Chỉ xoá lịch sử
        // phanh + nấc để vào lại AUTO không bị "phanh gấp" giả từ phiên cũ.
        g_spdf_hist_i = 0;
        g_spdf_hist_full = false;
        g_spdf_hist_ms = 0;
        g_brake_until = 0;
        g_sf_level = 0;
        g_stow_dir = -1;                    // vào lại AUTO: ưu tiên hạ (chống) khi còn chậm
        g_stow_peak = g_spd_f;              // seed khóa chiều = tốc độ hiện tại (không "đảo chiều" giả)
        g_stow_trough = g_spd_f;
        g_turn_lift_mm = 0.0f;
    }

    // 5) Build telemetry snapshot → comms.
    comms::TelemetrySnapshot t;
    t.speed_kmh   = hw::speed_kmh();
    t.roll_deg    = hw::imu_roll();
    t.pitch_deg   = pitch_deg();   // pitch than da bu offset + sai lech do xoay co lai
    t.yaw_deg     = 0.0f;
    t.roll_rate   = hw::imu_roll_rate();
    t.yaw_rate_dps = hw::imu_yaw_rate();   // gz (°/s) — để app tích phân hiển thị góc xoay (mô phỏng IMU)
    t.pos_l_mm    = hw::pos_mm(sys::Side::Left);
    t.pos_r_mm    = hw::pos_mm(sys::Side::Right);
    t.sol_l_open  = hw::sol_is_open(sys::Side::Left);
    t.sol_r_open  = hw::sol_is_open(sys::Side::Right);
    t.lock_l_closed = hw::lock_closed(sys::Side::Left);
    t.lock_r_closed = hw::lock_closed(sys::Side::Right);
    t.state       = st;
    t.shutdown_pressed = hw::shutdown_pressed();
    t.battery_v   = hw::battery_v();
    t.target_l_mm = sh.tgt_on[0] ? sh.tgt_mm[0] : t.pos_l_mm;
    t.target_r_mm = sh.tgt_on[1] ? sh.tgt_mm[1] : t.pos_r_mm;
    t.current_l_amp = hw::current_a(sys::Side::Left);
    t.current_r_amp = hw::current_a(sys::Side::Right);
    t.current_amp_max = fmaxf(fabsf(t.current_l_amp), fabsf(t.current_r_amp));
    t.pot_l_raw   = hw::pot_raw(sys::Side::Left);
    t.pot_r_raw   = hw::pot_raw(sys::Side::Right);
    t.motor_l_duty = hw::cyl_duty(sys::Side::Left);
    t.motor_r_duty = hw::cyl_duty(sys::Side::Right);
    t.cyl_fault_l = g_cyl_fault[0];
    t.cyl_fault_r = g_cyl_fault[1];
    t.armed       = armed_;
    t.auto_ok     = sh.auto_mode;
    t.mpu_ok      = hw::imu_ok();
    t.over_l      = hw::over_current(sys::Side::Left);
    t.over_r      = hw::over_current(sys::Side::Right);
    t.diag_block  = (st == sys::ControlState::SafeBoot);
    { tof::Reading l = tof::get(sys::Side::Left), r = tof::get(sys::Side::Right);
      t.tof_l_mm = tof_display_mm(sys::Side::Left);
      t.tof_r_mm = tof_display_mm(sys::Side::Right);
      t.tof_ok_l = l.ok; t.tof_ok_r = r.ok;
      t.tca_ok = l.ok || r.ok; t.tof_fault = tof::fault_mask(); }
    t.fault_level = g_fault_level;     // mức lỗi THẬT (thay hard-code) — app hiển thị màu/cảnh báo
    t.fault_reason = g_fault_reason;
    t.slope_warn = g_slope_block;      // đang chặn hạ chân vì quá dốc/nghiêng (chống lật)
    // Estimator (nghiêng thân + góc lái) — app mô phỏng vẽ thẳng từ đây.
    t.body_roll_deg = g_body_roll;
    t.steer_deg     = g_steer_deg;
    t.lean_tof_deg  = g_lean_tof;
    t.steering      = g_steering;
    // Field 54: nhả-quẹo đang chạy (0=không, 1=nhấc TRÁI, 2=nhấc PHẢI) — app hiện chip trạng thái.
    t.turn_assist   = (sh.auto_mode && g_auto_cmd == AutoCmd::TurnRelease && g_turn_side >= 0)
                    ? (uint8_t)(g_turn_side + 1) : 0;
    // Fields 55..61 (thu thập dữ liệu + tối ưu BT):
    t.fw_ms          = now_ms;                                   // mốc thời gian firmware (trục thời gian chuẩn)
    t.seq            = ++g_telem_seq;                            // số thứ tự gói (phát hiện rớt)
    t.speed_filt_kmh = g_spd_f;                                  // tốc độ đã lọc EMA (= OLED)
    t.sf_pct         = (uint8_t)lroundf(stow_sf() * 100.0f);     // % chống theo nấc
    const bool follow_or_turn =
        sh.auto_mode && (g_auto_cmd == AutoCmd::TurnRelease || g_auto_cmd == AutoCmd::StowFollow);
    t.turn_lift_mm   = follow_or_turn ? g_turn_lift_mm : 0.0f;   // lift bên cua (0 khi không cua)
    t.auto_cmd       = sh.auto_mode ? (uint8_t)g_auto_cmd : 0;   // 0..4 (Hold/Deploy/Stow/TurnRelease/Follow)
    t.brake_fast     = (g_brake_until != 0);                     // đang phanh gấp
    comms::capture(t);

    publish_status(st, armed_, t.diag_block);

    // 6) autodbg: log nhanh khi motor đang chạy để bắt được thời điểm vừa chạm.
    const bool motor_active_dbg =
        (t.motor_l_duty != 0) || (t.motor_r_duty != 0) || (g_req[0] != 0) || (g_req[1] != 0);
    const uint32_t dbg_period_ms = motor_active_dbg ? 50 : 400;
    if (now_ms - g_last_dbg_ms >= dbg_period_ms) {
        g_last_dbg_ms = now_ms;
        const tof::Reading raw_l = tof::get(sys::Side::Left);
        const tof::Reading raw_r = tof::get(sys::Side::Right);
        const float pitch_raw = hw::imu_pitch_raw() - g_cal.pitch_off;
        const float pitch_body = t.pitch_deg;
        LOG_I("autodbg",
              "st=%u tgtL=%.0f tgtR=%.0f posL=%.1f posR=%.1f reqL=%d reqR=%d "
              "appL=%d appR=%d iL=%.2f iR=%.2f roll=%.1f rF=%.1f gz=%.0f body=%.1f steer=%.1f pRaw=%.1f pit=%.1f lean=%.1f spd=%.1f bat=%.1f tofL=%u tofR=%u rawL=%u rawR=%u en=%d "
              "lkL=%d lkR=%d soL=%d soR=%d",
              (unsigned)st, t.target_l_mm, t.target_r_mm, t.pos_l_mm, t.pos_r_mm,
              g_req[0], g_req[1], t.motor_l_duty, t.motor_r_duty,
              t.current_l_amp, t.current_r_amp, t.roll_deg, hw::imu_roll_raw(), hw::imu_yaw_rate() - g_gz_bias,
              t.body_roll_deg, t.steer_deg, pitch_raw, pitch_body, t.lean_tof_deg,
              t.speed_kmh, t.battery_v,
              t.tof_l_mm, t.tof_r_mm, raw_l.mm, raw_r.mm, armed_ ? 1 : 0,
              (int)t.lock_l_closed, (int)t.lock_r_closed,
              (int)t.sol_l_open, (int)t.sol_r_open);
    }

    // Log riêng cho bước xác nhận trái/phải của ghi-đông. Khi vào AUTO step 1 thì tắt để log dễ đọc.
    if (kSteerCheckMode || kSteerRuntimeLogEnabled) {
        int8_t rs = -1, as = -1;
        float rth = 0.0f, ath = 0.0f;
        const float gz_raw = hw::imu_yaw_rate() - g_gz_bias;
        const float gz_map = gz_raw * kTurnSteerSign;
        const float steer_map = g_steer_deg * kTurnSteerSign;
        const int8_t side = steer_debug_side(gz_map, steer_map, &rs, &as, &rth, &ath);
        const bool active =
            side >= 0 || fabsf(gz_map) >= 4.0f || fabsf(steer_map) >= 1.0f || fabsf(g_body_roll) >= 1.0f;
        const uint32_t period = active ? 100 : 500;
        if (now_ms - g_steer_dbg_ms >= period) {
            g_steer_dbg_ms = now_ms;
            LOG_I("STEERDBG",
                  "side=%s rate=%s angle=%s gzRaw=%.1f gzMap=%.1f thR=%.1f steer=%.1f steerMap=%.1f thA=%.1f body=%.1f imu=%.1f lean=%.1f tofL=%d tofR=%d",
                  turn_side_name(side), turn_side_name(rs), turn_side_name(as),
                  gz_raw, gz_map, rth, g_steer_deg, steer_map, ath,
                  g_body_roll, hw::imu_roll(), g_lean_tof,
                  tof::get(sys::Side::Left).ok ? 1 : 0,
                  tof::get(sys::Side::Right).ok ? 1 : 0);
        }
    }
}

// --------------------------- Core 0: handle_command ------------------------
void handle_command(const comms::Command& c) {
    using K = comms::CmdKind;
    char lk[8]; to_lower(c.key, lk, sizeof(lk));
    const float v = c.value;
    const bool on = (v != 0.0f);

    switch (c.kind) {
        case K::ArmCmd:
            if (on) {                          // ARM:1
                char reasons[64];
                const int nf = arm_self_test(reasons, sizeof(reasons));
                if (nf == 0) {
                    portENTER_CRITICAL(&g_mux); g_sh.arm_req = 1; portEXIT_CRITICAL(&g_mux);
                    comms::bt_println("ARM,OK");
                } else {
                    char b[96]; snprintf(b, sizeof(b), "ARM,FAIL,count=%d,%s", nf, reasons);
                    comms::bt_println(b);
                }
            } else {                            // ARM:0
                portENTER_CRITICAL(&g_mux); g_sh.arm_req = 3; portEXIT_CRITICAL(&g_mux);
                comms::bt_println("ARM,DISARMED");
            }
            break;

        case K::ForceArm:
            portENTER_CRITICAL(&g_mux); g_sh.arm_req = 2; portEXIT_CRITICAL(&g_mux);
            comms::bt_println("ARM,FORCED_DEV");
            break;

        case K::ModeCmd:
            if (kSteerCheckMode && on) {
                portENTER_CRITICAL(&g_mux); g_sh.auto_mode = false; portEXIT_CRITICAL(&g_mux);
                comms::bt_println("ACK:STEER_CHECK_AUTO_BLOCKED");
            } else {
                portENTER_CRITICAL(&g_mux); g_sh.auto_mode = on; portEXIT_CRITICAL(&g_mux);
                comms::bt_println(on ? "ACK:MOD_AUTO (tu ha chan + can bang)" : "ACK:MOD_MANUAL");
            }
            break;

        // Jog tay HUỶ luôn target-hold (tgt_on=false): sau khi thả nút, xi-lanh
        // ĐỨNG YÊN tại chỗ vừa jog, KHÔNG tự rút về vị trí mục tiêu cũ (cpl/cpr).
        case K::JogCylLUp:   portENTER_CRITICAL(&g_mux); g_sh.jog_on[0]=on; g_sh.jog_dir[0]=-1; g_sh.tgt_on[0]=false; portEXIT_CRITICAL(&g_mux); break; // rút
        case K::JogCylLDown: portENTER_CRITICAL(&g_mux); g_sh.jog_on[0]=on; g_sh.jog_dir[0]=+1; g_sh.tgt_on[0]=false; portEXIT_CRITICAL(&g_mux); break; // duỗi
        case K::JogCylRUp:   portENTER_CRITICAL(&g_mux); g_sh.jog_on[1]=on; g_sh.jog_dir[1]=-1; g_sh.tgt_on[1]=false; portEXIT_CRITICAL(&g_mux); break;
        case K::JogCylRDown: portENTER_CRITICAL(&g_mux); g_sh.jog_on[1]=on; g_sh.jog_dir[1]=+1; g_sh.tgt_on[1]=false; portEXIT_CRITICAL(&g_mux); break;

        case K::CylTargetL: portENTER_CRITICAL(&g_mux); g_sh.tgt_on[0]=true; g_sh.tgt_mm[0]=v; g_sh.jog_on[0]=false; portEXIT_CRITICAL(&g_mux); break;
        case K::CylTargetR: portENTER_CRITICAL(&g_mux); g_sh.tgt_on[1]=true; g_sh.tgt_mm[1]=v; g_sh.jog_on[1]=false; portEXIT_CRITICAL(&g_mux); break;

        // LATCH theo cảm biến khóa: nút MỞ (MLO:1/MRO:1) KHỞI ĐỘNG kích; tín hiệu thả
        // (MLO:0/MRO:0) BỎ QUA → solenoid tự duy trì đến khi khóa bên đó mở (xem update_lock).
        // Nút KHÓA (MLC/MRC) = hủy kích thủ công. Trái/Phải độc lập.
        case K::SolenoidLOpen:  if (on) hw::sol_request(sys::Side::Left,  true);  break;
        case K::SolenoidLClose:         hw::sol_request(sys::Side::Left,  false); break;
        case K::SolenoidROpen:  if (on) hw::sol_request(sys::Side::Right, true);  break;
        case K::SolenoidRClose:         hw::sol_request(sys::Side::Right, false); break;

        case K::SetParam: cfg::set_float(lk, v); break;
        case K::LockCmd:  cfg::set_float(lk, v); break;   // ll/lr = lock_pos L/R (mm)

        case K::PotCalibLMin: cfg::set_pot_min(sys::Side::Left,  (uint16_t)v); break;
        case K::PotCalibLMax: cfg::set_pot_max(sys::Side::Left,  (uint16_t)v); break;
        case K::PotCalibRMin: cfg::set_pot_min(sys::Side::Right, (uint16_t)v); break;
        case K::PotCalibRMax: cfg::set_pot_max(sys::Side::Right, (uint16_t)v); break;

        case K::GetConfig: {
            char b[256];
            comms::format_cfg(b, sizeof(b));
            comms::bt_print(b);
            Serial.print(b);  // Cho phép chốt CFG sau test qua USB-Serial.
        } break;  // 28 truong, BT + USB
        case K::Diagnostic: send_diag(); break;
        case K::SaveCfg:   cfg::save();             comms::bt_println("ACK:SAVED");     break;
        case K::CalibImu:  portENTER_CRITICAL(&g_mux); g_sh.req_calib = true; portEXIT_CRITICAL(&g_mux);
                           comms::bt_println("ACK:IMU_CALIB"); break;
        case K::ResetCfg:  cfg::reset_to_defaults(); comms::bt_println("ACK:CFG_RESET"); break;
        case K::TofCalibrate: comms::bt_println("ACK:TOFCAL"); break;
        case K::AngleZero:     estcal_zero();        comms::bt_println("ACK:ANGLE_ZERO"); break;
        case K::SteerCenter:   estcal_steer_center(); comms::bt_println("ACK:STEER_CENTER"); break;
        case K::SteerCalLeft:  estcal_steer_left();  comms::bt_println("ACK:STEER_CAP1"); break;
        case K::SteerCalRight: estcal_steer_right(); comms::bt_println("ACK:STEER_CAP2"); break;
        case K::SteerBodyGain:
            estcal_set_body_gain(v);
            { char b[40]; snprintf(b, sizeof(b), "ACK:SBG,%.3f", g_cal.steer_body_k); comms::bt_println(b); }
            break;
        case K::SteerGainLeft:
            estcal_set_steer_gain(true, v);
            { char b[48]; snprintf(b, sizeof(b), "ACK:SGL,%.3f", g_cal.steer_gl); comms::bt_println(b); }
            break;
        case K::SteerGainRight:
            estcal_set_steer_gain(false, v);
            { char b[48]; snprintf(b, sizeof(b), "ACK:SGR,%.3f", g_cal.steer_gr); comms::bt_println(b); }
            break;

        case K::Unknown:
        default:
            { char b[48]; snprintf(b, sizeof(b), "SYS:UNKNOWN_CMD %.7s", c.key); comms::bt_println(b); }
            break;
    }
}

}  // namespace control
