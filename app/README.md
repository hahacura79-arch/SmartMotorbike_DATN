# SmartMotorbike

Ứng dụng Flutter dùng để giám sát, chẩn đoán, thử nghiệm và hiệu chỉnh hệ thống
SmartMotorbike qua Bluetooth Classic SPP.

## Mục Tiêu

- Kết nối Bluetooth Classic với ESP32 và đọc telemetry mở rộng của đồ án hiện tại.
- Hiển thị dashboard cảm biến/cơ cấu: MPU, Hall, pot L/R, battery, ACS712 L/R,
  xi lanh, solenoid, khóa cơ khí, shutdown và SAFE_BOOT.
- Ghi log CSV/đồ thị phục vụ kiểm thử và nghiệm thu.
- Không copy `build/`, APK hoặc artifact generated nặng từ app gốc.

## Lưu Ý

Tên hiển thị của ứng dụng là `SmartMotorbike`; namespace Android là
`com.smartmotorbike.app`. `applicationId` cũ được giữ lại để bản mới cập nhật
trực tiếp lên ứng dụng đang dùng và không làm mất kết quả test đã lưu. Tên
package Dart nội bộ vẫn là `app_v2`.

## Lệnh Hay Dùng

```powershell
flutter pub get
flutter analyze
flutter run
```
