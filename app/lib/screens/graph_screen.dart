import 'dart:async';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import '../models/telemetry.dart';
import '../models/telemetry_history.dart';
import '../widgets/mini_control_overlay.dart';

// ==========================================================
// TAB ĐỒ THỊ — realtime line charts 30s + export CSV trip log
// Đồ thị realtime và xuất CSV telemetry.
// ==========================================================
// 5 chart cuộn 30s gần nhất:
//   1. Roll (°)             — bám đỉnh nghiêng
//   2. Roll-rate (°/s)      — xem dao động/phục hồi
//   3. Pos/Target (mm)      — đối chiếu lệnh điều khiển và feedback
//   4. Current L/R (A)      — chẩn đoán kẹt/quá tải từng xi lanh
//   5. Speed (km/h)
//   6. Battery (V)
//
// Export CSV: lưu TOÀN BỘ trip log từ lúc connect → app's Documents folder
// → mở system share sheet (share_plus) để user gửi đi đâu cũng được.

class GraphScreen extends StatefulWidget {
  final TelemetryHistory history;
  final bool isConnected;
  final bool isAutoMode;
  final ValueChanged<bool>? onToggleMode;
  final ValueChanged<String>? onSend;
  final Telemetry currentTelemetry;
  const GraphScreen({
    super.key,
    required this.history,
    required this.isConnected,
    required this.isAutoMode,
    required this.currentTelemetry,
    this.onToggleMode,
    this.onSend,
  });

  @override
  State<GraphScreen> createState() => _GraphScreenState();
}

class _GraphScreenState extends State<GraphScreen> {
  // Bám timer để rebuild chart mỗi 200ms — tránh phụ thuộc setState từ
  // parent (parent rebuild mỗi telemetry tick có thể không trigger chart
  // animation mượt).
  Timer? _refresh;
  bool _exporting = false;

  @override
  void initState() {
    super.initState();
    _refresh = Timer.periodic(const Duration(milliseconds: 200), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _refresh?.cancel();
    super.dispose();
  }

  Future<void> _exportCsv() async {
    if (widget.history.tripCount == 0) {
      _snack('Chưa có dữ liệu — kết nối ESP32 và đợi telemetry');
      return;
    }
    setState(() => _exporting = true);
    try {
      final file = await widget.history.writeCsvFile();
      if (!mounted) return;
      // share_plus 10.x API — Share.shareXFiles (13.x đổi sang SharePlus.instance.share)
      await Share.shareXFiles(
        [XFile(file.path)],
        text:
            'SmartMotorbike trip log — ${widget.history.tripCount} mẫu, '
            '${widget.history.tripDuration.inSeconds}s',
        subject: 'SmartMotorbike Trip CSV',
      );
      if (!mounted) return;
      _snack('Đã xuất ${widget.history.tripCount} mẫu → ${file.path}');
    } catch (e) {
      if (!mounted) return;
      _snack('Lỗi xuất CSV: $e', sec: 3);
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _exportRecordedCsv() async {
    if (widget.history.recordCount == 0) {
      _snack('Đoạn ghi trống — bấm GHI trước thao tác cần đo');
      return;
    }
    setState(() => _exporting = true);
    try {
      final file = await widget.history.writeRecordedCsvFile();
      if (!mounted) return;
      await Share.shareXFiles(
        [XFile(file.path)],
        text:
            'SmartMotorbike PHIÊN ĐO — ${widget.history.recordCount} mẫu, '
            '${widget.history.recordDuration.inSeconds}s',
        subject: 'SmartMotorbike Record CSV',
      );
      if (!mounted) return;
      _snack('Đã xuất phiên đo ${widget.history.recordCount} mẫu');
    } catch (e) {
      if (!mounted) return;
      _snack('Lỗi xuất phiên đo: $e', sec: 3);
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  void _clearLog() {
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: const Color(0xFF161B22),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        title: const Text(
          'Xóa nhật ký?',
          style: TextStyle(color: Colors.white),
        ),
        content: Text(
          'Sẽ xóa toàn bộ ${widget.history.tripCount} mẫu hiện có.\n'
          'Không thể hoàn tác.',
          style: const TextStyle(color: Colors.grey),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('HỦY'),
          ),
          TextButton(
            onPressed: () {
              widget.history.clear();
              setState(() {});
              Navigator.pop(context);
              _snack('Đã xóa nhật ký');
            },
            child: const Text(
              'XÓA',
              style: TextStyle(
                color: Colors.redAccent,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _snack(String msg, {int sec = 2}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        duration: Duration(seconds: sec),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final samples = widget.history.chartSamples;
    final hasData = samples.isNotEmpty;

    return Stack(
      children: [
        Positioned.fill(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // ── Header info ───────────────────────────────
                _LogStatusCard(history: widget.history),
                const SizedBox(height: 10),

                // ── GHI PHIÊN ĐO (bấm trước thao tác cần đo → bấm dừng → xuất riêng) ──
                _RecordBar(
                  history: widget.history,
                  onToggle: () {
                    if (widget.history.isRecording) {
                      widget.history.stopRecording();
                    } else {
                      widget.history.startRecording();
                    }
                    setState(() {});
                  },
                  onExport:
                      (widget.history.hasRecording &&
                          !widget.history.isRecording)
                      ? _exportRecordedCsv
                      : null,
                ),
                const SizedBox(height: 10),

                if (!hasData)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      vertical: 30,
                      horizontal: 16,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFF161B22),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: const Color(0xFF30363D)),
                    ),
                    child: Column(
                      children: [
                        Icon(
                          widget.isConnected
                              ? Icons.hourglass_top
                              : Icons.bluetooth_disabled,
                          color: Colors.grey,
                          size: 30,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          widget.isConnected
                              ? 'Đang đợi telemetry từ ESP32...'
                              : 'Chưa kết nối Bluetooth.\nKết nối để bắt đầu ghi log.',
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: Colors.grey,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),

                if (hasData) ...[
                  // ── Fusion nghiêng thân: THÂN(fusion) vs ROLL MPU vs ToF ──────
                  _ChartCard(
                    title: 'NGHIÊNG THÂN vs ROLL MPU vs ToF',
                    unit: '°',
                    color: Colors.cyanAccent,
                    icon: Icons.screen_rotation,
                    samples: samples,
                    series: const [
                      _SeriesSpec(
                        label: 'Thân (fusion)',
                        color: Colors.cyanAccent,
                        picker: _pickBodyRoll,
                      ),
                      _SeriesSpec(
                        label: 'Roll MPU',
                        color: Colors.white38,
                        picker: _pickRoll,
                      ),
                      _SeriesSpec(
                        label: 'ToF',
                        color: Colors.orangeAccent,
                        picker: _pickLeanTof,
                      ),
                    ],
                    minSpan: 4,
                    includeZero: true,
                  ),
                  const SizedBox(height: 10),

                  // ── Góc lái (ghi-đông) ───────────────────────
                  _ChartCard(
                    title: 'GÓC LÁI (GHI-ĐÔNG)',
                    unit: '°',
                    color: Colors.purpleAccent,
                    icon: Icons.u_turn_left,
                    samples: samples,
                    series: const [
                      _SeriesSpec(
                        label: 'Góc lái',
                        color: Colors.purpleAccent,
                        picker: _pickSteer,
                      ),
                    ],
                    minSpan: 20,
                    includeZero: true,
                  ),
                  const SizedBox(height: 10),

                  _ChartCard(
                    title: 'TỐC ĐỘ NGHIÊNG ROLL',
                    unit: '°/s',
                    color: Colors.yellowAccent,
                    icon: Icons.sync,
                    samples: samples,
                    series: const [
                      _SeriesSpec(
                        label: 'Roll-rate',
                        color: Colors.yellowAccent,
                        picker: _pickRollRate,
                      ),
                    ],
                    minSpan: 20,
                    includeZero: true,
                  ),
                  const SizedBox(height: 10),

                  // ── Cylinder pos chart (L vs R — kiểm asymmetric) ─
                  _ChartCard(
                    title: 'XI LANH: LỆNH / FEEDBACK',
                    unit: 'mm',
                    color: Colors.greenAccent,
                    icon: Icons.straighten,
                    samples: samples,
                    series: const [
                      _SeriesSpec(
                        label: 'Trái',
                        color: Colors.orangeAccent,
                        picker: _pickPosL,
                      ),
                      _SeriesSpec(
                        label: 'Đích T',
                        color: Color(0xFFFFD166),
                        picker: _pickTargetL,
                      ),
                      _SeriesSpec(
                        label: 'Phải',
                        color: Colors.cyanAccent,
                        picker: _pickPosR,
                      ),
                      _SeriesSpec(
                        label: 'Đích P',
                        color: Color(0xFF8AC6FF),
                        picker: _pickTargetR,
                      ),
                    ],
                    minSpan: 20,
                  ),
                  const SizedBox(height: 10),

                  _ChartCard(
                    title: 'DÒNG XI LANH TRÁI / PHẢI',
                    unit: 'A',
                    color: Colors.orangeAccent,
                    icon: Icons.electrical_services,
                    samples: samples,
                    series: const [
                      _SeriesSpec(
                        label: 'Dòng T',
                        color: Colors.orangeAccent,
                        picker: _pickCurrentL,
                      ),
                      _SeriesSpec(
                        label: 'Dòng P',
                        color: Colors.cyanAccent,
                        picker: _pickCurrentR,
                      ),
                    ],
                    minSpan: 1.0,
                    includeZero: true,
                  ),
                  const SizedBox(height: 10),

                  _ChartCard(
                    title: 'LASER VL53L0X TRÁI / PHẢI',
                    unit: 'mm',
                    color: Colors.lightBlueAccent,
                    icon: Icons.straighten,
                    samples: samples,
                    series: const [
                      _SeriesSpec(
                        label: 'ToF T',
                        color: Colors.lightBlueAccent,
                        picker: _pickTofL,
                      ),
                      _SeriesSpec(
                        label: 'ToF P',
                        color: Colors.greenAccent,
                        picker: _pickTofR,
                      ),
                    ],
                    minSpan: 50,
                  ),
                  const SizedBox(height: 10),

                  // ── Speed chart: thuật toán dùng speedFilt, speed thô giữ để đối chiếu nhiễu ──
                  _ChartCard(
                    title: 'VẬN TỐC: ĐÃ LỌC / ĐO TRỰC TIẾP',
                    unit: 'km/h',
                    color: Colors.cyanAccent,
                    icon: Icons.speed,
                    samples: samples,
                    series: const [
                      _SeriesSpec(
                        label: 'Đã lọc',
                        color: Colors.cyanAccent,
                        picker: _pickSpeedFilt,
                      ),
                      _SeriesSpec(
                        label: 'Đo trực tiếp',
                        color: Colors.white38,
                        picker: _pickSpeed,
                      ),
                    ],
                    minSpan: 5,
                    includeZero: true,
                  ),
                  const SizedBox(height: 10),

                  // ── Battery chart ──────────────────────────
                  _ChartCard(
                    title: 'ẮC-QUY',
                    unit: 'V',
                    color: Colors.greenAccent,
                    icon: Icons.battery_full,
                    samples: samples,
                    series: const [
                      _SeriesSpec(
                        label: 'Battery',
                        color: Colors.greenAccent,
                        picker: _pickBattery,
                      ),
                    ],
                    minSpan: 1.0,
                  ),
                  const SizedBox(height: 14),
                ],

                // ── Action buttons ────────────────────────────
                Row(
                  children: [
                    Expanded(
                      child: ElevatedButton.icon(
                        onPressed: _exporting || widget.history.tripCount == 0
                            ? null
                            : _exportCsv,
                        icon: _exporting
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(Icons.share, color: Colors.white),
                        label: const Text(
                          'XUẤT CSV',
                          style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.cyan[700],
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: widget.history.tripCount == 0
                            ? null
                            : _clearLog,
                        icon: const Icon(
                          Icons.delete_outline,
                          color: Colors.redAccent,
                        ),
                        label: const Text(
                          'XÓA LOG',
                          style: TextStyle(
                            color: Colors.redAccent,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        style: OutlinedButton.styleFrom(
                          side: BorderSide(
                            color: Colors.redAccent.withValues(alpha: 0.6),
                          ),
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        Positioned.fill(
          child: MiniControlOverlay(
            isConnected: widget.isConnected,
            isAutoMode: widget.isAutoMode,
            onToggleMode: widget.onToggleMode,
            onSend: widget.onSend,
            telemetry: widget.currentTelemetry,
            title: 'DK do thi',
          ),
        ),
      ],
    );
  }
}

// ── Series helpers (top-level cho const constructor) ──────────────
double _pickRoll(TelemetrySample s) => s.roll;
double _pickRollRate(TelemetrySample s) => s.rollRate;
double _pickPosL(TelemetrySample s) => s.posL;
double _pickPosR(TelemetrySample s) => s.posR;
double _pickTargetL(TelemetrySample s) => s.targetL;
double _pickTargetR(TelemetrySample s) => s.targetR;
double _pickCurrentL(TelemetrySample s) => s.currentL;
double _pickCurrentR(TelemetrySample s) => s.currentR;
double _pickTofL(TelemetrySample s) => s.tofLmm < 0 ? 0 : s.tofLmm.toDouble();
double _pickTofR(TelemetrySample s) => s.tofRmm < 0 ? 0 : s.tofRmm.toDouble();
double _pickSpeed(TelemetrySample s) => s.speed;
double _pickSpeedFilt(TelemetrySample s) => s.speedFilt;
double _pickBattery(TelemetrySample s) => s.battery;
double _pickBodyRoll(TelemetrySample s) => s.bodyRoll;
double _pickLeanTof(TelemetrySample s) => s.leanTof;
double _pickSteer(TelemetrySample s) => s.steerDeg;

class _SeriesSpec {
  final String label;
  final Color color;
  final double Function(TelemetrySample) picker;
  const _SeriesSpec({
    required this.label,
    required this.color,
    required this.picker,
  });
}

// ──────────────────────────────────────────────────────────────────
class _LogStatusCard extends StatelessWidget {
  final TelemetryHistory history;
  const _LogStatusCard({required this.history});

  @override
  Widget build(BuildContext context) {
    final n = history.tripCount;
    final sec = history.tripDuration.inSeconds;
    final mm = (sec ~/ 60).toString().padLeft(2, '0');
    final ss = (sec % 60).toString().padLeft(2, '0');
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF161B22),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFF30363D)),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.fiber_smart_record,
            color: Colors.cyanAccent,
            size: 20,
          ),
          const SizedBox(width: 8),
          const Text(
            'NHẬT KÝ',
            style: TextStyle(
              color: Colors.grey,
              fontSize: 11,
              fontWeight: FontWeight.bold,
              letterSpacing: 1,
            ),
          ),
          const Spacer(),
          _StatPill(label: 'Mẫu', value: '$n'),
          const SizedBox(width: 6),
          _StatPill(label: 'Thời lượng', value: '$mm:$ss'),
        ],
      ),
    );
  }
}

class _RecordBar extends StatelessWidget {
  final TelemetryHistory history;
  final VoidCallback onToggle;
  final VoidCallback? onExport;
  const _RecordBar({
    required this.history,
    required this.onToggle,
    this.onExport,
  });

  @override
  Widget build(BuildContext context) {
    final rec = history.isRecording;
    final has = history.hasRecording;
    final sec = history.recordDuration.inSeconds;
    final mm = (sec ~/ 60).toString().padLeft(2, '0');
    final ss = (sec % 60).toString().padLeft(2, '0');
    final accent = rec ? Colors.redAccent : Colors.cyanAccent;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF161B22),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: rec
              ? Colors.redAccent.withValues(alpha: 0.6)
              : const Color(0xFF30363D),
        ),
      ),
      child: Row(
        children: [
          Icon(
            rec ? Icons.fiber_manual_record : Icons.radio_button_unchecked,
            color: accent,
            size: 18,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              rec
                  ? 'ĐANG GHI  $mm:$ss · ${history.recordCount} mẫu'
                  : has
                  ? 'Đã ghi $mm:$ss · ${history.recordCount} mẫu'
                  : 'GHI PHIÊN ĐO',
              style: TextStyle(
                color: rec ? Colors.redAccent : Colors.white70,
                fontSize: 12,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
          if (onExport != null) ...[
            _smallBtn('XUẤT', Icons.ios_share, Colors.greenAccent, onExport!),
            const SizedBox(width: 6),
          ],
          _smallBtn(
            rec ? 'DỪNG' : 'GHI',
            rec ? Icons.stop : Icons.fiber_manual_record,
            accent,
            onToggle,
          ),
        ],
      ),
    );
  }

  Widget _smallBtn(String label, IconData ic, Color c, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: c.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: c.withValues(alpha: 0.6)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(ic, size: 14, color: c),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                color: c,
                fontSize: 11,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StatPill extends StatelessWidget {
  final String label, value;
  const _StatPill({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: Colors.cyanAccent.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.cyanAccent.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          Text(
            label,
            style: const TextStyle(
              color: Colors.grey,
              fontSize: 9,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(width: 4),
          Text(
            value,
            style: const TextStyle(
              color: Colors.cyanAccent,
              fontSize: 11,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }
}

// ──────────────────────────────────────────────────────────────────
class _ChartCard extends StatelessWidget {
  final String title;
  final String unit;
  final Color color;
  final IconData icon;
  final List<TelemetrySample> samples;
  final List<_SeriesSpec> series;
  final double
  minSpan; // khoảng Y tối thiểu (tránh phóng to nhiễu khi dữ liệu phẳng)
  final bool includeZero; // ép trục chứa mốc 0 (cho dòng/tốc độ)

  const _ChartCard({
    required this.title,
    required this.unit,
    required this.color,
    required this.icon,
    required this.samples,
    required this.series,
    required this.minSpan,
    this.includeZero = false,
  });

  @override
  Widget build(BuildContext context) {
    // X axis = phút giây tương đối từ thời điểm mẫu đầu (chart cuộn 30s,
    // sample đầu = 0s, sample cuối = ~30s).
    final t0 = samples.first.time;
    final xs = samples
        .map((s) => s.time.difference(t0).inMilliseconds / 1000.0)
        .toList();

    // ── AUTO-SCALE trục Y theo dữ liệu thật (để thấy biến thiên, không bị phẳng) ──
    double dMin = double.infinity, dMax = -double.infinity;
    for (final sp in series) {
      for (final s in samples) {
        final v = sp.picker(s);
        if (v.isNaN || v.isInfinite) continue;
        if (v < dMin) dMin = v;
        if (v > dMax) dMax = v;
      }
    }
    if (!dMin.isFinite || !dMax.isFinite) {
      dMin = 0;
      dMax = 1;
    }
    if (includeZero) {
      if (dMin > 0) dMin = 0;
      if (dMax < 0) dMax = 0;
    }
    // Đảm bảo khoảng tối thiểu (dữ liệu phẳng vẫn có trục hợp lý, không zoom vào nhiễu).
    if (dMax - dMin < minSpan) {
      final c = (dMax + dMin) / 2;
      dMin = c - minSpan / 2;
      dMax = c + minSpan / 2;
    }
    final pad = (dMax - dMin) * 0.12;
    double loY = dMin - pad;
    double hiY = dMax + pad;
    if (includeZero && loY > 0) loY = 0;
    final spanY = (hiY - loY) <= 0 ? 1.0 : (hiY - loY);

    final lines = <LineChartBarData>[];
    for (final sp in series) {
      final spots = <FlSpot>[];
      for (int i = 0; i < samples.length; i++) {
        spots.add(FlSpot(xs[i], sp.picker(samples[i])));
      }
      lines.add(
        LineChartBarData(
          spots: spots,
          isCurved: false,
          color: sp.color,
          barWidth: 2,
          dotData: const FlDotData(show: false),
          belowBarData: BarAreaData(
            show: series.length == 1,
            color: sp.color.withValues(alpha: 0.08),
          ),
        ),
      );
    }

    // Last value của series đầu — hiển thị ở header
    final lastVal = series.first.picker(samples.last);

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF161B22),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFF30363D)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 13, color: color),
              const SizedBox(width: 6),
              Text(
                title,
                style: const TextStyle(
                  color: Colors.grey,
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 1,
                ),
              ),
              const Spacer(),
              if (series.length == 1)
                Text(
                  '${lastVal.toStringAsFixed(1)} $unit',
                  style: TextStyle(
                    fontSize: 13,
                    color: color,
                    fontWeight: FontWeight.bold,
                  ),
                ),
            ],
          ),
          if (series.length > 1) ...[
            const SizedBox(height: 7),
            Wrap(
              spacing: 9,
              runSpacing: 5,
              children: series
                  .map(
                    (sp) => Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(width: 10, height: 3, color: sp.color),
                        const SizedBox(width: 3),
                        Text(
                          sp.label,
                          style: TextStyle(
                            fontSize: 9,
                            color: sp.color,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                  )
                  .toList(),
            ),
          ],
          const SizedBox(height: 10),
          SizedBox(
            height: 130,
            child: LineChart(
              LineChartData(
                minY: loY,
                maxY: hiY,
                minX: xs.first,
                maxX: xs.last < xs.first + 1 ? xs.first + 1 : xs.last,
                clipData: const FlClipData.all(),
                gridData: FlGridData(
                  show: true,
                  drawVerticalLine: false,
                  horizontalInterval: spanY / 4,
                  getDrawingHorizontalLine: (_) =>
                      const FlLine(color: Color(0xFF30363D), strokeWidth: 0.5),
                ),
                titlesData: FlTitlesData(
                  topTitles: const AxisTitles(
                    sideTitles: SideTitles(showTitles: false),
                  ),
                  rightTitles: const AxisTitles(
                    sideTitles: SideTitles(showTitles: false),
                  ),
                  bottomTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      reservedSize: 18,
                      interval: 5,
                      getTitlesWidget: (v, _) => Text(
                        '${v.toInt()}s',
                        style: const TextStyle(color: Colors.grey, fontSize: 9),
                      ),
                    ),
                  ),
                  leftTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      reservedSize: 36,
                      interval: spanY / 4,
                      getTitlesWidget: (v, _) => Text(
                        // nhãn 1 chữ số thập phân khi khoảng nhỏ (<10), nguyên khi lớn
                        spanY < 10
                            ? v.toStringAsFixed(1)
                            : v.toStringAsFixed(0),
                        style: const TextStyle(color: Colors.grey, fontSize: 9),
                      ),
                    ),
                  ),
                ),
                borderData: FlBorderData(
                  show: true,
                  border: const Border(
                    left: BorderSide(color: Color(0xFF30363D)),
                    bottom: BorderSide(color: Color(0xFF30363D)),
                  ),
                ),
                lineBarsData: lines,
                lineTouchData: const LineTouchData(enabled: false),
              ),
              duration: const Duration(milliseconds: 0),
            ),
          ),
        ],
      ),
    );
  }
}
