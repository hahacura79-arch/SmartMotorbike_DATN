import 'package:flutter/material.dart';
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'dart:io';
import '../data/test_scenarios.dart';
import '../models/telemetry.dart';
import '../models/telemetry_history.dart';
import '../models/test_scenario.dart';
import '../services/test_pdf_builder.dart';
import '../state/test_store.dart';
import '../widgets/mini_control_overlay.dart';
import 'test_detail_screen.dart';

// ==========================================================
// TAB KIỂM THỬ — danh sách bài test hiệu chỉnh + export PDF
// ==========================================================

class TestListScreen extends StatefulWidget {
  final TestStore store;
  final TelemetryHistory history;
  final Telemetry currentTelemetry;
  final String btDevice;
  final bool isConnected;
  final bool isAutoMode;
  final void Function(String) onSend;
  final ValueChanged<bool>? onToggleMode;
  final List<TestScenario> scenarios;
  final String screenTitle;
  final String guideTitle;
  final String guideText;
  final String reportTitle;
  final String reportNote;

  const TestListScreen({
    super.key,
    required this.store,
    required this.history,
    required this.currentTelemetry,
    required this.btDevice,
    required this.isConnected,
    required this.isAutoMode,
    required this.onSend,
    this.onToggleMode,
    required this.scenarios,
    required this.screenTitle,
    required this.guideTitle,
    required this.guideText,
    required this.reportTitle,
    required this.reportNote,
  });

  @override
  State<TestListScreen> createState() => _TestListScreenState();
}

class _TestListScreenState extends State<TestListScreen> {
  bool _exporting = false;

  @override
  void initState() {
    super.initState();
    widget.store.addListener(_onStoreChanged);
  }

  @override
  void dispose() {
    widget.store.removeListener(_onStoreChanged);
    super.dispose();
  }

  void _onStoreChanged() {
    if (mounted) setState(() {});
  }

  void _snack(String msg, {int sec = 2}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        duration: Duration(seconds: sec),
      ),
    );
  }

  Future<void> _exportPdf() async {
    setState(() => _exporting = true);
    try {
      final bytes = await buildTestReportPdf(
        session: widget.store.session.copyWith(btDevice: widget.btDevice),
        results: widget.store.results,
        scenarios: widget.scenarios,
        reportTitle: widget.reportTitle,
        reportNote: widget.reportNote,
      );
      final dir = await getApplicationDocumentsDirectory();
      final now = DateTime.now();
      String two(int n) => n.toString().padLeft(2, '0');
      final name =
          'smartmotorbike_testreport_${now.year}${two(now.month)}${two(now.day)}_'
          '${two(now.hour)}${two(now.minute)}.pdf';
      final file = File('${dir.path}/$name');
      await file.writeAsBytes(bytes);
      if (!mounted) return;
      await Share.shareXFiles(
        [XFile(file.path, mimeType: 'application/pdf')],
        subject: 'SmartMotorbike Test Report',
        text:
            'Báo cáo kiểm thử — ${widget.store.countByStatus(TestResultStatus.pass)} PASS / '
            '${widget.store.countByStatus(TestResultStatus.fail)} FAIL.',
      );
      if (!mounted) return;
      _snack('Đã tạo PDF: ${file.path}');
    } catch (e) {
      if (!mounted) return;
      _snack('Lỗi xuất PDF: $e', sec: 3);
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _previewPdf() async {
    setState(() => _exporting = true);
    try {
      await Printing.layoutPdf(
        onLayout: (_) => buildTestReportPdf(
          session: widget.store.session.copyWith(btDevice: widget.btDevice),
          results: widget.store.results,
          scenarios: widget.scenarios,
          reportTitle: widget.reportTitle,
          reportNote: widget.reportNote,
        ),
        name: widget.reportTitle,
      );
    } catch (e) {
      if (!mounted) return;
      _snack('Lỗi xem PDF: $e', sec: 3);
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _clearAll() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: const Color(0xFF161B22),
        title: const Text(
          'Xóa toàn bộ kết quả?',
          style: TextStyle(color: Colors.white),
        ),
        content: Text(
          'Sẽ xóa ${widget.store.results.length} kết quả test và thông tin buổi test.\n'
          'Không thể hoàn tác.',
          style: const TextStyle(color: Colors.grey),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('HỦY'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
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
    if (ok == true) {
      await widget.store.clearAll();
      _snack('Đã xóa toàn bộ');
    }
  }

  void _editSession() {
    final testerCtrl = TextEditingController(
      text: widget.store.session.testerName,
    );
    final weatherCtrl = TextEditingController(
      text: widget.store.session.weatherCondition,
    );
    showDialog(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: const Color(0xFF161B22),
        title: const Text(
          'Thông tin session',
          style: TextStyle(color: Colors.white),
        ),
        content: SizedBox(
          width: 320,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: testerCtrl,
                decoration: const InputDecoration(
                  labelText: 'Tên người test',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: weatherCtrl,
                decoration: const InputDecoration(
                  labelText: 'Thời tiết / điều kiện đường',
                  border: OutlineInputBorder(),
                ),
                maxLines: 2,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx),
            child: const Text('HỦY'),
          ),
          TextButton(
            onPressed: () async {
              // Capture navigator TRƯỚC await để tránh BuildContext gap warning
              final nav = Navigator.of(dialogCtx);
              await widget.store.updateSession(
                widget.store.session.copyWith(
                  testerName: testerCtrl.text.trim(),
                  weatherCondition: weatherCtrl.text.trim(),
                ),
              );
              nav.pop();
            },
            child: const Text(
              'LƯU',
              style: TextStyle(
                color: Colors.cyanAccent,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    final pass = store.countByStatus(TestResultStatus.pass);
    final fail = store.countByStatus(TestResultStatus.fail);
    final partial = store.countByStatus(TestResultStatus.partial);
    final total = widget.scenarios.length;
    final notRun =
        total -
        pass -
        fail -
        partial -
        store.countByStatus(TestResultStatus.skip);

    final benchTests = widget.scenarios
        .where((s) => s.category == TestCategory.bench)
        .toList();
    final onBikeTests = widget.scenarios
        .where((s) => s.category == TestCategory.onBike)
        .toList();

    return Stack(
      children: [
        Positioned.fill(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  widget.screenTitle,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 17,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 10),
                // ─ Session info card ─
                _SessionCard(session: store.session, onEdit: _editSession),
                const SizedBox(height: 10),

                _GuideCard(title: widget.guideTitle, body: widget.guideText),
                const SizedBox(height: 10),

                _LiveTelemetryCard(telemetry: widget.currentTelemetry),
                const SizedBox(height: 10),
                _ExportPanel(
                  exporting: _exporting,
                  onExport: _exportPdf,
                  onPreview: _previewPdf,
                ),
                const SizedBox(height: 10),

                // ─ Summary stats ─
                _SummaryRow(
                  pass: pass,
                  fail: fail,
                  partial: partial,
                  notRun: notRun,
                  total: total,
                ),
                const SizedBox(height: 12),

                // ─ Bench tests ─
                _SectionHeader(
                  label: 'TRÊN BÀN / XE ĐỨNG YÊN (${benchTests.length})',
                  icon: Icons.science_outlined,
                ),
                ...benchTests.map(
                  (sc) => _TestTile(
                    scenario: sc,
                    result: store.resultOf(sc.id),
                    onTap: () => _openDetail(sc),
                  ),
                ),
                const SizedBox(height: 14),

                // ─ On-bike tests ─
                _SectionHeader(
                  label: 'TRÊN XE / SÂN KÍN (${onBikeTests.length})',
                  icon: Icons.motorcycle,
                ),
                ...onBikeTests.map(
                  (sc) => _TestTile(
                    scenario: sc,
                    result: store.resultOf(sc.id),
                    onTap: () => _openDetail(sc),
                  ),
                ),
                const SizedBox(height: 20),

                // ─ Actions ─
                Row(
                  children: [
                    Expanded(
                      child: ElevatedButton.icon(
                        onPressed: _exporting ? null : _exportPdf,
                        icon: _exporting
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(
                                Icons.picture_as_pdf,
                                color: Colors.white,
                              ),
                        label: const Text(
                          'XUẤT PDF',
                          style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.green[700],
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
                        onPressed: _exporting ? null : _previewPdf,
                        icon: const Icon(
                          Icons.preview,
                          color: Colors.cyanAccent,
                        ),
                        label: const Text(
                          'XEM TRƯỚC',
                          style: TextStyle(
                            color: Colors.cyanAccent,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        style: OutlinedButton.styleFrom(
                          side: BorderSide(
                            color: Colors.cyanAccent.withValues(alpha: 0.6),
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
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  onPressed: _clearAll,
                  icon: const Icon(
                    Icons.delete_outline,
                    color: Colors.redAccent,
                  ),
                  label: const Text(
                    'XÓA TẤT CẢ KẾT QUẢ',
                    style: TextStyle(
                      color: Colors.redAccent,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  style: OutlinedButton.styleFrom(
                    side: BorderSide(
                      color: Colors.redAccent.withValues(alpha: 0.6),
                    ),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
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
            title: 'DK testing',
          ),
        ),
      ],
    );
  }

  void _openDetail(TestScenario sc) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => TestDetailScreen(
          scenario: sc,
          store: widget.store,
          history: widget.history,
          isConnected: widget.isConnected,
          onSend: widget.onSend,
          isAutoMode: widget.isAutoMode,
          onToggleMode: widget.onToggleMode,
          currentTelemetry: widget.currentTelemetry,
        ),
      ),
    );
  }
}

// ──────────────────────────────────────────────────────────────
class _ExportPanel extends StatelessWidget {
  final bool exporting;
  final VoidCallback onExport;
  final VoidCallback onPreview;

  const _ExportPanel({
    required this.exporting,
    required this.onExport,
    required this.onPreview,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: ElevatedButton.icon(
            onPressed: exporting ? null : onExport,
            icon: exporting
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.picture_as_pdf, color: Colors.white),
            label: const Text(
              'XUẤT PDF',
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.bold,
              ),
            ),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.green,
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
            onPressed: exporting ? null : onPreview,
            icon: const Icon(Icons.preview, color: Colors.cyanAccent),
            label: const Text(
              'XEM TRƯỚC',
              style: TextStyle(
                color: Colors.cyanAccent,
                fontWeight: FontWeight.bold,
              ),
            ),
            style: OutlinedButton.styleFrom(
              side: BorderSide(color: Colors.cyanAccent.withValues(alpha: 0.6)),
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _SessionCard extends StatelessWidget {
  final TestSession session;
  final VoidCallback onEdit;
  const _SessionCard({required this.session, required this.onEdit});

  @override
  Widget build(BuildContext context) {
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
              const Icon(
                Icons.assignment_ind,
                color: Colors.cyanAccent,
                size: 18,
              ),
              const SizedBox(width: 6),
              const Text(
                'THÔNG TIN BUỔI TEST',
                style: TextStyle(
                  color: Colors.grey,
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 1,
                ),
              ),
              const Spacer(),
              IconButton(
                onPressed: onEdit,
                icon: const Icon(
                  Icons.edit,
                  size: 16,
                  color: Colors.cyanAccent,
                ),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints.tightFor(
                  width: 24,
                  height: 24,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Người test: ${session.testerName.isEmpty ? "(chưa nhập)" : session.testerName}',
            style: const TextStyle(color: Colors.white, fontSize: 12),
          ),
          const SizedBox(height: 2),
          Text(
            'Điều kiện: ${session.weatherCondition.isEmpty ? "—" : session.weatherCondition}',
            style: const TextStyle(color: Colors.grey, fontSize: 11),
          ),
        ],
      ),
    );
  }
}

class _GuideCard extends StatelessWidget {
  final String title;
  final String body;
  const _GuideCard({required this.title, required this.body});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.cyanAccent.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.cyanAccent.withValues(alpha: 0.28)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.fact_check_outlined,
            color: Colors.cyanAccent,
            size: 20,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 13,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  body,
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 11,
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _LiveTelemetryCard extends StatelessWidget {
  final Telemetry telemetry;
  const _LiveTelemetryCard({required this.telemetry});

  @override
  Widget build(BuildContext context) {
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
          const Row(
            children: [
              Icon(Icons.sensors, color: Colors.cyanAccent, size: 18),
              SizedBox(width: 6),
              Text(
                'TELEMETRY HIỆN TẠI',
                style: TextStyle(
                  color: Colors.grey,
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 1,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _mini('State', telemetry.sysMode),
              _mini(
                'Tốc độ',
                '${(telemetry.stow7Valid ? telemetry.speedFilt : telemetry.speed).toStringAsFixed(1)} km/h',
              ),
              _mini('Roll', '${telemetry.roll.toStringAsFixed(1)}°'),
              _mini('Pitch', '${telemetry.pitch.toStringAsFixed(1)}°'),
              _mini(
                'L/R',
                '${telemetry.posL.toStringAsFixed(0)} / ${telemetry.posR.toStringAsFixed(0)} mm',
              ),
              _mini(
                'I L/R',
                '${telemetry.currentL.toStringAsFixed(1)} / ${telemetry.currentR.toStringAsFixed(1)} A',
              ),
              _mini(
                'Bat',
                telemetry.battery > 0
                    ? '${telemetry.battery.toStringAsFixed(1)} V'
                    : '—',
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _mini(String label, String value) {
    return Container(
      width: 96,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
      decoration: BoxDecoration(
        color: const Color(0xFF0D1117),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: const Color(0xFF30363D)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: const TextStyle(color: Colors.grey, fontSize: 9),
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 2),
          Text(
            value,
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.bold,
              fontSize: 11,
            ),
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}

class _SummaryRow extends StatelessWidget {
  final int pass, fail, partial, notRun, total;
  const _SummaryRow({
    required this.pass,
    required this.fail,
    required this.partial,
    required this.notRun,
    required this.total,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        _stat('PASS', pass, Colors.greenAccent),
        const SizedBox(width: 6),
        _stat('FAIL', fail, Colors.redAccent),
        const SizedBox(width: 6),
        _stat('PARTIAL', partial, Colors.orangeAccent),
        const SizedBox(width: 6),
        _stat('CHƯA', notRun, Colors.grey),
      ],
    );
  }

  Widget _stat(String label, int n, Color color) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 8),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: color.withValues(alpha: 0.4)),
        ),
        child: Column(
          children: [
            Text(
              '$n',
              style: TextStyle(
                color: color,
                fontWeight: FontWeight.bold,
                fontSize: 18,
              ),
            ),
            Text(
              label,
              style: TextStyle(
                color: color.withValues(alpha: 0.85),
                fontWeight: FontWeight.bold,
                fontSize: 9,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final String label;
  final IconData icon;
  const _SectionHeader({required this.label, required this.icon});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Icon(icon, size: 14, color: Colors.cyanAccent),
          const SizedBox(width: 6),
          Text(
            label,
            style: const TextStyle(
              color: Colors.cyanAccent,
              fontSize: 11,
              fontWeight: FontWeight.bold,
              letterSpacing: 1,
            ),
          ),
        ],
      ),
    );
  }
}

class _TestTile extends StatelessWidget {
  final TestScenario scenario;
  final TestResult? result;
  final VoidCallback onTap;

  const _TestTile({
    required this.scenario,
    required this.result,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final status = result?.status ?? TestResultStatus.notRun;
    Color color;
    IconData icon;
    switch (status) {
      case TestResultStatus.pass:
        color = Colors.greenAccent;
        icon = Icons.check_circle;
        break;
      case TestResultStatus.fail:
        color = Colors.redAccent;
        icon = Icons.cancel;
        break;
      case TestResultStatus.partial:
        color = Colors.orangeAccent;
        icon = Icons.warning_amber;
        break;
      case TestResultStatus.skip:
        color = Colors.grey;
        icon = Icons.skip_next;
        break;
      case TestResultStatus.notRun:
        color = Colors.grey.withValues(alpha: 0.4);
        icon = Icons.radio_button_unchecked;
        break;
    }
    final requiresChart = chartRequirementsFor(scenario).isNotEmpty;
    final hasChart = (result?.chartDataCsv.isNotEmpty ?? false);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: 3),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        decoration: BoxDecoration(
          color: const Color(0xFF0D1117),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: status == TestResultStatus.notRun
                ? const Color(0xFF30363D)
                : color.withValues(alpha: 0.4),
          ),
        ),
        child: Row(
          children: [
            Icon(icon, color: color, size: 18),
            const SizedBox(width: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: Colors.cyanAccent.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                scenario.id,
                style: const TextStyle(
                  color: Colors.cyanAccent,
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    scenario.title,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    scenario.purpose,
                    style: const TextStyle(color: Colors.grey, fontSize: 10),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            if (requiresChart) ...[
              const SizedBox(width: 6),
              Icon(
                Icons.show_chart,
                color: hasChart ? Colors.greenAccent : Colors.grey,
                size: 17,
              ),
            ],
            const SizedBox(width: 4),
            const Icon(Icons.chevron_right, color: Colors.grey, size: 18),
          ],
        ),
      ),
    );
  }
}
