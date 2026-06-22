# SmartMotorbike App Handoff

`app/` là ứng dụng Flutter chính thức của hệ thống SmartMotorbike.

Đã copy:

- `lib/`
- `test/`
- `android/`, `ios/`, `web/`, `windows/`, `linux/`, `macos/`
- `google_fonts/`
- `pubspec.yaml`, `pubspec.lock`, `analysis_options.yaml`
- bridge files `AGENTS.md`, `CLAUDE.md`, `GEMINI.md`

Không copy từ app gốc:

- `build/`
- `.idea/`
- `.vscode/`
- APK/AAB/IPA generated artifacts

Một số file generated như `.dart_tool/` hoặc platform generated config có thể
được Flutter tạo lại khi chạy `flutter pub get` hoặc mở project.

## Giao thức hiện tại

- Khi kết nối Bluetooth, app tự gửi `GET:1` để đọc cấu hình hiện tại từ
  firmware V2.
- Firmware trả gói `CFG` gồm 28 tham số, chỉ số 1..28. Các trường 18..21
  là bốn ngưỡng tốc độ; 22..28 là nhóm độ nhạy hỗ trợ cua.
- Gói `DATA` hiện có 62 phần tử, chỉ số 0..61. Các trường 55..61 mang
  thời gian firmware, số thứ tự gói, tốc độ lọc, mức hạ chân, lượng nhấc,
  lệnh tự động và trạng thái phanh gấp.
- Parser vẫn tương thích telemetry cũ không có các trường thêm.
- Field `kick` chỉ còn để giữ protocol; firmware mới bỏ chân chống và luôn gửi
  `0`. GPIO33 là ACS712 phải.

## Màn hình cài đặt

Màn Cài đặt chỉ đưa ra các tham số đang dùng trực tiếp trong firmware:

- Nấc tốc độ: `VST`, `VLS`, `VLE`, `VLO`.
- Hỗ trợ cua: `SCA`, `TAD`, `TLG`, `TLM`, `TPG`, `TPM`, `TAM`.
- Cân bằng/an toàn: `RL`, `KP`, `KD`, `SP`.
- Hành trình: `PLm`, `PLM`, `PRm`, `PRM`.
- Hiệu chỉnh góc: `AZER`, `SCM`, `ASL`, `ASR`.

Graph/CSV hiện lưu thêm target xi lanh, roll-rate, current tổng tương thích,
current trái/phải, raw pot, trạng thái motor, lỗi xi lanh, trạng thái SAFE_BOOT
và block self-test.
