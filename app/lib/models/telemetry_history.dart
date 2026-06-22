import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'telemetry.dart';

/// 1 mẫu telemetry kèm timestamp — phục vụ chart realtime + CSV export.
/// Lưu cả các giá trị logic (sol, lock, kick, mode) để CSV log đầy đủ.
class TelemetrySample {
  final DateTime time;
  final double speed, roll, pitch, yaw, posL, posR, battery;
  final double targetL, targetR, rollRate, current, currentL, currentR;
  final int potRawL, potRawR, tofLmm, tofRmm, cylFaultL, cylFaultR;
  final int turnAssist;
  final bool solL, solR, lockL, lockR, kickstand;
  final bool shutdownButton, motorL, motorR, armed, autoOk, mpuHealthy;
  final bool overCurrentL, overCurrentR;
  final bool tofOkL, tofOkR, tcaOk;
  final String diagBlock, tofFault;
  final String sysMode;

  /// Safety fault level (extension ESP32_Ce, default Ok cho firmware cũ).
  final FaultLevel faultLevel;

  /// Estimator The_End (firmware tính nghiêng THÂN thật + góc lái — fusion ToF+MPU).
  final double bodyRoll, steerDeg, leanTof;
  final bool steering, slopeWarn;

  /// Bước 7 (fields 55..61) — thu/thả chân theo nấc + tối ưu BT.
  final int
  fwMs; // mốc thời gian firmware (ms) — trục thời gian chuẩn cho chart
  final int seq; // số thứ tự gói — phát hiện rớt
  final double speedFilt; // tốc độ đã lọc EMA
  final int sfPct; // % chống theo nấc
  final double turnLiftMm; // lift bên cua
  final int autoCmd; // 0..4
  final bool brakeFast; // đang phanh gấp

  const TelemetrySample({
    required this.time,
    required this.speed,
    required this.roll,
    required this.pitch,
    required this.yaw,
    required this.posL,
    required this.posR,
    required this.battery,
    required this.targetL,
    required this.targetR,
    required this.rollRate,
    required this.current,
    required this.currentL,
    required this.currentR,
    required this.potRawL,
    required this.potRawR,
    required this.tofLmm,
    required this.tofRmm,
    required this.turnAssist,
    required this.solL,
    required this.solR,
    required this.lockL,
    required this.lockR,
    required this.kickstand,
    required this.shutdownButton,
    required this.motorL,
    required this.motorR,
    required this.cylFaultL,
    required this.cylFaultR,
    required this.armed,
    required this.autoOk,
    required this.mpuHealthy,
    required this.overCurrentL,
    required this.overCurrentR,
    required this.tofOkL,
    required this.tofOkR,
    required this.tcaOk,
    required this.diagBlock,
    required this.tofFault,
    required this.sysMode,
    this.faultLevel = FaultLevel.ok,
    this.bodyRoll = 0,
    this.steerDeg = 0,
    this.leanTof = 0,
    this.steering = false,
    this.slopeWarn = false,
    this.fwMs = 0,
    this.seq = 0,
    this.speedFilt = 0,
    this.sfPct = 100,
    this.turnLiftMm = 0,
    this.autoCmd = 0,
    this.brakeFast = false,
  });

  factory TelemetrySample.fromTelemetry(Telemetry t) => TelemetrySample(
    time: DateTime.now(),
    speed: t.speed,
    roll: t.roll,
    pitch: t.pitch,
    yaw: t.yaw,
    posL: t.posL,
    posR: t.posR,
    battery: t.battery,
    targetL: t.targetL,
    targetR: t.targetR,
    rollRate: t.rollRate,
    current: t.current,
    currentL: t.currentL,
    currentR: t.currentR,
    potRawL: t.potRawL,
    potRawR: t.potRawR,
    tofLmm: t.tofLmm,
    tofRmm: t.tofRmm,
    turnAssist: t.turnAssist,
    solL: t.solL,
    solR: t.solR,
    lockL: t.lockL,
    lockR: t.lockR,
    kickstand: t.kickstand,
    shutdownButton: t.shutdownButton,
    motorL: t.motorL,
    motorR: t.motorR,
    cylFaultL: t.cylFaultL,
    cylFaultR: t.cylFaultR,
    armed: t.armed,
    autoOk: t.autoOk,
    mpuHealthy: t.mpuHealthy,
    overCurrentL: t.overCurrentL,
    overCurrentR: t.overCurrentR,
    tofOkL: t.tofOkL,
    tofOkR: t.tofOkR,
    tcaOk: t.tcaOk,
    diagBlock: t.diagBlock,
    tofFault: t.tofFault,
    sysMode: t.sysMode,
    faultLevel: t.faultLevel,
    bodyRoll: t.estimatorValid ? t.bodyRollDeg : t.roll,
    steerDeg: t.steerDeg,
    leanTof: t.leanTofDeg,
    steering: t.steering,
    slopeWarn: t.slopeWarn,
    fwMs: t.fwMs,
    seq: t.seq,
    speedFilt: t.stow7Valid ? t.speedFilt : t.speed,
    sfPct: t.sfPct,
    turnLiftMm: t.turnLiftMm,
    autoCmd: t.autoCmd,
    brakeFast: t.brakeFast,
  );
}

/// Rolling buffer giữ mẫu telemetry trong WINDOW_MS gần nhất + lưu LOG đầy đủ
/// để export CSV.
///
/// 2 buffer riêng:
///   - `chartSamples`: trim 30s gần nhất, dùng cho LineChart (giới hạn 800 điểm,
///     đủ giữ 30 giây ở tốc độ telemetry khoảng 25 Hz)
///   - `tripLog`: KHÔNG trim — toàn bộ session từ lúc connect, dùng cho CSV.
///     Giới hạn 30000 mẫu (~20 phút @ 25Hz) để tránh OOM trên điện thoại yếu.
class TelemetryHistory extends ChangeNotifier {
  static const int chartWindowMs = 30000; // 30s cuộn
  static const int chartMaxPoints = 800;
  static const int tripLogMaxPoints = 30000;

  final List<TelemetrySample> chartSamples = [];
  final List<TelemetrySample> tripLog = [];
  DateTime? _sessionStart;

  void add(Telemetry t) {
    final s = TelemetrySample.fromTelemetry(t);
    _sessionStart ??= s.time;
    chartSamples.add(s);
    tripLog.add(s);

    // Trim chart: keep last 30s OR last 200 samples (whichever smaller)
    final cutoff = s.time.subtract(const Duration(milliseconds: chartWindowMs));
    while (chartSamples.isNotEmpty &&
        chartSamples.first.time.isBefore(cutoff)) {
      chartSamples.removeAt(0);
    }
    while (chartSamples.length > chartMaxPoints) {
      chartSamples.removeAt(0);
    }

    // Trip log: chỉ trim khi vượt max — giữ data oldest-first thay vì cuộn
    // (user thường muốn xem toàn bộ trip, nếu vượt thì cảnh báo)
    while (tripLog.length > tripLogMaxPoints) {
      tripLog.removeAt(0);
    }
    notifyListeners();
  }

  void clear() {
    chartSamples.clear();
    tripLog.clear();
    _sessionStart = null;
    _recordStart = null;
    _recordStop = null;
    notifyListeners();
  }

  DateTime? get sessionStart => _sessionStart;
  int get tripCount => tripLog.length;
  Duration get tripDuration {
    if (tripLog.isEmpty) return Duration.zero;
    return tripLog.last.time.difference(tripLog.first.time);
  }

  // ── GHI PHIÊN ĐO (record session) — đánh dấu mốc đo để xuất RIÊNG đoạn cần ──
  // Giúp "lấy số liệu chuyên nghiệp": bấm GHI ngay trước thao tác (vd: bật AUTO,
  // hạ chân trên dốc), bấm DỪNG sau đó → xuất CSV chỉ đoạn đó, kèm thời lượng/số mẫu.
  DateTime? _recordStart;
  DateTime? _recordStop;
  bool get isRecording => _recordStart != null && _recordStop == null;
  bool get hasRecording => _recordStart != null;

  void startRecording() {
    _recordStart = DateTime.now();
    _recordStop = null;
    notifyListeners();
  }

  void stopRecording() {
    if (_recordStart != null && _recordStop == null) {
      _recordStop = DateTime.now();
      notifyListeners();
    }
  }

  void clearRecording() {
    _recordStart = null;
    _recordStop = null;
    notifyListeners();
  }

  List<TelemetrySample> get recordedSamples {
    if (_recordStart == null) return const [];
    final end = _recordStop ?? DateTime.now();
    return tripLog
        .where((s) => !s.time.isBefore(_recordStart!) && !s.time.isAfter(end))
        .toList();
  }

  int get recordCount => recordedSamples.length;
  Duration get recordDuration {
    if (_recordStart == null) return Duration.zero;
    return (_recordStop ?? DateTime.now()).difference(_recordStart!);
  }

  /// Xuất CSV CHỈ đoạn đã ghi (full, không downsample). Tên file có hậu tố _record.
  Future<File> writeRecordedCsvFile() async {
    final dir = await getApplicationDocumentsDirectory();
    final now = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    final name =
        'smartmotorbike_record_${now.year}${two(now.month)}${two(now.day)}_'
        '${two(now.hour)}${two(now.minute)}${two(now.second)}.csv';
    final file = File('${dir.path}/$name');
    await file.writeAsString(samplesToCsv(recordedSamples, maxPoints: -1));
    return file;
  }

  /// Sinh CSV string từ tripLog **đầy đủ, KHÔNG downsample** — log an toàn cho
  /// đồ án phải giữ nguyên timeline. Dùng [samplesToCsv] với maxPoints tuỳ chọn
  /// khi muốn rút gọn cho PDF preview.
  String toCsv() {
    return samplesToCsv(tripLog, maxPoints: -1);
  }

  /// Sinh CSV từ danh sách mẫu bất kỳ. Truyền `maxPoints = -1` để giữ FULL
  /// (cho log an toàn). Truyền số dương để rút gọn đều theo thời gian
  /// (dùng cho PDF report).
  static String samplesToCsv(
    List<TelemetrySample> samples, {
    int maxPoints = 300,
  }) {
    final selected = (maxPoints < 0)
        ? samples
        : _downsample(samples, maxPoints: maxPoints);
    final buf = StringBuffer();
    buf.writeln(
      'time,speed_kmh,roll_deg,pitch_deg,yaw_deg,posL_mm,posR_mm,'
      'targetL_mm,targetR_mm,rollRate_dps,battery_V,current_A,currentL_A,currentR_A,'
      'potRawL,potRawR,tofL_mm,tofR_mm,tofOkL,tofOkR,tcaOk,tofFault,'
      'solL,solR,lockL,lockR,kickstand,shutdown,motorL,motorR,'
      'cylFaultL,cylFaultR,armed,autoOk,mpuOk,overCurrentL,overCurrentR,diagBlock,state,'
      'faultLevel,bodyRoll_deg,steer_deg,leanTof_deg,steering,turnAssist,slopeWarn,'
      'fw_ms,seq,speed_filt_kmh,sf_pct,turn_lift_mm,auto_cmd,brake_fast',
    );
    for (final s in selected) {
      buf.write(s.time.toIso8601String());
      buf.write(',');
      buf.write(s.speed.toStringAsFixed(1));
      buf.write(',');
      buf.write(s.roll.toStringAsFixed(2));
      buf.write(',');
      buf.write(s.pitch.toStringAsFixed(2));
      buf.write(',');
      buf.write(s.yaw.toStringAsFixed(2));
      buf.write(',');
      buf.write(s.posL.toStringAsFixed(1));
      buf.write(',');
      buf.write(s.posR.toStringAsFixed(1));
      buf.write(',');
      buf.write(s.targetL.toStringAsFixed(1));
      buf.write(',');
      buf.write(s.targetR.toStringAsFixed(1));
      buf.write(',');
      buf.write(s.rollRate.toStringAsFixed(2));
      buf.write(',');
      buf.write(s.battery.toStringAsFixed(1));
      buf.write(',');
      buf.write(s.current.toStringAsFixed(2));
      buf.write(',');
      buf.write(s.currentL.toStringAsFixed(2));
      buf.write(',');
      buf.write(s.currentR.toStringAsFixed(2));
      buf.write(',');
      buf.write(s.potRawL);
      buf.write(',');
      buf.write(s.potRawR);
      buf.write(',');
      buf.write(s.tofLmm);
      buf.write(',');
      buf.write(s.tofRmm);
      buf.write(',');
      buf.write(s.tofOkL ? 1 : 0);
      buf.write(',');
      buf.write(s.tofOkR ? 1 : 0);
      buf.write(',');
      buf.write(s.tcaOk ? 1 : 0);
      buf.write(',');
      buf.write(s.tofFault.replaceAll(',', ';'));
      buf.write(',');
      buf.write(s.solL ? 1 : 0);
      buf.write(',');
      buf.write(s.solR ? 1 : 0);
      buf.write(',');
      buf.write(s.lockL ? 1 : 0);
      buf.write(',');
      buf.write(s.lockR ? 1 : 0);
      buf.write(',');
      buf.write(s.kickstand ? 1 : 0);
      buf.write(',');
      buf.write(s.shutdownButton ? 1 : 0);
      buf.write(',');
      buf.write(s.motorL ? 1 : 0);
      buf.write(',');
      buf.write(s.motorR ? 1 : 0);
      buf.write(',');
      buf.write(s.cylFaultL);
      buf.write(',');
      buf.write(s.cylFaultR);
      buf.write(',');
      buf.write(s.armed ? 1 : 0);
      buf.write(',');
      buf.write(s.autoOk ? 1 : 0);
      buf.write(',');
      buf.write(s.mpuHealthy ? 1 : 0);
      buf.write(',');
      buf.write(s.overCurrentL ? 1 : 0);
      buf.write(',');
      buf.write(s.overCurrentR ? 1 : 0);
      buf.write(',');
      buf.write(s.diagBlock.replaceAll(',', ';'));
      buf.write(',');
      buf.write(s.sysMode);
      buf.write(',');
      buf.write(s.faultLevel.label);
      buf.write(',');
      buf.write(s.bodyRoll.toStringAsFixed(2));
      buf.write(',');
      buf.write(s.steerDeg.toStringAsFixed(1));
      buf.write(',');
      buf.write(s.leanTof.toStringAsFixed(2));
      buf.write(',');
      buf.write(s.steering ? 1 : 0);
      buf.write(',');
      buf.write(s.turnAssist);
      buf.write(',');
      buf.write(s.slopeWarn ? 1 : 0);
      buf.write(',');
      buf.write(s.fwMs);
      buf.write(',');
      buf.write(s.seq);
      buf.write(',');
      buf.write(s.speedFilt.toStringAsFixed(2));
      buf.write(',');
      buf.write(s.sfPct);
      buf.write(',');
      buf.write(s.turnLiftMm.toStringAsFixed(1));
      buf.write(',');
      buf.write(s.autoCmd);
      buf.write(',');
      buf.writeln(s.brakeFast ? 1 : 0);
    }
    return buf.toString();
  }

  static List<TelemetrySample> _downsample(
    List<TelemetrySample> samples, {
    required int maxPoints,
  }) {
    if (samples.length <= maxPoints) return List<TelemetrySample>.from(samples);
    if (maxPoints <= 2) return [samples.first, samples.last];
    final result = <TelemetrySample>[];
    for (int i = 0; i < maxPoints; i++) {
      final idx = (i * (samples.length - 1) / (maxPoints - 1)).round();
      result.add(samples[idx]);
    }
    return result;
  }

  /// Ghi CSV ra file trong thư mục Documents của app, trả về đường dẫn.
  /// Tên file: smartmotorbike_trip_YYYYMMDD_HHMMSS.csv
  Future<File> writeCsvFile() async {
    final dir = await getApplicationDocumentsDirectory();
    final now = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    final name =
        'smartmotorbike_trip_${now.year}${two(now.month)}${two(now.day)}_'
        '${two(now.hour)}${two(now.minute)}${two(now.second)}.csv';
    final file = File('${dir.path}/$name');
    await file.writeAsString(toCsv());
    return file;
  }
}
