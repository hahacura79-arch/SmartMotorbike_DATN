import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import '../models/telemetry_history.dart';
import '../models/test_scenario.dart';
import 'test_pdf_builder.dart';

// ==========================================================
// XUẤT RIÊNG TỪNG TEST — mỗi bài 1 file PDF + 1 file CSV, tự đặt tên.
//   Tên: <id>_<YYYYMMDD_HHMMSS>.<ext>  (vd T03_20260613_143000.csv)
//   Lưu vào thư mục Documents của app + mở hộp Share để gửi sang máy.
// ==========================================================

String _timestamp() {
  final n = DateTime.now();
  String two(int x) => x.toString().padLeft(2, '0');
  return '${n.year}${two(n.month)}${two(n.day)}_'
      '${two(n.hour)}${two(n.minute)}${two(n.second)}';
}

/// Xuất CSV ĐẦY ĐỦ (không downsample) của riêng 1 test → lưu + share.
/// Trả về đường dẫn file để hiển thị cho người dùng.
Future<String> exportTestCsv({
  required TestScenario scenario,
  required List<TelemetrySample> samples,
}) async {
  final dir = await getApplicationDocumentsDirectory();
  final name = '${scenario.id}_${_timestamp()}.csv';
  final file = File('${dir.path}/$name');
  await file.writeAsString(
    TelemetryHistory.samplesToCsv(samples, maxPoints: -1),
  );
  await Share.shareXFiles(
    [XFile(file.path, mimeType: 'text/csv')],
    subject: 'SmartMotorbike — ${scenario.id} dữ liệu',
    text: 'Dữ liệu test ${scenario.id}: ${scenario.title} (${samples.length} mẫu).',
  );
  return file.path;
}

/// Xuất PDF báo cáo CHỈ cho 1 test (tái dùng buildTestReportPdf với 1 scenario).
Future<String> exportTestPdf({
  required TestScenario scenario,
  required TestResult result,
  required TestSession session,
  String btDevice = '',
}) async {
  final bytes = await buildTestReportPdf(
    session: session.copyWith(btDevice: btDevice),
    results: {scenario.id: result},
    scenarios: [scenario],
    reportTitle: 'BÁO CÁO TEST ${scenario.id}',
    reportSubtitle: scenario.title,
  );
  final dir = await getApplicationDocumentsDirectory();
  final name = '${scenario.id}_${_timestamp()}.pdf';
  final file = File('${dir.path}/$name');
  await file.writeAsBytes(bytes);
  await Share.shareXFiles(
    [XFile(file.path, mimeType: 'application/pdf')],
    subject: 'SmartMotorbike — ${scenario.id} báo cáo',
    text: 'Báo cáo test ${scenario.id}: ${scenario.title}.',
  );
  return file.path;
}
