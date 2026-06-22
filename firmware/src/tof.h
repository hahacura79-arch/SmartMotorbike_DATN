// ============================================================================
//  tof.h  -  2x VL53L0X (ToF gầm xe) sau mux TCA9548A.
//
//  BẢN FIX chống chập chờn (vấn đề lớn của firmware cũ):
//    1. Đọc NON-BLOCKING: mỗi tick chỉ kiểm tra cờ data-ready + đọc 1 thanh ghi
//       (giữ bus I2C < ~1ms) → KHÔNG còn 'I2C lock timeout' chặn MPU 100Hz.
//    2. GIỮ giá trị tốt gần nhất + cờ stale: App thấy số ỔN ĐỊNH, chỉ báo
//       NOT-OK khi quá kTofStaleMs không có mẫu mới (hết nhấp nháy/miss).
//    3. Re-init có BACKOFF: miss nhiều mới thử init lại, không "init storm".
//
//  Dùng chung bus + mutex I2C với hardware (hw::i2c / hw::i2c_lock).
// ============================================================================
#pragma once

#include <cstdint>
#include "types.h"

namespace tof {

struct Reading {
    uint16_t mm = 0;
    bool     ok = false;   // có mẫu hợp lệ & chưa stale
};

bool    init();                  // ping TCA + init cả 2 VL53L0X (gọi 1 lần lúc boot)
void    tick(uint32_t now_ms);   // gọi định kỳ trên Core 1 (mỗi ~kTofPollPeriodMs)
Reading get(sys::Side s);        // giá trị tốt gần nhất (đã xét stale)
bool    tca_present();           // TCA9548A 0x70 có ping được không
uint8_t fault_mask();            // bit0 = L fail, bit1 = R fail

}  // namespace tof
