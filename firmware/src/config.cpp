// ============================================================================
//  config.cpp  -  cfg:: tham số runtime, lưu NVS qua Arduino Preferences.
//  Boot: load NVS; thiếu key → dùng mặc định app_config::kDefault*.
//  App gửi CMD:KEY:VALUE → control::handle_command() gọi cfg::set_float().
// ============================================================================
#include "config.h"

#include <Arduino.h>
#include <Preferences.h>
#include <cstring>

#include "log.h"

namespace cfg {

namespace {
Preferences g_prefs;
Config      g_cfg{};
bool        g_open = false;

void load_defaults(Config& c) {
    c.kp = app_config::kDefaultKp;
    c.ki = app_config::kDefaultKi;
    c.kd = app_config::kDefaultKd;
    c.v_down_kmh = app_config::kDefaultVDownKmh;
    c.v_up_kmh   = app_config::kDefaultVUpKmh;
    c.stand_kmh       = app_config::kDefaultStandKmh;
    c.lift_start_kmh  = app_config::kDefaultLiftStartKmh;
    c.lift_end_kmh    = app_config::kDefaultLiftEndKmh;
    c.lower_start_kmh = app_config::kDefaultLowerStartKmh;
    c.steer_center_angle_deg = app_config::kDefaultSteerCenterAngleDeg;
    c.turn_angle_dead_deg    = app_config::kDefaultTurnAngleDeadDeg;
    c.turn_lift_gain_mm_deg  = app_config::kDefaultTurnLiftGainMmDeg;
    c.turn_lift_max_mm       = app_config::kDefaultTurnLiftMaxMm;
    c.turn_push_gain_mm_deg  = app_config::kDefaultTurnPushGainMmDeg;
    c.turn_push_max_mm       = app_config::kDefaultTurnPushMaxMm;
    c.turn_assist_max_kmh    = app_config::kDefaultTurnAssistMaxKmh;
    c.park_pos_mm   = app_config::kDefaultParkPos;
    c.lock_pos_l_mm = app_config::kDefaultLockPosL;
    c.lock_pos_r_mm = app_config::kDefaultLockPosR;
    c.roll_max_deg  = app_config::kDefaultRollMax;
    c.pitch_max_deg = app_config::kDefaultPitchMax;
    c.k_roll        = app_config::kDefaultKRoll;
    c.deadband_deg  = app_config::kDefaultDeadband;
    // Biến trở B10K TUYẾN TÍNH (thay A103 log): thu thực tế home raw≈0, hết hành trình raw≈4092,
    // ĐỔI ĐỀU suốt hành trình (hết vùng chết). App vẫn calib lại được qua PLm/PLM/PRm/PRM.
    c.pot_l_min = 0;  c.pot_l_max = 4092;
    c.pot_r_min = 0;  c.pot_r_max = 4092;
    c.cyl_max_pwm = app_config::kPwmMax;
}

// Đọc 1 float từ NVS, mặc định nếu chưa có.
float gf(const char* k, float d) { return g_open ? g_prefs.getFloat(k, d) : d; }
uint16_t gu(const char* k, uint16_t d) { return g_open ? (uint16_t)g_prefs.getUShort(k, d) : d; }
}  // namespace

bool begin() {
    load_defaults(g_cfg);
    g_open = g_prefs.begin("smb_cfg", false);   // false = read/write
    if (!g_open) {
        LOG_W("cfg", "NVS open FAIL - dùng default in-memory");
        return false;
    }
    g_cfg.kp = gf("kp", g_cfg.kp);
    g_cfg.ki = gf("ki", g_cfg.ki);
    g_cfg.kd = gf("kd", g_cfg.kd);
    g_cfg.v_down_kmh = gf("vd", g_cfg.v_down_kmh);
    g_cfg.v_up_kmh   = gf("vu", g_cfg.v_up_kmh);
    g_cfg.stand_kmh       = gf("vst", g_cfg.stand_kmh);
    g_cfg.lift_start_kmh  = gf("vls", g_cfg.lift_start_kmh);
    g_cfg.lift_end_kmh    = gf("vle", g_cfg.lift_end_kmh);
    g_cfg.lower_start_kmh = gf("vlo", g_cfg.lower_start_kmh);
    g_cfg.steer_center_angle_deg = gf("sca", g_cfg.steer_center_angle_deg);
    g_cfg.turn_angle_dead_deg    = gf("tad", g_cfg.turn_angle_dead_deg);
    g_cfg.turn_lift_gain_mm_deg  = gf("tlg", g_cfg.turn_lift_gain_mm_deg);
    g_cfg.turn_lift_max_mm       = gf("tlm", g_cfg.turn_lift_max_mm);
    g_cfg.turn_push_gain_mm_deg  = gf("tpg", g_cfg.turn_push_gain_mm_deg);
    g_cfg.turn_push_max_mm       = gf("tpm", g_cfg.turn_push_max_mm);
    g_cfg.turn_assist_max_kmh    = gf("tam", g_cfg.turn_assist_max_kmh);
    g_cfg.park_pos_mm   = gf("pp", g_cfg.park_pos_mm);
    g_cfg.lock_pos_l_mm = gf("ll", g_cfg.lock_pos_l_mm);
    g_cfg.lock_pos_r_mm = gf("lr", g_cfg.lock_pos_r_mm);
    g_cfg.roll_max_deg  = gf("rl", g_cfg.roll_max_deg);
    g_cfg.pitch_max_deg = gf("ph", g_cfg.pitch_max_deg);
    g_cfg.k_roll        = gf("kr", g_cfg.k_roll);
    g_cfg.deadband_deg  = gf("db", g_cfg.deadband_deg);
    g_cfg.pot_l_min = gu("plm", g_cfg.pot_l_min);
    g_cfg.pot_l_max = gu("plM", g_cfg.pot_l_max);
    g_cfg.pot_r_min = gu("prm", g_cfg.pot_r_min);
    g_cfg.pot_r_max = gu("prM", g_cfg.pot_r_max);
    g_cfg.cyl_max_pwm = gu("sp", g_cfg.cyl_max_pwm);
    LOG_I("cfg", "loaded: kp=%.2f vDown=%.1f vUp=%.1f park=%.0f",
          g_cfg.kp, g_cfg.v_down_kmh, g_cfg.v_up_kmh, g_cfg.park_pos_mm);
    return true;
}

const Config& get() { return g_cfg; }

bool save() {
    if (!g_open) return false;
    g_prefs.putFloat("kp", g_cfg.kp);
    g_prefs.putFloat("ki", g_cfg.ki);
    g_prefs.putFloat("kd", g_cfg.kd);
    g_prefs.putFloat("vd", g_cfg.v_down_kmh);
    g_prefs.putFloat("vu", g_cfg.v_up_kmh);
    g_prefs.putFloat("vst", g_cfg.stand_kmh);
    g_prefs.putFloat("vls", g_cfg.lift_start_kmh);
    g_prefs.putFloat("vle", g_cfg.lift_end_kmh);
    g_prefs.putFloat("vlo", g_cfg.lower_start_kmh);
    g_prefs.putFloat("sca", g_cfg.steer_center_angle_deg);
    g_prefs.putFloat("tad", g_cfg.turn_angle_dead_deg);
    g_prefs.putFloat("tlg", g_cfg.turn_lift_gain_mm_deg);
    g_prefs.putFloat("tlm", g_cfg.turn_lift_max_mm);
    g_prefs.putFloat("tpg", g_cfg.turn_push_gain_mm_deg);
    g_prefs.putFloat("tpm", g_cfg.turn_push_max_mm);
    g_prefs.putFloat("tam", g_cfg.turn_assist_max_kmh);
    g_prefs.putFloat("pp", g_cfg.park_pos_mm);
    g_prefs.putFloat("ll", g_cfg.lock_pos_l_mm);
    g_prefs.putFloat("lr", g_cfg.lock_pos_r_mm);
    g_prefs.putFloat("rl", g_cfg.roll_max_deg);
    g_prefs.putFloat("ph", g_cfg.pitch_max_deg);
    g_prefs.putFloat("kr", g_cfg.k_roll);
    g_prefs.putFloat("db", g_cfg.deadband_deg);
    g_prefs.putUShort("plm", g_cfg.pot_l_min);
    g_prefs.putUShort("plM", g_cfg.pot_l_max);
    g_prefs.putUShort("prm", g_cfg.pot_r_min);
    g_prefs.putUShort("prM", g_cfg.pot_r_max);
    g_prefs.putUShort("sp", g_cfg.cyl_max_pwm);
    return true;
}

void reset_to_defaults() {
    load_defaults(g_cfg);
    if (g_open) { g_prefs.clear(); save(); }
    LOG_I("cfg", "reset về defaults");
}

bool set_float(const char* key, float v) {
    if (!key) return false;
    // key đã lowercase từ parser (trừ PLm/PLM... đi đường set_pot_*).
    if (!strcmp(key, "kp")) g_cfg.kp = v;
    else if (!strcmp(key, "ki")) g_cfg.ki = v;
    else if (!strcmp(key, "kd")) g_cfg.kd = v;
    else if (!strcmp(key, "vd")) g_cfg.v_down_kmh = v;
    else if (!strcmp(key, "vu")) g_cfg.v_up_kmh = v;
    else if (!strcmp(key, "vst")) g_cfg.stand_kmh = v;
    else if (!strcmp(key, "vls")) g_cfg.lift_start_kmh = v;
    else if (!strcmp(key, "vle")) g_cfg.lift_end_kmh = v;
    else if (!strcmp(key, "vlo")) g_cfg.lower_start_kmh = v;
    else if (!strcmp(key, "sca")) g_cfg.steer_center_angle_deg = constrain(v, 3.0f, 30.0f);
    else if (!strcmp(key, "tad")) g_cfg.turn_angle_dead_deg    = constrain(v, 0.0f, 20.0f);
    else if (!strcmp(key, "tlg")) g_cfg.turn_lift_gain_mm_deg  = constrain(v, 0.0f, 4.0f);
    else if (!strcmp(key, "tlm")) g_cfg.turn_lift_max_mm       = constrain(v, 0.0f, 60.0f);
    else if (!strcmp(key, "tpg")) g_cfg.turn_push_gain_mm_deg  = constrain(v, 0.0f, 3.0f);
    else if (!strcmp(key, "tpm")) g_cfg.turn_push_max_mm       = constrain(v, 0.0f, 40.0f);
    else if (!strcmp(key, "tam")) g_cfg.turn_assist_max_kmh    = constrain(v, 0.0f, 20.0f);
    else if (!strcmp(key, "pp")) g_cfg.park_pos_mm = v;
    else if (!strcmp(key, "kr")) g_cfg.k_roll = v;
    else if (!strcmp(key, "rl")) g_cfg.roll_max_deg = v;
    else if (!strcmp(key, "ph")) g_cfg.pitch_max_deg = v;
    else if (!strcmp(key, "db")) g_cfg.deadband_deg = v;
    else if (!strcmp(key, "ll")) g_cfg.lock_pos_l_mm = v;
    else if (!strcmp(key, "lr")) g_cfg.lock_pos_r_mm = v;
    else if (!strcmp(key, "sp")) g_cfg.cyl_max_pwm = (uint16_t)constrain((int)v, 0, app_config::kPwmMax);
    else if (!strcmp(key, "cw")) { /* track width - không dùng ở bản Manual, chấp nhận */ }
    else return false;
    save();
    return true;
}

bool set_pot_min(sys::Side s, uint16_t raw) {
    if (s == sys::Side::Left) g_cfg.pot_l_min = raw; else g_cfg.pot_r_min = raw;
    save();
    return true;
}
bool set_pot_max(sys::Side s, uint16_t raw) {
    if (s == sys::Side::Left) g_cfg.pot_l_max = raw; else g_cfg.pot_r_max = raw;
    save();
    return true;
}

}  // namespace cfg
