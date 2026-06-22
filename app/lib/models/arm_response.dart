/// Response từ firmware sau khi App gửi `ARM:1` hoặc `ARM:0`.
///
/// Format từ firmware ESP32_Ce:
///   `ARM,OK`                                  → arm thành công
///   `ARM,FAIL,count=N,REASON1,REASON2,...`     → arm bị reject
///   `ARM,DISARMED`                             → đã disarm (sau ARM:0)
///
/// Mã reason được firmware định nghĩa trong `services/diagnostics.cpp`:
///   MPU_NOT_OK, POT_L_RANGE, POT_R_RANGE, ACS_L_ZERO, ACS_R_ZERO,
///   BAT_OUT_OF_RANGE, SHUTDOWN_SW_PRESSED, ...
enum ArmResultKind { ok, fail, disarmed, unknown }

class ArmResponse {
  final ArmResultKind kind;
  final List<String> reasons; // chỉ có giá trị khi kind == fail

  const ArmResponse._(this.kind, this.reasons);

  bool get isOk => kind == ArmResultKind.ok;
  bool get isFail => kind == ArmResultKind.fail;
  bool get isDisarmed => kind == ArmResultKind.disarmed;

  static const _reasonLabels = <String, String>{
    'MPU_NOT_OK': 'MPU6050 không phản hồi',
    'POT_L_RANGE': 'Biến trở TRÁI ngoài dải',
    'POT_R_RANGE': 'Biến trở PHẢI ngoài dải',
    'ACS_L_ZERO': 'ACS712 TRÁI sai điểm 0',
    'ACS_R_ZERO': 'ACS712 PHẢI sai điểm 0',
    'BAT_OUT_OF_RANGE': 'Ắc-quy ngoài 11.0-14.5 V',
    'SHUTDOWN_SW_PRESSED': 'Nút dừng khẩn đang nhấn',
  };

  String labelFor(String reason) => _reasonLabels[reason] ?? reason;

  /// Parse 1 dòng (đã trim, không có `\n`).
  /// Trả về null nếu không phải dòng ARM.
  static ArmResponse? tryParse(String line) {
    if (line == 'ARM,OK' || line == 'ARM,FORCED_DEV' || line == 'ARM,FORCED') {
      return const ArmResponse._(ArmResultKind.ok, []);
    }
    if (line == 'ARM,DISARMED') {
      return const ArmResponse._(ArmResultKind.disarmed, []);
    }
    if (line.startsWith('ARM,FAIL')) {
      final parts = line.split(',');
      final reasons = <String>[];
      // Format: ARM,FAIL,count=N,reason1,reason2,...
      for (int i = 3; i < parts.length; i++) {
        final r = parts[i].trim();
        if (r.isNotEmpty) reasons.add(r);
      }
      return ArmResponse._(ArmResultKind.fail, reasons);
    }
    return null;
  }

  /// Tóm tắt cho banner: dùng tiếng Việt, ngắn gọn.
  String get summary {
    switch (kind) {
      case ArmResultKind.ok:
        return 'ARM:1 thành công - sẵn sàng vận hành';
      case ArmResultKind.disarmed:
        return 'ARM:0 - quay về chế độ an toàn (SAFE_BOOT)';
      case ArmResultKind.fail:
        if (reasons.isEmpty) return 'ARM:1 bị từ chối';
        final pretty = reasons.map(labelFor).join('; ');
        return 'ARM:1 bị từ chối: $pretty';
      case ArmResultKind.unknown:
        return '';
    }
  }
}
