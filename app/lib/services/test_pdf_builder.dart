import 'dart:typed_data';
import 'dart:math' as math;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import '../data/test_scenarios.dart';
import '../models/test_scenario.dart';

// ==========================================================
// PDF BUILDER — báo cáo kiểm thử
// ==========================================================
// Cấu trúc:
//   Page 1:   Cover
//   Page 2:   Executive summary table + issues list
//   Page 3+:  Detail per test (mỗi test ~1 trang)
//   Cuối:     Appendix raw snapshot CSV
// ==========================================================

Future<Uint8List> buildTestReportPdf({
  required TestSession session,
  required Map<String, TestResult> results,
  List<TestScenario> scenarios = kTestScenarios,
  String reportTitle = 'BÁO CÁO KIỂM THỬ HIỆU CHỈNH',
  String reportSubtitle = 'HỆ THỐNG CÂN BẰNG XE MÁY (DATN)',
  String reportNote =
      'Sinh tự động bởi SmartMotorbike App - dùng PDF này để đối chiếu lỗi và hiệu chỉnh hệ thống.',
}) async {
  final ttf = await PdfGoogleFonts.robotoRegular();
  final ttfBold = await PdfGoogleFonts.robotoBold();
  final ttfItalic = await PdfGoogleFonts.robotoItalic();
  final symbolFont = await PdfGoogleFonts.notoSansSymbolsRegular();
  final symbolFont2 = await PdfGoogleFonts.notoSansSymbols2Regular();
  final theme = pw.ThemeData.withFont(
    base: ttf,
    bold: ttfBold,
    italic: ttfItalic,
    fontFallback: [symbolFont, symbolFont2],
  );

  final doc = pw.Document(
    theme: theme,
    title: 'SmartMotorbike Test Report',
    author: session.testerName.isEmpty ? 'DATN team' : session.testerName,
    creator: 'SmartMotorbike App',
  );

  // ─ Page 1: Cover ──────────────────────────────────────
  doc.addPage(
    pw.Page(
      pageFormat: PdfPageFormat.a4,
      build: (context) => _buildCover(
        session,
        results,
        scenarios,
        reportTitle,
        reportSubtitle,
        reportNote,
      ),
    ),
  );

  // ─ Page 2: Summary ────────────────────────────────────
  doc.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      header: (_) => _pageHeader('TÓM TẮT KẾT QUẢ'),
      footer: _pageFooter,
      build: (_) => [
        _buildSummaryTable(results, scenarios),
        pw.SizedBox(height: 16),
        _buildIssuesList(results, scenarios),
      ],
    ),
  );

  // ─ Pages 3+: Detail per test ──────────────────────────
  for (final sc in scenarios) {
    final r = results[sc.id];
    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        header: (_) => _pageHeader('${sc.id} · ${sc.title}'),
        footer: _pageFooter,
        build: (_) => _buildScenarioDetail(sc, r),
      ),
    );
  }

  return await doc.save();
}

// ═══════════════════════════════════════════════════════════
// COVER
// ═══════════════════════════════════════════════════════════
pw.Widget _buildCover(
  TestSession s,
  Map<String, TestResult> results,
  List<TestScenario> scenarios,
  String reportTitle,
  String reportSubtitle,
  String reportNote,
) {
  final n = results.length;
  final pass = results.values
      .where((r) => r.status == TestResultStatus.pass)
      .length;
  final fail = results.values
      .where((r) => r.status == TestResultStatus.fail)
      .length;
  final partial = results.values
      .where((r) => r.status == TestResultStatus.partial)
      .length;
  final pct = scenarios.isEmpty ? 0 : (pass * 100 / scenarios.length).round();

  return pw.Column(
    crossAxisAlignment: pw.CrossAxisAlignment.start,
    children: [
      pw.SizedBox(height: 40),
      pw.Text(
        reportTitle,
        style: pw.TextStyle(fontSize: 26, fontWeight: pw.FontWeight.bold),
      ),
      pw.Text(
        reportSubtitle,
        style: pw.TextStyle(fontSize: 18, color: PdfColors.grey700),
      ),
      pw.SizedBox(height: 30),
      pw.Container(height: 2, color: PdfColors.grey400),
      pw.SizedBox(height: 20),
      _kv('Ngày báo cáo', _fmt(DateTime.now())),
      _kv('Phiên test bắt đầu', _fmt(s.createdAt)),
      _kv('Tester', s.testerName.isEmpty ? '(chưa nhập)' : s.testerName),
      _kv(
        'Điều kiện thời tiết / đường',
        s.weatherCondition.isEmpty ? '—' : s.weatherCondition,
      ),
      _kv('Phiên bản hệ thống', s.firmwareVersion),
      _kv('Bluetooth device', s.btDevice.isEmpty ? '—' : s.btDevice),
      pw.SizedBox(height: 30),
      pw.Container(
        padding: const pw.EdgeInsets.all(16),
        decoration: pw.BoxDecoration(
          color: PdfColors.grey100,
          borderRadius: const pw.BorderRadius.all(pw.Radius.circular(8)),
        ),
        child: pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Text(
              'TỔNG KẾT NHANH',
              style: pw.TextStyle(
                fontSize: 12,
                fontWeight: pw.FontWeight.bold,
                color: PdfColors.grey700,
              ),
            ),
            pw.SizedBox(height: 8),
            pw.Text(
              'Đã chạy: $n / ${scenarios.length} test'
              ' ($pct% PASS so với tổng số)',
              style: const pw.TextStyle(fontSize: 14),
            ),
            pw.SizedBox(height: 4),
            pw.Row(
              children: [
                _badge('PASS $pass', PdfColors.green700),
                pw.SizedBox(width: 8),
                _badge('FAIL $fail', PdfColors.red700),
                pw.SizedBox(width: 8),
                _badge('PARTIAL $partial', PdfColors.orange700),
              ],
            ),
          ],
        ),
      ),
      pw.Spacer(),
      pw.Container(height: 1, color: PdfColors.grey400),
      pw.SizedBox(height: 6),
      pw.Text(
        reportNote,
        style: pw.TextStyle(fontSize: 9, color: PdfColors.grey600),
      ),
    ],
  );
}

// ═══════════════════════════════════════════════════════════
// SUMMARY TABLE
// ═══════════════════════════════════════════════════════════
pw.Widget _buildSummaryTable(
  Map<String, TestResult> results,
  List<TestScenario> scenarios,
) {
  return pw.Table(
    border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.5),
    columnWidths: const {
      0: pw.FixedColumnWidth(40),
      1: pw.FlexColumnWidth(4),
      2: pw.FixedColumnWidth(55),
      3: pw.FixedColumnWidth(60),
      4: pw.FixedColumnWidth(70),
    },
    children: [
      // Header
      pw.TableRow(
        decoration: const pw.BoxDecoration(color: PdfColors.grey200),
        children: [
          _th('ID'),
          _th('Tên test'),
          _th('Loại'),
          _th('Kết quả'),
          _th('Thời gian'),
        ],
      ),
      // Rows
      ...scenarios.map((sc) {
        final r = results[sc.id];
        final st = r?.status ?? TestResultStatus.notRun;
        PdfColor color;
        switch (st) {
          case TestResultStatus.pass:
            color = PdfColors.green700;
            break;
          case TestResultStatus.fail:
            color = PdfColors.red700;
            break;
          case TestResultStatus.partial:
            color = PdfColors.orange700;
            break;
          case TestResultStatus.skip:
            color = PdfColors.grey700;
            break;
          case TestResultStatus.notRun:
            color = PdfColors.grey400;
            break;
        }
        return pw.TableRow(
          children: [
            _td(sc.id),
            _td(sc.title),
            _td(sc.category.label, fontSize: 8),
            _td(st.label, color: color, bold: true),
            _td(
              r?.testTime != null ? _fmtShort(r!.testTime!) : '—',
              fontSize: 8,
            ),
          ],
        );
      }),
    ],
  );
}

// ═══════════════════════════════════════════════════════════
// ISSUES LIST (extract FAIL + PARTIAL)
// ═══════════════════════════════════════════════════════════
pw.Widget _buildIssuesList(
  Map<String, TestResult> results,
  List<TestScenario> scenarios,
) {
  final issues = <pw.Widget>[];
  for (final sc in scenarios) {
    final r = results[sc.id];
    if (r == null) continue;
    if (r.status != TestResultStatus.fail &&
        r.status != TestResultStatus.partial) {
      continue;
    }
    issues.add(
      pw.Container(
        margin: const pw.EdgeInsets.only(bottom: 8),
        padding: const pw.EdgeInsets.all(8),
        decoration: pw.BoxDecoration(
          color: r.status == TestResultStatus.fail
              ? PdfColors.red50
              : PdfColors.orange50,
          borderRadius: const pw.BorderRadius.all(pw.Radius.circular(4)),
          border: pw.Border.all(
            color: r.status == TestResultStatus.fail
                ? PdfColors.red300
                : PdfColors.orange300,
          ),
        ),
        child: pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Text(
              _pdfText('${r.status.label} · ${sc.id} — ${sc.title}'),
              style: pw.TextStyle(
                fontSize: 11,
                fontWeight: pw.FontWeight.bold,
                color: r.status == TestResultStatus.fail
                    ? PdfColors.red700
                    : PdfColors.orange700,
              ),
            ),
            if (r.actualObservation.isNotEmpty) ...[
              pw.SizedBox(height: 3),
              pw.Text(
                _pdfText('Quan sát: ${r.actualObservation}'),
                style: const pw.TextStyle(fontSize: 9),
              ),
            ],
            if (r.notes.isNotEmpty) ...[
              pw.SizedBox(height: 3),
              pw.Text(
                _pdfText('Ghi chú: ${r.notes}'),
                style: const pw.TextStyle(fontSize: 9),
              ),
            ],
          ],
        ),
      ),
    );
  }
  if (issues.isEmpty) {
    return pw.Container(
      padding: const pw.EdgeInsets.all(8),
      decoration: pw.BoxDecoration(
        color: PdfColors.green50,
        borderRadius: const pw.BorderRadius.all(pw.Radius.circular(4)),
        border: pw.Border.all(color: PdfColors.green300),
      ),
      child: pw.Text(
        'Không có test FAIL/PARTIAL trong session này.',
        style: pw.TextStyle(
          fontSize: 11,
          color: PdfColors.green700,
          fontWeight: pw.FontWeight.bold,
        ),
      ),
    );
  }
  return pw.Column(
    crossAxisAlignment: pw.CrossAxisAlignment.start,
    children: [
      pw.Text(
        'VẤN ĐỀ CẦN XỬ LÝ',
        style: pw.TextStyle(
          fontSize: 13,
          fontWeight: pw.FontWeight.bold,
          color: PdfColors.grey800,
        ),
      ),
      pw.SizedBox(height: 8),
      ...issues,
    ],
  );
}

// ═══════════════════════════════════════════════════════════
// DETAIL PER SCENARIO
// ═══════════════════════════════════════════════════════════
List<pw.Widget> _buildScenarioDetail(TestScenario sc, TestResult? r) {
  final widgets = <pw.Widget>[];
  final st = r?.status ?? TestResultStatus.notRun;
  final chartDefs = chartRequirementsFor(sc);
  final chartPoints = r == null
      ? const <_PdfTelemetryPoint>[]
      : _parseChartCsv(r.chartDataCsv);

  // ─ Status banner ─
  PdfColor stColor;
  switch (st) {
    case TestResultStatus.pass:
      stColor = PdfColors.green700;
      break;
    case TestResultStatus.fail:
      stColor = PdfColors.red700;
      break;
    case TestResultStatus.partial:
      stColor = PdfColors.orange700;
      break;
    case TestResultStatus.skip:
      stColor = PdfColors.grey700;
      break;
    case TestResultStatus.notRun:
      stColor = PdfColors.grey500;
      break;
  }
  widgets.add(
    pw.Container(
      padding: const pw.EdgeInsets.all(8),
      decoration: pw.BoxDecoration(
        color: stColor,
        borderRadius: const pw.BorderRadius.all(pw.Radius.circular(4)),
      ),
      child: pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Text(
            'KẾT QUẢ: ${st.label}',
            style: pw.TextStyle(
              fontSize: 14,
              color: PdfColors.white,
              fontWeight: pw.FontWeight.bold,
            ),
          ),
          pw.Text(
            _pdfText(sc.category.label),
            style: pw.TextStyle(fontSize: 11, color: PdfColors.white),
          ),
        ],
      ),
    ),
  );
  widgets.add(pw.SizedBox(height: 12));

  widgets.add(_section('Mục đích kiểm thử'));
  widgets.add(
    pw.Container(
      padding: const pw.EdgeInsets.all(6),
      decoration: pw.BoxDecoration(
        color: PdfColors.grey100,
        borderRadius: const pw.BorderRadius.all(pw.Radius.circular(4)),
      ),
      child: pw.Text(
        _pdfText(sc.purpose),
        style: const pw.TextStyle(fontSize: 10),
      ),
    ),
  );
  widgets.add(pw.SizedBox(height: 8));

  // ─ Pre-condition ─
  widgets.add(_section('Tiền điều kiện'));
  for (int i = 0; i < sc.preCondition.length; i++) {
    final checked =
        (r?.preConditionChecked.length ?? 0) > i && r!.preConditionChecked[i];
    widgets.add(_bullet('${checked ? '✓' : '✗'} ${sc.preCondition[i]}'));
  }
  widgets.add(pw.SizedBox(height: 8));

  // ─ Steps ─
  widgets.add(_section('Các bước thực hiện'));
  for (final step in sc.steps) {
    widgets.add(_bullet(step));
  }
  widgets.add(pw.SizedBox(height: 8));

  // ─ Expected ─
  widgets.add(_section('Hành vi kỳ vọng'));
  widgets.add(
    pw.Container(
      padding: const pw.EdgeInsets.all(6),
      decoration: pw.BoxDecoration(
        color: PdfColors.blue50,
        borderRadius: const pw.BorderRadius.all(pw.Radius.circular(4)),
      ),
      child: pw.Text(
        _pdfText(sc.expected),
        style: const pw.TextStyle(fontSize: 10),
      ),
    ),
  );
  widgets.add(pw.SizedBox(height: 8));

  if (sc.passCriteria.isNotEmpty || sc.failCriteria.isNotEmpty) {
    widgets.add(
      pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          if (sc.passCriteria.isNotEmpty)
            pw.Expanded(
              child: _criteriaPdfBox(
                'PASS khi',
                sc.passCriteria,
                PdfColors.green700,
                PdfColors.green50,
              ),
            ),
          if (sc.passCriteria.isNotEmpty && sc.failCriteria.isNotEmpty)
            pw.SizedBox(width: 8),
          if (sc.failCriteria.isNotEmpty)
            pw.Expanded(
              child: _criteriaPdfBox(
                'FAIL khi',
                sc.failCriteria,
                PdfColors.red700,
                PdfColors.red50,
              ),
            ),
        ],
      ),
    );
    widgets.add(pw.SizedBox(height: 8));
  }

  // ─ Actual ─
  if (r != null && r.actualObservation.isNotEmpty) {
    widgets.add(_section('Quan sát thực tế'));
    widgets.add(
      pw.Container(
        padding: const pw.EdgeInsets.all(6),
        decoration: pw.BoxDecoration(
          color: PdfColors.grey100,
          borderRadius: const pw.BorderRadius.all(pw.Radius.circular(4)),
        ),
        child: pw.Text(
          _pdfText(r.actualObservation),
          style: const pw.TextStyle(fontSize: 10),
        ),
      ),
    );
    widgets.add(pw.SizedBox(height: 8));
  }

  // ─ Sub-metrics ─
  if (sc.subMetrics.isNotEmpty) {
    widgets.add(_section('Số liệu đo'));
    widgets.add(
      pw.Table(
        border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.5),
        columnWidths: const {
          0: pw.FlexColumnWidth(3),
          1: pw.FixedColumnWidth(80),
          2: pw.FixedColumnWidth(40),
        },
        children: [
          pw.TableRow(
            decoration: const pw.BoxDecoration(color: PdfColors.grey200),
            children: [_th('Chỉ số'), _th('Giá trị'), _th('Đơn vị')],
          ),
          ...sc.subMetrics.map((sm) {
            final v = r?.subMetricValues[sm.key] ?? '—';
            return pw.TableRow(
              children: [_td(sm.label), _td(v), _td(sm.unit, fontSize: 8)],
            );
          }),
        ],
      ),
    );
    widgets.add(pw.SizedBox(height: 8));
  }

  // ─ Snapshot (5 dòng đầu/giữa/cuối) ─
  if (chartDefs.isNotEmpty) {
    widgets.add(_section('Đồ thị theo telemetry'));
    if (chartPoints.length < 2) {
      widgets.add(
        pw.Container(
          padding: const pw.EdgeInsets.all(6),
          decoration: pw.BoxDecoration(
            color: PdfColors.orange50,
            borderRadius: const pw.BorderRadius.all(pw.Radius.circular(4)),
            border: pw.Border.all(color: PdfColors.orange300, width: 0.5),
          ),
          child: pw.Text(
            _pdfText(
              'Chưa có đủ dữ liệu để vẽ đồ thị. Trong app hãy bấm BẮT ĐẦU GHI, thực hiện thao tác test, sau đó bấm DỪNG & LƯU trước khi xuất PDF.',
            ),
            style: pw.TextStyle(fontSize: 9, color: PdfColors.orange900),
          ),
        ),
      );
      widgets.add(pw.SizedBox(height: 8));
    } else {
      for (final chart in chartDefs) {
        widgets.add(_telemetryChart(chart, chartPoints));
        widgets.add(pw.SizedBox(height: 8));
      }
    }
  }

  if (r != null && r.snapshotSummary.isNotEmpty) {
    widgets.add(_section('Snapshot dữ liệu (5 dòng đại diện)'));
    widgets.add(
      pw.Container(
        padding: const pw.EdgeInsets.all(6),
        decoration: pw.BoxDecoration(
          color: PdfColors.grey900,
          borderRadius: const pw.BorderRadius.all(pw.Radius.circular(4)),
        ),
        child: pw.Text(
          _pdfText(r.snapshotSummary),
          style: pw.TextStyle(
            fontSize: 7,
            color: PdfColors.white,
            font: pw.Font.courier(),
          ),
        ),
      ),
    );
    widgets.add(pw.SizedBox(height: 8));
  }

  // ─ Notes ─
  if (r != null && r.notes.isNotEmpty) {
    widgets.add(_section('Ghi chú'));
    widgets.add(
      pw.Container(
        padding: const pw.EdgeInsets.all(6),
        decoration: pw.BoxDecoration(
          color: PdfColors.yellow50,
          borderRadius: const pw.BorderRadius.all(pw.Radius.circular(4)),
        ),
        child: pw.Text(
          _pdfText(r.notes),
          style: const pw.TextStyle(fontSize: 10),
        ),
      ),
    );
  }

  if (sc.evidence.isNotEmpty) {
    widgets.add(_section('Bằng chứng cần lưu'));
    for (final item in sc.evidence) {
      widgets.add(_bullet(item));
    }
  }

  return widgets;
}

// ═══════════════════════════════════════════════════════════
// HELPERS
// ═══════════════════════════════════════════════════════════
class _PdfTelemetryPoint {
  final DateTime time;
  final double speed;
  final double roll;
  final double pitch;
  final double yaw;
  final double posL;
  final double posR;
  final double targetL;
  final double targetR;
  final double rollRate;
  final double battery;
  final double current;
  final double currentL;
  final double currentR;
  final double tofL;
  final double tofR;
  final double speedFilt;
  final double bodyRoll;
  final double steer;
  final double sfPct;
  final double turnLift;
  final String state;

  const _PdfTelemetryPoint({
    required this.time,
    required this.speed,
    required this.roll,
    required this.pitch,
    required this.yaw,
    required this.posL,
    required this.posR,
    required this.targetL,
    required this.targetR,
    required this.rollRate,
    required this.battery,
    required this.current,
    required this.currentL,
    required this.currentR,
    required this.tofL,
    required this.tofR,
    this.speedFilt = 0,
    this.bodyRoll = 0,
    this.steer = 0,
    this.sfPct = 0,
    this.turnLift = 0,
    required this.state,
  });
}

List<_PdfTelemetryPoint> _parseChartCsv(String csv) {
  final lines = csv
      .split(RegExp(r'\r?\n'))
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty)
      .toList();
  if (lines.length <= 1) return const [];

  final points = <_PdfTelemetryPoint>[];
  final header = lines.first.split(',').map((e) => e.trim()).toList();
  int idx(String name, int fallback) {
    final i = header.indexOf(name);
    return i >= 0 ? i : fallback;
  }

  final iSpeed = idx('speed_kmh', 1);
  final iRoll = idx('roll_deg', 2);
  final iPitch = idx('pitch_deg', 3);
  final iYaw = idx('yaw_deg', 4);
  final iPosL = idx('posL_mm', 5);
  final iPosR = idx('posR_mm', 6);
  final iTargetL = idx('targetL_mm', 7);
  final iTargetR = idx('targetR_mm', 8);
  final iRollRate = idx('rollRate_dps', 9);
  final iBattery = idx('battery_V', 10);
  final iCurrent = idx('current_A', 11);
  final iCurrentL = idx('currentL_A', 12);
  final iCurrentR = idx('currentR_A', 13);
  final iTofL = idx('tofL_mm', -1);
  final iTofR = idx('tofR_mm', -1);
  final iSpeedFilt = idx('speed_filt_kmh', -1);
  final iBodyRoll = idx('bodyRoll_deg', -1);
  final iSteer = idx('steer_deg', -1);
  final iSfPct = idx('sf_pct', -1);
  final iTurnLift = idx('turn_lift_mm', -1);
  final iState = idx('state', header.length - 1);

  for (final line in lines.skip(1)) {
    final p = line.split(',');
    if (p.length < 7) continue;
    final time = DateTime.tryParse(p[0].trim());
    if (time == null) continue;
    double d(int i) =>
        (i >= 0 && p.length > i) ? (double.tryParse(p[i].trim()) ?? 0) : 0;
    String s(int i) => (i >= 0 && p.length > i) ? p[i].trim() : '';
    points.add(
      _PdfTelemetryPoint(
        time: time,
        speed: d(iSpeed),
        roll: d(iRoll),
        pitch: d(iPitch),
        yaw: d(iYaw),
        posL: d(iPosL),
        posR: d(iPosR),
        targetL: d(iTargetL),
        targetR: d(iTargetR),
        rollRate: d(iRollRate),
        battery: d(iBattery),
        current: d(iCurrent),
        currentL: d(iCurrentL),
        currentR: d(iCurrentR),
        tofL: d(iTofL),
        tofR: d(iTofR),
        speedFilt: d(iSpeedFilt),
        bodyRoll: d(iBodyRoll),
        steer: d(iSteer),
        sfPct: d(iSfPct),
        turnLift: d(iTurnLift),
        state: s(iState),
      ),
    );
  }
  return points;
}

pw.Widget _telemetryChart(TestChartDef def, List<_PdfTelemetryPoint> points) {
  final t0 = points.first.time;
  final xMax = math.max(
    1.0,
    points.last.time.difference(t0).inMilliseconds / 1000.0,
  );

  final observed = <double>[
    for (final point in points)
      for (final series in def.series) _fieldValue(point, series.field),
  ].where((v) => v.isFinite).toList();
  final observedMin = observed.reduce(math.min);
  final observedMax = observed.reduce(math.max);
  var minY = def.minY == null ? observedMin : math.min(def.minY!, observedMin);
  var maxY = def.maxY == null ? observedMax : math.max(def.maxY!, observedMax);
  if (minY == maxY) {
    minY -= 1;
    maxY += 1;
  } else if (def.minY == null || def.maxY == null) {
    final pad = (maxY - minY) * 0.12;
    minY -= pad;
    maxY += pad;
  }

  final datasets = <pw.LineDataSet<pw.PointChartValue>>[];
  for (var i = 0; i < def.series.length; i++) {
    final series = def.series[i];
    datasets.add(
      pw.LineDataSet<pw.PointChartValue>(
        legend: series.label,
        color: _seriesColor(i),
        lineWidth: 1.4,
        drawPoints: false,
        data: [
          for (final point in points)
            pw.PointChartValue(
              point.time.difference(t0).inMilliseconds / 1000.0,
              _fieldValue(point, series.field),
            ),
        ],
      ),
    );
  }

  return pw.Container(
    padding: const pw.EdgeInsets.all(8),
    decoration: pw.BoxDecoration(
      color: PdfColors.grey100,
      borderRadius: const pw.BorderRadius.all(pw.Radius.circular(4)),
      border: pw.Border.all(color: PdfColors.grey400, width: 0.5),
    ),
    child: pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Expanded(
              child: pw.Text(
                _pdfText(def.title),
                style: pw.TextStyle(
                  fontSize: 10,
                  fontWeight: pw.FontWeight.bold,
                ),
              ),
            ),
            pw.Text(
              '${points.length} điểm · ${xMax.toStringAsFixed(1)}s',
              style: pw.TextStyle(fontSize: 8, color: PdfColors.grey700),
            ),
          ],
        ),
        pw.SizedBox(height: 6),
        pw.SizedBox(
          height: 145,
          child: pw.Chart(
            grid: pw.CartesianGrid(
              xAxis: pw.FixedAxis<double>(
                _ticks(0, xMax),
                format: (v) => '${v.toStringAsFixed(xMax < 10 ? 1 : 0)}s',
                textStyle: pw.TextStyle(fontSize: 7, color: PdfColors.grey700),
                divisions: true,
                divisionsColor: PdfColors.grey300,
              ),
              yAxis: pw.FixedAxis<double>(
                _ticks(minY, maxY),
                format: (v) =>
                    '${v.toStringAsFixed(_axisDecimals(minY, maxY))}${def.yUnit}',
                textStyle: pw.TextStyle(fontSize: 7, color: PdfColors.grey700),
                divisions: true,
                divisionsColor: PdfColors.grey300,
              ),
            ),
            datasets: datasets,
            overlay: pw.ChartLegend(
              position: pw.Alignment.topRight,
              direction: pw.Axis.horizontal,
              textStyle: const pw.TextStyle(fontSize: 7),
              padding: const pw.EdgeInsets.all(3),
            ),
          ),
        ),
      ],
    ),
  );
}

double _fieldValue(_PdfTelemetryPoint point, TelemetryField field) {
  switch (field) {
    case TelemetryField.speed:
      return point.speed;
    case TelemetryField.roll:
      return point.roll;
    case TelemetryField.pitch:
      return point.pitch;
    case TelemetryField.yaw:
      return point.yaw;
    case TelemetryField.posL:
      return point.posL;
    case TelemetryField.posR:
      return point.posR;
    case TelemetryField.targetL:
      return point.targetL;
    case TelemetryField.targetR:
      return point.targetR;
    case TelemetryField.rollRate:
      return point.rollRate;
    case TelemetryField.battery:
      return point.battery;
    case TelemetryField.current:
      return point.current;
    case TelemetryField.currentL:
      return point.currentL;
    case TelemetryField.currentR:
      return point.currentR;
    case TelemetryField.tofL:
      return point.tofL;
    case TelemetryField.tofR:
      return point.tofR;
    case TelemetryField.speedFilt:
      return point.speedFilt;
    case TelemetryField.bodyRoll:
      return point.bodyRoll;
    case TelemetryField.steer:
      return point.steer;
    case TelemetryField.sfPct:
      return point.sfPct;
    case TelemetryField.turnLift:
      return point.turnLift;
  }
}

List<double> _ticks(double min, double max) {
  if (max <= min) max = min + 1;
  return List<double>.generate(5, (i) => min + (max - min) * i / 4);
}

int _axisDecimals(double min, double max) {
  final span = (max - min).abs();
  if (span <= 5) return 1;
  return 0;
}

PdfColor _seriesColor(int index) {
  switch (index % 6) {
    case 0:
      return PdfColors.blue700;
    case 1:
      return PdfColors.orange700;
    case 2:
      return PdfColors.green700;
    case 3:
      return PdfColors.purple700;
    case 4:
      return PdfColors.red700;
    default:
      return PdfColors.cyan700;
  }
}

String _pdfText(String text) {
  return text
      .replaceAll('\u{1F4F8}', '[camera]')
      .replaceAll('\u2705', '[PASS]')
      .replaceAll('\u274C', '[FAIL]')
      .replaceAll('\u26A0', '[WARN]')
      .replaceAll('\u23ED', '[SKIP]')
      .replaceAll('\u2B1C', '[ ]')
      // Emoji variation selectors are commonly unsupported as standalone glyphs
      // in PDF fonts. Dropping them keeps the base symbol renderable.
      .replaceAll('\uFE0E', '')
      .replaceAll('\uFE0F', '')
      .replaceAll('\u200D', '');
}

pw.Widget _pageHeader(String title) {
  return pw.Container(
    padding: const pw.EdgeInsets.only(bottom: 8),
    margin: const pw.EdgeInsets.only(bottom: 10),
    decoration: const pw.BoxDecoration(
      border: pw.Border(
        bottom: pw.BorderSide(color: PdfColors.grey400, width: 1),
      ),
    ),
    child: pw.Row(
      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
      children: [
        pw.Text(
          _pdfText(title),
          style: pw.TextStyle(
            fontSize: 11,
            fontWeight: pw.FontWeight.bold,
            color: PdfColors.grey800,
          ),
        ),
        pw.Text(
          'SmartMotorbike DATN',
          style: pw.TextStyle(fontSize: 9, color: PdfColors.grey600),
        ),
      ],
    ),
  );
}

pw.Widget _pageFooter(pw.Context ctx) {
  return pw.Container(
    margin: const pw.EdgeInsets.only(top: 8),
    child: pw.Row(
      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
      children: [
        pw.Text(
          'Sinh ${_fmt(DateTime.now())}',
          style: pw.TextStyle(fontSize: 8, color: PdfColors.grey600),
        ),
        pw.Text(
          'Trang ${ctx.pageNumber}/${ctx.pagesCount}',
          style: pw.TextStyle(fontSize: 8, color: PdfColors.grey600),
        ),
      ],
    ),
  );
}

pw.Widget _kv(String k, String v) {
  return pw.Padding(
    padding: const pw.EdgeInsets.symmetric(vertical: 3),
    child: pw.Row(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.SizedBox(
          width: 180,
          child: pw.Text(
            '${_pdfText(k)}:',
            style: pw.TextStyle(
              fontSize: 11,
              fontWeight: pw.FontWeight.bold,
              color: PdfColors.grey700,
            ),
          ),
        ),
        pw.Expanded(
          child: pw.Text(_pdfText(v), style: const pw.TextStyle(fontSize: 11)),
        ),
      ],
    ),
  );
}

pw.Widget _section(String t) => pw.Padding(
  padding: const pw.EdgeInsets.only(top: 6, bottom: 4),
  child: pw.Text(
    _pdfText(t).toUpperCase(),
    style: pw.TextStyle(
      fontSize: 10,
      fontWeight: pw.FontWeight.bold,
      color: PdfColors.grey700,
      letterSpacing: 1,
    ),
  ),
);

pw.Widget _bullet(String t) => pw.Padding(
  padding: const pw.EdgeInsets.only(left: 6, bottom: 2),
  child: pw.Text(_pdfText('• $t'), style: const pw.TextStyle(fontSize: 10)),
);

pw.Widget _criteriaPdfBox(
  String title,
  List<String> items,
  PdfColor ink,
  PdfColor fill,
) => pw.Container(
  padding: const pw.EdgeInsets.all(6),
  decoration: pw.BoxDecoration(
    color: fill,
    borderRadius: const pw.BorderRadius.all(pw.Radius.circular(4)),
    border: pw.Border.all(color: ink, width: 0.5),
  ),
  child: pw.Column(
    crossAxisAlignment: pw.CrossAxisAlignment.start,
    children: [
      pw.Text(
        _pdfText(title).toUpperCase(),
        style: pw.TextStyle(
          color: ink,
          fontSize: 9,
          fontWeight: pw.FontWeight.bold,
        ),
      ),
      pw.SizedBox(height: 4),
      ...items.map(
        (item) => pw.Padding(
          padding: const pw.EdgeInsets.only(bottom: 2),
          child: pw.Text(
            _pdfText('• $item'),
            style: const pw.TextStyle(fontSize: 8.5),
          ),
        ),
      ),
    ],
  ),
);

pw.Widget _th(String t) => pw.Padding(
  padding: const pw.EdgeInsets.all(4),
  child: pw.Text(
    _pdfText(t),
    style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold),
  ),
);

pw.Widget _td(
  String t, {
  double fontSize = 9,
  bool bold = false,
  PdfColor? color,
}) => pw.Padding(
  padding: const pw.EdgeInsets.all(4),
  child: pw.Text(
    _pdfText(t),
    style: pw.TextStyle(
      fontSize: fontSize,
      fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
      color: color,
    ),
  ),
);

pw.Widget _badge(String t, PdfColor c) => pw.Container(
  padding: const pw.EdgeInsets.symmetric(horizontal: 8, vertical: 3),
  decoration: pw.BoxDecoration(
    color: c,
    borderRadius: const pw.BorderRadius.all(pw.Radius.circular(10)),
  ),
  child: pw.Text(
    _pdfText(t),
    style: pw.TextStyle(
      color: PdfColors.white,
      fontSize: 10,
      fontWeight: pw.FontWeight.bold,
    ),
  ),
);

String _fmt(DateTime d) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${d.year}-${two(d.month)}-${two(d.day)} '
      '${two(d.hour)}:${two(d.minute)}:${two(d.second)}';
}

String _fmtShort(DateTime d) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(d.hour)}:${two(d.minute)}';
}
