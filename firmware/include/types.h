// ============================================================================
//  types.h  -  Enum / kiểu dữ liệu dùng chung toàn hệ thống.
// ============================================================================
#pragma once

#include <stdint.h>

#ifdef __cplusplus
namespace sys {

// Bên trái / phải cho 2 xi lanh, 2 POT, 2 ACS712, 2 lock, 2 ToF
enum class Side : uint8_t { Left = 0, Right = 1 };
constexpr uint8_t kSideCount = 2;
inline uint8_t idx(Side s) { return static_cast<uint8_t>(s); }

// Chiều chuyển động xi lanh
enum class CylDir : int8_t {
    Stop    = 0,
    Extend  = 1,    // duỗi ra (push down)
    Retract = -1,   // rút về
};

// Trạng thái sức khỏe của 1 nguồn dữ liệu / 1 cơ cấu
enum class Health : uint8_t {
    Unknown  = 0,
    Ok       = 1,
    Degraded = 2,
    Failed   = 3,
};

// Mức độ lỗi tổng (telemetry hiển thị)
enum class FaultLevel : uint8_t {
    Ok       = 0,
    Degraded = 1,
    Limp     = 2,
    Fault    = 3,
};

// Trạng thái FSM điều khiển.
// THE_END: SafeBoot/Manual vẫn là nền cứu hộ; các state auto dưới đây đang được
// dùng cho Deploy/Balance/Stow/TurnRelease và giữ tên để telemetry/app tương thích.
enum class ControlState : uint8_t {
    SafeBoot        = 0,
    Homing          = 1,
    Standby         = 2,
    ParkingAssist   = 3,
    BalancingActive = 4,
    Riding          = 5,
    Manual          = 6,   // ⭐ chế độ chính hiện tại
    Shutdown        = 7,
    Fault           = 8,
    // Reserve cho TinyML override sau này
    AiBumpIgnore     = 16,
    AiSkidEmergency  = 17,
    AiSteadyLoadComp = 18,
};

// Trạng thái khóa cơ khí (cảm biến lock thật)
enum class LockState : uint8_t {
    Open    = 0,   // chốt đã nhả
    Locked  = 1,   // chốt đã đóng đúng (sensor xác nhận)
    Unknown = 2,   // sensor mất tin cậy
};

}  // namespace sys
#endif  // __cplusplus
