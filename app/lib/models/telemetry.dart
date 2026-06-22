import 'package:flutter/material.dart';

/// FaultLevel - mức tin cậy tổng của hệ thống (trục độc lập với sysMode).
/// Đồng bộ với enum `sys::FaultLevel` trong firmware ESP32_Ce.
enum FaultLevel { ok, degraded, limp, fault }

extension FaultLevelExt on FaultLevel {
  String get label {
    switch (this) {
      case FaultLevel.ok:
        return 'OK';
      case FaultLevel.degraded:
        return 'DEGRADED';
      case FaultLevel.limp:
        return 'LIMP';
      case FaultLevel.fault:
        return 'FAULT';
    }
  }

  String get displayLabel {
    switch (this) {
      case FaultLevel.ok:
        return 'Bình thường';
      case FaultLevel.degraded:
        return 'Suy giảm';
      case FaultLevel.limp:
        return 'Hạn chế';
      case FaultLevel.fault:
        return 'Lỗi nghiêm trọng';
    }
  }

  Color get color {
    switch (this) {
      case FaultLevel.ok:
        return Colors.greenAccent;
      case FaultLevel.degraded:
        return Colors.yellowAccent;
      case FaultLevel.limp:
        return Colors.orangeAccent;
      case FaultLevel.fault:
        return Colors.redAccent;
    }
  }

  IconData get icon {
    switch (this) {
      case FaultLevel.ok:
        return Icons.verified_outlined;
      case FaultLevel.degraded:
        return Icons.warning_amber_outlined;
      case FaultLevel.limp:
        return Icons.report_problem_outlined;
      case FaultLevel.fault:
        return Icons.dangerous_outlined;
    }
  }

  static FaultLevel fromInt(int v) {
    switch (v) {
      case 1:
        return FaultLevel.degraded;
      case 2:
        return FaultLevel.limp;
      case 3:
        return FaultLevel.fault;
      case 0:
      default:
        return FaultLevel.ok;
    }
  }
}

class Telemetry {
  final double speed, roll, pitch, yaw, posL, posR;
  final double battery; // V — điện áp ắc-quy từ telemetry
  final double current; // A — max(abs(left), abs(right)) để tương thích app cũ
  final double currentL, currentR; // A — dòng riêng từng xi lanh
  final double targetL,
      targetR; // mm — vị trí mục tiêu firmware đang điều khiển
  final double rollRate; // °/s — tốc độ nghiêng để vẽ dao động/phục hồi
  final int potRawL, potRawR; // ADC 0-4095, dùng khi calib hành trình
  final int tofLmm, tofRmm; // mm, -1 = chưa có mẫu hợp lệ
  final bool solL, solR; // Trạng thái solenoid (ON/OFF)
  final bool lockL, lockR; // Trạng thái khóa cơ khí (LOCKED/UNLOCKED)
  final bool kickstand; // legacy field, hiện firmware mới luôn gửi 0
  final bool shutdownButton;
  final bool motorL, motorR;
  final int cylFaultL, cylFaultR;
  final bool armed, autoOk, mpuHealthy, overCurrentL, overCurrentR;
  final bool tofOkL, tofOkR, tcaOk;
  final String diagBlock;
  final String tofFault;
  final String sysMode;

  /// EXTENSION từ firmware ESP32_Ce (field 39).
  /// Firmware cũ không gửi → default OK.
  final FaultLevel faultLevel;

  /// Lý do mức lỗi hiện tại (field 49, ESP32_Ce): "OK"/"BTS_L"/"IMU_FAIL"/...
  /// Dùng để hiển thị + ghi nhật ký NGUYÊN NHÂN khi mức lỗi đổi.
  final String faultReason;

  /// Wave 4 extension (fields 40..47, ESP32_Ce). Firmware cũ → default neutral.
  /// `aiKind`: 0=none, 1=BumpIgnore, 2=SkidEmergency, 3=SteadyLoadComp.
  final int aiKind;
  final double slopePitchDeg;
  final bool slopeWarn;
  final double yawRateDps;
  final bool cornering;
  final int groundLmm;
  final int groundRmm;
  final double parkTargetLmm;
  final double parkTargetRmm;

  /// Estimator firmware (fields 50..53). Firmware TÍNH sẵn nghiêng THÂN thật + góc lái
  /// (tách nhiễu lái bằng ToF+MPU) để AUTO dùng; app mô phỏng vẽ THẲNG từ đây.
  /// `estimatorValid` = firmware có gửi (gói đủ dài) → app dùng; cũ → app tự fusion.
  final double bodyRollDeg; // nghiêng THÂN (miễn nhiễm lái)
  final double steerDeg; // góc lái
  final double leanTofDeg; // nghiêng từ ToF đã lọc trong firmware
  final bool steering; // đang bẻ lái?
  final bool estimatorValid;

  /// Field 54 (The_End): NHẢ-QUẸO đang chạy — 0=không, 1=nhấc chân TRÁI, 2=nhấc chân PHẢI.
  /// Firmware nhả chốt + rút xilanh bên quẹo để xe nghiêng vào cua khi xuất phát chậm.
  final int turnAssist;

  /// Fields 55..61 (The_End 2026-06-13) — thu thập dữ liệu Bước 7 + tối ưu BT.
  /// Firmware cũ không gửi → default. `stow7Valid` chỉ bật khi đủ toàn bộ field 55..61.
  final int fwMs; // 55: mốc thời gian firmware (ms) — trục thời gian CHÍNH XÁC
  final int seq; // 56: số thứ tự gói — phát hiện rớt
  final double speedFilt; // 57: tốc độ đã lọc EMA (hiển thị mượt)
  final int sfPct; // 58: % chống chân theo nấc (100=chống hết, 0=home)
  final double turnLiftMm; // 59: lượng nhấc chân bên cua
  final int autoCmd; // 60: 0 Hold,1 Deploy,2 Stow,3 TurnRelease,4 StowFollow
  final bool brakeFast; // 61: đang phanh gấp
  final bool stow7Valid;

  const Telemetry({
    this.speed = 0,
    this.roll = 0,
    this.pitch = 0,
    this.yaw = 0,
    this.posL = 0,
    this.posR = 0,
    this.battery = 0,
    this.current = 0,
    this.currentL = 0,
    this.currentR = 0,
    this.targetL = 0,
    this.targetR = 0,
    this.rollRate = 0,
    this.potRawL = 0,
    this.potRawR = 0,
    this.tofLmm = -1,
    this.tofRmm = -1,
    this.solL = false,
    this.solR = false,
    this.lockL = false,
    this.lockR = false,
    this.kickstand = false,
    this.shutdownButton = false,
    this.motorL = false,
    this.motorR = false,
    this.cylFaultL = 0,
    this.cylFaultR = 0,
    this.armed = false,
    this.autoOk = false,
    this.mpuHealthy = false,
    this.overCurrentL = false,
    this.overCurrentR = false,
    this.tofOkL = false,
    this.tofOkR = false,
    this.tcaOk = false,
    this.diagBlock = '',
    this.tofFault = '',
    this.sysMode = 'STANDBY',
    this.faultLevel = FaultLevel.ok,
    this.faultReason = '',
    this.aiKind = 0,
    this.slopePitchDeg = 0,
    this.slopeWarn = false,
    this.yawRateDps = 0,
    this.cornering = false,
    this.groundLmm = 0,
    this.groundRmm = 0,
    this.parkTargetLmm = 0,
    this.parkTargetRmm = 0,
    this.bodyRollDeg = 0,
    this.steerDeg = 0,
    this.leanTofDeg = 0,
    this.steering = false,
    this.estimatorValid = false,
    this.turnAssist = 0,
    this.fwMs = 0,
    this.seq = 0,
    this.speedFilt = 0,
    this.sfPct = 100,
    this.turnLiftMm = 0,
    this.autoCmd = 0,
    this.brakeFast = false,
    this.stow7Valid = false,
  });

  /// Nhãn lệnh AUTO cho UI (field 60).
  String get autoCmdLabel {
    switch (autoCmd) {
      case 1:
        return 'HẠ CHÂN';
      case 2:
        return 'THU CHÂN';
      case 3:
        return 'NHẢ QUẸO';
      case 4:
        return 'BÁM NẤC';
      default:
        return 'CHỜ';
    }
  }

  /// Tên AI override (cho UI).
  String get aiKindLabel {
    switch (aiKind) {
      case 1:
        return 'AI: ổ gà';
      case 2:
        return 'AI: phanh khẩn';
      case 3:
        return 'AI: bù tải';
      default:
        return '';
    }
  }

  bool get aiActive => aiKind != 0;

  // Giao thức nhận từ ESP32: DATA append-only 62 phần tử (0..61).
  // 40..49 giữ tương thích với protocol cũ; auto/app hiện dùng estimator 50..54:
  // bodyRoll, steerDeg, leanTof, steering, turnAssist; 55..61 là nhóm telemetry AUTO.
  //
  // Index 39 (faultLevel) là EXTENSION của ESP32_Ce - firmware cũ không gửi.
  // Index 50..53 (bodyRoll,steerDeg,leanTof,steering) = EXTENSION estimator The_End:
  // firmware tính sẵn nghiêng thân thật + góc lái (ToF+MPU) để AUTO dùng & app vẽ thẳng.
  // Tương thích ngược: mọi field thiếu lấy default (estimatorValid=false → app tự fusion).
  /// Trả về null nếu gói rõ ràng không hợp lệ (header thiếu / quá ngắn).
  /// Caller nên dùng method này thay vì `fromCsv` để bắt được packet hỏng,
  /// đặc biệt quan trọng cho log an toàn (không lẫn vào DATA giả).
  static Telemetry? tryParseCsv(List<String> p) {
    if (p.length < 13) return null;
    if (p[0].trim() != 'DATA') return null;
    return Telemetry.fromCsv(p);
  }

  factory Telemetry.fromCsv(List<String> p) {
    if (p.length < 13) return const Telemetry();
    double d(int i, [double fallback = 0]) =>
        p.length > i ? (double.tryParse(p[i].trim()) ?? fallback) : fallback;
    int n(int i, [int fallback = 0]) =>
        p.length > i ? (int.tryParse(p[i].trim()) ?? fallback) : fallback;
    bool b(int i) => p.length > i && p[i].trim() == '1';

    final mode = p[12].trim();
    final shutdown = b(13) || mode == 'SHUTDOWN';
    final battery = d(14);
    final posL = d(5);
    final posR = d(6);
    final current = d(18);

    return Telemetry(
      speed: d(1),
      roll: d(2),
      pitch: d(3),
      yaw: d(4),
      posL: posL,
      posR: posR,
      solL: b(7),
      solR: b(8),
      lockL: b(9),
      lockR: b(10),
      kickstand: b(11),
      sysMode: mode,
      shutdownButton: shutdown,
      battery: battery,
      targetL: d(15, posL),
      targetR: d(16, posR),
      rollRate: d(17),
      current: current,
      currentL: d(19, current),
      currentR: d(20, current),
      potRawL: n(21),
      potRawR: n(22),
      motorL: b(23),
      motorR: b(24),
      cylFaultL: n(25),
      cylFaultR: n(26),
      armed: p.length > 27 ? b(27) : mode != 'SAFE_BOOT',
      autoOk: p.length > 28 ? b(28) : mode != 'SAFE_BOOT',
      mpuHealthy: p.length > 29 ? b(29) : mode != 'SAFE_BOOT',
      overCurrentL: b(30),
      overCurrentR: b(31),
      diagBlock: p.length > 32 ? p[32].trim() : '',
      tofLmm: n(33, -1),
      tofRmm: n(34, -1),
      tofOkL: b(35),
      tofOkR: b(36),
      tcaOk: b(37),
      tofFault: p.length > 38 ? p[38].trim() : '',
      // ESP32_Ce extension. Nếu không có field 39 → giả định OK (tương thích firmware cũ).
      faultLevel: FaultLevelExt.fromInt(n(39, 0)),
      // Wave 4 extension fields 40..48
      aiKind: n(40, 0),
      slopePitchDeg: d(41),
      slopeWarn: b(42),
      yawRateDps: d(43),
      cornering: b(44),
      groundLmm: n(45),
      groundRmm: n(46),
      parkTargetLmm: d(47),
      parkTargetRmm: d(48),
      faultReason: p.length > 49 ? p[49].trim() : '',
      // Estimator (fields 50..53). Firmware cũ không gửi → estimatorValid=false → app tự fusion.
      bodyRollDeg: d(50),
      steerDeg: d(51),
      leanTofDeg: d(52),
      steering: b(53),
      estimatorValid: p.length > 53,
      // Field 54: nhả-quẹo (0/1/2). Firmware cũ không gửi → 0.
      turnAssist: n(54, 0),
      // Fields 55..61 (Bước 7). Firmware cũ thiếu → default; stow7Valid=false.
      fwMs: n(55, 0),
      seq: n(56, 0),
      speedFilt: d(57, d(1)), // thiếu → fallback tốc độ thô (field 1)
      sfPct: n(58, 100),
      turnLiftMm: d(59, 0),
      autoCmd: n(60, 0),
      brakeFast: b(61),
      stow7Valid: p.length > 61,
    );
  }

  bool get safeBoot => sysMode == 'SAFE_BOOT' || !armed;
  bool get autoMode => autoOk;
  bool get hasCylinderFault => cylFaultL != 0 || cylFaultR != 0;
  bool get hasOverCurrent => overCurrentL || overCurrentR;
  bool get hasTof => tofOkL || tofOkR;

  /// Có thực sự đang trong tình trạng cần cảnh báo người dùng không.
  /// Mức Degraded chấp nhận được, Limp/Fault cần can thiệp.
  bool get needsAttention =>
      faultLevel == FaultLevel.limp || faultLevel == FaultLevel.fault;

  String cylinderFaultLabel(int code) {
    switch (code) {
      case 0:
        return 'OK';
      case 1:
        return 'JAM';
      case 2:
        return 'POT';
      case 3:
        return 'LOCK';
      default:
        return 'F$code';
    }
  }
}
