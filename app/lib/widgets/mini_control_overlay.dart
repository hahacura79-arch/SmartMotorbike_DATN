import 'dart:async';

import 'package:flutter/material.dart';

import '../models/telemetry.dart';

const Duration _kJogHeartbeat = Duration(milliseconds: 150);
const Set<String> _kJogCmds = {'CLU', 'CLD', 'CRU', 'CRD'};

class MiniControlOverlay extends StatefulWidget {
  final bool isConnected;
  final bool isAutoMode;
  final ValueChanged<bool>? onToggleMode;
  final ValueChanged<String>? onSend;
  final Telemetry? telemetry;
  final String title;

  const MiniControlOverlay({
    super.key,
    required this.isConnected,
    required this.isAutoMode,
    this.onToggleMode,
    this.onSend,
    this.telemetry,
    this.title = 'DK nhanh',
  });

  @override
  State<MiniControlOverlay> createState() => _MiniControlOverlayState();
}

class _MiniControlOverlayState extends State<MiniControlOverlay> {
  final Map<String, Timer> _jogTimers = {};
  final Set<String> _pressed = {};
  bool _open = false;
  Offset _pos = const Offset(-1, -1);

  bool get _live => widget.isConnected && widget.onSend != null;

  @override
  void didUpdateWidget(covariant MiniControlOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((oldWidget.isConnected && !widget.isConnected) ||
        (!oldWidget.isAutoMode && widget.isAutoMode)) {
      _cancelAllJog();
    }
  }

  @override
  void dispose() {
    _cancelAllJog();
    super.dispose();
  }

  void _send(String cmd) {
    if (!_live) return;
    widget.onSend!(cmd);
  }

  void _cancelAllJog() {
    for (final t in _jogTimers.values) {
      t.cancel();
    }
    _jogTimers.clear();
    for (final cmd in _pressed.toList()) {
      if (_kJogCmds.contains(cmd)) _send('$cmd:0');
    }
    _pressed.clear();
  }

  void _jogPress(String cmd) {
    if (!_live || widget.isAutoMode || _pressed.contains(cmd)) return;
    setState(() => _pressed.add(cmd));
    _send('MOD:0');
    _send('$cmd:1');
    _jogTimers[cmd]?.cancel();
    _jogTimers[cmd] = Timer.periodic(_kJogHeartbeat, (_) {
      if (!_live || widget.isAutoMode || !_pressed.contains(cmd)) {
        _jogTimers.remove(cmd)?.cancel();
        if (_pressed.remove(cmd)) _send('$cmd:0');
        if (mounted) setState(() {});
        return;
      }
      _send('$cmd:1');
    });
  }

  void _jogRelease(String cmd) {
    if (!_pressed.contains(cmd)) return;
    setState(() => _pressed.remove(cmd));
    _jogTimers.remove(cmd)?.cancel();
    _send('$cmd:0');
    Future.delayed(const Duration(milliseconds: 40), () => _send('$cmd:0'));
  }

  void _jogPressMulti(List<String> cmds) {
    for (final cmd in cmds) {
      _jogPress(cmd);
    }
  }

  void _jogReleaseMulti(List<String> cmds) {
    for (final cmd in cmds) {
      _jogRelease(cmd);
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, cons) {
        final panelW = _open ? 190.0 : 42.0;
        final panelH = _open ? 248.0 : 42.0;
        final maxL = (cons.maxWidth - panelW - 8).clamp(0.0, double.infinity);
        final maxT = (cons.maxHeight - panelH - 8).clamp(0.0, double.infinity);
        final left = (_pos.dx < 0 ? maxL : _pos.dx).clamp(0.0, maxL);
        final top = (_pos.dy < 0 ? 10.0 : _pos.dy).clamp(0.0, maxT);

        void drag(Offset delta) {
          setState(() {
            _pos = Offset(
              (left + delta.dx).clamp(0.0, maxL),
              (top + delta.dy).clamp(0.0, maxT),
            );
          });
        }

        return Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned(
              left: left,
              top: top,
              child: _open ? _panel(drag) : _chip(drag),
            ),
          ],
        );
      },
    );
  }

  Widget _chip(void Function(Offset) onDrag) {
    return GestureDetector(
      onPanUpdate: (d) => onDrag(d.delta),
      onTap: () => setState(() => _open = true),
      child: Tooltip(
        message: 'Mo bang dieu khien nhanh',
        child: Container(
          width: 42,
          height: 42,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: const Color(0xFF0D141C).withValues(alpha: 0.94),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: _live ? Colors.cyanAccent : Colors.white24,
            ),
            boxShadow: const [
              BoxShadow(
                color: Colors.black54,
                blurRadius: 12,
                offset: Offset(0, 4),
              ),
            ],
          ),
          child: Icon(
            Icons.sports_esports,
            size: 21,
            color: _live ? Colors.cyanAccent : Colors.white38,
          ),
        ),
      ),
    );
  }

  Widget _panel(void Function(Offset) onDrag) {
    final t = widget.telemetry;
    final auto = widget.isAutoMode;
    final jogEnabled = _live && !auto;
    final armed = t?.armed ?? false;
    final state = t?.sysMode ?? (_live ? 'LIVE' : 'OFFLINE');

    return Container(
      width: 190,
      padding: const EdgeInsets.fromLTRB(8, 5, 8, 8),
      decoration: BoxDecoration(
        color: const Color(0xFF0D141C).withValues(alpha: 0.94),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.white24),
        boxShadow: const [
          BoxShadow(
            color: Colors.black54,
            blurRadius: 18,
            offset: Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          GestureDetector(
            onPanUpdate: (d) => onDrag(d.delta),
            behavior: HitTestBehavior.opaque,
            child: Row(
              children: [
                const Icon(
                  Icons.drag_indicator,
                  size: 15,
                  color: Colors.white38,
                ),
                const SizedBox(width: 2),
                Icon(
                  _live ? Icons.bluetooth_connected : Icons.bluetooth_disabled,
                  size: 14,
                  color: _live ? Colors.greenAccent : Colors.redAccent,
                ),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    widget.title,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                GestureDetector(
                  onTap: () => setState(() => _open = false),
                  child: const Icon(
                    Icons.close,
                    size: 16,
                    color: Colors.white38,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 5),
          Row(
            children: [
              Expanded(child: _statusPill(armed ? 'ARM' : 'LOCK', armed)),
              const SizedBox(width: 5),
              Expanded(child: _statusPill(state, _live)),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              _modeButton(
                'AUTO',
                auto,
                _live ? () => widget.onToggleMode?.call(true) : null,
              ),
              const SizedBox(width: 5),
              _modeButton(
                'TAY',
                !auto,
                _live ? () => widget.onToggleMode?.call(false) : null,
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              _smallAction(
                label: 'ARM',
                icon: Icons.lock_open,
                active: armed,
                onTap: _live ? () => _send('ARM:1') : null,
              ),
              const SizedBox(width: 5),
              _smallAction(
                label: 'DIA',
                icon: Icons.fact_check_outlined,
                active: false,
                onTap: _live ? () => _send('DIA') : null,
              ),
              const SizedBox(width: 5),
              _smallAction(
                label: 'OFF',
                icon: Icons.power_settings_new,
                active: false,
                onTap: _live
                    ? () {
                        _cancelAllJog();
                        _send('ARM:0');
                      }
                    : null,
              ),
            ],
          ),
          const SizedBox(height: 8),
          const Row(
            children: [
              Expanded(child: _JogLabel('TRAI')),
              SizedBox(width: 5),
              Expanded(child: _JogLabel('PHAI')),
              SizedBox(width: 5),
              Expanded(child: _JogLabel('CA 2')),
            ],
          ),
          const SizedBox(height: 3),
          Row(
            children: [
              Expanded(
                child: _jogButton(Icons.keyboard_arrow_up, const [
                  'CLU',
                ], jogEnabled),
              ),
              const SizedBox(width: 5),
              Expanded(
                child: _jogButton(Icons.keyboard_arrow_up, const [
                  'CRU',
                ], jogEnabled),
              ),
              const SizedBox(width: 5),
              Expanded(
                child: _jogButton(Icons.keyboard_double_arrow_up, const [
                  'CLU',
                  'CRU',
                ], jogEnabled),
              ),
            ],
          ),
          const SizedBox(height: 5),
          Row(
            children: [
              Expanded(
                child: _jogButton(Icons.keyboard_arrow_down, const [
                  'CLD',
                ], jogEnabled),
              ),
              const SizedBox(width: 5),
              Expanded(
                child: _jogButton(Icons.keyboard_arrow_down, const [
                  'CRD',
                ], jogEnabled),
              ),
              const SizedBox(width: 5),
              Expanded(
                child: _jogButton(Icons.keyboard_double_arrow_down, const [
                  'CLD',
                  'CRD',
                ], jogEnabled),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            !_live
                ? 'Chua ket noi BT'
                : auto
                ? 'AUTO dang khoa jog'
                : _telemetryLine(t),
            textAlign: TextAlign.center,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white54, fontSize: 9),
          ),
        ],
      ),
    );
  }

  String _telemetryLine(Telemetry? t) {
    if (t == null) return 'giu nut de jog';
    final l = t.posL.toStringAsFixed(0);
    final r = t.posR.toStringAsFixed(0);
    final iL = t.currentL.toStringAsFixed(1);
    final iR = t.currentR.toStringAsFixed(1);
    return 'L$l R$r mm  I$iL/$iR A';
  }

  Widget _statusPill(String text, bool active) {
    final c = active ? Colors.greenAccent : Colors.white38;
    return Container(
      height: 22,
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: 5),
      decoration: BoxDecoration(
        color: active
            ? c.withValues(alpha: 0.12)
            : Colors.white.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: c.withValues(alpha: 0.55)),
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: c, fontSize: 9, fontWeight: FontWeight.bold),
      ),
    );
  }

  Widget _modeButton(String label, bool active, VoidCallback? onTap) {
    final c = active ? Colors.cyanAccent : Colors.white38;
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          height: 28,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active ? c.withValues(alpha: 0.15) : Colors.transparent,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: onTap == null ? Colors.white12 : c),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: onTap == null ? Colors.white24 : c,
              fontSize: 11,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
      ),
    );
  }

  Widget _smallAction({
    required String label,
    required IconData icon,
    required bool active,
    required VoidCallback? onTap,
  }) {
    final enabled = onTap != null;
    final c = !enabled
        ? Colors.white24
        : active
        ? Colors.greenAccent
        : Colors.white70;
    return Expanded(
      child: Tooltip(
        message: label,
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            height: 30,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: active ? c.withValues(alpha: 0.14) : Colors.transparent,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(
                color: c.withValues(alpha: enabled ? 0.8 : 0.35),
              ),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 14, color: c),
                const SizedBox(width: 3),
                Flexible(
                  child: Text(
                    label,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: c,
                      fontSize: 9,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _jogButton(IconData icon, List<String> cmds, bool enabled) {
    final pressed = cmds.any(_pressed.contains);
    final c = !enabled
        ? Colors.white12
        : pressed
        ? Colors.amberAccent
        : Colors.white70;
    return GestureDetector(
      onTapDown: enabled ? (_) => _jogPressMulti(cmds) : null,
      onTapUp: enabled ? (_) => _jogReleaseMulti(cmds) : null,
      onTapCancel: enabled ? () => _jogReleaseMulti(cmds) : null,
      child: Container(
        height: 34,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: pressed
              ? Colors.amberAccent.withValues(alpha: 0.18)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: c),
        ),
        child: Icon(icon, size: 20, color: c),
      ),
    );
  }
}

class _JogLabel extends StatelessWidget {
  final String text;
  const _JogLabel(this.text);

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      textAlign: TextAlign.center,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(
        color: Colors.white38,
        fontSize: 8,
        fontWeight: FontWeight.bold,
      ),
    );
  }
}
