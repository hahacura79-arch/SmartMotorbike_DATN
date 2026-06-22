// ============================================================================
//  diag_tool.cpp - Standalone bench diagnostic firmware.
//  Upload with:
//    platformio run -e diag_tool -t upload --upload-port COM8
//
//  Purpose:
//    - Diagnose damaged I2C devices after ESP32 failure.
//    - Read analog/digital sensors without Bluetooth/app.
//    - Test solenoids and BTS7960 actuators only by explicit timed commands.
//
//  Serial: 115200 baud, newline terminated commands.
// ============================================================================
#include <Arduino.h>
#include <Wire.h>
#include <math.h>
#include <string.h>

#include "config.h"
#include "pins.h"

namespace {

enum Side : uint8_t { L = 0, R = 1, B = 2 };

struct MotorCh {
    uint8_t rpwm;
    uint8_t lpwm;
    uint8_t en;
    uint8_t ch_r;
    uint8_t ch_l;
    bool invert;
};

// Same logical mapping as hardware.cpp:
// logical Left uses physical Right motor pins, logical Right uses physical Left pins.
MotorCh g_motor[2] = {
    { pins::kCylRRpwm, pins::kCylRLpwm, pins::kCylREn, app_config::kPwmChCylRR, app_config::kPwmChCylRL, true  },
    { pins::kCylLRpwm, pins::kCylLLpwm, pins::kCylLEn, app_config::kPwmChCylLR, app_config::kPwmChCylLL, false },
};

constexpr uint8_t kSolPin[2]  = { pins::kSolL, pins::kSolR };
constexpr uint8_t kLockPin[2] = { pins::kLockL, pins::kLockR };
constexpr uint8_t kPotPin[2]  = { pins::kPotL, pins::kPotR };

// ACS side mapping intentionally follows the real unit:
// logical Left current is on GPIO33, logical Right current is on GPIO39.
constexpr uint8_t kCurSidePin[2] = { pins::kCurrentR, pins::kCurrentL };
constexpr uint8_t kCurPhysicalPin[2] = { pins::kCurrentL, pins::kCurrentR };

volatile uint32_t g_hall_pulses = 0;
volatile uint32_t g_last_hall_us = 0;
float g_cur_zero_mv[2] = { 2500.0f, 2500.0f };  // side order: L(GPIO33), R(GPIO39)
bool g_stream = true;
bool g_mech_armed = false;
uint32_t g_mech_arm_until = 0;
uint32_t g_last_stream = 0;
char g_line[128] = {0};
uint8_t g_line_len = 0;

const char* side_name(Side s) {
    if (s == L) return "L";
    if (s == R) return "R";
    return "BOTH";
}

Side parse_side(const char* s) {
    if (!s || !*s) return B;
    const char c = (char)toupper((unsigned char)s[0]);
    if (c == 'L') return L;
    if (c == 'R') return R;
    return B;
}

bool i2c_lines_idle() {
    pinMode(pins::kI2cSda, INPUT_PULLUP);
    pinMode(pins::kI2cScl, INPUT_PULLUP);
    delay(2);
    return digitalRead(pins::kI2cSda) == HIGH && digitalRead(pins::kI2cScl) == HIGH;
}

void print_i2c_lines() {
    pinMode(pins::kI2cSda, INPUT_PULLUP);
    pinMode(pins::kI2cScl, INPUT_PULLUP);
    delay(2);
    Serial.printf("I2C_LINES SDA(GPIO21)=%u SCL(GPIO22)=%u",
                  (unsigned)digitalRead(pins::kI2cSda),
                  (unsigned)digitalRead(pins::kI2cScl));
    if (!i2c_lines_idle()) {
        Serial.print("  <-- BUS_STUCK_LOW / short or dead module holding bus");
    }
    Serial.println();
}

void i2c_begin() {
    Wire.begin(pins::kI2cSda, pins::kI2cScl, app_config::kI2cBusHz);
    Wire.setTimeOut(app_config::kI2cTransactionTimeoutMs);
}

bool i2c_ping(uint8_t addr) {
    if (!i2c_lines_idle()) return false;
    Wire.beginTransmission(addr);
    return Wire.endTransmission() == 0;
}

void scan_i2c_bus(const char* prefix, bool skip_tca = false) {
    print_i2c_lines();
    if (!i2c_lines_idle()) {
        Serial.printf("%s scan skipped: SDA/SCL not idle\n", prefix);
        return;
    }
    uint8_t found = 0;
    Serial.printf("%s scan 0x03..0x77\n", prefix);
    for (uint8_t a = 0x03; a <= 0x77; ++a) {
        if (skip_tca && a == pins::kAddrTca9548a) continue;
        Wire.beginTransmission(a);
        const uint8_t err = Wire.endTransmission();
        if (err == 0) {
            Serial.printf("  %s device 0x%02X", prefix, a);
            if (a == pins::kAddrMpu6050) Serial.print(" MPU6050");
            if (a == pins::kAddrOledSsd || a == 0x3D) Serial.print(" OLED");
            if (a == pins::kAddrTca9548a) Serial.print(" TCA9548A");
            if (a == pins::kAddrVl53l0x) Serial.print(" VL53L0X");
            Serial.println();
            ++found;
        }
        delay(1);
    }
    Serial.printf("%s scan done: %u device(s)\n", prefix, found);
}

bool tca_select(uint8_t ch) {
    if (ch > 7 || !i2c_lines_idle()) return false;
    Wire.beginTransmission(pins::kAddrTca9548a);
    Wire.write((uint8_t)(1u << ch));
    return Wire.endTransmission() == 0;
}

void tca_disable() {
    if (!i2c_lines_idle()) return;
    Wire.beginTransmission(pins::kAddrTca9548a);
    Wire.write((uint8_t)0);
    Wire.endTransmission();
}

void scan_tca_channels() {
    if (!i2c_ping(pins::kAddrTca9548a)) {
        Serial.println("TCA scan skipped: no TCA9548A at 0x70 or bus stuck");
        return;
    }
    for (uint8_t ch = 0; ch < 8; ++ch) {
        if (!tca_select(ch)) {
            Serial.printf("TCA ch%u select FAIL\n", ch);
            continue;
        }
        char prefix[12];
        snprintf(prefix, sizeof(prefix), "TCA[%u]", ch);
        scan_i2c_bus(prefix, true);
    }
    tca_disable();
}

void recover_i2c_bus() {
    Serial.println("I2C_RECOVER: pulse SCL 9 times, then re-init Wire");
    pinMode(pins::kI2cSda, INPUT_PULLUP);
    pinMode(pins::kI2cScl, OUTPUT);
    digitalWrite(pins::kI2cScl, HIGH);
    delay(2);
    for (uint8_t i = 0; i < 9; ++i) {
        digitalWrite(pins::kI2cScl, LOW);
        delayMicroseconds(8);
        digitalWrite(pins::kI2cScl, HIGH);
        delayMicroseconds(8);
    }
    pinMode(pins::kI2cScl, INPUT_PULLUP);
    i2c_begin();
    print_i2c_lines();
}

uint16_t adc_avg(uint8_t pin, uint8_t n = 16) {
    uint32_t sum = 0;
    for (uint8_t i = 0; i < n; ++i) {
        sum += (uint16_t)analogRead(pin);
        delayMicroseconds(300);
    }
    return (uint16_t)(sum / n);
}

uint32_t mv_avg(uint8_t pin, uint8_t n = 16) {
    uint32_t sum = 0;
    for (uint8_t i = 0; i < n; ++i) {
        sum += (uint32_t)analogReadMilliVolts(pin);
        delayMicroseconds(300);
    }
    return sum / n;
}

float current_side_a(Side s) {
    const uint8_t i = (s == R) ? 1 : 0;
    const float mv = (float)mv_avg(kCurSidePin[i], 8);
    float amp = (mv - g_cur_zero_mv[i]) / app_config::kAcsMvPerAmp;
    if (fabsf(amp) < app_config::kAcsDeadbandAmp) amp = 0.0f;
    return amp;
}

float battery_v() {
    return ((float)mv_avg(pins::kBatMonitor, 8) / 1000.0f) * app_config::kBatDividerRatio;
}

void IRAM_ATTR hall_isr() {
    const uint32_t now = micros();
    if (now - g_last_hall_us >= app_config::kHallDebounceUs) {
        ++g_hall_pulses;
        g_last_hall_us = now;
    }
}

void stop_all_motors() {
    for (auto& m : g_motor) {
        ledcWrite(m.ch_r, 0);
        ledcWrite(m.ch_l, 0);
        digitalWrite(m.en, LOW);
    }
}

void drive_side(Side s, int16_t pwm) {
    if (s == B) {
        drive_side(L, pwm);
        drive_side(R, pwm);
        return;
    }
    MotorCh& m = g_motor[(s == R) ? 1 : 0];
    if (m.invert) pwm = -pwm;
    pwm = constrain(pwm, -255, 255);
    digitalWrite(m.en, pwm == 0 ? LOW : HIGH);
    if (pwm >= 0) {
        ledcWrite(m.ch_l, 0);
        ledcWrite(m.ch_r, (uint8_t)pwm);
    } else {
        ledcWrite(m.ch_r, 0);
        ledcWrite(m.ch_l, (uint8_t)(-pwm));
    }
}

void pulse_solenoid(Side s, uint32_t ms) {
    if (s == B) {
        pulse_solenoid(L, ms);
        pulse_solenoid(R, ms);
        return;
    }
    const uint8_t i = (s == R) ? 1 : 0;
    ms = constrain((int)ms, 20, 5000);
    Serial.printf("SOL %s pin=%u HIGH %lums\n", side_name(s), kSolPin[i], (unsigned long)ms);
    digitalWrite(kSolPin[i], HIGH);
    const uint32_t t0 = millis();
    while (millis() - t0 < ms) {
        Serial.printf("  t=%lums lock=%s curL=%.2fA curR=%.2fA\n",
                      (unsigned long)(millis() - t0),
                      digitalRead(kLockPin[i]) == LOW ? "CLOSED" : "OPEN",
                      current_side_a(L), current_side_a(R));
        delay(100);
    }
    digitalWrite(kSolPin[i], LOW);
    Serial.printf("SOL %s OFF\n", side_name(s));
}

void run_motor_test(Side s, int dir, int pwm, uint32_t ms) {
    pwm = constrain(pwm, 0, 255);
    ms = constrain((int)ms, 50, 3000);
    const int16_t cmd = (int16_t)(dir * pwm);  // + = lower/extend, - = up/retract
    Serial.printf("MOTOR %s %s pwm=%d ms=%lu\n",
                  side_name(s), dir > 0 ? "DOWN/EXTEND" : "UP/RETRACT",
                  pwm, (unsigned long)ms);
    drive_side(s, cmd);
    const uint32_t t0 = millis();
    while (millis() - t0 < ms) {
        Serial.printf("  t=%lums potL=%u potR=%u curL=%.2fA curR=%.2fA lockL=%u lockR=%u\n",
                      (unsigned long)(millis() - t0),
                      adc_avg(pins::kPotL, 4), adc_avg(pins::kPotR, 4),
                      current_side_a(L), current_side_a(R),
                      (unsigned)digitalRead(pins::kLockL), (unsigned)digitalRead(pins::kLockR));
        delay(100);
    }
    stop_all_motors();
    Serial.println("MOTOR stop");
}

void print_snapshot() {
    static uint32_t last_pulses = 0;
    static uint32_t last_ms = 0;
    const uint32_t now = millis();
    const uint32_t pulses = g_hall_pulses;
    float kmh = 0.0f;
    if (last_ms != 0 && now > last_ms) {
        const float dt = (float)(now - last_ms) / 1000.0f;
        const float rev = (float)(pulses - last_pulses) / app_config::kHallMagnets;
        const float mps = (rev * (PI * app_config::kWheelDiameterM)) / dt;
        kmh = mps * 3.6f;
    }
    last_pulses = pulses;
    last_ms = now;

    print_i2c_lines();
    Serial.printf("I2C_PING MPU(0x68)=%u OLED3C=%u OLED3D=%u TCA(0x70)=%u\n",
                  (unsigned)i2c_ping(pins::kAddrMpu6050),
                  (unsigned)i2c_ping(0x3C), (unsigned)i2c_ping(0x3D),
                  (unsigned)i2c_ping(pins::kAddrTca9548a));
    Serial.printf("DIG lockL(GPIO16)=%u[%s] lockR(GPIO17)=%u[%s] shutdown(GPIO25)=%u hallPulses=%lu speed=%.2fkmh\n",
                  (unsigned)digitalRead(pins::kLockL),
                  digitalRead(pins::kLockL) == LOW ? "CLOSED" : "OPEN",
                  (unsigned)digitalRead(pins::kLockR),
                  digitalRead(pins::kLockR) == LOW ? "CLOSED" : "OPEN",
                  (unsigned)digitalRead(pins::kShutdownSw),
                  (unsigned long)pulses, kmh);
    Serial.printf("ADC potL GPIO34 raw=%u mv=%lu | potR GPIO35 raw=%u mv=%lu | bat GPIO36 %.2fV\n",
                  adc_avg(pins::kPotL), (unsigned long)mv_avg(pins::kPotL),
                  adc_avg(pins::kPotR), (unsigned long)mv_avg(pins::kPotR),
                  battery_v());
    Serial.printf("ACS sideL GPIO33 zero=%.0fmV now=%lumV %.2fA | sideR GPIO39 zero=%.0fmV now=%lumV %.2fA\n",
                  g_cur_zero_mv[0], (unsigned long)mv_avg(kCurSidePin[0]), current_side_a(L),
                  g_cur_zero_mv[1], (unsigned long)mv_avg(kCurSidePin[1]), current_side_a(R));
    Serial.printf("ACS physical GPIO39=%lumV | GPIO33=%lumV\n",
                  (unsigned long)mv_avg(kCurPhysicalPin[0]),
                  (unsigned long)mv_avg(kCurPhysicalPin[1]));
}

void print_help() {
    Serial.println();
    Serial.println("=== SmartMotorbike DIAG TOOL ===");
    Serial.println("Commands:");
    Serial.println("  help                 - show this help");
    Serial.println("  read                 - print one full sensor snapshot");
    Serial.println("  stream 1|0           - enable/disable 1Hz snapshots");
    Serial.println("  scan                 - scan main I2C bus");
    Serial.println("  tca                  - scan all TCA9548A channels");
    Serial.println("  recover              - pulse SCL to try freeing stuck I2C bus");
    Serial.println("  arm_mech             - allow actuator tests for 10 seconds");
    Serial.println("  disarm               - stop motors, disable actuator tests");
    Serial.println("  stop                 - stop all motors and solenoids");
    Serial.println("  sol L|R|B ms         - pulse solenoid, max 5000ms");
    Serial.println("  motor L|R|B up pwm ms   - retract/up timed motor test");
    Serial.println("  motor L|R|B down pwm ms - extend/down timed motor test");
    Serial.println();
    Serial.println("Safety:");
    Serial.println("  Actuator commands require arm_mech first and are time-limited.");
    Serial.println("  Start motor tests with pwm 120..160 and ms 300..700.");
    Serial.println("  If I2C_LINES shows SDA=0 or SCL=0, unplug I2C modules one by one.");
    Serial.println();
}

void process_command(char* line) {
    char* argv[6] = {0};
    uint8_t argc = 0;
    for (char* tok = strtok(line, " ,:\t"); tok && argc < 6; tok = strtok(nullptr, " ,:\t")) {
        argv[argc++] = tok;
    }
    if (argc == 0) return;
    for (char* p = argv[0]; *p; ++p) *p = (char)tolower((unsigned char)*p);

    if (!strcmp(argv[0], "help") || !strcmp(argv[0], "?")) {
        print_help();
    } else if (!strcmp(argv[0], "read")) {
        print_snapshot();
    } else if (!strcmp(argv[0], "stream")) {
        if (argc >= 2) g_stream = atoi(argv[1]) != 0;
        Serial.printf("stream=%u\n", (unsigned)g_stream);
    } else if (!strcmp(argv[0], "scan")) {
        scan_i2c_bus("MAIN");
    } else if (!strcmp(argv[0], "tca")) {
        scan_tca_channels();
    } else if (!strcmp(argv[0], "recover")) {
        recover_i2c_bus();
    } else if (!strcmp(argv[0], "arm_mech")) {
        g_mech_armed = true;
        g_mech_arm_until = millis() + 10000;
        Serial.println("MECH ARMED for 10s");
    } else if (!strcmp(argv[0], "disarm")) {
        g_mech_armed = false;
        stop_all_motors();
        digitalWrite(pins::kSolL, LOW);
        digitalWrite(pins::kSolR, LOW);
        Serial.println("MECH DISARMED");
    } else if (!strcmp(argv[0], "stop")) {
        stop_all_motors();
        digitalWrite(pins::kSolL, LOW);
        digitalWrite(pins::kSolR, LOW);
        Serial.println("STOP all outputs off");
    } else if (!strcmp(argv[0], "sol")) {
        if (!g_mech_armed || millis() > g_mech_arm_until) {
            g_mech_armed = false;
            Serial.println("DENY: run arm_mech first");
            return;
        }
        if (argc < 3) { Serial.println("usage: sol L|R|B ms"); return; }
        pulse_solenoid(parse_side(argv[1]), (uint32_t)atoi(argv[2]));
    } else if (!strcmp(argv[0], "motor")) {
        if (!g_mech_armed || millis() > g_mech_arm_until) {
            g_mech_armed = false;
            Serial.println("DENY: run arm_mech first");
            return;
        }
        if (argc < 5) { Serial.println("usage: motor L|R|B up|down pwm ms"); return; }
        const int dir = (tolower((unsigned char)argv[2][0]) == 'u') ? -1 : +1;
        run_motor_test(parse_side(argv[1]), dir, atoi(argv[3]), (uint32_t)atoi(argv[4]));
    } else {
        Serial.println("Unknown command. Type help");
    }
}

void setup_outputs() {
    for (auto& m : g_motor) {
        pinMode(m.en, OUTPUT);
        digitalWrite(m.en, LOW);
        ledcSetup(m.ch_r, app_config::kPwmFreqHz, app_config::kPwmBits);
        ledcSetup(m.ch_l, app_config::kPwmFreqHz, app_config::kPwmBits);
        ledcAttachPin(m.rpwm, m.ch_r);
        ledcAttachPin(m.lpwm, m.ch_l);
        ledcWrite(m.ch_r, 0);
        ledcWrite(m.ch_l, 0);
    }
    pinMode(pins::kSolL, OUTPUT);
    pinMode(pins::kSolR, OUTPUT);
    digitalWrite(pins::kSolL, LOW);
    digitalWrite(pins::kSolR, LOW);
}

void setup_inputs_adc() {
    pinMode(pins::kLockL, INPUT_PULLUP);
    pinMode(pins::kLockR, INPUT_PULLUP);
    pinMode(pins::kShutdownSw, INPUT_PULLUP);
    pinMode(pins::kHallSpeed, INPUT_PULLUP);
    attachInterrupt(digitalPinToInterrupt(pins::kHallSpeed), hall_isr, FALLING);

    analogReadResolution(12);
    analogSetAttenuation(ADC_11db);
    const uint8_t apins[] = {
        pins::kPotL, pins::kPotR, pins::kBatMonitor, pins::kCurrentL, pins::kCurrentR
    };
    for (uint8_t p : apins) {
        pinMode(p, INPUT);
        analogSetPinAttenuation(p, ADC_11db);
    }
}

void calibrate_currents() {
    for (uint8_t i = 0; i < 2; ++i) {
        uint32_t sum = 0;
        for (uint8_t n = 0; n < 80; ++n) {
            sum += mv_avg(kCurSidePin[i], 2);
            delay(2);
        }
        g_cur_zero_mv[i] = (float)sum / 80.0f;
    }
    Serial.printf("ACS zero: sideL(GPIO33)=%.0fmV sideR(GPIO39)=%.0fmV\n",
                  g_cur_zero_mv[0], g_cur_zero_mv[1]);
}

}  // namespace

void setup() {
    Serial.begin(115200);
    delay(300);
    setup_outputs();
    setup_inputs_adc();
    i2c_begin();

    Serial.println();
    Serial.println("==============================================");
    Serial.println(" SmartMotorbike ESP32 DIAG TOOL");
    Serial.println("==============================================");
    Serial.println("No Bluetooth / no AUTO. Serial-only diagnostics.");
    Serial.println("All motors and solenoids are OFF at boot.");
    Serial.println("----------------------------------------------");
    calibrate_currents();
    print_help();
    scan_i2c_bus("MAIN");
    print_snapshot();
}

void loop() {
    while (Serial.available() > 0) {
        const char c = (char)Serial.read();
        if (c == '\r') continue;
        if (c == '\n') {
            g_line[g_line_len] = '\0';
            process_command(g_line);
            g_line_len = 0;
            g_line[0] = '\0';
        } else if (g_line_len < sizeof(g_line) - 1) {
            g_line[g_line_len++] = c;
        } else {
            g_line_len = 0;
        }
    }

    if (g_mech_armed && millis() > g_mech_arm_until) {
        g_mech_armed = false;
        stop_all_motors();
        digitalWrite(pins::kSolL, LOW);
        digitalWrite(pins::kSolR, LOW);
        Serial.println("MECH auto-disarm timeout");
    }

    if (g_stream && millis() - g_last_stream >= 1000) {
        g_last_stream = millis();
        print_snapshot();
    }
}
