/// Báo cáo chẩn đoán đa dòng nhận từ firmware ESP32_Ce khi gửi lệnh `DIA` hoặc `CHK`.
///
/// Firmware trả về:
/// ```
/// DIAG,BEGIN
/// DIAG,I2C,MPU6050,0x68,OK
/// DIAG,ADC,POT_L,raw=1234,mm=45.2,OK
/// DIAG,DI,SHUTDOWN,RELEASED
/// ...
/// DIAG,STATE,fsm=2,fault_lvl=0,armed=1,reason=ok
/// DIAG,ARM,OK
/// DIAG,END
/// ```
///
/// App tích lũy từng dòng giữa `BEGIN`/`END` rồi tạo 1 [DiagnosticReport] hoàn chỉnh.
class DiagnosticEntry {
  final String category; // I2C / ADC / DI / IMU / STATE / ARM
  final String name; // MPU6050, POT_L, SHUTDOWN, ...
  final String details; // phần còn lại của dòng (chưa parse sâu)
  final String? status; // OK / DEGRADED / FAILED / RELEASED / PRESSED / ...

  const DiagnosticEntry({
    required this.category,
    required this.name,
    required this.details,
    this.status,
  });

  bool get isHealthy =>
      status == null ||
      status == 'OK' ||
      status == 'RELEASED' ||
      status == 'LOCKED' ||
      status == 'OPEN';

  /// Parse 1 dòng "DIAG,CATEGORY,NAME,...".
  /// Trả về null nếu dòng không hợp lệ.
  static DiagnosticEntry? fromLine(String line) {
    if (!line.startsWith('DIAG,')) return null;
    final parts = line.split(',');
    if (parts.length < 3) return null;
    final cat = parts[1];
    if (cat == 'BEGIN' || cat == 'END') return null;
    final name = parts.length > 2 ? parts[2] : '';
    final rest = parts.length > 3 ? parts.sublist(3).join(',') : '';
    // Status thường là token cuối cùng nếu là từ in hoa.
    String? status;
    for (final token in parts.sublist(3).reversed) {
      final t = token.trim();
      if (t == 'OK' ||
          t == 'DEGRADED' ||
          t == 'FAILED' ||
          t == 'UNKNOWN' ||
          t == 'PRESSED' ||
          t == 'RELEASED' ||
          t == 'LOCKED' ||
          t == 'OPEN') {
        status = t;
        break;
      }
    }
    return DiagnosticEntry(
      category: cat,
      name: name,
      details: rest,
      status: status,
    );
  }
}

class DiagnosticReport {
  final DateTime time;
  final List<DiagnosticEntry> entries;
  final bool armEligible;
  final List<String> armFailReasons;

  const DiagnosticReport({
    required this.time,
    required this.entries,
    required this.armEligible,
    required this.armFailReasons,
  });

  int get totalCount => entries.length;
  int get unhealthyCount => entries.where((e) => !e.isHealthy).length;
  bool get allHealthy => unhealthyCount == 0;

  Iterable<DiagnosticEntry> byCategory(String cat) =>
      entries.where((e) => e.category == cat);

  /// Builder: tích lũy line trong khi nhận BT, hoàn thiện khi gặp `DIAG,END`.
  static DiagnosticReport? buildFromLines(Iterable<String> lines) {
    final entries = <DiagnosticEntry>[];
    bool armOk = true;
    final reasons = <String>[];
    bool sawBegin = false;
    bool sawEnd = false;
    for (final raw in lines) {
      final line = raw.trim();
      if (line == 'DIAG,BEGIN') {
        sawBegin = true;
        entries.clear();
        continue;
      }
      if (line == 'DIAG,END') {
        sawEnd = true;
        break;
      }
      if (!line.startsWith('DIAG,')) continue;

      // Trường hợp đặc biệt: DIAG,ARM,FAIL,count=N,reason1,reason2,...
      if (line.startsWith('DIAG,ARM,FAIL')) {
        armOk = false;
        final parts = line.split(',');
        // Bỏ qua "DIAG,ARM,FAIL,count=N", lấy reason từ index 4 trở đi.
        for (int i = 4; i < parts.length; i++) {
          final r = parts[i].trim();
          if (r.isNotEmpty) reasons.add(r);
        }
        continue;
      }
      if (line == 'DIAG,ARM,OK') {
        armOk = true;
        continue;
      }

      final e = DiagnosticEntry.fromLine(line);
      if (e != null) entries.add(e);
    }
    if (!sawBegin || !sawEnd) return null;
    return DiagnosticReport(
      time: DateTime.now(),
      entries: entries,
      armEligible: armOk,
      armFailReasons: reasons,
    );
  }
}
