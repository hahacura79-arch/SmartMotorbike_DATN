import 'telemetry_history.dart';

// ==========================================================
// TEST SCENARIO MODELS
// ==========================================================
// TestScenario: định nghĩa STATIC từ data/test_scenarios.dart — không đổi.
// TestResult:   user-filled — lưu vào SharedPreferences qua TestStore.
// SubMetricDef: định nghĩa số liệu cần đo cho test đó (vd. drift_deg).
// ==========================================================

enum TestCategory { bench, onBike }

enum TestResultStatus { notRun, pass, fail, partial, skip }

enum TelemetryField {
  speed,
  roll,
  pitch,
  yaw,
  posL,
  posR,
  targetL,
  targetR,
  rollRate,
  battery,
  current,
  currentL,
  currentR,
  tofL,
  tofR,
  // Bước 7 / estimator (The_End 2026-06-13)
  speedFilt, // tốc độ đã lọc EMA
  bodyRoll, // nghiêng THÂN thật
  steer, // góc lái
  sfPct, // % chống theo nấc
  turnLift, // lift bên cua
}

/// Lấy giá trị 1 trường telemetry từ 1 mẫu — DÙNG CHUNG cho chart realtime + PDF.
double telemetryFieldValue(TelemetrySample s, TelemetryField f) {
  switch (f) {
    case TelemetryField.speed:
      return s.speed;
    case TelemetryField.roll:
      return s.roll;
    case TelemetryField.pitch:
      return s.pitch;
    case TelemetryField.yaw:
      return s.yaw;
    case TelemetryField.posL:
      return s.posL;
    case TelemetryField.posR:
      return s.posR;
    case TelemetryField.targetL:
      return s.targetL;
    case TelemetryField.targetR:
      return s.targetR;
    case TelemetryField.rollRate:
      return s.rollRate;
    case TelemetryField.battery:
      return s.battery;
    case TelemetryField.current:
      return s.current;
    case TelemetryField.currentL:
      return s.currentL;
    case TelemetryField.currentR:
      return s.currentR;
    case TelemetryField.tofL:
      return s.tofLmm.toDouble();
    case TelemetryField.tofR:
      return s.tofRmm.toDouble();
    case TelemetryField.speedFilt:
      return s.speedFilt;
    case TelemetryField.bodyRoll:
      return s.bodyRoll;
    case TelemetryField.steer:
      return s.steerDeg;
    case TelemetryField.sfPct:
      return s.sfPct.toDouble();
    case TelemetryField.turnLift:
      return s.turnLiftMm;
  }
}

class SubMetricDef {
  final String key;
  final String label;
  final String unit;
  const SubMetricDef({
    required this.key,
    required this.label,
    required this.unit,
  });
}

class ChartSeriesDef {
  final TelemetryField field;
  final String label;

  const ChartSeriesDef({required this.field, required this.label});
}

class TestChartDef {
  final String title;
  final String yUnit;
  final List<ChartSeriesDef> series;
  final double? minY;
  final double? maxY;

  const TestChartDef({
    required this.title,
    required this.yUnit,
    required this.series,
    this.minY,
    this.maxY,
  });
}

class TestScenario {
  final String id;
  final String title;
  final TestCategory category;
  final String purpose;
  final List<String> preCondition;
  final List<String> steps;
  final String expected;
  final List<String> passCriteria;
  final List<String> failCriteria;
  final List<String> evidence;
  final List<TestChartDef> charts;
  final List<SubMetricDef> subMetrics;
  final bool needsSnapshot;

  const TestScenario({
    required this.id,
    required this.title,
    required this.category,
    required this.purpose,
    required this.preCondition,
    required this.steps,
    required this.expected,
    this.passCriteria = const [],
    this.failCriteria = const [],
    this.evidence = const [],
    this.charts = const [],
    this.subMetrics = const [],
    this.needsSnapshot = false,
  });
}

class TestResult {
  final String scenarioId;
  final TestResultStatus status;
  final List<bool> preConditionChecked; // song song với scenario.preCondition
  final String actualObservation;
  final Map<String, String> subMetricValues; // key → value as string
  final String notes;
  final DateTime? testTime;
  final List<TelemetrySample>
  snapshotSamples; // chỉ giữ trong RAM, không lưu prefs
  final String snapshotSummary; // CSV 5 dòng (đầu/giữa/cuối) — LƯU prefs
  final String chartDataCsv; // CSV đã rút gọn để vẽ đồ thị trong PDF

  const TestResult({
    required this.scenarioId,
    this.status = TestResultStatus.notRun,
    this.preConditionChecked = const [],
    this.actualObservation = '',
    this.subMetricValues = const {},
    this.notes = '',
    this.testTime,
    this.snapshotSamples = const [],
    this.snapshotSummary = '',
    this.chartDataCsv = '',
  });

  TestResult copyWith({
    TestResultStatus? status,
    List<bool>? preConditionChecked,
    String? actualObservation,
    Map<String, String>? subMetricValues,
    String? notes,
    DateTime? testTime,
    List<TelemetrySample>? snapshotSamples,
    String? snapshotSummary,
    String? chartDataCsv,
  }) {
    return TestResult(
      scenarioId: scenarioId,
      status: status ?? this.status,
      preConditionChecked: preConditionChecked ?? this.preConditionChecked,
      actualObservation: actualObservation ?? this.actualObservation,
      subMetricValues: subMetricValues ?? this.subMetricValues,
      notes: notes ?? this.notes,
      testTime: testTime ?? this.testTime,
      snapshotSamples: snapshotSamples ?? this.snapshotSamples,
      snapshotSummary: snapshotSummary ?? this.snapshotSummary,
      chartDataCsv: chartDataCsv ?? this.chartDataCsv,
    );
  }

  // ─ Serialization cho SharedPreferences ─
  // snapshotSamples KHÔNG serialize (size lớn, dễ vỡ prefs). Chỉ giữ
  // snapshotSummary (5 dòng CSV) đủ cho PDF.
  Map<String, dynamic> toJson() => {
    'id': scenarioId,
    'status': status.index,
    'preChecked': preConditionChecked,
    'actual': actualObservation,
    'metrics': subMetricValues,
    'notes': notes,
    'time': testTime?.toIso8601String(),
    'snapshot': snapshotSummary,
    'chartCsv': chartDataCsv,
  };

  factory TestResult.fromJson(Map<String, dynamic> j) {
    return TestResult(
      scenarioId: j['id'] as String,
      status: TestResultStatus.values[(j['status'] as int?) ?? 0],
      preConditionChecked: (j['preChecked'] as List?)?.cast<bool>() ?? const [],
      actualObservation: (j['actual'] as String?) ?? '',
      subMetricValues:
          (j['metrics'] as Map?)?.cast<String, String>() ?? const {},
      notes: (j['notes'] as String?) ?? '',
      testTime: j['time'] != null
          ? DateTime.tryParse(j['time'] as String)
          : null,
      snapshotSummary: (j['snapshot'] as String?) ?? '',
      chartDataCsv: (j['chartCsv'] as String?) ?? '',
    );
  }
}

// ── Session metadata cho PDF cover ─────────────────────────────
class TestSession {
  final String testerName;
  final String weatherCondition;
  final String firmwareVersion;
  final String btDevice;
  final DateTime createdAt;

  const TestSession({
    this.testerName = '',
    this.weatherCondition = '',
    this.firmwareVersion = 'SmartMotorbike',
    this.btDevice = '',
    required this.createdAt,
  });

  TestSession copyWith({
    String? testerName,
    String? weatherCondition,
    String? firmwareVersion,
    String? btDevice,
  }) {
    return TestSession(
      testerName: testerName ?? this.testerName,
      weatherCondition: weatherCondition ?? this.weatherCondition,
      firmwareVersion: firmwareVersion ?? this.firmwareVersion,
      btDevice: btDevice ?? this.btDevice,
      createdAt: createdAt,
    );
  }

  Map<String, dynamic> toJson() => {
    'tester': testerName,
    'weather': weatherCondition,
    'firmware': firmwareVersion,
    'bt': btDevice,
    'createdAt': createdAt.toIso8601String(),
  };

  factory TestSession.fromJson(Map<String, dynamic> j) {
    return TestSession(
      testerName: (j['tester'] as String?) ?? '',
      weatherCondition: (j['weather'] as String?) ?? '',
      firmwareVersion: (j['firmware'] as String?) ?? 'SmartMotorbike',
      btDevice: (j['bt'] as String?) ?? '',
      createdAt:
          DateTime.tryParse((j['createdAt'] as String?) ?? '') ??
          DateTime.now(),
    );
  }
}

// ── Helpers ──────────────────────────────────────────────────
extension TestResultStatusX on TestResultStatus {
  String get label {
    switch (this) {
      case TestResultStatus.pass:
        return 'PASS';
      case TestResultStatus.fail:
        return 'FAIL';
      case TestResultStatus.partial:
        return 'PARTIAL';
      case TestResultStatus.skip:
        return 'SKIP';
      case TestResultStatus.notRun:
        return 'Chưa chạy';
    }
  }

  String get emoji {
    switch (this) {
      case TestResultStatus.pass:
        return '✅';
      case TestResultStatus.fail:
        return '❌';
      case TestResultStatus.partial:
        return '⚠️';
      case TestResultStatus.skip:
        return '⏭️';
      case TestResultStatus.notRun:
        return '⬜';
    }
  }
}

extension TestCategoryX on TestCategory {
  String get label {
    switch (this) {
      case TestCategory.bench:
        return 'TRÊN BÀN';
      case TestCategory.onBike:
        return 'TRÊN XE';
    }
  }
}
