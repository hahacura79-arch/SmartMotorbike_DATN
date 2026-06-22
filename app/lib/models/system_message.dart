import 'package:flutter/material.dart';

/// Loại thông điệp nhận từ ESP32 (sau "SYS:" hoặc "ACK:")
enum SystemMessageType {
  fault, // SYS:Fault:XXX — lỗi nghiêm trọng (cảm biến, timeout)
  warning, // SYS:Slope! — cảnh báo
  info, // SYS:MANUAL mode, SYS:Calib OK — thông tin
  ack, // ACK:CMD — xác nhận đã nhận lệnh
}

class SystemMessage {
  final String content; // Nội dung sau "SYS:" hoặc "ACK:"
  final DateTime time;
  final SystemMessageType type;

  const SystemMessage._(this.content, this.time, this.type);

  /// Parse 1 thông điệp "SYS:..." → SystemMessage
  factory SystemMessage.sys(String content) {
    final c = content.trim();
    final t = c.startsWith('Fault:')
        ? SystemMessageType.fault
        : (c.contains('!') || c.toLowerCase().contains('timeout'))
        ? SystemMessageType.warning
        : SystemMessageType.info;
    return SystemMessage._(c, DateTime.now(), t);
  }

  /// Parse 1 thông điệp "ACK:..." → SystemMessage
  factory SystemMessage.ack(String content) =>
      SystemMessage._(content.trim(), DateTime.now(), SystemMessageType.ack);

  /// Tạo thông điệp với loại chỉ định (dùng cho log nội bộ của app, vd khi
  /// mức lỗi telemetry đổi → ghi nhật ký kèm nguyên nhân).
  factory SystemMessage.custom(String content, SystemMessageType type) =>
      SystemMessage._(content.trim(), DateTime.now(), type);

  /// Tiền tố hiển thị
  String get prefix {
    switch (type) {
      case SystemMessageType.fault:
        return 'LỖI';
      case SystemMessageType.warning:
        return 'CẢNH BÁO';
      case SystemMessageType.info:
        return 'TT';
      case SystemMessageType.ack:
        return 'OK';
    }
  }

  /// Màu hiển thị theo loại
  Color get color {
    switch (type) {
      case SystemMessageType.fault:
        return Colors.redAccent;
      case SystemMessageType.warning:
        return Colors.orangeAccent;
      case SystemMessageType.info:
        return Colors.cyanAccent;
      case SystemMessageType.ack:
        return Colors.greenAccent;
    }
  }

  /// Icon hiển thị
  IconData get icon {
    switch (type) {
      case SystemMessageType.fault:
        return Icons.error_outline;
      case SystemMessageType.warning:
        return Icons.warning_amber_outlined;
      case SystemMessageType.info:
        return Icons.info_outline;
      case SystemMessageType.ack:
        return Icons.check_circle_outline;
    }
  }

  /// Dịch nội dung lỗi/cảnh báo sang tiếng Việt
  String get displayContent {
    const map = {
      // FAULT
      'Fault:CYL': 'Xi lanh lỗi (kẹt hoặc đứt pot)',
      'Fault:SHD_TIMEOUT': 'Quá thời gian thu hệ thống',
      'Fault:BAL_TIMEOUT': 'Xi lanh không bám kịp mục tiêu cân bằng',
      'Fault:REC_TIMEOUT': 'Phục hồi cân bằng quá thời gian',
      'Fault:MPU': 'Lỗi cảm biến MPU6050',
      'Fault:LOW_BAT': 'Ắc-quy yếu (<10V) — tự khóa hệ thống',
      'Fault:PARK_TIMEOUT': 'Quá thời gian hỗ trợ đỗ xe',
      'Fault:ANTITIP_FAIL': 'Anti-tip: cứu xe thất bại — kiểm tra ngay',
      'Fault:ANTITIP_TIMEOUT': 'Anti-tip: quá thời gian rebalance',
      // WARNING/INFO
      'Slope!': 'Cảnh báo độ dốc!',
      'ANTITIP! Xe nghieng': '⚠ Xe bị xô nghiêng — đang chống đổ!',
      'Anti-tip OK - kiem tra xe': '✓ Đã chống đổ thành công — kiểm tra xe',
      'Low battery': '⚠ Ắc-quy yếu (<11V) — cần sạc',
      'MANUAL mode': 'Đã vào chế độ thủ công',
      'AUTO mode': 'Đã vào chế độ tự động',
      'BT timeout -> AUTO': 'Mất BT — tự về AUTO',
      'Shutdown requested': 'Bắt đầu thu hệ thống',
      'Shutdown OK - tat cong tac chinh': 'Thu hệ thống xong — tắt công tắc',
      'Switch OFF -> restart': 'Công tắc OFF — khởi động lại',
      'Resetting...': 'Đang khởi động lại...',
      'Calib OK': '✓ Calib MPU thành công',
      'Emergency CYL fault': '⚠ Khẩn cấp — xi lanh lỗi',
    };
    return map[content] ?? content;
  }

  /// Giải thích nguyên nhân + cách khắc phục (hiện khi bấm vào dòng nhật ký).
  /// Khớp theo từ khoá trong nội dung để bao được cả thông điệp động.
  String get explanation {
    final c = content;
    final lc = c.toLowerCase();
    bool has(String s) => lc.contains(s.toLowerCase());

    // ── Bluetooth (do app sinh ra) ─────────────────────────────
    if (has('BT_DISCONNECT')) {
      if (has('remote closed') || has('socket') || has('read failed')) {
        return 'NGUYÊN NHÂN: ESP32 (hoặc tầng Bluetooth Android) đã đóng kết nối — '
            'thường do ghép nối (bond) cũ bị hỏng, hoặc ESP32 vừa khởi động lại.\n\n'
            'KHẮC PHỤC:\n'
            '• Vào Cài đặt Bluetooth Android → quên/huỷ ghép "SmartMotorbike" → ghép lại.\n'
            '• Kiểm tra ESP32 có tự reboot không (xem Serial: dòng "Reset: ...").\n'
            '• Đảm bảo nguồn ESP32 ổn định (không sụt áp khi đóng solenoid/motor).';
      }
      if (has('tx ') || has('allsent')) {
        return 'NGUYÊN NHÂN: Gửi dữ liệu xuống ESP32 bị lỗi (luồng ghi đã đóng) — '
            'kết nối đã rớt ngay trước đó.\n\n'
            'KHẮC PHỤC: Kết nối lại; nếu lặp lại nhiều, ghép nối lại Bluetooth.';
      }
      return 'NGUYÊN NHÂN: Mất kết nối Bluetooth.\n\n'
          'KHẮC PHỤC: Kết nối lại. Nếu rớt ngay khi vừa nối → quên ghép nối rồi ghép lại.';
    }
    if (has('BT_CONNECTED')) {
      return 'Đã kết nối Bluetooth tới ESP32 thành công.';
    }
    if (has('DATA_PARSE_ERR')) {
      return 'NGUYÊN NHÂN: App nhận được 1 gói telemetry (DATA,...) sai định dạng — '
          'thường do nhiễu Bluetooth làm rớt/ghép sai byte.\n\n'
          'KHẮC PHỤC: Bỏ qua nếu thỉnh thoảng. Nếu liên tục → kiểm tra nhiễu/khoảng cách BT.';
    }
    if (has('CFG_PARSE_ERR')) {
      return 'NGUYÊN NHÂN: Gói cấu hình (CFG,...) sai định dạng.\n\n'
          'KHẮC PHỤC: Gửi lại GET:1 để đọc lại cấu hình.';
    }

    // ── ARM / Manual ───────────────────────────────────────────
    if (has('SAFE_BOOT') || has('DENIED')) {
      return 'NGUYÊN NHÂN: Lệnh bị từ chối vì hệ thống chưa ARM (đang ở SAFE_BOOT).\n\n'
          'KHẮC PHỤC: Bấm ARM trước. Nếu self-test fail, dùng FORCE (DEV) để bypass khi bringup.';
    }
    if (has('SELFTEST_FAIL') || has('ARM,FAIL') || has('ARM FAIL')) {
      return 'NGUYÊN NHÂN: Self-test khi ARM phát hiện cảm biến/cơ cấu chưa đạt '
          '(xem các mã kèm theo: POT/IMU/ACS/BTS...).\n\n'
          'KHẮC PHỤC: Sửa phần được liệt kê, ARM lại. Khi bringup có thể bấm FORCE (DEV) để bỏ qua.';
    }

    // ── Mã lỗi cảm biến/cơ cấu từ firmware ─────────────────────
    if (has('BTS_BOTH')) {
      return 'NGUYÊN NHÂN: CẢ HAI driver BTS7960 / xi lanh báo lỗi (được lệnh chạy nhưng '
          'vị trí không đổi & dòng quá thấp).\n\n'
          'KHẮC PHỤC: Kiểm tra nguồn động lực 2 BTS, dây motor, chân EN. '
          'Lưu ý: khi xi lanh tì sát cữ cuối hành trình có thể báo nhầm.';
    }
    if (has('BTS_L') || (has('BTS') && has('side=0'))) {
      return 'NGUYÊN NHÂN: Driver/xi lanh TRÁI được lệnh chạy nhưng vị trí không đổi & dòng thấp.\n\n'
          'KHẮC PHỤC: Kiểm tra motor/nguồn/EN bên trái. Có thể là báo nhầm khi xi lanh tì cữ cuối.';
    }
    if (has('BTS_R') || (has('BTS') && has('side=1'))) {
      return 'NGUYÊN NHÂN: Driver/xi lanh PHẢI được lệnh chạy nhưng vị trí không đổi & dòng thấp.\n\n'
          'KHẮC PHỤC: Kiểm tra motor/nguồn/EN bên phải. Có thể là báo nhầm khi xi lanh tì cữ cuối.';
    }
    if (has('IMU')) {
      return 'NGUYÊN NHÂN: Cảm biến góc nghiêng MPU6050 lỗi/không đọc được (I2C).\n\n'
          'KHẮC PHỤC: Kiểm tra dây SDA(21)/SCL(22), nguồn 3V3 của MPU. Để xe đứng yên lúc khởi động để calib.';
    }
    if (has('POT_BOTH')) {
      return 'NGUYÊN NHÂN: Cả 2 biến trở hành trình lỗi.\n\n'
          'KHẮC PHỤC: Kiểm tra dây POT (GPIO34 trái, GPIO35 phải) và nguồn 3V3 cho POT.';
    }
    if (has('POT_L')) {
      return 'NGUYÊN NHÂN: Biến trở hành trình TRÁI lỗi (GPIO34).\n\nKHẮC PHỤC: Kiểm tra dây + cơ cấu bám trục.';
    }
    if (has('POT_R')) {
      return 'NGUYÊN NHÂN: Biến trở hành trình PHẢI lỗi (GPIO35).\n\nKHẮC PHỤC: Kiểm tra dây + cơ cấu bám trục.';
    }
    if (has('ACS')) {
      return 'NGUYÊN NHÂN: Cảm biến dòng ACS712 đọc điện áp nghỉ bất thường (lệch xa 2.5V).\n\n'
          'KHẮC PHỤC: Kiểm tra nguồn 5V cho ACS712 và dây tín hiệu OUT (GPIO39 trái, GPIO33 phải).';
    }
    if (has('low_battery') || has('LOW_BAT') || has('brownout')) {
      return 'NGUYÊN NHÂN: Điện áp nguồn tụt thấp (<10.5V) — hệ thống tự khoá an toàn.\n\n'
          'KHẮC PHỤC: Sạc/đổi ắc-quy. Kiểm tra sụt áp khi motor/solenoid kéo dòng lớn.';
    }
    if (has('overcurrent') || has('over')) {
      return 'NGUYÊN NHÂN: Dòng động cơ vượt ngưỡng (kẹt cơ khí hoặc quá tải).\n\n'
          'KHẮC PHỤC: Kiểm tra xi lanh có bị kẹt/quá hành trình không.';
    }
    if (has('shutdown_sw')) {
      return 'NGUYÊN NHÂN: Công tắc dừng khẩn (GPIO25) đang ở trạng thái kích hoạt.\n\n'
          'KHẮC PHỤC: Nhả/tắt công tắc dừng khẩn. (Manual DEV có thể bypass.)';
    }
    if (has('MANY_DEGRADED')) {
      return 'NGUYÊN NHÂN: Nhiều cảm biến cùng suy giảm (≥3) → hệ hạ cấp.\n\n'
          'KHẮC PHỤC: Mở DIA để xem chi tiết phần nào đang suy giảm.';
    }
    if (has('slope')) {
      return 'NGUYÊN NHÂN: Góc dốc (pitch) vượt ngưỡng an toàn.\n\n'
          'KHẮC PHỤC: Đặt xe phẳng hơn. Nếu sai do gá MPU lệch → calib lại (CAL:1).';
    }

    // ── ACK thường gặp ─────────────────────────────────────────
    if (type == SystemMessageType.ack) {
      if (has('MOD_MANUAL') || has('FORCED')) return 'Đã chuyển sang chế độ Manual (DEV).';
      if (has('MOD_AUTO')) return 'Đã chuyển sang chế độ Auto.';
      if (has('CAL')) return 'Liên quan hiệu chuẩn MPU/ToF.';
      if (has('SAV')) return 'Đã lưu cấu hình vào bộ nhớ NVS.';
      return 'ESP32 xác nhận đã nhận lệnh: $c';
    }

    return 'Không có giải thích chi tiết cho thông điệp này.\nNội dung gốc: $c';
  }

  /// Định dạng giờ: "HH:MM:SS"
  String get formattedTime {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
  }
}
