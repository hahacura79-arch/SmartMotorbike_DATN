// ============================================================================
//  log.h  -  Logger tối giản qua Serial. Format khớp log cũ: [  ms][L][tag] msg
//  Mức: 0=OFF 1=ERR 2=WARN 3=INFO 4=DEBUG 5=TRACE (app_config::kLogLevel).
// ============================================================================
#pragma once

#include <Arduino.h>
#include <cstdarg>
#include "config.h"

namespace logger {
inline void emit(char lvl, const char* tag, const char* fmt, ...) {
    char buf[320];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(buf, sizeof(buf), fmt, ap);
    va_end(ap);
    Serial.printf("[%6lu][%c][%s] %s\n", (unsigned long)millis(), lvl, tag, buf);
}
}  // namespace logger

#define LOG_E(tag, ...) do { if (app_config::kLogLevel >= 1) logger::emit('E', tag, __VA_ARGS__); } while (0)
#define LOG_W(tag, ...) do { if (app_config::kLogLevel >= 2) logger::emit('W', tag, __VA_ARGS__); } while (0)
#define LOG_I(tag, ...) do { if (app_config::kLogLevel >= 3) logger::emit('I', tag, __VA_ARGS__); } while (0)
#define LOG_D(tag, ...) do { if (app_config::kLogLevel >= 4) logger::emit('D', tag, __VA_ARGS__); } while (0)
#define LOG_T(tag, ...) do { if (app_config::kLogLevel >= 5) logger::emit('T', tag, __VA_ARGS__); } while (0)
