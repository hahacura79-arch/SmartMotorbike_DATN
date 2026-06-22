import 'package:flutter/material.dart';
import '../data/test_scenarios.dart';
import '../models/telemetry.dart';
import '../models/telemetry_history.dart';
import '../models/test_scenario.dart';
import '../state/test_store.dart';
import '../services/test_export.dart';
import '../widgets/realtime_test_chart.dart';
import '../widgets/mini_control_overlay.dart';

// ==========================================================
// TEST DETAIL — form điền thông tin 1 test scenario
// ==========================================================

class TestDetailScreen extends StatefulWidget {
  final TestScenario scenario;
  final TestStore store;
  final TelemetryHistory history;
  final bool isConnected;
  final void Function(String) onSend;
  final bool isAutoMode;
  final ValueChanged<bool>? onToggleMode;
  final Telemetry? currentTelemetry;

  const TestDetailScreen({
    super.key,
    required this.scenario,
    required this.store,
    required this.history,
    required this.isConnected,
    required this.onSend,
    this.isAutoMode = false,
    this.onToggleMode,
    this.currentTelemetry,
  });

  @override
  State<TestDetailScreen> createState() => _TestDetailScreenState();
}

class _TestDetailScreenState extends State<TestDetailScreen> {
  late List<bool> _preChecked;
  late TextEditingController _actualCtrl;
  late TextEditingController _notesCtrl;
  late Map<String, TextEditingController> _metricCtrls;
  TestResultStatus _status = TestResultStatus.notRun;
  String _snapshotSummary = '';
  int _snapshotSampleCount = 0;
  String _chartDataCsv = '';
  int _chartSampleCount = 0;
  DateTime? _recordStartTime;
  List<TelemetrySample> _recordedSamples =
      []; // đoạn đã ghi (đầy đủ) cho chart + xuất
  bool _exporting = false;

  // ── Mode + telemetry LIVE cho overlay điều khiển ──────────────────────────
  // Màn này được push (route riêng) nên KHÔNG tự nhận cập nhật từ MainScreen.
  // → tự nghe `history` (ChangeNotifier) để lấy mode/telemetry mới nhất, nếu không
  //   overlay kẹt AUTO → khóa jog dù firmware đã sang MANUAL.
  late bool _isAutoMode;
  late Telemetry _liveTel;
  DateTime? _lastModeToggleAt;
  DateTime _lastUiTick = DateTime.fromMillisecondsSinceEpoch(0);
  static const int _modeBlackoutMs = 1500;

  @override
  void initState() {
    super.initState();
    final existing = widget.store.resultOf(widget.scenario.id);
    _preChecked = List.filled(widget.scenario.preCondition.length, false);
    if (existing != null &&
        existing.preConditionChecked.length ==
            widget.scenario.preCondition.length) {
      _preChecked = List.from(existing.preConditionChecked);
    }
    _actualCtrl = TextEditingController(
      text: existing?.actualObservation ?? '',
    );
    _notesCtrl = TextEditingController(text: existing?.notes ?? '');
    _metricCtrls = {
      for (final sm in widget.scenario.subMetrics)
        sm.key: TextEditingController(
          text: existing?.subMetricValues[sm.key] ?? '',
        ),
    };
    _status = existing?.status ?? TestResultStatus.notRun;
    _snapshotSummary = existing?.snapshotSummary ?? '';
    _chartDataCsv = existing?.chartDataCsv ?? '';
    _chartSampleCount = _countCsvSamples(_chartDataCsv);

    _isAutoMode = widget.isAutoMode;
    _liveTel = widget.currentTelemetry ?? const Telemetry();
    widget.history.addListener(_onHistoryTick);
  }

  // Cập nhật mode + telemetry LIVE từ mẫu telemetry mới nhất (giống MainScreen).
  void _onHistoryTick() {
    if (!mounted || widget.history.tripLog.isEmpty) return;
    final s = widget.history.tripLog.last;
    bool auto = _isAutoMode;
    final canSync =
        _lastModeToggleAt == null ||
        DateTime.now().difference(_lastModeToggleAt!).inMilliseconds >
            _modeBlackoutMs;
    if (canSync) {
      // Manual là chế độ người dùng giữ chủ động — chỉ rời Manual khi telemetry
      // báo đã rời MANUAL thật (khớp logic ở MainScreen).
      auto = s.sysMode != 'MANUAL' && s.autoOk;
    }
    final now = DateTime.now();
    // Đổi mode → cập nhật NGAY; còn lại thì throttle ~150ms cho đỡ rebuild dày.
    if (auto == _isAutoMode &&
        now.difference(_lastUiTick).inMilliseconds < 150) {
      return;
    }
    _lastUiTick = now;
    setState(() {
      _isAutoMode = auto;
      _liveTel = Telemetry(
        posL: s.posL,
        posR: s.posR,
        currentL: s.currentL,
        currentR: s.currentR,
        armed: s.armed,
        sysMode: s.sysMode,
      );
    });
  }

  // Người dùng gạt AUTO/TAY trong overlay: cập nhật cục bộ NGAY (lạc quan) + khóa
  // đồng bộ 1.5s, rồi gửi lệnh xuống firmware qua callback của MainScreen.
  void _handleToggleMode(bool v) {
    setState(() {
      _isAutoMode = v;
      _lastModeToggleAt = DateTime.now();
    });
    widget.onToggleMode?.call(v);
  }

  @override
  void dispose() {
    widget.history.removeListener(_onHistoryTick);
    _actualCtrl.dispose();
    _notesCtrl.dispose();
    for (final c in _metricCtrls.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _snack(String m, {int sec = 1}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(m),
        duration: Duration(seconds: sec),
      ),
    );
  }

  void _sendCalib() {
    if (!widget.isConnected) {
      _snack('Chua ket noi ESP32', sec: 2);
      return;
    }
    widget.onSend('CAL:1');
    _snack('Da gui lenh CAL MPU6050');
  }

  Future<void> _confirmResetEsp32() async {
    if (!widget.isConnected) {
      _snack('Chua ket noi ESP32', sec: 2);
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: const Color(0xFF161B22),
        title: const Text(
          'Reset cấu hình?',
          style: TextStyle(color: Colors.white),
        ),
        content: const Text(
          'Lệnh RST:1 đưa cấu hình SmartMotorbike về mặc định và lưu lại NVS. Đây không phải lệnh khởi động lại ESP32.',
          style: TextStyle(color: Colors.grey),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('HUY'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text(
              'RESET CFG',
              style: TextStyle(
                color: Colors.redAccent,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );
    if (ok != true) return;
    widget.onSend('RST:1');
    _snack('Da gui lenh RESET CFG', sec: 2);
  }

  int _countCsvSamples(String csv) {
    final lines = csv
        .split('\n')
        .where((line) => line.trim().isNotEmpty)
        .length;
    return lines > 1 ? lines - 1 : 0;
  }

  void _startChartRecording() {
    if (widget.history.tripLog.isEmpty) {
      _snack('Chưa có telemetry - hãy kết nối ESP32 trước', sec: 2);
      return;
    }
    setState(() => _recordStartTime = DateTime.now());
    _snack('Đã bắt đầu ghi dữ liệu đồ thị');
  }

  void _stopChartRecording() {
    final start = _recordStartTime;
    if (start == null) return;
    final samples = widget.history.tripLog
        .where((sample) => !sample.time.isBefore(start))
        .toList();
    if (samples.length < 2) {
      _snack('Chưa đủ mẫu mới trong lúc ghi', sec: 2);
      return;
    }
    _storeTelemetryEvidence(samples);
    setState(() => _recordStartTime = null);
    _snack('Đã lưu $_chartSampleCount điểm để vẽ đồ thị PDF', sec: 2);
  }

  void _captureSnapshot() {
    final samples = widget.history.chartSamples;
    if (samples.isEmpty) {
      _snack('Chưa có telemetry - kết nối ESP32 và đợi DATA stream', sec: 2);
      return;
    }
    _storeTelemetryEvidence(samples);
    _snack('Đã lưu nhanh $_chartSampleCount điểm từ 30 giây gần nhất', sec: 2);
  }

  TelemetrySample? _latestSample() {
    if (widget.history.chartSamples.isNotEmpty) {
      return widget.history.chartSamples.last;
    }
    if (widget.history.tripLog.isNotEmpty) {
      return widget.history.tripLog.last;
    }
    return null;
  }

  void _appendCurrentStateToObservation() {
    final sample = _latestSample();
    if (sample == null) {
      _snack('Chưa có telemetry để ghi trạng thái', sec: 2);
      return;
    }
    final line = _stateLine(sample);
    final current = _actualCtrl.text.trimRight();
    final next = current.isEmpty ? line : '$current\n$line';
    setState(() {
      _actualCtrl.text = next;
      _actualCtrl.selection = TextSelection.collapsed(offset: next.length);
    });
    _snack('Đã ghi trạng thái vào quan sát');
  }

  String _stateLine(TelemetrySample s) {
    String two(int n) => n.toString().padLeft(2, '0');
    final time =
        '${two(s.time.hour)}:${two(s.time.minute)}:${two(s.time.second)}';
    return '[$time] state=${s.sysMode}, speedFilt=${s.speedFilt.toStringAsFixed(1)} km/h, '
        'speedRaw=${s.speed.toStringAsFixed(1)} km/h, '
        'roll=${s.roll.toStringAsFixed(2)}°, pitch=${s.pitch.toStringAsFixed(2)}°, '
        'posL=${s.posL.toStringAsFixed(1)} mm, posR=${s.posR.toStringAsFixed(1)} mm, '
        'iL=${s.currentL.toStringAsFixed(2)} A, iR=${s.currentR.toStringAsFixed(2)} A, '
        'tofL=${s.tofLmm} mm, tofR=${s.tofRmm} mm, '
        'bat=${s.battery.toStringAsFixed(1)} V';
  }

  void _storeTelemetryEvidence(List<TelemetrySample> samples) {
    if (samples.isEmpty) return;
    final chartCsv = TelemetryHistory.samplesToCsv(samples);
    final picks = <TelemetrySample>[
      samples.first,
      if (samples.length > 1) samples[samples.length ~/ 4],
      if (samples.length > 1) samples[samples.length ~/ 2],
      if (samples.length > 1) samples[samples.length * 3 ~/ 4],
      samples.last,
    ];
    // Build CSV summary
    final buf = StringBuffer();
    buf.writeln(
      'time,speed,roll,pitch,posL,posR,currentL,currentR,tofL,tofR,bat,state',
    );
    for (final s in picks) {
      String two(int n) => n.toString().padLeft(2, '0');
      buf.writeln(
        '${two(s.time.hour)}:${two(s.time.minute)}:${two(s.time.second)},'
        '${s.speed.toStringAsFixed(1)},'
        '${s.roll.toStringAsFixed(2)},'
        '${s.pitch.toStringAsFixed(2)},'
        '${s.posL.toStringAsFixed(1)},'
        '${s.posR.toStringAsFixed(1)},'
        '${s.currentL.toStringAsFixed(2)},'
        '${s.currentR.toStringAsFixed(2)},'
        '${s.tofLmm},'
        '${s.tofRmm},'
        '${s.battery.toStringAsFixed(1)},'
        '${s.sysMode}',
      );
    }
    setState(() {
      _snapshotSummary = buf.toString();
      _snapshotSampleCount = samples.length;
      _chartDataCsv = chartCsv;
      _chartSampleCount = _countCsvSamples(chartCsv);
      _recordedSamples = List<TelemetrySample>.from(
        samples,
      ); // giữ để vẽ + xuất riêng
    });
  }

  // Mẫu để VẼ chart: đang ghi → đoạn từ lúc bấm GHI (lớn dần); đã ghi xong → đoạn đã ghi;
  // còn lại → cửa sổ realtime 30s gần nhất.
  List<TelemetrySample> _chartSamplesForDisplay() {
    final start = _recordStartTime;
    if (start != null) {
      return widget.history.tripLog
          .where((s) => !s.time.isBefore(start))
          .toList();
    }
    if (_recordedSamples.isNotEmpty) return _recordedSamples;
    return widget.history.chartSamples;
  }

  Future<void> _exportCsvThisTest() async {
    final samples = _recordedSamples.isNotEmpty
        ? _recordedSamples
        : widget.history.chartSamples;
    if (samples.length < 2) {
      _snack('Chưa có dữ liệu — hãy bấm GHI rồi DỪNG trước', sec: 2);
      return;
    }
    setState(() => _exporting = true);
    try {
      final path = await exportTestCsv(
        scenario: widget.scenario,
        samples: samples,
      );
      if (mounted) _snack('Đã xuất CSV: $path', sec: 3);
    } catch (e) {
      if (mounted) _snack('Lỗi xuất CSV: $e', sec: 3);
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _exportPdfThisTest() async {
    setState(() => _exporting = true);
    try {
      final result = TestResult(
        scenarioId: widget.scenario.id,
        status: _status,
        preConditionChecked: List.from(_preChecked),
        actualObservation: _actualCtrl.text.trim(),
        subMetricValues: {
          for (final e in _metricCtrls.entries)
            if (e.value.text.trim().isNotEmpty) e.key: e.value.text.trim(),
        },
        notes: _notesCtrl.text.trim(),
        testTime: DateTime.now(),
        snapshotSummary: _snapshotSummary,
        chartDataCsv: _chartDataCsv,
      );
      final path = await exportTestPdf(
        scenario: widget.scenario,
        result: result,
        session: widget.store.session,
      );
      if (mounted) _snack('Đã xuất PDF: $path', sec: 3);
    } catch (e) {
      if (mounted) _snack('Lỗi xuất PDF: $e', sec: 3);
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _save() async {
    final result = TestResult(
      scenarioId: widget.scenario.id,
      status: _status,
      preConditionChecked: List.from(_preChecked),
      actualObservation: _actualCtrl.text.trim(),
      subMetricValues: {
        for (final e in _metricCtrls.entries)
          if (e.value.text.trim().isNotEmpty) e.key: e.value.text.trim(),
      },
      notes: _notesCtrl.text.trim(),
      testTime: _status == TestResultStatus.notRun ? null : DateTime.now(),
      snapshotSummary: _snapshotSummary,
      chartDataCsv: _chartDataCsv,
    );
    await widget.store.saveResult(result);
    if (!mounted) return;
    _snack('Đã lưu ${widget.scenario.id}');
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final sc = widget.scenario;
    final chartDefs = chartRequirementsFor(sc);
    final isRecording = _recordStartTime != null;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          '${sc.id} · ${sc.title}',
          style: const TextStyle(fontSize: 14),
        ),
      ),
      body: Stack(
        children: [
          Column(
            children: [
              AnimatedBuilder(
                animation: widget.history,
                builder: (context, _) => _LiveTestTelemetryPanel(
                  sample: _latestSample(),
                  isRecording: isRecording,
                  savedPoints: _chartSampleCount,
                  chartCount: chartDefs.length,
                  onAppendState: _appendCurrentStateToObservation,
                  onCalib: _sendCalib,
                  onResetEsp32: _confirmResetEsp32,
                  onSaveWindow: _captureSnapshot,
                  onStartRecord: isRecording ? null : _startChartRecording,
                  onStopRecord: isRecording ? _stopChartRecording : null,
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Category badge
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.cyanAccent.withValues(alpha: 0.15),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Text(
                              sc.category.label,
                              style: const TextStyle(
                                color: Colors.cyanAccent,
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                                letterSpacing: 1,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),

                      // ─ BIỂU ĐỒ THỜI GIAN THỰC ─
                      if (chartDefs.isNotEmpty) ...[
                        _label(
                          isRecording
                              ? 'BIỂU ĐỒ (ĐANG GHI ●)'
                              : 'BIỂU ĐỒ THỜI GIAN THỰC',
                          _recordedSamples.isNotEmpty && !isRecording
                              ? 'Đang xem đoạn đã ghi (${_recordedSamples.length} mẫu)'
                              : 'Cuộn 30s gần nhất',
                        ),
                        const SizedBox(height: 4),
                        AnimatedBuilder(
                          animation: widget.history,
                          builder: (context, _) {
                            final s = _chartSamplesForDisplay();
                            return Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                for (final d in chartDefs)
                                  RealtimeTestChart(def: d, samples: s),
                              ],
                            );
                          },
                        ),
                        const SizedBox(height: 14),
                      ],

                      _label('MỤC ĐÍCH', ''),
                      const SizedBox(height: 4),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Colors.white.withValues(alpha: 0.04),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: const Color(0xFF30363D)),
                        ),
                        child: Text(
                          sc.purpose,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),

                      // ─ Pre-condition ─
                      _label('TIỀN ĐIỀU KIỆN', 'Đánh dấu khi đã hoàn thành'),
                      const SizedBox(height: 6),
                      ...List.generate(sc.preCondition.length, (i) {
                        return CheckboxListTile(
                          dense: true,
                          value: _preChecked[i],
                          onChanged: (v) =>
                              setState(() => _preChecked[i] = v ?? false),
                          title: Text(
                            sc.preCondition[i],
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                            ),
                          ),
                          controlAffinity: ListTileControlAffinity.leading,
                          contentPadding: EdgeInsets.zero,
                          activeColor: Colors.cyanAccent,
                        );
                      }),
                      const SizedBox(height: 12),

                      // ─ Steps ─
                      _label('CÁC BƯỚC THỰC HIỆN', ''),
                      const SizedBox(height: 4),
                      ...sc.steps.map(
                        (s) => Padding(
                          padding: const EdgeInsets.only(bottom: 4, left: 6),
                          child: Text(
                            '• $s',
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),

                      // ─ Expected ─
                      _label('HÀNH VI KỲ VỌNG', ''),
                      const SizedBox(height: 4),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Colors.cyanAccent.withValues(alpha: 0.06),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                            color: Colors.cyanAccent.withValues(alpha: 0.3),
                          ),
                        ),
                        child: Text(
                          sc.expected,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),

                      if (sc.passCriteria.isNotEmpty ||
                          sc.failCriteria.isNotEmpty) ...[
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (sc.passCriteria.isNotEmpty)
                              Expanded(
                                child: _criteriaBox(
                                  title: 'PASS KHI',
                                  items: sc.passCriteria,
                                  color: Colors.greenAccent,
                                ),
                              ),
                            if (sc.passCriteria.isNotEmpty &&
                                sc.failCriteria.isNotEmpty)
                              const SizedBox(width: 8),
                            if (sc.failCriteria.isNotEmpty)
                              Expanded(
                                child: _criteriaBox(
                                  title: 'FAIL KHI',
                                  items: sc.failCriteria,
                                  color: Colors.redAccent,
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 14),
                      ],

                      // ─ Actual ─
                      _label(
                        'QUAN SÁT THỰC TẾ',
                        'Mô tả điều bạn thấy/nghe/đo được',
                      ),
                      const SizedBox(height: 6),
                      TextField(
                        controller: _actualCtrl,
                        minLines: 3,
                        maxLines: 6,
                        decoration: const InputDecoration(
                          hintText:
                              'Ví dụ: "Cyl về parkPos trong 4.2s, sol có tiếng click..."',
                          hintStyle: TextStyle(fontSize: 11),
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 14),

                      // ─ Sub-metrics ─
                      if (sc.subMetrics.isNotEmpty) ...[
                        _label(
                          'SỐ LIỆU ĐO',
                          'Nhập giá trị đo được (để trống nếu không đo)',
                        ),
                        const SizedBox(height: 6),
                        ...sc.subMetrics.map(
                          (sm) => Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: TextField(
                              controller: _metricCtrls[sm.key],
                              keyboardType:
                                  const TextInputType.numberWithOptions(
                                    decimal: true,
                                    signed: true,
                                  ),
                              decoration: InputDecoration(
                                labelText: sm.label,
                                suffixText: sm.unit,
                                labelStyle: const TextStyle(fontSize: 11),
                                isDense: true,
                                border: const OutlineInputBorder(),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                      ],

                      // ─ Snapshot ─
                      if (chartDefs.isNotEmpty) ...[
                        _label(
                          'ĐỒ THỊ XUẤT PDF',
                          'Ghi đoạn telemetry đúng lúc chạy bài test',
                        ),
                        const SizedBox(height: 6),
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.04),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: const Color(0xFF30363D)),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              ...chartDefs.map(
                                (chart) => Padding(
                                  padding: const EdgeInsets.only(bottom: 4),
                                  child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      const Icon(
                                        Icons.show_chart,
                                        size: 15,
                                        color: Colors.cyanAccent,
                                      ),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: Text(
                                          '${chart.title} (${chart.yUnit})',
                                          style: const TextStyle(
                                            color: Colors.white70,
                                            fontSize: 12,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: [
                                  ElevatedButton.icon(
                                    onPressed: isRecording
                                        ? null
                                        : _startChartRecording,
                                    icon: const Icon(
                                      Icons.play_arrow,
                                      size: 18,
                                    ),
                                    label: const Text('BẮT ĐẦU GHI'),
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: Colors.cyan[700],
                                      foregroundColor: Colors.white,
                                    ),
                                  ),
                                  ElevatedButton.icon(
                                    onPressed: isRecording
                                        ? _stopChartRecording
                                        : null,
                                    icon: const Icon(Icons.stop, size: 18),
                                    label: const Text('DỪNG & LƯU'),
                                    style: ElevatedButton.styleFrom(
                                      backgroundColor: Colors.orange[700],
                                      foregroundColor: Colors.white,
                                    ),
                                  ),
                                  OutlinedButton.icon(
                                    onPressed: _captureSnapshot,
                                    icon: const Icon(Icons.history, size: 18),
                                    label: const Text('LƯU 30 GIÂY'),
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: Colors.cyanAccent,
                                      side: BorderSide(
                                        color: Colors.cyanAccent.withValues(
                                          alpha: 0.6,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              if (isRecording) ...[
                                const SizedBox(height: 8),
                                const Text(
                                  'Đang ghi dữ liệu. Hãy thực hiện đúng thao tác test rồi bấm DỪNG & LƯU.',
                                  style: TextStyle(
                                    color: Colors.orangeAccent,
                                    fontSize: 11,
                                  ),
                                ),
                              ],
                              if (_chartSampleCount > 0) ...[
                                const SizedBox(height: 8),
                                Text(
                                  'Đã lưu $_chartSampleCount điểm dữ liệu để vẽ đồ thị trong PDF.',
                                  style: const TextStyle(
                                    color: Colors.greenAccent,
                                    fontSize: 11,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(height: 14),
                      ],

                      if (sc.needsSnapshot) ...[
                        _label(
                          'SNAPSHOT TELEMETRY',
                          'Bấm khi đang ở khoảnh khắc quan trọng',
                        ),
                        const SizedBox(height: 6),
                        OutlinedButton.icon(
                          onPressed: _captureSnapshot,
                          icon: const Icon(
                            Icons.camera_alt,
                            color: Colors.cyanAccent,
                          ),
                          label: Text(
                            _snapshotSummary.isEmpty
                                ? 'CHỤP SNAPSHOT'
                                : 'CHỤP LẠI ($_snapshotSampleCount mẫu)',
                            style: const TextStyle(
                              color: Colors.cyanAccent,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          style: OutlinedButton.styleFrom(
                            side: BorderSide(
                              color: Colors.cyanAccent.withValues(alpha: 0.6),
                            ),
                            padding: const EdgeInsets.symmetric(vertical: 10),
                          ),
                        ),
                        if (_snapshotSummary.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: const Color(0xFF0D1117),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: const Color(0xFF30363D),
                              ),
                            ),
                            child: Text(
                              _snapshotSummary,
                              style: const TextStyle(
                                fontFamily: 'monospace',
                                fontSize: 9,
                                color: Colors.white70,
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(height: 14),
                      ],

                      if (sc.evidence.isNotEmpty) ...[
                        _label(
                          'BẰNG CHỨNG CẦN LƯU',
                          'Để dùng trong báo cáo và đối chiếu lỗi',
                        ),
                        const SizedBox(height: 6),
                        ...sc.evidence.map(
                          (item) => Padding(
                            padding: const EdgeInsets.only(bottom: 4, left: 6),
                            child: Text(
                              '• $item',
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 14),
                      ],

                      // ─ Result status ─
                      _label('KẾT QUẢ', ''),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          _statusChip(
                            TestResultStatus.pass,
                            'PASS',
                            Colors.greenAccent,
                          ),
                          _statusChip(
                            TestResultStatus.fail,
                            'FAIL',
                            Colors.redAccent,
                          ),
                          _statusChip(
                            TestResultStatus.partial,
                            'PARTIAL',
                            Colors.orangeAccent,
                          ),
                          _statusChip(
                            TestResultStatus.skip,
                            'SKIP',
                            Colors.grey,
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),

                      // ─ Notes ─
                      _label(
                        'GHI CHÚ',
                        'Nguyên nhân nghi ngờ, hướng hiệu chỉnh, việc cần kiểm lại',
                      ),
                      const SizedBox(height: 6),
                      TextField(
                        controller: _notesCtrl,
                        minLines: 2,
                        maxLines: 5,
                        decoration: const InputDecoration(
                          hintText:
                              'Ví dụ: "kRoll=1.5 quá nhẹ, đề xuất tăng 2.0..."',
                          hintStyle: TextStyle(fontSize: 11),
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 20),

                      // ─ Xuất RIÊNG test này (PDF + CSV, tự đặt tên) ─
                      _label(
                        'XUẤT RIÊNG TEST NÀY',
                        'PDF báo cáo + CSV dữ liệu (tên có mã test + giờ)',
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Expanded(
                            child: ElevatedButton.icon(
                              onPressed: _exporting ? null : _exportPdfThisTest,
                              icon: const Icon(Icons.picture_as_pdf, size: 18),
                              label: const Text('PDF'),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFF993C1D),
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(
                                  vertical: 12,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: ElevatedButton.icon(
                              onPressed: _exporting ? null : _exportCsvThisTest,
                              icon: const Icon(Icons.table_chart, size: 18),
                              label: const Text('CSV'),
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFF0F6E56),
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(
                                  vertical: 12,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (_exporting)
                        const Padding(
                          padding: EdgeInsets.only(top: 8),
                          child: LinearProgressIndicator(minHeight: 2),
                        ),
                      const SizedBox(height: 14),

                      // ─ Save ─
                      ElevatedButton.icon(
                        onPressed: _save,
                        icon: const Icon(Icons.save, color: Colors.white),
                        label: const Text(
                          'LƯU & QUAY LẠI',
                          style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.cyan[700],
                          padding: const EdgeInsets.symmetric(vertical: 14),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          // Bảng điều khiển nổi (jog xi lanh / mode) NGAY trong màn test —
          // khỏi thoát ra ngoài làm mất trạng thái đang ghi.
          Positioned.fill(
            child: MiniControlOverlay(
              isConnected: widget.isConnected,
              isAutoMode: _isAutoMode,
              onToggleMode: _handleToggleMode,
              onSend: widget.onSend,
              telemetry: _liveTel,
              title: 'ĐK ${widget.scenario.id}',
            ),
          ),
        ],
      ),
    );
  }

  Widget _label(String title, String sub) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Text(
          title,
          style: const TextStyle(
            color: Colors.grey,
            fontSize: 10,
            fontWeight: FontWeight.bold,
            letterSpacing: 1,
          ),
        ),
        const SizedBox(width: 8),
        if (sub.isNotEmpty)
          Expanded(
            child: Text(
              sub,
              style: const TextStyle(
                color: Colors.grey,
                fontSize: 9,
                fontStyle: FontStyle.italic,
              ),
            ),
          ),
      ],
    );
  }

  Widget _criteriaBox({
    required String title,
    required List<String> items,
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              color: color,
              fontSize: 10,
              fontWeight: FontWeight.bold,
              letterSpacing: 1,
            ),
          ),
          const SizedBox(height: 6),
          ...items.map(
            (item) => Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                '• $item',
                style: const TextStyle(color: Colors.white70, fontSize: 11),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _statusChip(TestResultStatus s, String label, Color color) {
    final active = _status == s;
    return GestureDetector(
      onTap: () => setState(() => _status = s),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: active ? color : color.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: active ? color : color.withValues(alpha: 0.5),
            width: active ? 2 : 1,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: active ? Colors.black : color,
            fontWeight: FontWeight.bold,
            fontSize: 12,
          ),
        ),
      ),
    );
  }
}

class _LiveTestTelemetryPanel extends StatelessWidget {
  final TelemetrySample? sample;
  final bool isRecording;
  final int savedPoints;
  final int chartCount;
  final VoidCallback onAppendState;
  final VoidCallback onCalib;
  final VoidCallback onResetEsp32;
  final VoidCallback onSaveWindow;
  final VoidCallback? onStartRecord;
  final VoidCallback? onStopRecord;

  const _LiveTestTelemetryPanel({
    required this.sample,
    required this.isRecording,
    required this.savedPoints,
    required this.chartCount,
    required this.onAppendState,
    required this.onCalib,
    required this.onResetEsp32,
    required this.onSaveWindow,
    required this.onStartRecord,
    required this.onStopRecord,
  });

  @override
  Widget build(BuildContext context) {
    final s = sample;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(12, 10, 12, 0),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFF161B22),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: isRecording ? Colors.orangeAccent : const Color(0xFF30363D),
          width: isRecording ? 1.5 : 1,
        ),
        boxShadow: const [
          BoxShadow(color: Colors.black38, blurRadius: 8, offset: Offset(0, 3)),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                isRecording ? Icons.fiber_manual_record : Icons.sensors,
                color: isRecording ? Colors.orangeAccent : Colors.cyanAccent,
                size: 17,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  s == null ? 'CHƯA CÓ DATA' : s.sysMode,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              if (savedPoints > 0)
                Text(
                  '$savedPoints điểm',
                  style: const TextStyle(
                    color: Colors.greenAccent,
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          // Số liệu GỌN: chip 1 dòng. "Thân" = nghiêng THÂN xe (ToF+MPU), "Lái" = góc tay lái.
          Wrap(
            spacing: 5,
            runSpacing: 5,
            children: [
              _LiveMini(
                'Tốc',
                s == null ? '-' : '${s.speedFilt.toStringAsFixed(1)} km/h',
              ),
              _LiveMini(
                'Thân',
                s == null ? '-' : '${s.bodyRoll.toStringAsFixed(1)}°',
                accent: const Color(0xFF5DCAA5),
              ),
              _LiveMini(
                'Lái',
                s == null ? '-' : '${s.steerDeg.toStringAsFixed(1)}°',
                accent: const Color(0xFFF0997B),
              ),
              _LiveMini(
                'Pitch',
                s == null ? '-' : '${s.pitch.toStringAsFixed(1)}°',
              ),
              _LiveMini(
                'Chân T',
                s == null ? '-' : '${s.posL.toStringAsFixed(0)}mm',
              ),
              _LiveMini(
                'Chân P',
                s == null ? '-' : '${s.posR.toStringAsFixed(0)}mm',
              ),
              _LiveMini(
                'Dòng T',
                s == null ? '-' : '${s.currentL.toStringAsFixed(1)}A',
              ),
              _LiveMini(
                'Dòng P',
                s == null ? '-' : '${s.currentR.toStringAsFixed(1)}A',
              ),
              _LiveMini('sf', s == null ? '-' : '${s.sfPct}%'),
              _LiveMini(
                'Pin',
                s == null ? '-' : '${s.battery.toStringAsFixed(1)}V',
              ),
            ],
          ),
          const SizedBox(height: 8),
          // 1 hàng: nút GHI to + 4 icon phụ nhỏ (gọn, tooltip giữ ý nghĩa).
          Row(
            children: [
              if (chartCount > 0)
                Expanded(
                  child: ElevatedButton.icon(
                    onPressed: isRecording ? onStopRecord : onStartRecord,
                    icon: Icon(
                      isRecording ? Icons.stop : Icons.play_arrow,
                      size: 18,
                    ),
                    label: Text(isRecording ? 'DỪNG & LƯU' : 'BẮT ĐẦU GHI'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: isRecording
                          ? Colors.orange[700]
                          : Colors.cyan[700],
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 10),
                    ),
                  ),
                )
              else
                const Spacer(),
              _MiniIconBtn(
                icon: Icons.note_add,
                color: Colors.cyanAccent,
                tip: 'Ghi trạng thái vào quan sát',
                onTap: onAppendState,
              ),
              _MiniIconBtn(
                icon: Icons.history,
                color: Colors.cyanAccent,
                tip: 'Lưu nhanh 30 giây gần nhất',
                onTap: onSaveWindow,
              ),
              _MiniIconBtn(
                icon: Icons.center_focus_strong,
                color: Colors.greenAccent,
                tip: 'CAL MPU (zero nghiêng)',
                onTap: onCalib,
              ),
              _MiniIconBtn(
                icon: Icons.restart_alt,
                color: Colors.redAccent,
                tip: 'Reset cấu hình (RST:1)',
                onTap: onResetEsp32,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _MiniIconBtn extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String tip;
  final VoidCallback onTap;
  const _MiniIconBtn({
    required this.icon,
    required this.color,
    required this.tip,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tip,
      child: IconButton(
        onPressed: onTap,
        icon: Icon(icon, size: 20, color: color),
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.all(6),
        constraints: const BoxConstraints(minWidth: 38, minHeight: 38),
      ),
    );
  }
}

class _LiveMini extends StatelessWidget {
  final String label;
  final String value;
  final Color? accent; // tô màu value để nổi bật (Thân/Lái)

  const _LiveMini(this.label, this.value, {this.accent});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: const Color(0xFF0D1117),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: accent?.withValues(alpha: 0.45) ?? const Color(0xFF30363D),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: const TextStyle(color: Colors.grey, fontSize: 9.5),
          ),
          const SizedBox(width: 5),
          Text(
            value,
            style: TextStyle(
              color: accent ?? Colors.white,
              fontSize: 12,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }
}
