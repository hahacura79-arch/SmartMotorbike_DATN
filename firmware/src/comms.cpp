// ============================================================================
//  comms.cpp  -  Bluetooth SPP + parse lệnh + build telemetry. (GỘP 3 file cũ)
// ============================================================================
#include "comms.h"

#include <Arduino.h>
#include <BluetoothSerial.h>
#include <esp_bt.h>
#include <cstring>
#include <cstdio>
#include <cstdlib>

#include "config.h"
#include "log.h"

namespace comms {

// ============================ Bluetooth Classic SPP =========================
namespace {
BluetoothSerial g_bt;
bool     g_ready = false;
uint32_t g_last_write_warn_ms = 0;

void spp_callback(esp_spp_cb_event_t event, esp_spp_cb_param_t* param) {
    switch (event) {
        case ESP_SPP_SRV_OPEN_EVT:
            LOG_I("bt", "SPP open heap=%u", (unsigned)ESP.getFreeHeap());
            break;
        case ESP_SPP_CLOSE_EVT:
            LOG_W("bt", "SPP close heap=%u", (unsigned)ESP.getFreeHeap());
            parser_reset();
            break;
        case ESP_SPP_CONG_EVT:
            if (param && param->cong.cong) LOG_W("bt", "SPP congested");
            break;
        default:
            break;
    }
}
}  // namespace

bool bt_init() {
    g_bt.register_callback(spp_callback);
    if (!g_bt.begin(app_config::kBtDeviceName)) {
        LOG_E("bt", "begin('%s') FAIL", app_config::kBtDeviceName);
        return false;
    }
    esp_bt_sleep_disable();
    g_ready = true;
    LOG_I("bt", "SPP '%s' ready - chờ pair", app_config::kBtDeviceName);
    return true;
}

bool   bt_is_connected() { return g_ready && g_bt.hasClient(); }
size_t bt_available()    { return g_ready ? g_bt.available() : 0; }
int    bt_read()         { return g_ready ? g_bt.read() : -1; }

size_t bt_write(const uint8_t* data, size_t len) {
    if (!g_ready || !data || len == 0 || !g_bt.hasClient()) return 0;
    const size_t written = g_bt.write(data, len);
    if (written != len) {
        const uint32_t now = millis();
        if (now - g_last_write_warn_ms > 1000) {
            g_last_write_warn_ms = now;
            LOG_W("bt", "write drop len=%u wrote=%u", (unsigned)len, (unsigned)written);
        }
    }
    return written;
}
size_t bt_print(const char* s)   { return s ? bt_write((const uint8_t*)s, std::strlen(s)) : 0; }
size_t bt_println(const char* s) { size_t n = bt_print(s); n += bt_write((const uint8_t*)"\n", 1); return n; }

// ================================ Command parser ============================
namespace {
constexpr size_t kBufSize = 48;
char   g_buf[kBufSize];
size_t g_len = 0;

bool ieq(const char* a, const char* b) {
    for (; *a && *b; ++a, ++b)
        if (tolower((unsigned char)*a) != tolower((unsigned char)*b)) return false;
    return *a == 0 && *b == 0;
}

CmdKind classify_case_sensitive(const char* key) {
    if (strcmp(key, "PLm") == 0) return CmdKind::PotCalibLMin;
    if (strcmp(key, "PLM") == 0) return CmdKind::PotCalibLMax;
    if (strcmp(key, "PRm") == 0) return CmdKind::PotCalibRMin;
    if (strcmp(key, "PRM") == 0) return CmdKind::PotCalibRMax;
    return CmdKind::Unknown;
}

CmdKind classify_case_insensitive(const char* key) {
    if (ieq(key, "get"))  return CmdKind::GetConfig;
    if (ieq(key, "arm"))  return CmdKind::ArmCmd;
    if (ieq(key, "dia") || ieq(key, "chk")) return CmdKind::Diagnostic;
    if (ieq(key, "ll") || ieq(key, "lr"))   return CmdKind::LockCmd;
    if (ieq(key, "mod"))  return CmdKind::ModeCmd;
    if (ieq(key, "clu"))  return CmdKind::JogCylLUp;
    if (ieq(key, "cld"))  return CmdKind::JogCylLDown;
    if (ieq(key, "cru"))  return CmdKind::JogCylRUp;
    if (ieq(key, "crd"))  return CmdKind::JogCylRDown;
    if (ieq(key, "cpl"))  return CmdKind::CylTargetL;
    if (ieq(key, "cpr"))  return CmdKind::CylTargetR;
    if (ieq(key, "mlo"))  return CmdKind::SolenoidLOpen;
    if (ieq(key, "mlc"))  return CmdKind::SolenoidLClose;
    if (ieq(key, "mro"))  return CmdKind::SolenoidROpen;
    if (ieq(key, "mrc"))  return CmdKind::SolenoidRClose;
    if (ieq(key, "sav"))  return CmdKind::SaveCfg;
    if (ieq(key, "cal"))  return CmdKind::CalibImu;
    if (ieq(key, "rst"))  return CmdKind::ResetCfg;
    if (ieq(key, "force_arm") || ieq(key, "farm")) return CmdKind::ForceArm;
    if (ieq(key, "tofcal")) return CmdKind::TofCalibrate;
    if (ieq(key, "azer")) return CmdKind::AngleZero;
    if (ieq(key, "asm") || ieq(key, "scm")) return CmdKind::SteerCenter;
    if (ieq(key, "asl"))  return CmdKind::SteerCalLeft;
    if (ieq(key, "asr"))  return CmdKind::SteerCalRight;
    if (ieq(key, "sbg"))  return CmdKind::SteerBodyGain;
    if (ieq(key, "sgl"))  return CmdKind::SteerGainLeft;
    if (ieq(key, "sgr"))  return CmdKind::SteerGainRight;

    static const char* kParams[] = {
        "kp","ki","kd","vd","vu","pp","kr","rl","ph","sp","db","cw",
        "vst","vls","vle","vlo",   // AUTO ngưỡng nấc: stand/liftStart/liftEnd/lowerStart (km/h)
        "sca","tad","tlg","tlm","tpg","tpm","tam", // AUTO cua: center/dead/lift/push/assist max
    };
    for (const char* p : kParams)
        if (ieq(key, p)) return CmdKind::SetParam;
    return CmdKind::Unknown;
}

bool parse_line(const char* line, Command& out) {
    const char* colon = strchr(line, ':');
    char key[16] = {0};
    if (colon) {
        const size_t klen = (size_t)(colon - line);
        if (klen >= sizeof(key)) return false;
        memcpy(key, line, klen);
    } else {
        const size_t klen = strlen(line);
        if (klen >= sizeof(key)) return false;
        memcpy(key, line, klen);
    }
    CmdKind kind = classify_case_sensitive(key);
    if (kind == CmdKind::Unknown) kind = classify_case_insensitive(key);

    strncpy(out.key, key, sizeof(out.key) - 1);
    out.key[sizeof(out.key) - 1] = '\0';
    out.kind = kind;
    if (colon && colon[1] != '\0') { out.value = atof(colon + 1); out.has_value = true; }
    else                          { out.value = 0.0f;            out.has_value = false; }
    return kind != CmdKind::Unknown;
}
}  // namespace

void parser_reset() { g_len = 0; g_buf[0] = '\0'; }

bool parser_feed(char c, Command& out) {
    if (c == '\r') return false;
    if (c == '\n') {
        g_buf[g_len] = '\0';
        const bool ok = (g_len > 0) && parse_line(g_buf, out);
        g_len = 0;
        return ok;
    }
    if (g_len < kBufSize - 1) g_buf[g_len++] = c;
    else                      g_len = 0;   // overflow → reset
    return false;
}

// ================================== Telemetry ===============================
namespace {
portMUX_TYPE      g_mux = portMUX_INITIALIZER_UNLOCKED;
TelemetrySnapshot g_snap{};

const char* state_name(sys::ControlState s) {
    switch (s) {
        case sys::ControlState::SafeBoot:         return "SAFE_BOOT";
        case sys::ControlState::Homing:           return "HOMING";
        case sys::ControlState::Standby:          return "STANDBY";
        case sys::ControlState::ParkingAssist:    return "PARKING";
        case sys::ControlState::BalancingActive:  return "BALANCE";
        case sys::ControlState::Riding:           return "RIDING";
        case sys::ControlState::Manual:           return "MANUAL";
        case sys::ControlState::Shutdown:         return "SHUTDOWN";
        case sys::ControlState::Fault:            return "FAULT";
        case sys::ControlState::AiBumpIgnore:     return "AI_BUMP";
        case sys::ControlState::AiSkidEmergency:  return "AI_SKID";
        case sys::ControlState::AiSteadyLoadComp: return "AI_LOAD";
        default:                                  return "UNKNOWN";
    }
}

const char* tof_fault_label(uint8_t mask) {
    switch (mask & 0x03) {
        case 0x00: return "OK";
        case 0x01: return "L";
        case 0x02: return "R";
        case 0x03: return "LR";
        default:   return "?";
    }
}
}  // namespace

void capture(const TelemetrySnapshot& s) {
    portENTER_CRITICAL(&g_mux);
    g_snap = s;
    portEXIT_CRITICAL(&g_mux);
}

size_t format(char* out, size_t cap) {
    TelemetrySnapshot s;
    portENTER_CRITICAL(&g_mux);
    s = g_snap;
    portEXIT_CRITICAL(&g_mux);

    return snprintf(out, cap,
        "DATA,%.2f,%.2f,%.2f,%.2f,%.2f,%.2f,%d,%d,%d,%d,%u,%s,%d,"
        "%.2f,%.2f,%.2f,%.2f,%.2f,%.2f,%.2f,%u,%u,"
        "%d,%d,%d,%d,%d,%d,%d,%d,%d,"
        "%s,"
        "%u,%u,%d,%d,%d,"
        "%s,"
        "%u,"
        "%u,%.2f,%d,%.2f,%d,%u,%u,%.2f,%.2f,"
        "%s,"
        "%.2f,%.2f,%.2f,%d,%u,"
        "%lu,%lu,%.2f,%u,%.2f,%u,%d\n",   // 55..61: fw_ms,seq,spdF,sfPct,liftMm,autoCmd,brakeFast
        s.speed_kmh, s.roll_deg, s.pitch_deg, s.yaw_deg,
        s.pos_l_mm, s.pos_r_mm,
        (int)s.sol_l_open, (int)s.sol_r_open,
        (int)s.lock_l_closed, (int)s.lock_r_closed,
        0u,                            // kick (field 11) - luôn 0, giữ tương thích app
        state_name(s.state),
        (int)s.shutdown_pressed,
        s.battery_v,
        s.target_l_mm, s.target_r_mm,
        s.roll_rate,
        s.current_amp_max, s.current_l_amp, s.current_r_amp,
        (unsigned)s.pot_l_raw, (unsigned)s.pot_r_raw,
        (int)(s.motor_l_duty != 0), (int)(s.motor_r_duty != 0),
        (int)s.cyl_fault_l, (int)s.cyl_fault_r,
        (int)s.armed, (int)s.auto_ok, (int)s.mpu_ok,
        (int)s.over_l, (int)s.over_r,
        s.diag_block ? "SAFE_BOOT" : "",
        (unsigned)s.tof_l_mm, (unsigned)s.tof_r_mm,
        (int)s.tof_ok_l, (int)s.tof_ok_r, (int)s.tca_ok,
        tof_fault_label(s.tof_fault),
        (unsigned)s.fault_level,
        (unsigned)s.ai_kind,
        s.slope_pitch_deg, (int)s.slope_warn,
        s.yaw_rate_dps, (int)s.cornering,
        (unsigned)s.ground_l_mm, (unsigned)s.ground_r_mm,
        s.park_target_l_mm, s.park_target_r_mm,
        s.fault_reason ? s.fault_reason : "OK",
        s.body_roll_deg, s.steer_deg, s.lean_tof_deg, (int)s.steering,
        (unsigned)s.turn_assist,
        (unsigned long)s.fw_ms, (unsigned long)s.seq, s.speed_filt_kmh,
        (unsigned)s.sf_pct, s.turn_lift_mm, (unsigned)s.auto_cmd, (int)s.brake_fast);
}

size_t format_cfg(char* out, size_t cap) {
    const auto& c = cfg::get();
    // 17 trường gốc (index 1..17) GIỮ NGUYÊN cho app cũ. APPEND:
    //   18..21 = stand/liftStart/liftEnd/lowerStart.
    //   22..28 = steerCenter/turnDead/liftGain/liftMax/pushGain/pushMax/assistMax.
    return snprintf(out, cap,
        "CFG,%.3f,%.3f,%.3f,%.2f,%.2f,%.2f,%.2f,%.2f,%.2f,%.2f,%u,%.2f,%.2f,%u,%u,%u,%u,"
        "%.2f,%.2f,%.2f,%.2f,"
        "%.2f,%.2f,%.2f,%.2f,%.2f,%.2f,%.2f\n",
        c.kp, c.ki, c.kd,
        c.v_down_kmh, c.v_up_kmh,
        c.roll_max_deg, c.pitch_max_deg,
        c.park_pos_mm, c.k_roll, c.deadband_deg,
        (unsigned)c.cyl_max_pwm,
        c.lock_pos_l_mm, c.lock_pos_r_mm,
        (unsigned)c.pot_l_min, (unsigned)c.pot_l_max,
        (unsigned)c.pot_r_min, (unsigned)c.pot_r_max,
        c.stand_kmh, c.lift_start_kmh, c.lift_end_kmh, c.lower_start_kmh,
        c.steer_center_angle_deg, c.turn_angle_dead_deg,
        c.turn_lift_gain_mm_deg, c.turn_lift_max_mm,
        c.turn_push_gain_mm_deg, c.turn_push_max_mm,
        c.turn_assist_max_kmh);
}

}  // namespace comms
