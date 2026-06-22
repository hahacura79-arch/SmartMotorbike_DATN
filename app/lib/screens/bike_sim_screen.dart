// ============================================================================
//  bike_sim_screen.dart  -  MÔ PHỎNG 3D XE HONDA SUPER DREAM theo cảm biến thật.
//  Engine 3D wireframe tự viết (không thư viện ngoài):
//    * Mô hình đúng tỉ lệ (wheelbase 1175, rake 26.5°, bánh 17"...).
//    * NGHIÊNG THÂN + GÓC LÁI: ưu tiên do FIRMWARE tính (estimator, fields 50..53) — AUTO
//      cân bằng theo CHÍNH các giá trị này (1 nguồn chân lý). Firmware cũ → app tự fusion (fallback).
//    * Tách nhiễu lái: ToF(khung, miễn nhiễm lái) cho nghiêng thân; roll_MPU − thân = góc lái.
//    * Kéo tay để XOAY camera nhìn xe mọi góc; bảng điều khiển gửi lệnh BT; nút reset.
// ============================================================================
import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';

import '../models/telemetry.dart';

class BikeSimScreen extends StatefulWidget {
  final Telemetry telemetry;
  final bool isConnected;
  final bool isAutoMode;
  final void Function(bool auto)? onToggleMode;
  final void Function(String cmd)? onSend;
  const BikeSimScreen({
    super.key,
    required this.telemetry,
    required this.isConnected,
    this.isAutoMode = false,
    this.onToggleMode,
    this.onSend,
  });

  @override
  State<BikeSimScreen> createState() => _BikeSimScreenState();
}

// Heartbeat giữ nút jog xi lanh (giống Dashboard): nhả tay là gửi ":0".
const Duration _kJogHeartbeat = Duration(milliseconds: 150);
const Set<String> _kJogCmds = {'CLU', 'CLD', 'CRU', 'CRD'};

class _BikeSimScreenState extends State<BikeSimScreen> {
  Timer? _timer;
  DateTime _last = DateTime.now();

  // ---- Bảng điều khiển xe thật (gửi lệnh BT) ----
  bool _showCtrl = true; // hiện/ẩn bảng điều khiển trên viewport
  Offset _ctrlPos = const Offset(
    -1,
    -1,
  ); // vị trí bảng (kéo được); <0 = mặc định
  final Set<String> _pressed = {};
  final Map<String, Timer> _jogTimers = {};

  // Camera orbit (radian)
  double _azim = -0.6, _elev = 0.32;

  // ---- Động học từ MPU ----
  double _steerDeg =
      0; // góc lái hiển thị (tích phân gz đã trừ bias, tự về 0 khi nhả)
  double _wheelSpin = 0; // góc lăn bánh (từ tốc độ)
  double _gzBias = 0; // tự hiệu chỉnh bias gz (chữa drift)
  double _bodyRoll = 0; // roll THÂN xe (fusion ToF+MPU)
  double _bodyPitch =
      0; // pitch THÂN (đóng băng khi bẻ lái — MPU đầu xe nhiễu pitch theo lái)
  bool _bodyPitchSeed = false;
  double _leanForSteer = 0; // nghiêng thân đã lọc riêng để tách góc lái
  double _steerProxyFilt =
      0; // roll_MPU - thân, đã lọc/deadband cho tín hiệu lái
  bool _bodySeed = false;
  bool _leanSteerSeed = false;
  bool _steerProxySeed = false;
  bool _steering = false; // ĐANG bẻ lái?
  int _steerDir = 0; // -1 trái / +1 phải
  bool _tofWarn = false; // ToF bị che/lỗi (1 bên ngoài vùng hợp lệ)
  bool _demo = false; // DEMO tự diễn (xem trên máy ảo / khi chưa kết nối)
  double _demoT = 0;
  double _posL = 0,
      _posR = 0; // vị trí xi lanh hiển thị (cảm biến thật hoặc demo)

  static const double _rake = 26.5 * math.pi / 180.0;
  // Ngưỡng nhận biết BẺ LÁI theo yaw-rate (số liệu: xoay cổ gz tới ~60°/s, đứng yên ~0).
  static const double _kGzSteer = 8.0; // |gz| > đây = đang bẻ lái
  // HIỆU CHỈNH ToF→nghiêng thân (thu thực tế, corr 0.993): (tofL-tofR)=k*roll+b.
  static const double _tofSlope = 8.25; // mm / độ
  static const double _tofOffset = -13.36; // mm khi thân THẲNG (lệch lắp đặt)
  static const double _tofGain =
      0.22; // kéo bodyRoll về ToF vừa đủ mượt, tránh thân xe rung theo ToF
  static const double _tofMin = 150,
      _tofMax = 700; // vùng hợp lệ (ngoài = che/lỗi)
  static const double _steerLeanGain =
      0.16; // mốc ToF riêng cho góc lái, lọc nhiễu mạnh hơn
  static const double _steerProxyDeadband =
      0.35; // độ, triệt rung nhỏ quanh tâm lái
  static const double _steerProxySlowAlpha = 0.25;
  static const double _steerProxyFastAlpha =
      0.88; // bám nhanh khi đang bẻ lái (giảm trễ)
  static const double _steerOutSlowAlpha = 0.35;
  static const double _steerOutFastAlpha =
      0.95; // ghi-đông theo gần như tức thời
  // Gain riêng 2 chiều (MPU trên cổ lái → biên roll lệch nhẹ). Hiệu chỉnh từ SỐ LIỆU THẬT
  // (sau CAL + thu xi lanh): hết lái roll = -13.5° / +15.1° → map về ∓45°/±45° đối xứng.
  static const double _steerNegGain = 3.33; // 45 / 13.5
  static const double _steerPosGain = 2.98; // 45 / 15.1

  double _deadband(double v, double band) {
    if (v.abs() <= band) return 0;
    return v > 0 ? v - band : v + band;
  }

  double _steerTargetFromProxy(double steerProxy) {
    final gain = steerProxy < 0 ? _steerNegGain : _steerPosGain;
    return (steerProxy * gain).clamp(-45.0, 45.0).toDouble();
  }

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(milliseconds: 33), (_) {
      final now = DateTime.now();
      final dt = now.difference(_last).inMicroseconds / 1e6;
      _last = now;
      final t = widget.telemetry;
      // ToF mỗi bên hợp lệ? (ngoài vùng = bị che/lỗi)
      final lOk = t.tofOkL && t.tofLmm >= _tofMin && t.tofLmm <= _tofMax;
      final rOk = t.tofOkR && t.tofRmm >= _tofMin && t.tofRmm <= _tofMax;
      final bothOk = lOk && rOk;
      final double? leanToF = bothOk
          ? ((t.tofLmm - t.tofRmm) - _tofOffset) / _tofSlope
          : null;
      if (!_bodySeed) {
        _bodyRoll = leanToF ?? t.roll;
        _leanForSteer = _bodyRoll;
        _bodySeed = true;
        _leanSteerSeed = true;
      }
      final demoOn = _demo || !widget.isConnected;
      if (demoOn) {
        // ---- DEMO (máy ảo / chưa kết nối): tự cho xe nghiêng/lái/duỗi chân + bánh quay ----
        _demoT += dt;
        _bodyRoll = 14 * math.sin(_demoT * 0.5);
        _bodyPitch = 3 * math.sin(_demoT * 0.33);
        _bodyPitchSeed = true;
        _steerDeg = 33 * math.sin(_demoT * 0.7);
        _steering = _steerDeg.abs() > 5;
        _steerDir = _steerDeg >= 0 ? 1 : -1;
        _posL = (50 + 50 * math.sin(_demoT * 0.6)).clamp(0.0, 100.0);
        _posR = (50 + 50 * math.sin(_demoT * 0.6 + 1.2)).clamp(0.0, 100.0);
        _wheelSpin += 1.6 * dt;
        _tofWarn = false;
      } else if (t.estimatorValid) {
        // ===== Firmware ĐÃ tính sẵn (estimator) — app chỉ HIỂN THỊ (1 nguồn chân lý).
        //  AUTO trên firmware cũng cân bằng theo CHÍNH các giá trị này. =====
        _bodyRoll = t.bodyRollDeg;
        _steerDeg = t.steerDeg;
        _steering = t.steering;
        _steerDir = _steerDeg > 0 ? 1 : (_steerDeg < 0 ? -1 : 0);
        _tofWarn = !bothOk;
        // PITCH thân (cosmetic): bám MPU, đóng băng khi bẻ lái (firmware chưa tính pitch thân).
        if (!_bodyPitchSeed) {
          _bodyPitch = t.pitch;
          _bodyPitchSeed = true;
        } else if (!t.steering) {
          _bodyPitch += 0.15 * (t.pitch - _bodyPitch);
        }
        final v = (t.stow7Valid ? t.speedFilt : t.speed) / 3.6; // km/h → m/s
        _wheelSpin += (v / 0.27) * dt;
        _posL = t.posL;
        _posR = t.posR;
      } else {
        // ===== Fallback: firmware CŨ không gửi estimator → app tự fusion (logic gốc) =====
        final gzRaw = t.yawRateDps;
        if ((gzRaw - _gzBias).abs() < 3.0) _gzBias += 0.02 * (gzRaw - _gzBias);
        final gz = gzRaw - _gzBias;
        final tofSpurious =
            leanToF != null &&
            (leanToF - _bodyRoll).abs() > 8 &&
            t.rollRate.abs() < 3 &&
            gz.abs() < 3;
        if (leanToF != null && !tofSpurious) {
          if (!_leanSteerSeed) {
            _leanForSteer = leanToF;
            _leanSteerSeed = true;
          } else {
            _leanForSteer += _steerLeanGain * (leanToF - _leanForSteer);
          }
        }
        final bodyForSteer = _leanSteerSeed ? _leanForSteer : _bodyRoll;

        // GÓC LÁI = roll_MPU − nghiêng_thân đã lọc từ ToF.
        // Deadband + lọc riêng giúp tín hiệu đủ ổn định để dùng làm điều khiển.
        final steerProxyRaw = _deadband(
          t.roll - bodyForSteer,
          _steerProxyDeadband,
        );
        final steerMoving = gz.abs() > _kGzSteer || steerProxyRaw.abs() > 1.0;
        final proxyAlpha = steerMoving
            ? _steerProxyFastAlpha
            : _steerProxySlowAlpha;
        if (!_steerProxySeed) {
          _steerProxyFilt = steerProxyRaw;
          _steerProxySeed = true;
        } else {
          _steerProxyFilt += proxyAlpha * (steerProxyRaw - _steerProxyFilt);
        }
        if (!steerMoving && _steerProxyFilt.abs() < 0.25) _steerProxyFilt = 0;

        _steering = steerMoving || _steerDeg.abs() > 2;
        _steerDir = _steerProxyFilt > 0 ? 1 : (_steerProxyFilt < 0 ? -1 : 0);
        final steerTarget = _steerTargetFromProxy(_steerProxyFilt);
        final steerErr = steerTarget - _steerDeg;
        if (!steerMoving && steerTarget.abs() < 1.0 && _steerDeg.abs() < 1.0) {
          _steerDeg = 0;
        } else {
          final outAlpha = (steerMoving || steerErr.abs() > 5)
              ? _steerOutFastAlpha
              : _steerOutSlowAlpha;
          _steerDeg += outAlpha * steerErr;
        }
        _steerDeg = _steerDeg.clamp(-45.0, 45.0);

        // FUSION nghiêng thân để vẽ khung xe. Khi có ToF hợp lệ, ưu tiên ToF để thân xe
        // không đi theo roll giả do xoay cổ lái.
        _tofWarn = !bothOk;
        if (leanToF != null) {
          // Chống CHE ToF: nhảy xa bodyRoll mà MPU không hề động → che/nhiễu → bỏ qua.
          if (tofSpurious) {
            _tofWarn = true;
          } else {
            _bodyRoll += _tofGain * (leanToF - _bodyRoll);
          }
        } else if (!_steering) {
          _bodyRoll += t.rollRate * dt;
        }
        _bodyRoll = _bodyRoll.clamp(-45.0, 45.0);

        // PITCH thân: bám MPU khi KHÔNG bẻ lái; ĐÓNG BĂNG khi bẻ lái (xoay cổ làm pitch MPU lệch).
        if (!_bodyPitchSeed) {
          _bodyPitch = t.pitch;
          _bodyPitchSeed = true;
        } else if (!steerMoving) {
          _bodyPitch += 0.15 * (t.pitch - _bodyPitch);
        }

        final v = (t.stow7Valid ? t.speedFilt : t.speed) / 3.6; // km/h → m/s
        _wheelSpin += (v / 0.27) * dt;
        _posL = t.posL;
        _posR = t.posR;
      }
      if (mounted) setState(() {});
    });
  }

  @override
  void didUpdateWidget(covariant BikeSimScreen old) {
    super.didUpdateWidget(old);
    // Đổi sang AUTO hoặc rớt kết nối → hủy mọi nút jog đang giữ (an toàn).
    if (widget.isAutoMode != old.isAutoMode ||
        (old.isConnected && !widget.isConnected)) {
      _cancelAllJog();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _cancelAllJog();
    super.dispose();
  }

  // ---- Gửi lệnh + jog xi lanh (giống Dashboard) ----
  void _send(String cmd) => widget.onSend?.call(cmd);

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
    if (widget.isAutoMode || !widget.isConnected) return;
    if (_pressed.contains(cmd)) return;
    setState(() => _pressed.add(cmd));
    _send('MOD:0');
    _send('$cmd:1');
    _jogTimers[cmd]?.cancel();
    _jogTimers[cmd] = Timer.periodic(_kJogHeartbeat, (_) {
      if (widget.isAutoMode || !_pressed.contains(cmd)) {
        _jogTimers.remove(cmd)?.cancel();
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

  @override
  Widget build(BuildContext context) {
    final t = widget.telemetry;
    final realRoll = _bodyRoll; // roll THÂN (fusion ToF+MPU, miễn nhiễm lái)
    final tofValid =
        t.tofOkL &&
        t.tofOkR &&
        t.tofLmm >= _tofMin &&
        t.tofLmm <= _tofMax &&
        t.tofRmm >= _tofMin &&
        t.tofRmm <= _tofMax;
    final leanToF = tofValid
        ? (t.estimatorValid
              ? t.leanTofDeg
              : ((t.tofLmm - t.tofRmm) - _tofOffset) / _tofSlope)
        : 0.0;
    final displaySpeed = t.stow7Valid ? t.speedFilt : t.speed;
    final moving = displaySpeed > 0.5;

    String status;
    Color statusColor;
    if (_tofWarn) {
      status = '⚠ ToF CHE/LỖI';
      statusColor = Colors.redAccent;
    } else if (t.turnAssist != 0) {
      // Firmware đang NHẢ-QUẸO: nhả chốt + nhấc xilanh bên quẹo để xe nghiêng vào cua.
      status = t.turnAssist == 1
          ? '↰ NHẢ QUẸO TRÁI (nhấc chân T)'
          : 'NHẢ QUẸO PHẢI (nhấc chân P) ↱';
      statusColor = Colors.amberAccent;
    } else if (_steering) {
      status = _steerDir > 0 ? 'BẺ LÁI PHẢI →' : '← BẺ LÁI TRÁI';
      statusColor = Colors.cyanAccent;
    } else if (realRoll.abs() > 3.0) {
      status = 'NGHIÊNG THẬT';
      statusColor = Colors.orangeAccent;
    } else {
      status = 'CÂN BẰNG';
      statusColor = Colors.greenAccent;
    }

    return Scaffold(
      backgroundColor: const Color(0xFF05070A),
      body: SafeArea(
        child: Column(
          children: [
            _topBar(t, moving, status, statusColor),
            // Viewport 3D — kéo để xoay camera; bảng điều khiển kéo di chuyển được
            Expanded(
              child: LayoutBuilder(
                builder: (ctx, cons) {
                  final panelW = _showCtrl ? 168.0 : 38.0;
                  final panelH = _showCtrl ? 200.0 : 38.0;
                  final maxL = (cons.maxWidth - panelW).clamp(
                    0.0,
                    double.infinity,
                  );
                  final maxT = (cons.maxHeight - panelH).clamp(
                    0.0,
                    double.infinity,
                  );
                  // _ctrlPos < 0 → chưa đặt → mặc định góc phải-trên
                  final left = (_ctrlPos.dx < 0 ? maxL : _ctrlPos.dx).clamp(
                    0.0,
                    maxL,
                  );
                  final top = (_ctrlPos.dy < 0 ? 8.0 : _ctrlPos.dy).clamp(
                    0.0,
                    maxT,
                  );
                  void onDrag(Offset delta) {
                    setState(() {
                      _ctrlPos = Offset(
                        (left + delta.dx).clamp(0.0, maxL),
                        (top + delta.dy).clamp(0.0, maxT),
                      );
                    });
                  }

                  return Stack(
                    children: [
                      Positioned.fill(
                        child: GestureDetector(
                          onPanUpdate: (d) {
                            setState(() {
                              _azim -= d.delta.dx * 0.01;
                              _elev = (_elev - d.delta.dy * 0.01).clamp(
                                -0.2,
                                1.4,
                              );
                            });
                          },
                          child: ClipRect(
                            child: CustomPaint(
                              size: Size.infinite,
                              painter: _BikePainter(
                                rollDeg: realRoll,
                                pitchDeg: _bodyPitch,
                                steerDeg: _steerDeg,
                                wheelSpin: _wheelSpin,
                                posLmm: _posL,
                                posRmm: _posR,
                                azim: _azim,
                                elev: _elev,
                                rake: _rake,
                              ),
                            ),
                          ),
                        ),
                      ),
                      // Bảng điều khiển xe thật (gửi lệnh BT) — kéo để di chuyển
                      Positioned(
                        left: left,
                        top: top,
                        child: _ctrlPanel(t, onDrag),
                      ),
                    ],
                  );
                },
              ),
            ),
            _bottomPanel(t, realRoll, leanToF, tofValid),
          ],
        ),
      ),
    );
  }

  // ====================================================================
  //  BẢNG ĐIỀU KHIỂN XE THẬT (overlay góc phải) — gửi lệnh BT, xem 3D phản ứng
  // ====================================================================
  Widget _ctrlPanel(Telemetry t, void Function(Offset) onDrag) {
    final hasSend = widget.onSend != null;
    final live = widget.isConnected && hasSend;
    // Nút thu gọn (icon tay cầm) — kéo để di chuyển, chạm để mở
    if (!_showCtrl) {
      return GestureDetector(
        onPanUpdate: (d) => onDrag(d.delta),
        child: _ctrlChip(
          icon: Icons.sports_esports,
          color: live ? Colors.cyanAccent : Colors.white38,
          onTap: () => setState(() => _showCtrl = true),
        ),
      );
    }
    final auto = widget.isAutoMode;
    return Container(
      width: 168,
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
      decoration: BoxDecoration(
        color: const Color(0xFF0D141C).withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.white24),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Header (KÉO để di chuyển bảng) + nút thu gọn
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
                  live ? Icons.bluetooth_connected : Icons.bluetooth_disabled,
                  size: 13,
                  color: live ? Colors.greenAccent : Colors.redAccent,
                ),
                const SizedBox(width: 4),
                const Expanded(
                  child: Text(
                    'ĐIỀU KHIỂN',
                    style: TextStyle(
                      color: Colors.white70,
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 0.5,
                    ),
                  ),
                ),
                InkWell(
                  onTap: () => setState(() => _showCtrl = false),
                  child: const Icon(
                    Icons.close,
                    size: 15,
                    color: Colors.white38,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          // Chế độ AUTO / TAY
          Row(
            children: [
              _segBtn(
                'AUTO',
                auto,
                live ? () => widget.onToggleMode?.call(true) : null,
              ),
              const SizedBox(width: 4),
              _segBtn(
                'TAY',
                !auto,
                live ? () => widget.onToggleMode?.call(false) : null,
              ),
            ],
          ),
          const SizedBox(height: 8),
          // Jog xi lanh — chỉ ở chế độ TAY
          Row(
            children: const [
              Expanded(child: _JogLabel('TRÁI')),
              SizedBox(width: 4),
              Expanded(child: _JogLabel('PHẢI')),
              SizedBox(width: 4),
              Expanded(child: _JogLabel('CẢ 2')),
            ],
          ),
          const SizedBox(height: 3),
          // Hàng ▲ THU (lên)
          Row(
            children: [
              Expanded(
                child: _jogBtn(Icons.keyboard_arrow_up, const [
                  'CLU',
                ], live && !auto),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: _jogBtn(Icons.keyboard_arrow_up, const [
                  'CRU',
                ], live && !auto),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: _jogBtn(Icons.keyboard_double_arrow_up, const [
                  'CLU',
                  'CRU',
                ], live && !auto),
              ),
            ],
          ),
          const SizedBox(height: 4),
          // Hàng ▼ HẠ (xuống)
          Row(
            children: [
              Expanded(
                child: _jogBtn(Icons.keyboard_arrow_down, const [
                  'CLD',
                ], live && !auto),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: _jogBtn(Icons.keyboard_arrow_down, const [
                  'CRD',
                ], live && !auto),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: _jogBtn(Icons.keyboard_double_arrow_down, const [
                  'CLD',
                  'CRD',
                ], live && !auto),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            !live
                ? 'Chưa kết nối BT'
                : auto
                ? 'Đang AUTO — chuyển TAY để jog'
                : '▲ thu chân · ▼ hạ chân',
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white38, fontSize: 9),
          ),
          // ===== CALIB GÓC LÁI (azer/asl/asr) — calib trực tiếp từ app =====
          const Divider(color: Colors.white12, height: 14),
          const Text(
            'CALIB GÓC LÁI',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Colors.white54,
              fontSize: 9,
              fontWeight: FontWeight.bold,
              letterSpacing: 0.5,
            ),
          ),
          const SizedBox(height: 3),
          Row(
            children: [
              Expanded(child: _calibBtn('GIỮA', 'AZER', live)),
              const SizedBox(width: 4),
              Expanded(child: _calibBtn('TRÁI', 'ASL', live)),
              const SizedBox(width: 4),
              Expanded(child: _calibBtn('PHẢI', 'ASR', live)),
            ],
          ),
          const SizedBox(height: 3),
          const Text(
            'Lái thẳng→GIỮA · xoay hết trái→TRÁI · hết phải→PHẢI',
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.white30, fontSize: 8),
          ),
        ],
      ),
    );
  }

  // Nút calib góc lái: chạm gửi 1 lệnh (azer/asl/asr) + báo đã gửi.
  Widget _calibBtn(String label, String cmd, bool enabled) {
    return InkWell(
      onTap: enabled
          ? () {
              _send('$cmd:1');
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text('Calib góc lái: đã gửi "$label" ($cmd)'),
                  duration: const Duration(milliseconds: 900),
                  behavior: SnackBarBehavior.floating,
                ),
              );
            }
          : null,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        height: 30,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: enabled
              ? Colors.amberAccent.withValues(alpha: 0.14)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: enabled ? Colors.amberAccent : Colors.white12,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: enabled ? Colors.amberAccent : Colors.white24,
            fontSize: 10,
            fontWeight: FontWeight.bold,
          ),
        ),
      ),
    );
  }

  Widget _ctrlChip({
    required IconData icon,
    required Color color,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        width: 38,
        height: 38,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: const Color(0xFF0D141C).withValues(alpha: 0.92),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: Colors.white24),
        ),
        child: Icon(icon, size: 20, color: color),
      ),
    );
  }

  Widget _segBtn(String label, bool active, VoidCallback? onTap) {
    final c = active ? Colors.cyanAccent : Colors.white38;
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(6),
        child: Container(
          height: 26,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active ? c.withValues(alpha: 0.16) : Colors.transparent,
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

  Widget _jogBtn(IconData icon, List<String> cmds, bool enabled) {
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

  void _jogPressMulti(List<String> cmds) {
    for (final c in cmds) {
      _jogPress(c);
    }
  }

  void _jogReleaseMulti(List<String> cmds) {
    for (final c in cmds) {
      _jogRelease(c);
    }
  }

  Widget _topBar(Telemetry t, bool moving, String status, Color sc) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      color: const Color(0xFF0D141C),
      child: Row(
        children: [
          const Icon(Icons.motorcycle, color: Colors.cyanAccent, size: 20),
          const SizedBox(width: 6),
          const Text(
            'DREAM 3D',
            style: TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.bold,
              fontSize: 14,
            ),
          ),
          const SizedBox(width: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: sc.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: sc),
            ),
            child: Text(
              status,
              style: TextStyle(
                color: sc,
                fontSize: 11,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
          const Spacer(),
          Icon(
            moving ? Icons.directions_run : Icons.pause_circle_outline,
            color: moving ? Colors.greenAccent : Colors.white38,
            size: 18,
          ),
          const SizedBox(width: 4),
          Text(
            moving
                ? 'CHẠY ${(t.stow7Valid ? t.speedFilt : t.speed).toStringAsFixed(0)}'
                : 'DỪNG',
            style: TextStyle(
              color: moving ? Colors.greenAccent : Colors.white38,
              fontSize: 12,
            ),
          ),
        ],
      ),
    );
  }

  Widget _bottomPanel(
    Telemetry t,
    double realRoll,
    double leanToF,
    bool tofValid,
  ) {
    Widget cell(String label, String val, Color c) => Expanded(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: const TextStyle(color: Colors.white38, fontSize: 10),
          ),
          const SizedBox(height: 2),
          Text(
            val,
            style: TextStyle(
              color: c,
              fontSize: 14,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      color: const Color(0xFF0D141C),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              cell(
                'Roll thân',
                '${realRoll.toStringAsFixed(1)}°',
                Colors.cyanAccent,
              ),
              cell(
                'Pitch',
                '${t.pitch.toStringAsFixed(1)}°',
                Colors.amberAccent,
              ),
              cell(
                'Góc lái',
                '${_steerDeg.toStringAsFixed(1)}°',
                Colors.greenAccent,
              ),
              cell(
                'Nghiêng ToF',
                tofValid ? '${leanToF.toStringAsFixed(1)}°' : '--',
                Colors.orangeAccent,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              cell('XL Trái', '${_posL.toStringAsFixed(0)}mm', Colors.white70),
              cell('XL Phải', '${_posR.toStringAsFixed(0)}mm', Colors.white70),
              cell('Roll MPU', '${t.roll.toStringAsFixed(1)}°', Colors.white38),
              Expanded(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.center,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _miniBtn(
                        _demo ? Icons.stop_circle : Icons.play_circle,
                        _demo ? 'Tắt demo' : 'Demo',
                        () => setState(() {
                          _demo = !_demo;
                          _demoT = 0;
                        }),
                      ),
                      const SizedBox(width: 4),
                      _miniBtn(
                        Icons.center_focus_strong,
                        'Góc nhìn',
                        () => setState(() {
                          _azim = -0.6;
                          _elev = 0.32;
                        }),
                      ),
                      const SizedBox(width: 4),
                      _miniBtn(
                        Icons.restart_alt,
                        'Lái',
                        () => setState(() {
                          _steerDeg = 0;
                          _bodySeed = false;
                          _leanSteerSeed = false;
                          _steerProxySeed = false;
                        }),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _miniBtn(IconData ic, String label, VoidCallback onTap) {
    return Tooltip(
      message: label,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(6),
        child: Container(
          width: 34,
          height: 34,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            border: Border.all(color: Colors.white24),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Icon(ic, size: 17, color: Colors.white70),
        ),
      ),
    );
  }
}

// Nhãn cột jog (TRÁI / PHẢI / CẢ 2)
class _JogLabel extends StatelessWidget {
  final String text;
  const _JogLabel(this.text);
  @override
  Widget build(BuildContext context) => Text(
    text,
    textAlign: TextAlign.center,
    style: const TextStyle(
      color: Colors.white38,
      fontSize: 9,
      fontWeight: FontWeight.bold,
    ),
  );
}

// ===========================================================================
//  3D math
// ===========================================================================
class _V3 {
  double x, y, z;
  _V3(this.x, this.y, this.z);
  _V3 clone() => _V3(x, y, z);
}

_V3 _rotX(_V3 p, double a) {
  final c = math.cos(a), s = math.sin(a);
  return _V3(p.x, p.y * c - p.z * s, p.y * s + p.z * c);
}

_V3 _rotY(_V3 p, double a) {
  final c = math.cos(a), s = math.sin(a);
  return _V3(p.x * c + p.z * s, p.y, -p.x * s + p.z * c);
}

_V3 _rotZ(_V3 p, double a) {
  final c = math.cos(a), s = math.sin(a);
  return _V3(p.x * c - p.y * s, p.x * s + p.y * c, p.z);
}

// Rodrigues: xoay điểm p quanh trục đơn vị u qua điểm pivot, góc a.
_V3 _rotAxis(_V3 p, _V3 pivot, _V3 u, double a) {
  final px = p.x - pivot.x, py = p.y - pivot.y, pz = p.z - pivot.z;
  final c = math.cos(a), s = math.sin(a), t = 1 - c;
  final dot = px * u.x + py * u.y + pz * u.z;
  final cx = u.y * pz - u.z * py,
      cy = u.z * px - u.x * pz,
      cz = u.x * py - u.y * px;
  return _V3(
    pivot.x + px * c + cx * s + u.x * dot * t,
    pivot.y + py * c + cy * s + u.y * dot * t,
    pivot.z + pz * c + cz * s + u.z * dot * t,
  );
}

// Một đoạn polyline + cờ part để áp transform.
class _Seg {
  final List<_V3> pts;
  final bool front; // thuộc cụm lái (xoay theo steer)
  final int wheel; // 0=không, 1=trước, 2=sau (quay theo tốc độ quanh trục bánh)
  final _V3? wheelCenter;
  final bool cyl; // chân chống / xi lanh (tô màu cam)
  final Color? fillColor; // != null → mặt ĐẶC (tô kín) cho vẻ xe thật
  const _Seg(
    this.pts, {
    this.front = false,
    this.wheel = 0,
    this.wheelCenter,
    this.cyl = false,
    this.fillColor,
  });
}

// ===========================================================================
//  Painter
// ===========================================================================
class _BikePainter extends CustomPainter {
  final double rollDeg,
      pitchDeg,
      steerDeg,
      wheelSpin,
      posLmm,
      posRmm,
      azim,
      elev,
      rake;
  _BikePainter({
    required this.rollDeg,
    required this.pitchDeg,
    required this.steerDeg,
    required this.wheelSpin,
    required this.posLmm,
    required this.posRmm,
    required this.azim,
    required this.elev,
    required this.rake,
  });

  // ---- Kích thước thật (m) Honda Super Dream ----
  static const double wb = 1.175; // wheelbase
  static const double r = 0.27; // bán kính bánh
  static const double frontX = wb / 2, rearX = -wb / 2;
  static const double hbarH = 0.95, hbarHalfW = 0.3275, seatH = 0.772;

  // Trục lái (đơn vị, hướng lên-sau) + pivot đầu lái
  _V3 get _steerAxis => _V3(-math.sin(rake), 0, math.cos(rake));
  _V3 get _headPivot => _V3(0.42, 0, 0.90);

  List<_Seg> _build() {
    final segs = <_Seg>[];

    // ===== MẶT ĐẶC (vẽ trước, nằm sau) — bánh vẽ MÂM (không tô đặc) =====
    const bodyFill = Color(0xFF34373D); // vỏ thân xám đậm
    const engFill = Color(0xFF4A4E55); // khối máy
    // vỏ thân (silhouette cub Dream) đặc 2 bên — viền ngoài khép kín
    const prof = <List<double>>[
      [0.30, 0.27], // sàn trước (step-through)
      [0.50, 0.40], // yếm dưới
      [0.52, 0.66], // yếm trên (đầu xe)
      [0.40, 0.74], // cổ/bình xăng
      [0.05, 0.80], // trước yên
      [-0.52, 0.81], // yên dài phẳng
      [-0.66, 0.72], // đuôi
      [-0.63, 0.55], // hông đuôi
      [-0.42, 0.42], // ốp sườn sau
      [-0.18, 0.33],
      [0.02, 0.29], // trên máy
      [0.16, 0.27], // sàn
      [0.30, 0.27],
    ];
    for (final yo in [-0.085, 0.085]) {
      segs.add(
        _Seg([for (final p in prof) _V3(p[0], yo, p[1])], fillColor: bodyFill),
      );
    }
    // khối máy đặc
    const eng = <List<double>>[
      [0.0, 0.22],
      [0.20, 0.24],
      [0.20, 0.44],
      [-0.02, 0.42],
    ];
    for (final yo in [-0.11, 0.11]) {
      segs.add(
        _Seg([for (final p in eng) _V3(p[0], yo, p[1])], fillColor: engFill),
      );
    }

    // ----- BÁNH = MÂM XE: lốp (vành ngoài, 2 mặt) + vành trong + đùm + 10 nan hoa -----
    void wheel(double cx, bool isFront) {
      final center = _V3(cx, 0, r);
      final wno = isFront ? 1 : 2;
      void ringAt(double rad, double yo) {
        final ring = <_V3>[];
        for (int i = 0; i <= 24; i++) {
          final a = i / 24 * 2 * math.pi;
          ring.add(_V3(cx + rad * math.cos(a), yo, r + rad * math.sin(a)));
        }
        segs.add(_Seg(ring, front: isFront, wheel: wno, wheelCenter: center));
      }

      ringAt(r, -0.04); // lốp (mặt trái)
      ringAt(r, 0.04); // lốp (mặt phải)
      ringAt(r * 0.64, 0.0); // vành trong (rim)
      ringAt(r * 0.15, 0.0); // đùm (hub)
      // 10 nan hoa từ đùm ra vành
      for (int i = 0; i < 10; i++) {
        final a = i / 10 * 2 * math.pi;
        segs.add(
          _Seg(
            [
              _V3(cx + r * 0.15 * math.cos(a), 0, r + r * 0.15 * math.sin(a)),
              _V3(cx + r * 0.64 * math.cos(a), 0, r + r * 0.64 * math.sin(a)),
            ],
            front: isFront,
            wheel: wno,
            wheelCenter: center,
          ),
        );
      }
    }

    wheel(frontX, true);
    wheel(rearX, false);

    // ----- PHUỘC TRƯỚC: đầu lái → trục bánh trước (2 ống) -----
    final fAxle = _V3(frontX, 0, r);
    for (final yo in [-0.05, 0.05]) {
      segs.add(
        _Seg([
          _V3(_headPivot.x + yo, yo, _headPivot.z),
          _V3(fAxle.x, yo, fAxle.z),
        ], front: true),
      );
    }
    // ----- GHI-ĐÔNG: cột lên + thanh ngang + 2 tay nắm -----
    final barTop = _V3(0.38, 0, hbarH + 0.06);
    segs.add(_Seg([_headPivot, barTop], front: true));
    segs.add(
      _Seg([
        _V3(barTop.x, -hbarHalfW, barTop.z),
        _V3(barTop.x, hbarHalfW, barTop.z),
      ], front: true),
    );

    // ----- KHUNG SỐNG LƯNG + thân -----
    final neck = _headPivot;
    final tank = _V3(0.05, 0, 0.78); // bình xăng/cổ
    final seatF = _V3(-0.20, 0, seatH);
    final seatR = _V3(-0.55, 0, seatH);
    final engine = _V3(0.02, 0, 0.30);
    final rAxle = _V3(rearX, 0, r);
    segs.add(_Seg([neck, tank, seatF, seatR])); // sống lưng trên
    segs.add(_Seg([neck, engine])); // ống xuống máy
    segs.add(_Seg([engine, _V3(-0.15, 0, 0.26), rAxle])); // gắp sau
    segs.add(_Seg([seatR, _V3(-0.62, 0, 0.62), rAxle])); // giảm xóc sau
    segs.add(_Seg([tank, engine])); // thân step-through
    // yên rộng 2 mép
    for (final yo in [-0.12, 0.12]) {
      segs.add(_Seg([_V3(seatF.x, yo, seatF.z), _V3(seatR.x, yo, seatR.z)]));
    }

    // ----- CHI TIẾT cho giống Dream -----
    // chắn bùn TRƯỚC (cung trên bánh trước) — theo cụm lái
    {
      final f = <_V3>[];
      for (int i = 0; i <= 8; i++) {
        final a = math.pi * (0.18 + 0.64 * i / 8);
        f.add(
          _V3(
            frontX + (r + 0.05) * math.cos(a),
            0,
            r + (r + 0.05) * math.sin(a),
          ),
        );
      }
      segs.add(_Seg(f, front: true));
    }
    // đèn pha (vòng tròn trước cổ) — theo cụm lái
    {
      final c = _V3(0.52, 0, 0.80);
      const hr = 0.06;
      final ring = <_V3>[];
      for (int i = 0; i <= 12; i++) {
        final a = i / 12 * 2 * math.pi;
        ring.add(_V3(c.x + hr * math.cos(a), 0, c.z + hr * math.sin(a)));
      }
      segs.add(_Seg(ring, front: true));
    }
    // yếm/sàn step-through (cub)
    segs.add(
      _Seg([_V3(0.40, 0, 0.60), _V3(0.30, 0, 0.30), _V3(0.10, 0, 0.27)]),
    );
    // chắn bùn SAU
    {
      final f = <_V3>[];
      for (int i = 0; i <= 8; i++) {
        final a = math.pi * (0.22 + 0.62 * i / 8);
        f.add(
          _V3(
            rearX + (r + 0.05) * math.cos(a),
            0,
            r + (r + 0.05) * math.sin(a),
          ),
        );
      }
      segs.add(_Seg(f));
    }
    // ống xả (thấp, bên phải)
    segs.add(
      _Seg([
        _V3(0.05, 0.10, 0.22),
        _V3(rearX + 0.12, 0.13, 0.19),
        _V3(rearX, 0.13, 0.21),
      ]),
    );
    // gác-ba-ga / tay vịn sau (chrome) — 2 thanh + ngang
    for (final yo in [-0.13, 0.13]) {
      segs.add(
        _Seg([
          _V3(-0.40, yo, 0.82),
          _V3(-0.66, yo, 0.86),
          _V3(-0.72, yo, 0.80),
        ]),
      );
    }
    segs.add(_Seg([_V3(-0.66, -0.13, 0.86), _V3(-0.66, 0.13, 0.86)]));
    // tay nắm ghi-đông (2 đầu) — theo cụm lái
    segs.add(
      _Seg([
        _V3(0.36, -hbarHalfW, hbarH + 0.05),
        _V3(0.36, -hbarHalfW + 0.06, hbarH + 0.05),
      ], front: true),
    );
    segs.add(
      _Seg([
        _V3(0.36, hbarHalfW - 0.06, hbarH + 0.05),
        _V3(0.36, hbarHalfW, hbarH + 0.05),
      ], front: true),
    );

    // CƠ CẤU A-B-F (đúng thiết kế) — mặt phẳng DỌC song song mặt phẳng tâm xe, 2 bên (±y):
    //   A = tâm bánh sau. B = mỏ khung. Đoạn A-B SONG SONG MẶT ĐƯỜNG (cùng z).
    //   A→F = chân LÒ XO cứng (dài cố định), pivot quanh A. F = bánh con (caster).
    //   XI LANH B→C: C nằm trên thân lò xo ~3/10 tính từ A. Xi lanh duỗi → xoay chân, hạ F xuống đất.
    void leg(double posMm, double sgn) {
      final f = (posMm / 100.0).clamp(0.0, 1.0);
      final yo = sgn * 0.12;
      const ax = rearX, az = r; // A = tâm bánh sau
      const bx = rearX + 0.39,
          bz = r; // B = mỏ khung, AB SONG SONG mặt đường (cùng z=r)
      const lAF = 0.42; // chiều dài chân lò xo A→F
      final th =
          (-8.0 - 24.0 * f) *
          math.pi /
          180.0; // góc cánh tay: thu -8° → duỗi -32°
      final dirx = math.cos(th), dirz = math.sin(th);
      final F = _V3(ax + lAF * dirx, yo, az + lAF * dirz); // bàn chân (caster)
      final C = _V3(
        ax + 0.30 * lAF * dirx,
        yo,
        az + 0.30 * lAF * dirz,
      ); // xi lanh nối ~3/10 từ A
      final A = _V3(ax, yo, az), B = _V3(bx, yo, bz);
      segs.add(_Seg([A, B])); // mỏ khung A-B (song song mặt đường)
      // LÒ XO A→F (helix)
      final pux = -dirz, puz = dirx; // pháp tuyến trong mặt phẳng
      const turns = 9, perTurn = 6;
      final spring = <_V3>[];
      for (int i = 0; i <= turns * perTurn; i++) {
        final s = i / (turns * perTurn);
        final off = 0.024 * math.sin(s * turns * 2 * math.pi);
        spring.add(
          _V3(
            ax + lAF * dirx * s + off * pux,
            yo,
            az + lAF * dirz * s + off * puz,
          ),
        );
      }
      segs.add(_Seg(spring, cyl: true));
      // XI LANH B→C (C ~3/10 thân lò xo) + nét lõi
      segs.add(_Seg([B, C], cyl: true));
      segs.add(_Seg([B, _V3((B.x + C.x) / 2, yo, (B.z + C.z) / 2)], cyl: true));
      // BÁNH CON (caster) tại F — chạm đất khi duỗi hết
      const fr = 0.05;
      final ring = <_V3>[];
      for (int i = 0; i <= 12; i++) {
        final a = i / 12 * 2 * math.pi;
        ring.add(
          _V3(F.x + fr * math.cos(a), yo, (F.z - fr) + fr * math.sin(a)),
        );
      }
      segs.add(_Seg(ring, cyl: true));
    }

    leg(posLmm, -1.0); // TRÁI → -y (mặt phẳng song song)
    leg(posRmm, 1.0); // PHẢI → +y

    return segs;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final segs = _build();
    final cx = size.width / 2, cy = size.height * 0.52;
    final ppm = (size.width / 2.6).clamp(90.0, 220.0);
    const camDist = 3.4, focal = 2.6;

    final rollR = rollDeg * math.pi / 180.0;
    final pitchR = pitchDeg * math.pi / 180.0;
    final steerR = steerDeg * math.pi / 180.0;
    final axis = _steerAxis, pivot = _headPivot;

    Offset? project(_V3 p) {
      var q = p.clone();
      // camera orbit
      q = _rotZ(q, azim);
      q = _rotX(q, elev);
      final depth = camDist - q.y;
      if (depth <= 0.1) return null;
      final s = focal / depth;
      return Offset(cx + s * q.x * ppm, cy - s * (q.z - 0.45) * ppm);
    }

    _V3 transform(_V3 p0, _Seg seg) {
      var p = p0.clone();
      // 1) bánh quay quanh trục bánh (trục y) theo tốc độ
      if (seg.wheel != 0 && seg.wheelCenter != null) {
        final c = seg.wheelCenter!;
        p = _V3(p.x - c.x, p.y - c.y, p.z - c.z);
        p = _rotY(p, wheelSpin);
        p = _V3(p.x + c.x, p.y + c.y, p.z + c.z);
      }
      // 2) cụm lái xoay quanh trục lái nghiêng
      if (seg.front) p = _rotAxis(p, pivot, axis, steerR);
      // 3) tư thế thân xe: roll (x, ĐẢO dấu cho khớp chiều thật) → pitch (y)
      p = _rotX(p, -rollR);
      p = _rotY(p, pitchR);
      return p;
    }

    // ----- lưới mặt đất (mốc không gian) -----
    final gp = Paint()
      ..color = Colors.white12
      ..strokeWidth = 1;
    for (double gx = -1.2; gx <= 1.2001; gx += 0.3) {
      final a = project(_V3(gx, -0.6, 0)), b = project(_V3(gx, 0.6, 0));
      if (a != null && b != null) canvas.drawLine(a, b, gp);
    }
    for (double gy = -0.6; gy <= 0.6001; gy += 0.3) {
      final a = project(_V3(-1.2, gy, 0)), b = project(_V3(1.2, gy, 0));
      if (a != null && b != null) canvas.drawLine(a, b, gp);
    }

    // ----- xe -----
    final bodyP = Paint()
      ..color = Colors.cyanAccent
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    final frontP = Paint()
      ..color = Colors.greenAccent
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    final cylP = Paint()
      ..color = Colors.orangeAccent
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    final wheelP =
        Paint() // BÁNH XE: xám sáng trung tính (không xanh) — mâm/nan hoa mảnh
          ..color = const Color(0xFFC7CED6)
          ..strokeWidth = 1.4
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round;

    Path? buildPath(_Seg seg) {
      final path = Path();
      bool started = false;
      for (final p0 in seg.pts) {
        final o = project(transform(p0, seg));
        if (o == null) {
          started = false;
          continue;
        }
        if (!started) {
          path.moveTo(o.dx, o.dy);
          started = true;
        } else {
          path.lineTo(o.dx, o.dy);
        }
      }
      return started ? path : null;
    }

    // PASS 1: mặt ĐẶC (nền) — tô kín
    for (final seg in segs) {
      if (seg.fillColor == null) continue;
      final path = buildPath(seg);
      if (path == null) continue;
      path.close();
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.fill
          ..color = seg.fillColor!,
      );
    }
    // PASS 2: NÉT khung/chi tiết — vẽ đè lên
    for (final seg in segs) {
      if (seg.fillColor != null) continue;
      final paint = seg.cyl
          ? cylP
          : seg.wheel != 0
          ? wheelP // bánh xe luôn xám trung tính (kể cả bánh trước)
          : (seg.front ? frontP : bodyP);
      final path = buildPath(seg);
      if (path != null) canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _BikePainter old) =>
      old.rollDeg != rollDeg ||
      old.pitchDeg != pitchDeg ||
      old.steerDeg != steerDeg ||
      old.wheelSpin != wheelSpin ||
      old.posLmm != posLmm ||
      old.posRmm != posRmm ||
      old.azim != azim ||
      old.elev != elev;
}
