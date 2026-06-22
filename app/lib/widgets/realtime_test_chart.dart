import 'package:flutter/material.dart';
import 'package:fl_chart/fl_chart.dart';
import '../models/telemetry_history.dart';
import '../models/test_scenario.dart';

// ==========================================================
// REALTIME TEST CHART — vẽ 1 TestChartDef từ list mẫu telemetry.
// Trục X = thời gian (giây) lấy từ fw_ms firmware nếu có (chính xác,
// miễn nhiễm giật BT), fallback giờ máy. Tự auto-scale Y nếu chart
// không khai báo minY/maxY. Dùng cho cả realtime (chartSamples) và
// xem lại (đoạn đã ghi).
// ==========================================================

const List<Color> _kSeriesColors = [
  Color(0xFF1D9E75), // teal
  Color(0xFFD85A30), // coral
  Color(0xFF378ADD), // blue
  Color(0xFFBA7517), // amber
];

class RealtimeTestChart extends StatelessWidget {
  final TestChartDef def;
  final List<TelemetrySample> samples;
  final double height;

  const RealtimeTestChart({
    super.key,
    required this.def,
    required this.samples,
    this.height = 170,
  });

  /// X (giây) của 1 mẫu — ưu tiên fw_ms firmware (mốc chuẩn), fallback giờ máy.
  static double _x(TelemetrySample s, TelemetrySample base) {
    if (s.fwMs > 0 && base.fwMs > 0) {
      return (s.fwMs - base.fwMs) / 1000.0;
    }
    return s.time.difference(base.time).inMilliseconds / 1000.0;
  }

  @override
  Widget build(BuildContext context) {
    final title = Text(
      def.title,
      style: const TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w600,
        color: Colors.white70,
      ),
    );

    if (samples.length < 2) {
      return Container(
        height: height,
        margin: const EdgeInsets.symmetric(vertical: 6),
        padding: const EdgeInsets.all(12),
        decoration: _boxDeco(),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            title,
            const Expanded(
              child: Center(
                child: Text(
                  'Chưa có dữ liệu — bấm GHI và đợi DATA',
                  style: TextStyle(color: Colors.grey, fontSize: 12),
                ),
              ),
            ),
          ],
        ),
      );
    }

    final base = samples.first;
    // Auto-scale Y nếu def không ép min/max.
    double? lo = def.minY, hi = def.maxY;
    if (lo == null || hi == null) {
      double mn = double.infinity, mx = -double.infinity;
      for (final s in samples) {
        for (final ser in def.series) {
          final v = telemetryFieldValue(s, ser.field);
          if (v < mn) mn = v;
          if (v > mx) mx = v;
        }
      }
      if (mn == double.infinity) {
        mn = 0;
        mx = 1;
      }
      final span = (mx - mn).abs();
      final pad = span < 1e-3 ? 1.0 : span * 0.12;
      lo ??= mn - pad;
      hi ??= mx + pad;
    }

    final bars = <LineChartBarData>[];
    for (int i = 0; i < def.series.length; i++) {
      final ser = def.series[i];
      final spots = <FlSpot>[
        for (final s in samples)
          FlSpot(_x(s, base), telemetryFieldValue(s, ser.field)),
      ];
      bars.add(
        LineChartBarData(
          spots: spots,
          isCurved: false,
          color: _kSeriesColors[i % _kSeriesColors.length],
          barWidth: 2,
          dotData: const FlDotData(show: false),
        ),
      );
    }

    final lastX = _x(samples.last, base);

    return Container(
      height: height,
      margin: const EdgeInsets.symmetric(vertical: 6),
      padding: const EdgeInsets.fromLTRB(10, 10, 12, 6),
      decoration: _boxDeco(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(child: title),
              for (int i = 0; i < def.series.length; i++) ...[
                Container(
                  width: 10,
                  height: 3,
                  color: _kSeriesColors[i % _kSeriesColors.length],
                ),
                const SizedBox(width: 3),
                Text(
                  def.series[i].label,
                  style: const TextStyle(fontSize: 10, color: Colors.white60),
                ),
                const SizedBox(width: 8),
              ],
            ],
          ),
          const SizedBox(height: 4),
          Expanded(
            child: LineChart(
              LineChartData(
                minY: lo,
                maxY: hi,
                minX: 0,
                maxX: lastX < 1 ? 1.0 : lastX,
                lineBarsData: bars,
                gridData: FlGridData(
                  show: true,
                  drawVerticalLine: false,
                  horizontalInterval: ((hi - lo) / 4).abs().clamp(0.1, 1e9),
                  getDrawingHorizontalLine: (_) =>
                      const FlLine(color: Color(0x22FFFFFF), strokeWidth: 1),
                ),
                titlesData: FlTitlesData(
                  topTitles: const AxisTitles(
                    sideTitles: SideTitles(showTitles: false),
                  ),
                  rightTitles: const AxisTitles(
                    sideTitles: SideTitles(showTitles: false),
                  ),
                  leftTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      reservedSize: 34,
                      getTitlesWidget: (v, meta) => Text(
                        v.toStringAsFixed(0),
                        style: const TextStyle(
                          fontSize: 9,
                          color: Colors.white38,
                        ),
                      ),
                    ),
                  ),
                  bottomTitles: AxisTitles(
                    sideTitles: SideTitles(
                      showTitles: true,
                      reservedSize: 18,
                      getTitlesWidget: (v, meta) => Text(
                        '${v.toStringAsFixed(0)}s',
                        style: const TextStyle(
                          fontSize: 9,
                          color: Colors.white38,
                        ),
                      ),
                    ),
                  ),
                ),
                borderData: FlBorderData(show: false),
                lineTouchData: const LineTouchData(enabled: false),
              ),
            ),
          ),
        ],
      ),
    );
  }

  BoxDecoration _boxDeco() => BoxDecoration(
    color: const Color(0xFF0E1116),
    borderRadius: BorderRadius.circular(10),
    border: Border.all(color: const Color(0xFF222A33)),
  );
}
