import 'dart:async';
import 'package:flutter/material.dart';
import '../models/telemetry.dart';
import '../models/system_message.dart';
import '../models/diagnostic_report.dart';
import '../models/arm_response.dart';

// Heartbeat cho nút giữ jog xi lanh (CLU/CLD/CRU/CRD).
// Firmware có dead-man 300ms — App lặp lại :1 mỗi 150ms để chịu được
// rớt gói BT khi ESP32 Bluetooth Classic đang gửi telemetry.
const Duration _kJogHeartbeat = Duration(milliseconds: 150);
const Set<String> _kJogCmds = {'CLU', 'CLD', 'CRU', 'CRD'};

// Palette dùng chung
const _kCardBg = Color(0xFF161B22);
const _kCardBorder = Color(0xFF30363D);
const _kPanelInnerBg = Color(0xFF0D1117);

Color _batteryStatusColor(double v) {
  if (v >= 12.0) return Colors.greenAccent;
  if (v >= 11.0) return Colors.yellowAccent;
  if (v >= 10.0) return Colors.orangeAccent;
  return Colors.redAccent;
}

Color _currentStatusColor(double a, bool over) {
  if (over || a.abs() >= 7.0) return Colors.redAccent;
  if (a.abs() >= 4.0) return Colors.orangeAccent;
  return Colors.greenAccent;
}

Color _tofStatusColor(bool ok, int mm) {
  if (!ok) return Colors.orangeAccent;
  if (mm < 30 || mm > 1200) return Colors.redAccent;
  return Colors.lightBlueAccent;
}

// ==========================================================
// TAB DASHBOARD — hiển thị telemetry + điều khiển
// ==========================================================
class DashboardScreen extends StatefulWidget {
  final Telemetry telemetry;
  final bool isAutoMode;
  final bool isConnected;
  final ValueChanged<bool> onToggleMode;
  final void Function(String) onSend;
  final List<SystemMessage> sysMessages;
  final SystemMessage? bannerMsg;
  final VoidCallback onClearMessages;

  /// Báo cáo chẩn đoán gần nhất (nullable). Hiển thị degraded parts trong Safety panel.
  final DiagnosticReport? latestDiag;

  /// Phản hồi ARM gần nhất. Hiển thị reason khi ARM,FAIL.
  final ArmResponse? latestArmResponse;

  const DashboardScreen({
    super.key,
    required this.telemetry,
    required this.isAutoMode,
    required this.isConnected,
    required this.onToggleMode,
    required this.onSend,
    this.sysMessages = const [],
    this.bannerMsg,
    required this.onClearMessages,
    this.latestDiag,
    this.latestArmResponse,
  });

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  final Set<String> _pressed = {};
  final Map<String, Timer> _jogTimers = {};

  final _cylLCtrl = TextEditingController();
  final _cylRCtrl = TextEditingController();

  // Defer các panel nặng (CylinderPanel/SystemHealth/Manual/SysLog) sang frame
  // thứ 2 để frame đầu render thật nhẹ → tránh Skipped frames + treo cold-start.
  bool _heavyPanelsReady = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _heavyPanelsReady = true);
    });
  }

  void _cancelAllJog() {
    for (final t in _jogTimers.values) {
      t.cancel();
    }
    _jogTimers.clear();
    if (_pressed.isNotEmpty) {
      for (final cmd in _pressed) {
        if (_kJogCmds.contains(cmd)) widget.onSend('$cmd:0');
      }
      _pressed.clear();
    }
  }

  @override
  void didUpdateWidget(covariant DashboardScreen old) {
    super.didUpdateWidget(old);
    if (widget.isAutoMode != old.isAutoMode ||
        (old.isConnected && !widget.isConnected)) {
      _cancelAllJog();
    }
  }

  @override
  void dispose() {
    for (final t in _jogTimers.values) {
      t.cancel();
    }
    _jogTimers.clear();
    _cylLCtrl.dispose();
    _cylRCtrl.dispose();
    super.dispose();
  }

  void _press(String cmd) {
    if (widget.isAutoMode) return;
    if (_pressed.contains(cmd)) return;
    setState(() => _pressed.add(cmd));
    widget.onSend('MOD:0');
    widget.onSend('$cmd:1');
    if (_kJogCmds.contains(cmd)) {
      _jogTimers[cmd]?.cancel();
      _jogTimers[cmd] = Timer.periodic(_kJogHeartbeat, (_) {
        if (widget.isAutoMode || !_pressed.contains(cmd)) {
          _jogTimers.remove(cmd)?.cancel();
          return;
        }
        widget.onSend('$cmd:1');
      });
    }
  }

  void _release(String cmd) {
    setState(() => _pressed.remove(cmd));
    _jogTimers.remove(cmd)?.cancel();
    if (_kJogCmds.contains(cmd)) {
      widget.onSend('$cmd:0');
      Future.delayed(
        const Duration(milliseconds: 40),
        () => widget.onSend('$cmd:0'),
      );
    } else {
      widget.onSend('$cmd:0');
    }
  }

  bool get _isDanger =>
      widget.telemetry.sysMode == 'RECOVERY' ||
      widget.telemetry.sysMode == 'NGUY_HIEM' ||
      widget.telemetry.sysMode == 'FAULT' ||
      widget.telemetry.faultLevel == FaultLevel.fault;

  String _translateMode(String m) {
    // Map cho cả 2 firmware: SmartMotorbike_ESP32 (legacy) + ESP32_Ce (mới).
    const map = {
      // Legacy
      'STANDBY': 'ĐỖ XE / NGHỈ',
      'RIDING': 'ĐANG DI CHUYỂN',
      'BALANCING': 'CÂN BẰNG TỐC ĐỘ THẤP',
      'BALANCING_ACTIVE': 'CÂN BẰNG TỐC ĐỘ THẤP',
      'LOCKING': 'ĐANG KHÓA CƠ CẤU',
      'RECOVERY': 'ĐANG PHỤC HỒI CÂN BẰNG',
      'PARKING_ASSIST': 'HỖ TRỢ ĐỖ XE',
      'NGUY_HIEM': '⚠ HỆ THỐNG LỖI!',
      'MANUAL': 'CHẾ ĐỘ THỦ CÔNG',
      'SHUTDOWN': 'ĐANG THU HỆ THỐNG...',
      'SAFE_BOOT': 'TỰ KIỂM TRA AN TOÀN',
      // ESP32_Ce mới
      'HOMING': 'CĂN CHỈNH BAN ĐẦU',
      'BALANCE': 'CÂN BẰNG TỐC ĐỘ THẤP',
      'PARKING': 'HỖ TRỢ ĐỖ XE',
      'FAULT': '⚠ HỆ THỐNG LỖI!',
      'AI_BUMP': 'AI: VƯỢT GỜ GIẢM TỐC',
      'AI_SKID': 'AI: PHANH KHẨN CẤP',
      'AI_LOAD': 'AI: BÙ TẢI LỆCH',
    };
    return map[m] ?? m;
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.telemetry;
    final modeLabel = _translateMode(t.sysMode);
    final showSafetyFirst =
        !t.armed ||
        t.faultLevel == FaultLevel.fault ||
        t.faultLevel == FaultLevel.limp ||
        (widget.latestArmResponse?.isFail ?? false);

    return Column(
      children: [
        if (_isDanger)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
            child: _DangerBanner(modeLabel),
          ),
        if (widget.bannerMsg != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
            child: _SysBanner(msg: widget.bannerMsg!),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
          child: _PinnedStatusPanel(
            telemetry: t,
            isAutoMode: widget.isAutoMode,
            isConnected: widget.isConnected,
            sysModeLabel: modeLabel,
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (showSafetyFirst) ...[
                  _SafetyPanel(
                    telemetry: t,
                    isConnected: widget.isConnected,
                    onSend: widget.onSend,
                    latestDiag: widget.latestDiag,
                    latestArmResponse: widget.latestArmResponse,
                  ),
                  const SizedBox(height: 10),
                ],

                _ModeSwitch(
                  isAuto: widget.isAutoMode,
                  onToggle: widget.onToggleMode,
                  sysModeLabel: modeLabel,
                ),

                if (!widget.isAutoMode && _heavyPanelsReady) ...[
                  const SizedBox(height: 10),
                  RepaintBoundary(
                    child: _ManualPanel(
                      pressed: _pressed,
                      onPress: _press,
                      onRelease: _release,
                      cylLCtrl: _cylLCtrl,
                      cylRCtrl: _cylRCtrl,
                      onSend: widget.onSend,
                    ),
                  ),
                ],
                const SizedBox(height: 10),

                if (widget.isAutoMode)
                  RepaintBoundary(
                    child: _HeroPanel(
                      telemetry: t,
                      isAutoMode: widget.isAutoMode,
                      isConnected: widget.isConnected,
                      sysModeLabel: modeLabel,
                    ),
                  ),
                if (widget.isAutoMode) const SizedBox(height: 10),

                if (!showSafetyFirst) ...[
                  _SafetyPanel(
                    telemetry: t,
                    isConnected: widget.isConnected,
                    onSend: widget.onSend,
                    latestDiag: widget.latestDiag,
                    latestArmResponse: widget.latestArmResponse,
                  ),
                  const SizedBox(height: 10),
                ],

                if (_heavyPanelsReady) ...[
                  RepaintBoundary(child: _CylinderPanel(telemetry: t)),
                  const SizedBox(height: 10),
                  RepaintBoundary(child: _SystemHealthPanel(telemetry: t)),
                  const SizedBox(height: 10),
                  _SysLogButton(
                    messages: widget.sysMessages,
                    onClear: widget.onClearMessages,
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

// ==========================================================
// WIDGET CHUNG
// ==========================================================

class _PinnedStatusPanel extends StatelessWidget {
  final Telemetry telemetry;
  final bool isAutoMode;
  final bool isConnected;
  final String sysModeLabel;

  const _PinnedStatusPanel({
    required this.telemetry,
    required this.isAutoMode,
    required this.isConnected,
    required this.sysModeLabel,
  });

  @override
  Widget build(BuildContext context) {
    final t = telemetry;
    final displaySpeed = t.stow7Valid ? t.speedFilt : t.speed;
    final modeColor = isAutoMode ? Colors.greenAccent : Colors.orangeAccent;
    final batColor = _batteryStatusColor(t.battery);
    final curColor = _currentStatusColor(t.current, t.hasOverCurrent);

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: _kCardBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: t.shutdownButton
              ? Colors.redAccent.withValues(alpha: 0.75)
              : _kCardBorder,
          width: t.shutdownButton ? 2 : 1,
        ),
        boxShadow: const [
          BoxShadow(color: Colors.black45, blurRadius: 8, offset: Offset(0, 3)),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(
                isConnected
                    ? Icons.bluetooth_connected
                    : Icons.bluetooth_disabled,
                size: 18,
                color: isConnected ? Colors.cyanAccent : Colors.grey,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  sysModeLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              _Pill(
                icon: isAutoMode ? Icons.autorenew : Icons.touch_app,
                label: isAutoMode ? 'AUTO' : 'MANUAL',
                color: modeColor,
              ),
              if (!t.armed) ...[
                const SizedBox(width: 6),
                const _Pill(
                  icon: Icons.lock_outline,
                  label: 'CHƯA ARM',
                  color: Colors.amber,
                ),
              ],
              if (t.shutdownButton) ...[
                const SizedBox(width: 6),
                const _Pill(
                  icon: Icons.power_settings_new,
                  label: 'THU/STOP',
                  color: Colors.redAccent,
                ),
              ],
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: _PinnedMetric(
                  label: 'Tốc độ',
                  value: displaySpeed.toStringAsFixed(1),
                  unit: 'km/h',
                  color: Colors.cyanAccent,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: _PinnedMetric(
                  // Nghiêng THÂN thật (fusion ToF+MPU, miễn nhiễm lái) khi firmware có estimator;
                  // firmware cũ → roll MPU thô.
                  label: t.estimatorValid ? 'Nghiêng thân' : 'Roll',
                  value: (t.estimatorValid ? t.bodyRollDeg : t.roll)
                      .toStringAsFixed(1),
                  unit: '°',
                  color: (t.estimatorValid ? t.bodyRollDeg : t.roll).abs() > 5
                      ? Colors.orangeAccent
                      : Colors.lightBlueAccent,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: _PinnedMetric(
                  label: 'Pin',
                  value: t.battery.toStringAsFixed(1),
                  unit: 'V',
                  color: batColor,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: _PinnedMetric(
                  label: 'Dòng max',
                  value: t.current.toStringAsFixed(2),
                  unit: 'A',
                  color: curColor,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: _PinnedCylinderMetric(
                  side: 'Trái',
                  pos: t.posL,
                  target: t.targetL,
                  current: t.currentL,
                  locked: t.lockL,
                  motor: t.motorL,
                  color: Colors.orangeAccent,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: _PinnedCylinderMetric(
                  side: 'Phải',
                  pos: t.posR,
                  target: t.targetR,
                  current: t.currentR,
                  locked: t.lockR,
                  motor: t.motorR,
                  color: Colors.cyanAccent,
                ),
              ),
            ],
          ),
          if (t.stow7Valid) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: _PinnedMetric(
                    label: 'Lệnh tự động',
                    value: t.autoCmdLabel,
                    unit: '',
                    color: Colors.greenAccent,
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: _PinnedMetric(
                    label: 'Mức hạ chân',
                    value: '${t.sfPct}',
                    unit: '%',
                    color: Colors.lightBlueAccent,
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: _PinnedMetric(
                    label: 'Nhấc khi cua',
                    value: t.turnLiftMm.toStringAsFixed(1),
                    unit: 'mm',
                    color: Colors.orangeAccent,
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: _PinnedMetric(
                    label: 'Phanh gấp',
                    value: t.brakeFast ? 'CÓ' : 'KHÔNG',
                    unit: '',
                    color: t.brakeFast ? Colors.redAccent : Colors.greenAccent,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _PinnedMetric extends StatelessWidget {
  final String label;
  final String value;
  final String unit;
  final Color color;

  const _PinnedMetric({
    required this.label,
    required this.value,
    required this.unit,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(minHeight: 42),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: _kPanelInnerBg,
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: _kCardBorder),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Colors.grey,
              fontSize: 9,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 2),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              unit.isEmpty ? value : '$value $unit',
              maxLines: 1,
              style: TextStyle(
                color: color,
                fontSize: 14,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PinnedCylinderMetric extends StatelessWidget {
  final String side;
  final double pos;
  final double target;
  final double current;
  final bool locked;
  final bool motor;
  final Color color;

  const _PinnedCylinderMetric({
    required this.side,
    required this.pos,
    required this.target,
    required this.current,
    required this.locked,
    required this.motor,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final lockColor = locked ? Colors.greenAccent : Colors.orangeAccent;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
      decoration: BoxDecoration(
        color: _kPanelInnerBg,
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: _kCardBorder),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'XL $side',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.grey,
                    fontSize: 9,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              Icon(
                motor ? Icons.play_arrow : Icons.stop,
                color: motor ? color : Colors.grey,
                size: 13,
              ),
              const SizedBox(width: 4),
              Icon(
                locked ? Icons.lock : Icons.lock_open,
                color: lockColor,
                size: 13,
              ),
            ],
          ),
          const SizedBox(height: 3),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              '${pos.toStringAsFixed(1)} / ${target.toStringAsFixed(1)} mm',
              style: TextStyle(
                color: color,
                fontSize: 13,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
          const SizedBox(height: 2),
          Text(
            '${current.toStringAsFixed(2)} A  ${locked ? "LOCK" : "OPEN"}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: lockColor,
              fontSize: 10,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }
}

class _SectionCard extends StatelessWidget {
  final String title;
  final Widget child;
  const _SectionCard({required this.title, required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: _kCardBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: _kCardBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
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
          const SizedBox(height: 10),
          child,
        ],
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  const _Pill({required this.icon, required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: color),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              color: color,
              fontSize: 11,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }
}

// ==========================================================
// #1 — HERO PANEL (rich)
// Header  : BT • sysMode • AUTO/MANUAL
// Hero    : TỐC ĐỘ • ẮC-QUY • DÒNG MAX
// Tư thế  : Roll / Pitch / Yaw / Rate
// Dòng    : Trái / Phải / Max (số nhỏ, full chi tiết)
// Xi lanh : 2 hàng mini bar TRÁI/PHẢI (pos/target)
// ==========================================================
class _HeroPanel extends StatelessWidget {
  final Telemetry telemetry;
  final bool isAutoMode;
  final bool isConnected;
  final String sysModeLabel;

  const _HeroPanel({
    required this.telemetry,
    required this.isAutoMode,
    required this.isConnected,
    required this.sysModeLabel,
  });

  @override
  Widget build(BuildContext context) {
    final t = telemetry;
    final displaySpeed = t.stow7Valid ? t.speedFilt : t.speed;
    final batColor = _batteryStatusColor(t.battery);
    final curColor = _currentStatusColor(t.current, t.hasOverCurrent);

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _kCardBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: _kCardBorder),
        boxShadow: const [
          BoxShadow(
            color: Colors.black38,
            blurRadius: 10,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        children: [
          // Header: BT • sysMode • AUTO/MANUAL
          Row(
            children: [
              Icon(
                isConnected
                    ? Icons.bluetooth_connected
                    : Icons.bluetooth_disabled,
                size: 18,
                color: isConnected ? Colors.cyanAccent : Colors.grey,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  sysModeLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              // FaultLevel badge: chỉ hiển thị khi != OK (firmware ESP32_Ce).
              if (t.faultLevel != FaultLevel.ok) ...[
                _Pill(
                  icon: t.faultLevel.icon,
                  label: t.faultLevel.label,
                  color: t.faultLevel.color,
                ),
                const SizedBox(width: 6),
              ],
              // Nút SHUTDOWN (công tắc gạt) — badge đỏ NỔI BẬT khi đang BẬT (thu chân + ngừng auto).
              if (t.shutdownButton) ...[
                _Pill(
                  icon: Icons.power_settings_new,
                  label: 'THU/STOP',
                  color: Colors.redAccent,
                ),
                const SizedBox(width: 6),
              ],
              _Pill(
                icon: isAutoMode ? Icons.autorenew : Icons.touch_app,
                label: isAutoMode ? 'AUTO' : 'MANUAL',
                color: isAutoMode ? Colors.greenAccent : Colors.orangeAccent,
              ),
            ],
          ),
          const SizedBox(height: 12),

          // Hàng HERO: TỐC ĐỘ • ẮC-QUY • DÒNG MAX
          Row(
            children: [
              Expanded(
                child: _BigStat(
                  icon: Icons.speed,
                  label: 'TỐC ĐỘ',
                  value: displaySpeed.toStringAsFixed(1),
                  unit: 'km/h',
                  color: Colors.cyanAccent,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _BigStat(
                  icon: Icons.battery_charging_full,
                  label: 'ẮC-QUY',
                  value: t.battery.toStringAsFixed(1),
                  unit: 'V',
                  color: batColor,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _BigStat(
                  icon: Icons.bolt,
                  label: 'DÒNG MAX',
                  value: t.current.toStringAsFixed(2),
                  unit: 'A',
                  color: curColor,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),

          // Tư thế: nghiêng THÂN (fusion) / góc LÁI / pitch / rate. (Yaw firmware gửi 0 → bỏ.)
          _PostureStrip(
            bodyRoll: t.estimatorValid ? t.bodyRollDeg : t.roll,
            steerDeg: t.steerDeg,
            pitch: t.pitch,
            rollRate: t.rollRate,
            hasEstimator: t.estimatorValid,
          ),
          const SizedBox(height: 10),

          // 3 cell nhỏ: dòng trái • dòng phải • quá dòng (gộp gọn).
          // currentL/currentR đã hiển thị ở CylinderPanel chi tiết hơn, ở đây
          // cho cái nhìn nhanh đối xứng L vs R + cảnh báo overcurrent.
          Row(
            children: [
              Expanded(
                child: _MiniCell(
                  label: 'Dòng trái',
                  value: '${t.currentL.toStringAsFixed(2)} A',
                  color: _currentStatusColor(t.currentL, t.overCurrentL),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: _MiniCell(
                  label: 'Dòng phải',
                  value: '${t.currentR.toStringAsFixed(2)} A',
                  color: _currentStatusColor(t.currentR, t.overCurrentR),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: _MiniCell(
                  label: t.hasOverCurrent ? 'Quá dòng!' : 'Quá dòng',
                  value: t.hasOverCurrent ? 'CÓ' : 'KHÔNG',
                  color: t.hasOverCurrent
                      ? Colors.redAccent
                      : Colors.greenAccent,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),

          // Cylinder mini rows: TRÁI / PHẢI — chỉ progress bar + pos/target.
          // Chi tiết motor/sol/lock/fault/raw/ToF ở CylinderPanel bên dưới.
          _CylinderMiniRow(side: 'TRÁI', pos: t.posL, target: t.targetL),
          const SizedBox(height: 6),
          _CylinderMiniRow(side: 'PHẢI', pos: t.posR, target: t.targetR),
        ],
      ),
    );
  }
}

class _MiniCell extends StatelessWidget {
  final String label, value;
  final Color color;
  const _MiniCell({
    required this.label,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: _kPanelInnerBg,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: _kCardBorder),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.grey, fontSize: 9),
          ),
          const SizedBox(height: 2),
          Text(
            value,
            style: TextStyle(
              color: color,
              fontSize: 13,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }
}

class _CylinderMiniRow extends StatelessWidget {
  final String side;
  final double pos, target;
  const _CylinderMiniRow({
    required this.side,
    required this.pos,
    required this.target,
  });

  @override
  Widget build(BuildContext context) {
    final pct = (pos / 100.0).clamp(0.0, 1.0);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: _kPanelInnerBg,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: _kCardBorder),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 44,
            child: Text(
              'XL $side',
              style: const TextStyle(
                color: Colors.grey,
                fontSize: 10,
                fontWeight: FontWeight.bold,
                letterSpacing: 1,
              ),
            ),
          ),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: pct,
                minHeight: 8,
                backgroundColor: _kCardBorder,
                valueColor: const AlwaysStoppedAnimation(Colors.cyanAccent),
              ),
            ),
          ),
          const SizedBox(width: 10),
          SizedBox(
            width: 96,
            child: RichText(
              textAlign: TextAlign.right,
              text: TextSpan(
                style: const TextStyle(fontSize: 11),
                children: [
                  TextSpan(
                    text: pos.toStringAsFixed(1),
                    style: const TextStyle(
                      color: Colors.greenAccent,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const TextSpan(
                    text: ' / ',
                    style: TextStyle(color: Colors.grey),
                  ),
                  TextSpan(
                    text: '${target.toStringAsFixed(1)} mm',
                    style: const TextStyle(
                      color: Colors.cyanAccent,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _BigStat extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final String unit;
  final Color color;
  const _BigStat({
    required this.icon,
    required this.label,
    required this.value,
    required this.unit,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
      decoration: BoxDecoration(
        color: _kPanelInnerBg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: _kCardBorder),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 14, color: color),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.grey,
                    fontSize: 9,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 0.5,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: RichText(
              text: TextSpan(
                text: value,
                style: TextStyle(
                  color: color,
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                ),
                children: [
                  TextSpan(
                    text: ' $unit',
                    style: TextStyle(
                      color: color.withValues(alpha: 0.8),
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PostureStrip extends StatelessWidget {
  final double bodyRoll, steerDeg, pitch, rollRate;
  final bool hasEstimator;
  const _PostureStrip({
    required this.bodyRoll,
    required this.steerDeg,
    required this.pitch,
    required this.rollRate,
    this.hasEstimator = false,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: _kPanelInnerBg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: _kCardBorder),
      ),
      child: Row(
        children: [
          // Nghiêng THÂN thật (cam = góc quan trọng nhất cho cân bằng).
          Expanded(
            child: _AngleCell(
              label: hasEstimator ? 'Thân' : 'Roll',
              value: '${bodyRoll.toStringAsFixed(1)}°',
              color: bodyRoll.abs() > 20
                  ? Colors.redAccent
                  : Colors.orangeAccent,
            ),
          ),
          // Góc LÁI (ghi-đông) — tách từ estimator.
          Expanded(
            child: _AngleCell(
              label: 'Lái',
              value: '${steerDeg.toStringAsFixed(0)}°',
              color: Colors.greenAccent,
            ),
          ),
          Expanded(
            child: _AngleCell(
              label: 'Pitch',
              value: '${pitch.toStringAsFixed(1)}°',
              color: Colors.white,
            ),
          ),
          // Rate là chỉ số dao động → cyan.
          Expanded(
            child: _AngleCell(
              label: 'Rate',
              value: '${rollRate.toStringAsFixed(1)}°/s',
              color: Colors.cyanAccent,
            ),
          ),
        ],
      ),
    );
  }
}

class _AngleCell extends StatelessWidget {
  final String label, value;
  final Color color;
  const _AngleCell({
    required this.label,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(label, style: const TextStyle(color: Colors.grey, fontSize: 9)),
        const SizedBox(height: 2),
        Text(
          value,
          style: TextStyle(
            color: color,
            fontSize: 13,
            fontWeight: FontWeight.bold,
          ),
        ),
      ],
    );
  }
}

// ==========================================================
// #2 — CYLINDER PANEL
// Gộp 2 xi lanh TRÁI/PHẢI: pos/target/current/motor/sol/lock/fault/pot raw
// ==========================================================
class _CylinderPanel extends StatelessWidget {
  final Telemetry telemetry;
  const _CylinderPanel({required this.telemetry});

  @override
  Widget build(BuildContext context) {
    final t = telemetry;
    return _SectionCard(
      title: 'XI LANH',
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: _CylinderSideTile(
              side: 'TRÁI',
              pos: t.posL,
              target: t.targetL,
              current: t.currentL,
              motorOn: t.motorL,
              solOn: t.solL,
              locked: t.lockL,
              over: t.overCurrentL,
              faultCode: t.cylFaultL,
              faultLabel: t.cylinderFaultLabel(t.cylFaultL),
              potRaw: t.potRawL,
              tofMm: t.tofLmm,
              tofOk: t.tofOkL,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: _CylinderSideTile(
              side: 'PHẢI',
              pos: t.posR,
              target: t.targetR,
              current: t.currentR,
              motorOn: t.motorR,
              solOn: t.solR,
              locked: t.lockR,
              over: t.overCurrentR,
              faultCode: t.cylFaultR,
              faultLabel: t.cylinderFaultLabel(t.cylFaultR),
              potRaw: t.potRawR,
              tofMm: t.tofRmm,
              tofOk: t.tofOkR,
            ),
          ),
        ],
      ),
    );
  }
}

class _CylinderSideTile extends StatelessWidget {
  final String side;
  final double pos, target, current;
  final bool motorOn, solOn, locked, over;
  final int faultCode, potRaw, tofMm;
  final bool tofOk;
  final String faultLabel;

  const _CylinderSideTile({
    required this.side,
    required this.pos,
    required this.target,
    required this.current,
    required this.motorOn,
    required this.solOn,
    required this.locked,
    required this.over,
    required this.faultCode,
    required this.faultLabel,
    required this.potRaw,
    required this.tofMm,
    required this.tofOk,
  });

  @override
  Widget build(BuildContext context) {
    final pct = (pos / 100.0).clamp(0.0, 1.0);
    final curColor = _currentStatusColor(current, over);
    final faultColor = faultCode == 0 ? Colors.greenAccent : Colors.redAccent;

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: _kPanelInnerBg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: _kCardBorder),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            side,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 12,
              fontWeight: FontWeight.bold,
              letterSpacing: 1.5,
            ),
          ),
          const SizedBox(height: 8),

          // Hàng pos / target
          Row(
            children: [
              Expanded(
                child: _KV(
                  label: 'Vị trí',
                  value: '${pos.toStringAsFixed(1)} mm',
                  color: Colors.greenAccent,
                ),
              ),
              Expanded(
                child: _KV(
                  label: 'Mục tiêu',
                  value: '${target.toStringAsFixed(1)} mm',
                  color: Colors.cyanAccent,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),

          // Progress bar pos / 100mm
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: pct,
              minHeight: 6,
              backgroundColor: _kCardBorder,
              valueColor: AlwaysStoppedAnimation(Colors.greenAccent),
            ),
          ),
          const SizedBox(height: 8),

          // Dòng + over current
          _KV(
            label: over ? 'Dòng (QUÁ DÒNG)' : 'Dòng',
            value: '${current.toStringAsFixed(2)} A',
            color: curColor,
          ),
          const SizedBox(height: 8),

          _KV(
            label: 'Laser VL53L0X',
            value: tofOk ? '$tofMm mm' : 'MISS',
            color: _tofStatusColor(tofOk, tofMm),
          ),
          const SizedBox(height: 8),

          // Pills grid 2×2 cố định để 2 tile TRÁI/PHẢI luôn cân nhau,
          // không như Wrap dễ xuống dòng so le.
          Row(
            children: [
              Expanded(
                child: _SidePill(
                  icon: motorOn ? Icons.flash_on : Icons.flash_off,
                  label: motorOn ? 'MOTOR' : 'OFF',
                  color: motorOn ? Colors.cyanAccent : Colors.grey,
                ),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: _SidePill(
                  icon: solOn ? Icons.opacity : Icons.opacity_outlined,
                  label: solOn ? 'SOL' : 'OFF',
                  color: solOn ? Colors.cyanAccent : Colors.grey,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              Expanded(
                child: _SidePill(
                  icon: locked ? Icons.lock : Icons.lock_open,
                  label: locked ? 'KHÓA' : 'HỞ',
                  color: locked ? Colors.greenAccent : Colors.orangeAccent,
                ),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: _SidePill(
                  icon: faultCode == 0
                      ? Icons.check_circle_outline
                      : Icons.error_outline,
                  label: faultLabel,
                  color: faultColor,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),

          Text(
            'Pot raw: $potRaw',
            style: TextStyle(
              color: Colors.grey.withValues(alpha: 0.7),
              fontSize: 9,
              fontFamily: 'monospace',
            ),
          ),
        ],
      ),
    );
  }
}

class _SidePill extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  const _SidePill({
    required this.icon,
    required this.label,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 26,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: color,
                fontSize: 10,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _KV extends StatelessWidget {
  final String label, value;
  final Color color;
  const _KV({required this.label, required this.value, required this.color});

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(color: Colors.grey, fontSize: 9)),
        const SizedBox(height: 1),
        Text(
          value,
          style: TextStyle(
            color: color,
            fontSize: 12,
            fontWeight: FontWeight.bold,
          ),
        ),
      ],
    );
  }
}

// ==========================================================
// #3 — SYSTEM HEALTH PANEL
// armed / autoOk / mpu / safeBoot / shutdownButton / diagBlock / kickstand
// ==========================================================
class _SystemHealthPanel extends StatelessWidget {
  final Telemetry telemetry;
  const _SystemHealthPanel({required this.telemetry});

  @override
  Widget build(BuildContext context) {
    final t = telemetry;

    // Chip list — order theo logic: cảm biến trước, state máy sau, nút bấm cuối.
    final chips = <_HealthChip>[
      _HealthChip(
        label: 'MPU6050',
        ok: t.mpuHealthy,
        okLabel: 'OK',
        badLabel: 'LỖI',
        helpBody: t.mpuHealthy
            ? 'MPU6050 đang đọc được góc roll/pitch/yaw. ARM và AUTO có thể dùng dữ liệu nghiêng để chẩn đoán/cân bằng.'
            : 'MPU6050 đang lỗi hoặc mất I2C. ARM thường sẽ bị từ chối vì firmware không tin được góc nghiêng. Kiểm tra nguồn 3V3, GND, SDA GPIO21, SCL GPIO22 và địa chỉ 0x68.',
      ),
      _HealthChip(
        label: 'TCA/TOF BUS',
        ok: t.tcaOk,
        okLabel: 'OK',
        badLabel: 'MISS',
        badIsOrange: true,
        helpBody: t.tcaOk
            ? 'Telemetry đang có tín hiệu ToF/mux hợp lệ. Dùng DIA để xác nhận riêng TCA9548A nếu cần chẩn đoán phần cứng.'
            : 'Telemetry đang báo mất hoặc stale phần ToF/mux. Kiểm tra TCA9548A, dây I2C, nguồn module mux và hai VL53L0X.',
      ),
      _HealthChip(
        label: 'VL53 L/R',
        ok: t.tofOkL && t.tofOkR,
        okLabel: 'OK',
        badLabel: t.tofFault.isEmpty ? 'MISS' : t.tofFault,
        badIsOrange: true,
        helpBody: (t.tofOkL && t.tofOkR)
            ? 'Hai ToF trái/phải đang có mẫu đo hợp lệ. Số đo gầm xe sẽ ổn định; nếu stale firmware vẫn giữ giá trị tốt gần nhất.'
            : 'ToF đang miss/stale (${t.tofFault.isEmpty ? 'UNKNOWN' : t.tofFault}). App vẫn hiện số gần nhất nếu có, nhưng nên kiểm tra TCA, cáp cảm biến và hướng đầu VL53L0X.',
      ),
      _HealthChip(
        label: 'ARMED',
        ok: t.armed,
        okLabel: 'SẴN SÀNG',
        badLabel: 'CHƯA ARM',
        helpBody: t.armed
            ? 'SẴN SÀNG nghĩa là firmware đã nhận ARM thành công. Manual/AUTO được phép cấp lệnh động cơ, vẫn còn các lớp cắt an toàn như quá dòng và nút thu.'
            : 'CHƯA ARM nghĩa là hệ thống đang khóa lệnh chạy. Hãy bấm DIA để xem lỗi, sau đó bấm ARM. FORCE ARM chỉ dùng khi test bench và đã chắc cơ khí an toàn.',
      ),
      _HealthChip(
        label: 'AUTO MODE',
        ok: t.autoOk,
        okLabel: 'BẬT',
        badLabel: 'TẮT',
        helpBody: t.autoOk
            ? 'Firmware SmartMotorbike đang ở AUTO và chọn DEPLOY/STOW/FOLLOW bằng bậc thang VST/VLS/VLE/VLO cùng công tắc thu.'
            : 'Firmware đang ở MANUAL hoặc chưa bật AUTO. Đây không phải lỗi; dùng công tắc chế độ để gửi MOD:1 nếu muốn chạy tự động.',
      ),
      _HealthChip(
        label: 'SAFE BOOT',
        ok: !t.safeBoot,
        okLabel: 'ĐÃ QUA',
        badLabel: 'ĐANG TEST',
        badIsOrange: true,
        helpBody: t.safeBoot
            ? 'SAFE_BOOT là trạng thái khóa lúc mới khởi động hoặc khi chưa ARM. Firmware đọc cảm biến và chờ người dùng xác nhận trước khi cho xi lanh chạy.'
            : 'ĐÃ QUA nghĩa là hệ thống đã thoát khóa boot. Lúc này trạng thái ARMED và AUTO/MANUAL sẽ quyết định có được điều khiển hay không.',
      ),
      _HealthChip(
        label: 'NÚT THU',
        ok: !t.shutdownButton,
        okLabel: 'OFF',
        badLabel: 'ON',
        helpBody: t.shutdownButton
            ? 'Nút thu đang ON. Trong AUTO, firmware ưu tiên STOW: rút hai xi lanh về home và dừng auto. Trong MANUAL, nó được xem như tín hiệu dừng/thu an toàn.'
            : 'Nút thu đang OFF. Nếu đã ARM và AUTO đang bật, xe đứng yên đủ lâu thì firmware được phép hạ chân; khi xe chạy hoặc bật nút thu thì sẽ rút lên.',
      ),
      if (t.kickstand)
        const _HealthChip(
          label: 'CHÂN CHỐNG',
          ok: false,
          okLabel: 'UP',
          badLabel: 'XUỐNG',
          helpBody:
              'Tín hiệu chân chống đang báo xuống. Nếu firmware dùng tín hiệu này trong safety, một số chế độ có thể bị chặn để tránh cấp động cơ sai lúc.',
        ),
    ];

    return _SectionCard(
      title: 'TÌNH TRẠNG HỆ THỐNG',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Grid 3 cột cố định: mỗi hàng đúng 3 chip equal-width, padding ô
          // cuối nếu lẻ. Trước dùng Wrap → chip dài/ngắn khác nhau, lộn xộn.
          _ChipGrid(chips: chips, columns: 3, spacing: 6),
          if (t.diagBlock.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.orangeAccent.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: Colors.orangeAccent.withValues(alpha: 0.45),
                ),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.report_problem_outlined,
                    color: Colors.orangeAccent,
                    size: 16,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Diag block: ${t.diagBlock}',
                      style: const TextStyle(
                        color: Colors.orangeAccent,
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _HealthChip extends StatelessWidget {
  final String label, okLabel, badLabel;
  final bool ok;
  // Một số chip "bad" thực ra là warning chứ không phải lỗi (vd SAFE_BOOT vẫn
  // đang test), dùng màu cam thay vì đỏ.
  final bool badIsOrange;
  final String? helpBody;

  const _HealthChip({
    required this.label,
    required this.ok,
    required this.okLabel,
    required this.badLabel,
    this.badIsOrange = false,
    this.helpBody,
  });

  @override
  Widget build(BuildContext context) {
    final color = ok
        ? Colors.greenAccent
        : (badIsOrange ? Colors.orangeAccent : Colors.redAccent);
    final hasHelp = helpBody != null && helpBody!.trim().isNotEmpty;
    final chip = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.grey,
                    fontSize: 9,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 0.5,
                  ),
                ),
              ),
              if (hasHelp) ...[
                const SizedBox(width: 4),
                Container(
                  width: 15,
                  height: 15,
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.18),
                    shape: BoxShape.circle,
                    border: Border.all(color: color.withValues(alpha: 0.55)),
                  ),
                  child: Center(
                    child: Text(
                      'i',
                      style: TextStyle(
                        color: color,
                        fontSize: 10,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 2),
          Row(
            children: [
              Icon(
                ok ? Icons.check_circle : Icons.cancel_outlined,
                color: color,
                size: 13,
              ),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  ok ? okLabel : badLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: color,
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
    if (!hasHelp) return chip;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _showHealthHelp(context, label, helpBody!),
      child: chip,
    );
  }
}

void _showHealthHelp(BuildContext context, String title, String body) {
  showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(20, 18, 20, 6),
      contentPadding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
      actionsPadding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
      title: Row(
        children: [
          const Icon(Icons.info_outline, color: Colors.cyanAccent, size: 20),
          const SizedBox(width: 8),
          Expanded(child: Text(title)),
        ],
      ),
      content: SingleChildScrollView(
        child: Text(body, style: const TextStyle(fontSize: 13, height: 1.35)),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('OK'),
        ),
      ],
    ),
  );
}

// Grid N cột cố định cho list chip — mỗi hàng N chip equal-width, chip cuối
// thêm Spacer nếu danh sách lẻ để không bị stretch giả.
class _ChipGrid extends StatelessWidget {
  final List<Widget> chips;
  final int columns;
  final double spacing;

  const _ChipGrid({
    required this.chips,
    required this.columns,
    required this.spacing,
  });

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[];
    for (var i = 0; i < chips.length; i += columns) {
      final rowCells = <Widget>[];
      for (var j = 0; j < columns; j++) {
        if (j > 0) rowCells.add(SizedBox(width: spacing));
        final idx = i + j;
        rowCells.add(
          Expanded(child: idx < chips.length ? chips[idx] : const SizedBox()),
        );
      }
      if (rows.isNotEmpty) rows.add(SizedBox(height: spacing));
      rows.add(
        // IntrinsicHeight: Row cao = chip cao nhất (chip đều nhau) mà KHÔNG bị
        // ép chiều cao vô hạn (stretch trong scroll-view trước đây gây lỗi layout).
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: rowCells,
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: rows,
    );
  }
}

// ==========================================================
// BANNERS
// ==========================================================
class _DangerBanner extends StatelessWidget {
  final String text;
  const _DangerBanner(this.text);

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 14),
      decoration: BoxDecoration(
        color: Colors.redAccent,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(
            Icons.warning_amber_rounded,
            color: Colors.white,
            size: 20,
          ),
          const SizedBox(width: 8),
          Text(
            text,
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.bold,
              fontSize: 15,
            ),
          ),
        ],
      ),
    );
  }
}

class _SysBanner extends StatelessWidget {
  final SystemMessage msg;
  const _SysBanner({required this.msg});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
      decoration: BoxDecoration(
        color: msg.color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: msg.color.withValues(alpha: 0.7), width: 1.5),
      ),
      child: Row(
        children: [
          Icon(msg.icon, color: msg.color, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  msg.prefix,
                  style: TextStyle(
                    color: msg.color.withValues(alpha: 0.8),
                    fontSize: 9,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 1,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  msg.displayContent,
                  style: TextStyle(
                    color: msg.color,
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
          ),
          Text(
            msg.formattedTime,
            style: TextStyle(
              color: msg.color.withValues(alpha: 0.6),
              fontSize: 10,
            ),
          ),
        ],
      ),
    );
  }
}

// ==========================================================
// MODE SWITCH
// ==========================================================
class _ModeSwitch extends StatelessWidget {
  final bool isAuto;
  final ValueChanged<bool> onToggle;
  final String sysModeLabel;
  const _ModeSwitch({
    required this.isAuto,
    required this.onToggle,
    required this.sysModeLabel,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: _kCardBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: _kCardBorder),
      ),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text(
                'CHẾ ĐỘ ĐIỀU KHIỂN',
                style: TextStyle(
                  color: Colors.grey,
                  fontWeight: FontWeight.bold,
                  fontSize: 13,
                ),
              ),
              Row(
                children: [
                  Text(
                    'MANUAL',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 13,
                      color: !isAuto ? Colors.orangeAccent : Colors.grey,
                    ),
                  ),
                  Switch(
                    value: isAuto,
                    onChanged: onToggle,
                    activeThumbColor: Colors.greenAccent,
                    inactiveThumbColor: Colors.orangeAccent,
                  ),
                  Text(
                    'AUTO',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 13,
                      color: isAuto ? Colors.greenAccent : Colors.grey,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ==========================================================
// BẢNG ĐIỀU KHIỂN THỦ CÔNG (giữ nguyên logic + UI cũ)
// ==========================================================
class _ManualPanel extends StatelessWidget {
  final Set<String> pressed;
  final void Function(String) onPress;
  final void Function(String) onRelease;
  final TextEditingController cylLCtrl, cylRCtrl;
  final void Function(String) onSend;

  const _ManualPanel({
    required this.pressed,
    required this.onPress,
    required this.onRelease,
    required this.cylLCtrl,
    required this.cylRCtrl,
    required this.onSend,
  });

  String? _targetText(TextEditingController ctrl) {
    final raw = ctrl.text.trim();
    if (raw.isEmpty) return null;
    final parsed = double.tryParse(raw.replaceAll(',', '.'));
    if (parsed == null) return '';
    final clamped = parsed.clamp(0.0, 100.0).toDouble();
    final text = clamped.toStringAsFixed(
      clamped.truncateToDouble() == clamped ? 0 : 1,
    );
    if (text != raw) ctrl.text = text;
    return text;
  }

  @override
  Widget build(BuildContext context) {
    final cylinderGroup = _ManualGroup(
      title: 'XI LANH',
      labels: const ['TRÁI', 'PHẢI', 'CẢ 2'],
      children: [
        _HoldColumn(
          topCmd: 'CLU',
          topIcon: Icons.keyboard_double_arrow_up,
          topLabel: 'RÚT',
          botCmd: 'CLD',
          botIcon: Icons.keyboard_double_arrow_down,
          botLabel: 'HẠ',
          color: Colors.orangeAccent,
          pressed: pressed,
          onPress: onPress,
          onRelease: onRelease,
        ),
        _HoldColumn(
          topCmd: 'CRU',
          topIcon: Icons.keyboard_double_arrow_up,
          topLabel: 'RÚT',
          botCmd: 'CRD',
          botIcon: Icons.keyboard_double_arrow_down,
          botLabel: 'HẠ',
          color: Colors.cyanAccent,
          pressed: pressed,
          onPress: onPress,
          onRelease: onRelease,
        ),
        _HoldMultiColumn(
          topCmds: const ['CLU', 'CRU'],
          topIcon: Icons.keyboard_double_arrow_up,
          topLabel: 'RÚT',
          botCmds: const ['CLD', 'CRD'],
          botIcon: Icons.keyboard_double_arrow_down,
          botLabel: 'HẠ',
          color: Colors.lightGreenAccent,
          pressed: pressed,
          onPress: onPress,
          onRelease: onRelease,
        ),
      ],
    );
    final lockGroup = _ManualGroup(
      title: 'KHÓA',
      labels: const ['TRÁI', 'PHẢI'],
      children: [
        _HoldColumn(
          topCmd: 'MLO',
          topIcon: Icons.lock_open,
          topLabel: 'MỞ',
          botCmd: 'MLC',
          botIcon: Icons.lock,
          botLabel: 'KHÓA',
          color: Colors.greenAccent,
          pressed: pressed,
          onPress: onPress,
          onRelease: onRelease,
        ),
        _HoldColumn(
          topCmd: 'MRO',
          topIcon: Icons.lock_open,
          topLabel: 'MỞ',
          botCmd: 'MRC',
          botIcon: Icons.lock,
          botLabel: 'KHÓA',
          color: Colors.greenAccent,
          pressed: pressed,
          onPress: onPress,
          onRelease: onRelease,
        ),
      ],
    );

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: _kCardBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: _kCardBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'BẢNG ĐIỀU KHIỂN THỦ CÔNG',
            style: TextStyle(
              color: Colors.grey,
              fontSize: 10,
              fontWeight: FontWeight.bold,
              letterSpacing: 1,
            ),
          ),
          const SizedBox(height: 8),
          LayoutBuilder(
            builder: (context, constraints) {
              // Để 2 nhóm cạnh nhau cho gọn: Xi-lanh (3 cột) rộng hơn Khóa
              // (2 cột) theo tỉ lệ 3:2. Chỉ xếp dọc khi màn quá hẹp (< 260px).
              if (constraints.maxWidth < 260) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    cylinderGroup,
                    const SizedBox(height: 8),
                    lockGroup,
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(flex: 3, child: cylinderGroup),
                  const SizedBox(width: 8),
                  Expanded(flex: 2, child: lockGroup),
                ],
              );
            },
          ),
          const SizedBox(height: 8),
          const _InputLabel('VỊ TRÍ MỤC TIÊU (0 – 100 mm)'),
          const SizedBox(height: 6),
          Row(
            children: [
              _NumInput('Trái (mm)', cylLCtrl),
              const SizedBox(width: 8),
              _NumInput('Phải (mm)', cylRCtrl),
              const SizedBox(width: 8),
              _GoButton(
                color: Colors.orangeAccent,
                onTap: () {
                  FocusScope.of(context).unfocus();
                  final left = _targetText(cylLCtrl);
                  final right = _targetText(cylRCtrl);
                  if (left == '' || right == '') {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text(
                          'Vị trí phải là số trong khoảng 0-100 mm',
                        ),
                        duration: Duration(seconds: 1),
                      ),
                    );
                    return;
                  }
                  if (left != null) onSend('CPL:$left');
                  if (right != null) onSend('CPR:$right');
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Đã gửi vị trí xi lanh'),
                      duration: Duration(seconds: 1),
                    ),
                  );
                },
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _ManualGroup extends StatelessWidget {
  final String title;
  final List<String> labels;
  final List<Widget> children;

  const _ManualGroup({
    required this.title,
    required this.labels,
    required this.children,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(6, 6, 6, 7),
      decoration: BoxDecoration(
        color: _kPanelInnerBg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: _kCardBorder),
      ),
      child: Column(
        children: [
          Text(
            title,
            style: const TextStyle(
              color: Colors.grey,
              fontSize: 10,
              fontWeight: FontWeight.bold,
              letterSpacing: 0.5,
            ),
          ),
          const SizedBox(height: 4),
          Row(
            children: labels
                .map(
                  (l) => Expanded(
                    child: Text(
                      l,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.grey,
                        fontSize: 9,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                )
                .toList(),
          ),
          const SizedBox(height: 4),
          Row(
            children: children
                .map((child) => Expanded(child: Center(child: child)))
                .toList(),
          ),
        ],
      ),
    );
  }
}

class _HoldColumn extends StatelessWidget {
  final String topCmd, botCmd, topLabel, botLabel;
  final IconData topIcon, botIcon;
  final Color color;
  final Set<String> pressed;
  final void Function(String) onPress, onRelease;

  const _HoldColumn({
    required this.topCmd,
    required this.topIcon,
    required this.topLabel,
    required this.botCmd,
    required this.botIcon,
    required this.botLabel,
    required this.color,
    required this.pressed,
    required this.onPress,
    required this.onRelease,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        _HoldBtn(
          cmd: topCmd,
          icon: topIcon,
          label: topLabel,
          color: color,
          pressed: pressed,
          onPress: onPress,
          onRelease: onRelease,
        ),
        const SizedBox(height: 6),
        _HoldBtn(
          cmd: botCmd,
          icon: botIcon,
          label: botLabel,
          color: color,
          pressed: pressed,
          onPress: onPress,
          onRelease: onRelease,
        ),
      ],
    );
  }
}

class _HoldMultiColumn extends StatelessWidget {
  final List<String> topCmds, botCmds;
  final String topLabel, botLabel;
  final IconData topIcon, botIcon;
  final Color color;
  final Set<String> pressed;
  final void Function(String) onPress, onRelease;

  const _HoldMultiColumn({
    required this.topCmds,
    required this.topIcon,
    required this.topLabel,
    required this.botCmds,
    required this.botIcon,
    required this.botLabel,
    required this.color,
    required this.pressed,
    required this.onPress,
    required this.onRelease,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        _HoldMultiBtn(
          cmds: topCmds,
          icon: topIcon,
          label: topLabel,
          color: color,
          pressed: pressed,
          onPress: onPress,
          onRelease: onRelease,
        ),
        const SizedBox(height: 6),
        _HoldMultiBtn(
          cmds: botCmds,
          icon: botIcon,
          label: botLabel,
          color: color,
          pressed: pressed,
          onPress: onPress,
          onRelease: onRelease,
        ),
      ],
    );
  }
}

class _HoldBtn extends StatelessWidget {
  final String cmd, label;
  final IconData icon;
  final Color color;
  final Set<String> pressed;
  final void Function(String) onPress, onRelease;

  const _HoldBtn({
    required this.cmd,
    required this.icon,
    required this.label,
    required this.color,
    required this.pressed,
    required this.onPress,
    required this.onRelease,
  });

  @override
  Widget build(BuildContext context) {
    final isPressed = pressed.contains(cmd);
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (_) => onPress(cmd),
      onPointerUp: (_) => onRelease(cmd),
      onPointerCancel: (_) => onRelease(cmd),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 80),
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: isPressed
                ? [color.withValues(alpha: 0.55), color]
                : [const Color(0xFF21262D), _kCardBg],
          ),
          boxShadow: isPressed
              ? [
                  BoxShadow(
                    color: color.withValues(alpha: 0.55),
                    blurRadius: 9,
                    spreadRadius: 1,
                  ),
                ]
              : [
                  const BoxShadow(
                    color: Colors.black54,
                    blurRadius: 4,
                    offset: Offset(1, 2),
                  ),
                ],
          border: Border.all(
            color: isPressed ? color : _kCardBorder,
            width: isPressed ? 2 : 1,
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              icon,
              color: isPressed ? Colors.white : Colors.grey[400],
              size: isPressed ? 16 : 17,
            ),
            const SizedBox(height: 1),
            Text(
              label,
              style: TextStyle(
                fontSize: 7.5,
                fontWeight: FontWeight.bold,
                color: isPressed ? Colors.white : Colors.grey[500],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HoldMultiBtn extends StatelessWidget {
  final List<String> cmds;
  final String label;
  final IconData icon;
  final Color color;
  final Set<String> pressed;
  final void Function(String) onPress, onRelease;

  const _HoldMultiBtn({
    required this.cmds,
    required this.icon,
    required this.label,
    required this.color,
    required this.pressed,
    required this.onPress,
    required this.onRelease,
  });

  @override
  Widget build(BuildContext context) {
    final isPressed = cmds.isNotEmpty && cmds.every(pressed.contains);
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (_) {
        for (final cmd in cmds) {
          onPress(cmd);
        }
      },
      onPointerUp: (_) {
        for (final cmd in cmds.reversed) {
          onRelease(cmd);
        }
      },
      onPointerCancel: (_) {
        for (final cmd in cmds.reversed) {
          onRelease(cmd);
        }
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 80),
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: isPressed
                ? [color.withValues(alpha: 0.55), color]
                : [const Color(0xFF21262D), _kCardBg],
          ),
          boxShadow: isPressed
              ? [
                  BoxShadow(
                    color: color.withValues(alpha: 0.55),
                    blurRadius: 9,
                    spreadRadius: 1,
                  ),
                ]
              : [
                  const BoxShadow(
                    color: Colors.black54,
                    blurRadius: 4,
                    offset: Offset(1, 2),
                  ),
                ],
          border: Border.all(
            color: isPressed ? color : _kCardBorder,
            width: isPressed ? 2 : 1,
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              icon,
              color: isPressed ? Colors.white : Colors.grey[400],
              size: isPressed ? 16 : 17,
            ),
            const SizedBox(height: 1),
            Text(
              label,
              style: TextStyle(
                fontSize: 7.5,
                fontWeight: FontWeight.bold,
                color: isPressed ? Colors.white : Colors.grey[500],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _InputLabel extends StatelessWidget {
  final String text;
  const _InputLabel(this.text);

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: const TextStyle(
        color: Colors.grey,
        fontSize: 10,
        fontWeight: FontWeight.bold,
        letterSpacing: 0.5,
      ),
    );
  }
}

class _NumInput extends StatelessWidget {
  final String label;
  final TextEditingController ctrl;
  const _NumInput(this.label, this.ctrl);

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: TextField(
        controller: ctrl,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        textAlign: TextAlign.center,
        style: const TextStyle(fontSize: 14),
        decoration: InputDecoration(
          labelText: label,
          labelStyle: const TextStyle(fontSize: 10),
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 6,
            vertical: 8,
          ),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: const BorderSide(color: _kCardBorder),
          ),
        ),
      ),
    );
  }
}

class _GoButton extends StatelessWidget {
  final Color color;
  final VoidCallback onTap;
  const _GoButton({required this.color, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return ElevatedButton(
      style: ElevatedButton.styleFrom(
        backgroundColor: color,
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 14),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
      onPressed: onTap,
      child: const Text(
        'ĐI',
        style: TextStyle(
          color: Colors.black,
          fontWeight: FontWeight.bold,
          fontSize: 13,
        ),
      ),
    );
  }
}

// ==========================================================
// SYS LOG BUTTON — nút compact, tap mở bottom sheet chứa SysLogPanel
// ==========================================================
class _SysLogButton extends StatelessWidget {
  final List<SystemMessage> messages;
  final VoidCallback onClear;
  const _SysLogButton({required this.messages, required this.onClear});

  @override
  Widget build(BuildContext context) {
    final faultCount = messages
        .where((m) => m.type == SystemMessageType.fault)
        .length;
    final warnCount = messages
        .where((m) => m.type == SystemMessageType.warning)
        .length;
    final total = messages.length;

    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: () => _open(context),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: _kCardBg,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: _kCardBorder),
        ),
        child: Row(
          children: [
            const Icon(Icons.list_alt, color: Colors.grey, size: 16),
            const SizedBox(width: 8),
            const Text(
              'NHẬT KÝ HỆ THỐNG',
              style: TextStyle(
                color: Colors.grey,
                fontSize: 11,
                fontWeight: FontWeight.bold,
                letterSpacing: 1,
              ),
            ),
            const SizedBox(width: 8),
            if (faultCount > 0) _countBadge('$faultCount', Colors.redAccent),
            if (warnCount > 0) _countBadge('$warnCount', Colors.orangeAccent),
            const Spacer(),
            Text(
              total == 0 ? 'Trống' : '$total mục',
              style: const TextStyle(color: Colors.grey, fontSize: 11),
            ),
            const SizedBox(width: 6),
            const Icon(Icons.chevron_right, color: Colors.grey, size: 18),
          ],
        ),
      ),
    );
  }

  Widget _countBadge(String text, Color color) {
    return Container(
      margin: const EdgeInsets.only(right: 4),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: color,
          fontSize: 10,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }

  void _open(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: _kPanelInnerBg,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => DraggableScrollableSheet(
        initialChildSize: 0.6,
        minChildSize: 0.35,
        maxChildSize: 0.92,
        expand: false,
        builder: (_, scrollCtrl) => Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Drag handle nhỏ
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 8),
                  decoration: BoxDecoration(
                    color: _kCardBorder,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  controller: scrollCtrl,
                  child: SysLogPanel(
                    messages: messages,
                    onClear: () {
                      onClear();
                      Navigator.of(ctx).pop();
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ==========================================================
// SYS LOG PANEL — nội dung log (dùng trong bottom sheet)
// ==========================================================
class SysLogPanel extends StatefulWidget {
  final List<SystemMessage> messages;
  final VoidCallback onClear;
  const SysLogPanel({super.key, required this.messages, required this.onClear});

  @override
  State<SysLogPanel> createState() => SysLogPanelState();
}

class SysLogPanelState extends State<SysLogPanel> {
  bool _showAck = false;

  @override
  Widget build(BuildContext context) {
    final filtered = _showAck
        ? widget.messages
        : widget.messages
              .where((m) => m.type != SystemMessageType.ack)
              .toList();

    final faultCount = widget.messages
        .where((m) => m.type == SystemMessageType.fault)
        .length;
    final warnCount = widget.messages
        .where((m) => m.type == SystemMessageType.warning)
        .length;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: _kCardBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: _kCardBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.list_alt, color: Colors.grey, size: 14),
              const SizedBox(width: 6),
              const Text(
                'NHẬT KÝ HỆ THỐNG',
                style: TextStyle(
                  color: Colors.grey,
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 1,
                ),
              ),
              const SizedBox(width: 8),
              if (faultCount > 0) _badge('$faultCount', Colors.redAccent),
              if (warnCount > 0) _badge('$warnCount', Colors.orangeAccent),
              const Spacer(),
              GestureDetector(
                onTap: () => setState(() => _showAck = !_showAck),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: _showAck
                        ? Colors.greenAccent.withValues(alpha: 0.12)
                        : _kPanelInnerBg,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: _showAck
                          ? Colors.greenAccent.withValues(alpha: 0.5)
                          : _kCardBorder,
                    ),
                  ),
                  child: Text(
                    _showAck ? 'ẨN ACK' : 'HIỆN ACK',
                    style: TextStyle(
                      color: _showAck ? Colors.greenAccent : Colors.grey,
                      fontSize: 9,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              GestureDetector(
                onTap: widget.messages.isEmpty ? null : widget.onClear,
                child: Icon(
                  Icons.delete_outline,
                  size: 16,
                  color: widget.messages.isEmpty
                      ? Colors.grey.withValues(alpha: 0.3)
                      : Colors.grey,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (filtered.isEmpty)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(vertical: 14),
              child: const Text(
                'Chưa có thông điệp nào từ ESP32',
                style: TextStyle(color: Colors.grey, fontSize: 11),
                textAlign: TextAlign.center,
              ),
            )
          else
            // Bottom sheet đã có DraggableScrollableSheet, list dùng shrinkWrap
            // và physics: NeverScroll để sheet controller xử lý cuộn.
            ListView.separated(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: filtered.length,
              separatorBuilder: (_, _) =>
                  const Divider(color: _kCardBorder, height: 1),
              itemBuilder: (_, i) => _SysLogTile(msg: filtered[i]),
            ),
        ],
      ),
    );
  }

  Widget _badge(String text, Color color) {
    return Container(
      margin: const EdgeInsets.only(right: 4),
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: color,
          fontSize: 9,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }
}

class _SysLogTile extends StatelessWidget {
  final SystemMessage msg;
  const _SysLogTile({required this.msg});

  void _showDetail(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _kCardBg,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: msg.color.withValues(alpha: 0.5)),
        ),
        title: Row(
          children: [
            Icon(msg.icon, color: msg.color, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                msg.prefix,
                style: TextStyle(
                  color: msg.color,
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            Text(
              msg.formattedTime,
              style: TextStyle(
                color: Colors.grey.withValues(alpha: 0.7),
                fontSize: 11,
                fontFamily: 'monospace',
              ),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                msg.displayContent,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: _kPanelInnerBg,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: _kCardBorder),
                ),
                child: Text(
                  msg.explanation,
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 12.5,
                    height: 1.4,
                  ),
                ),
              ),
              if (msg.content != msg.displayContent) ...[
                const SizedBox(height: 10),
                Text(
                  'Mã gốc: ${msg.content}',
                  style: TextStyle(
                    color: Colors.grey.withValues(alpha: 0.6),
                    fontSize: 10,
                    fontFamily: 'monospace',
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('ĐÓNG'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: () => _showDetail(context),
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
        child: Row(
          children: [
            Icon(msg.icon, color: msg.color, size: 14),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: BoxDecoration(
                color: msg.color.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: msg.color.withValues(alpha: 0.4)),
              ),
              child: Text(
                msg.prefix,
                style: TextStyle(
                  color: msg.color,
                  fontSize: 8,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                msg.displayContent,
                style: const TextStyle(color: Colors.white, fontSize: 11),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 6),
            Text(
              msg.formattedTime,
              style: TextStyle(
                color: Colors.grey.withValues(alpha: 0.7),
                fontSize: 9,
                fontFamily: 'monospace',
              ),
            ),
            const SizedBox(width: 4),
            Icon(
              Icons.info_outline,
              size: 13,
              color: Colors.grey.withValues(alpha: 0.5),
            ),
          ],
        ),
      ),
    );
  }
}

// ==========================================================
// SAFETY PANEL — DIA / ARM / DISARM + fault badge
// Hiện đầy đủ khi !armed hoặc faultLevel != ok.
// ==========================================================
class _SafetyPanel extends StatelessWidget {
  final Telemetry telemetry;
  final bool isConnected;
  final void Function(String) onSend;
  final DiagnosticReport? latestDiag;
  final ArmResponse? latestArmResponse;

  const _SafetyPanel({
    required this.telemetry,
    required this.isConnected,
    required this.onSend,
    this.latestDiag,
    this.latestArmResponse,
  });

  /// Tóm tắt các "bộ phận đang suy giảm" — lấy từ DIA report gần nhất.
  String _degradedSummary() {
    final d = latestDiag;
    if (d == null) return '';
    final bad = d.entries.where((e) => !e.isHealthy).toList();
    if (bad.isEmpty) return '';
    // Lấy tối đa 3 phần để không dài dòng.
    final parts = bad
        .take(3)
        .map((e) => '${e.name}(${e.status ?? "?"})')
        .join(', ');
    final more = bad.length > 3 ? ' +${bad.length - 3}' : '';
    return '$parts$more';
  }

  @override
  Widget build(BuildContext context) {
    final t = telemetry;
    final armed = t.armed;
    final level = t.faultLevel;
    final critical = level == FaultLevel.fault || level == FaultLevel.limp;
    final needsAttention = !armed || critical;

    Color borderColor = _kCardBorder;
    if (critical) {
      borderColor = level.color;
    } else if (!armed) {
      borderColor = Colors.amber.withValues(alpha: 0.6);
    }

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: _kCardBg,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: borderColor, width: critical ? 2 : 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                armed ? Icons.shield_outlined : Icons.warning_amber_outlined,
                color: armed ? Colors.greenAccent : Colors.amber,
                size: 20,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  armed
                      ? 'ĐÃ KÍCH HOẠT — ${level.displayLabel}'
                      : 'CHƯA KÍCH HOẠT (SAFE_BOOT)',
                  style: TextStyle(
                    color: armed
                        ? (critical ? level.color : Colors.greenAccent)
                        : Colors.amber,
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                  ),
                ),
              ),
              if (critical) ...[
                Icon(level.icon, color: level.color, size: 18),
                const SizedBox(width: 4),
                Text(
                  level.label,
                  style: TextStyle(
                    color: level.color,
                    fontWeight: FontWeight.bold,
                    fontSize: 12,
                  ),
                ),
              ],
            ],
          ),
          if (needsAttention) ...[
            // ARM,FAIL reasons PERSISTENT panel (P0 fix - không chỉ banner 5s).
            if (latestArmResponse != null && latestArmResponse!.isFail)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.redAccent.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: Colors.redAccent, width: 1.5),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: const [
                          Icon(
                            Icons.error_outline,
                            color: Colors.redAccent,
                            size: 16,
                          ),
                          SizedBox(width: 6),
                          Text(
                            'ARM:1 BỊ TỪ CHỐI',
                            style: TextStyle(
                              color: Colors.redAccent,
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      ...latestArmResponse!.reasons.map(
                        (r) => Padding(
                          padding: const EdgeInsets.only(left: 4, top: 2),
                          child: Text(
                            '• ${latestArmResponse!.labelFor(r)}',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 11,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Khắc phục các lỗi trên rồi bấm ARM lại, hoặc dùng FORCE để bypass (DEV).',
                        style: TextStyle(
                          color: Colors.grey.shade400,
                          fontSize: 10,
                          fontStyle: FontStyle.italic,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            // Degraded summary từ DIA gần nhất.
            if (latestDiag != null && !latestDiag!.allHealthy)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: _kPanelInnerBg,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: _kCardBorder),
                  ),
                  child: Text(
                    'Suy giảm (${latestDiag!.unhealthyCount}/${latestDiag!.totalCount}): ${_degradedSummary()}',
                    style: const TextStyle(
                      color: Colors.orangeAccent,
                      fontSize: 11,
                      fontFamily: 'monospace',
                    ),
                  ),
                ),
              ),
            const SizedBox(height: 10),
            // HÀNG 1: DIA + ARM/DISARM
            Row(
              children: [
                Expanded(
                  child: _SafetyBtn(
                    label: 'DIA',
                    icon: Icons.health_and_safety_outlined,
                    color: Colors.cyanAccent,
                    enabled: isConnected,
                    onTap: () => onSend('DIA'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _SafetyBtn(
                    label: armed ? 'DISARM' : 'ARM',
                    icon: armed ? Icons.lock_outline : Icons.lock_open,
                    color: armed ? Colors.orangeAccent : Colors.greenAccent,
                    enabled: isConnected,
                    onTap: () => onSend(armed ? 'ARM:0' : 'ARM:1'),
                  ),
                ),
              ],
            ),
            // HÀNG 2: Xem báo cáo + FORCE ARM (DEV)
            if (latestDiag != null || !armed) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  if (latestDiag != null)
                    Expanded(
                      child: _SafetyBtn(
                        label: 'XEM BÁO CÁO',
                        icon: Icons.assignment_outlined,
                        color: Colors.lightBlueAccent,
                        enabled: true,
                        onTap: () => _showDiagReport(context, latestDiag!),
                      ),
                    ),
                  if (latestDiag != null && !armed) const SizedBox(width: 8),
                  if (!armed)
                    Expanded(
                      child: _SafetyBtn(
                        label: 'FORCE (DEV)',
                        icon: Icons.bolt,
                        color: Colors.amberAccent,
                        enabled: isConnected,
                        onTap: () => _confirmForceArm(context, onSend),
                      ),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 8),
            // Guidance highlight: bigger + bold + accent color.
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.cyanAccent.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: Colors.cyanAccent.withValues(alpha: 0.3),
                ),
              ),
              child: Text(
                !armed
                    ? '👉 BƯỚC 1: bấm DIA để xem báo cáo phần cứng\n'
                          '👉 BƯỚC 2: bấm ARM để cho phép motor\n'
                          '👉 Nếu phần cứng chưa đủ → bấm FORCE (chỉ DEV)'
                    : 'Đã ARM. Bấm DIA để xem chẩn đoán chi tiết.',
                style: const TextStyle(
                  color: Colors.cyanAccent,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  height: 1.4,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  // Modal hiển thị bảng chi tiết DIA report theo nhóm (I2C/ADC/DI/IMU/STATE).
  void _showDiagReport(BuildContext context, DiagnosticReport report) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: _kCardBg,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => DraggableScrollableSheet(
        initialChildSize: 0.7,
        minChildSize: 0.4,
        maxChildSize: 0.95,
        expand: false,
        builder: (ctx2, scroll) {
          final cats = <String>{};
          for (final e in report.entries) {
            cats.add(e.category);
          }
          return Column(
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: const BoxDecoration(
                  border: Border(bottom: BorderSide(color: _kCardBorder)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.assignment, color: Colors.lightBlueAccent),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'BÁO CÁO CHẨN ĐOÁN',
                        style: TextStyle(
                          color: report.allHealthy
                              ? Colors.greenAccent
                              : Colors.orangeAccent,
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    Text(
                      '${report.entries.length - report.unhealthyCount}/${report.entries.length} OK',
                      style: TextStyle(
                        color: report.allHealthy
                            ? Colors.greenAccent
                            : Colors.orangeAccent,
                        fontFamily: 'monospace',
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close, color: Colors.grey),
                      onPressed: () => Navigator.pop(ctx),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: ListView(
                  controller: scroll,
                  padding: const EdgeInsets.all(12),
                  children: [
                    for (final cat in cats) ...[
                      Padding(
                        padding: const EdgeInsets.only(top: 8, bottom: 4),
                        child: Text(
                          cat,
                          style: const TextStyle(
                            color: Colors.cyanAccent,
                            fontSize: 13,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      ...report.byCategory(cat).map((e) => _DiagRow(entry: e)),
                    ],
                    if (report.armFailReasons.isNotEmpty) ...[
                      const Padding(
                        padding: EdgeInsets.only(top: 12, bottom: 4),
                        child: Text(
                          'ARM SELF-TEST FAILED',
                          style: TextStyle(
                            color: Colors.redAccent,
                            fontSize: 13,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      ...report.armFailReasons.map(
                        (r) => Padding(
                          padding: const EdgeInsets.symmetric(
                            vertical: 2,
                            horizontal: 8,
                          ),
                          child: Text(
                            '• $r',
                            style: const TextStyle(
                              color: Colors.redAccent,
                              fontFamily: 'monospace',
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  // Xác nhận FORCE_ARM (bypass self-test - nguy hiểm nếu phần cứng chưa OK).
  void _confirmForceArm(BuildContext context, void Function(String) onSend) {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _kCardBg,
        title: Row(
          children: const [
            Icon(Icons.warning_amber, color: Colors.amber),
            SizedBox(width: 8),
            Text('FORCE ARM (DEV)', style: TextStyle(color: Colors.amber)),
          ],
        ),
        content: const Text(
          'Bỏ qua self-test, ARM ngay lập tức.\n\n'
          'Chỉ dùng khi đang bringup phần cứng test bench.\n'
          'KHÔNG dùng cho production hoặc test trên xe thật.',
          style: TextStyle(color: Colors.white, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('HỦY', style: TextStyle(color: Colors.grey)),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              onSend('FORCE_ARM:1');
            },
            child: const Text(
              'XÁC NHẬN FORCE',
              style: TextStyle(
                color: Colors.amber,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// 1 dòng entry trong DIA report modal.
class _DiagRow extends StatelessWidget {
  final DiagnosticEntry entry;
  const _DiagRow({required this.entry});

  Color _statusColor() {
    if (entry.isHealthy) return Colors.greenAccent;
    if (entry.status == 'DEGRADED') return Colors.orangeAccent;
    return Colors.redAccent;
  }

  IconData _statusIcon() {
    if (entry.isHealthy) return Icons.check_circle;
    if (entry.status == 'DEGRADED') return Icons.warning_amber;
    return Icons.cancel;
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 2, horizontal: 8),
      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 8),
      decoration: BoxDecoration(
        color: _kPanelInnerBg,
        borderRadius: BorderRadius.circular(4),
        border: Border(left: BorderSide(color: _statusColor(), width: 3)),
      ),
      child: Row(
        children: [
          Icon(_statusIcon(), color: _statusColor(), size: 14),
          const SizedBox(width: 6),
          SizedBox(
            width: 90,
            child: Text(
              entry.name,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          Expanded(
            child: Text(
              entry.details,
              style: TextStyle(
                color: Colors.grey.shade300,
                fontSize: 11,
                fontFamily: 'monospace',
              ),
            ),
          ),
          if (entry.status != null)
            Padding(
              padding: const EdgeInsets.only(left: 6),
              child: Text(
                entry.status!,
                style: TextStyle(
                  color: _statusColor(),
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _SafetyBtn extends StatelessWidget {
  final String label;
  final IconData icon;
  final Color color;
  final bool enabled;
  final VoidCallback onTap;

  const _SafetyBtn({
    required this.label,
    required this.icon,
    required this.color,
    required this.enabled,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
          decoration: BoxDecoration(
            color: _kPanelInnerBg,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: enabled ? color.withValues(alpha: 0.55) : _kCardBorder,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, color: enabled ? color : Colors.grey, size: 18),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  color: enabled ? color : Colors.grey,
                  fontWeight: FontWeight.bold,
                  fontSize: 13,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
