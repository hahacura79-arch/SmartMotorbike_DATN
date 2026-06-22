import 'package:flutter_test/flutter_test.dart';
import 'package:app_v2/models/test_scenario.dart';
import 'package:app_v2/services/test_pdf_builder.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('builds a PDF with Vietnamese and symbols', () async {
    final bytes = await buildTestReportPdf(
      session: TestSession(
        testerName: 'Đỗ Ánh',
        weatherCondition: 'Nắng nhẹ ±5° → đường khô',
        createdAt: DateTime(2026, 5, 19),
      ),
      results: {
        'B03': TestResult(
          scenarioId: 'B03',
          status: TestResultStatus.pass,
          actualObservation: 'Ổn định ±0.5°, Δpos ≈ 15mm, ≤500ms, 📸',
          notes: 'Có dấu ✓ ✗ → ≤ ≥ ≈ Δ ° ±',
          testTime: DateTime(2026, 5, 19, 9, 30),
          chartDataCsv:
              'time,speed_kmh,roll_deg,pitch_deg,yaw_deg,posL_mm,posR_mm,battery_V,solL,solR,lockL,lockR,kickstand,state\n'
              '2026-05-19T09:30:00,0.0,0.10,0.20,0.00,12.0,12.0,12.4,0,0,1,1,0,STANDBY\n'
              '2026-05-19T09:30:05,0.0,2.20,0.40,0.00,22.0,18.0,12.4,0,0,1,1,0,TEST\n'
              '2026-05-19T09:30:10,0.0,0.30,0.10,0.00,12.5,12.4,12.3,0,0,1,1,0,STANDBY\n',
        ),
      },
    );

    expect(bytes.length, greaterThan(1000));
    expect(String.fromCharCodes(bytes.take(4)), '%PDF');
  });
}
