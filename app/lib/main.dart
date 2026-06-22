import 'dart:convert';
import 'dart:typed_data';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_bluetooth_serial_plus/flutter_bluetooth_serial_plus.dart';
import 'models/telemetry.dart';
import 'models/telemetry_history.dart';
import 'models/system_message.dart';
import 'models/tuning_config.dart';
import 'models/diagnostic_report.dart';
import 'models/arm_response.dart';
import 'screens/dashboard_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/scanner_screen.dart';
import 'screens/graph_screen.dart';
import 'screens/test_list_screen.dart';
import 'screens/bike_sim_screen.dart';
import 'state/test_store.dart';
import 'data/test_scenarios.dart';

void main() => runApp(const MotorbikeBalanceApp());

class MotorbikeBalanceApp extends StatelessWidget {
  const MotorbikeBalanceApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'SmartMotorbike',
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF0D1117),
        colorScheme: const ColorScheme.dark(
          primary: Colors.cyanAccent,
          surface: Color(0xFF161B22),
        ),
        cardColor: const Color(0xFF161B22),
        dividerColor: const Color(0xFF30363D),
        navigationBarTheme: const NavigationBarThemeData(
          backgroundColor: Color(0xFF161B22),
          indicatorColor: Color(0x26FFFFFF),
        ),
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xFF161B22),
          elevation: 0,
          centerTitle: false,
        ),
      ),
      home: const MainScreen(),
    );
  }
}

// ==========================================================
// MÀN HÌNH CHÍNH — quản lý Bluetooth & điều hướng tab
// ==========================================================
class MainScreen extends StatefulWidget {
  const MainScreen({super.key});
  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen> {
  int _tabIndex = 0;

  BluetoothConnection? _conn;
  StreamSubscription<Uint8List>? _dataSub;
  bool _isConnected = false;
  String _devName = '';
  String _buffer = '';
  int _btSession = 0;

  Telemetry _tel = const Telemetry();
  // Mức lỗi gần nhất — để phát hiện THAY ĐỔI và tự ghi vào nhật ký kèm nguyên nhân.
  FaultLevel _lastFaultLevel = FaultLevel.ok;
  TuningConfig? _cfg;
  // Firmware mặc định boot ở MODE_AUTO → app mở app/kết nối phải đồng bộ AUTO.
  // Trước đây init = false (MANUAL) gây hiểu nhầm: xe đang AUTO mà app hiện MANUAL.
  // Giá trị này sẽ tự đồng bộ lại từ telemetry mỗi 200ms (xem _onData).
  bool _isAutoMode = false;

  // Mode toggle blackout — sau khi user gạt switch, bỏ qua sync từ telemetry
  // trong 1.5s để tránh race condition (firmware chưa kịp đổi state, telemetry
  // vẫn báo state cũ làm switch flip ngược lại).
  DateTime? _lastModeToggleAt;
  static const _modeToggleBlackoutMs = 1500;

  // History buffer: rolling 30s cho chart + trip log full
  // cho CSV export. Tự tích lũy mỗi khi nhận telemetry hợp lệ.
  final TelemetryHistory _history = TelemetryHistory();

  // Test module store (persisted qua SharedPreferences) — load() ở initState.
  final TestStore _testingStore = TestStore(namespace: 'testing');

  // Lịch sử thông điệp SYS / ACK (mới nhất ở index 0, tối đa 30)
  final List<SystemMessage> _sysMessages = [];
  // Thông điệp banner tạm thời — tự ẩn sau 5s
  SystemMessage? _bannerMsg;
  Timer? _bannerTimer;

  // Stale data: thời điểm gói DATA hợp lệ gần nhất. Nếu > 1500ms không có gói
  // (mặc dù BT vẫn connect) → app warning trên UI.
  DateTime? _lastDataAt;
  Timer? _staleCheckTimer;
  bool _staleWarn = false;

  // ── Diagnostic & ARM (firmware ESP32_Ce) ──────────────
  // Tích lũy multi-line `DIAG,...` giữa `DIAG,BEGIN` và `DIAG,END`.
  final List<String> _diagLines = [];
  bool _inDiagBlock = false;
  // Báo cáo chẩn đoán gần nhất (null khi chưa có). Đẩy xuống Dashboard
  // để Safety panel hiển thị reason + degraded parts.
  DiagnosticReport? _latestDiag;
  ArmResponse? _latestArmResponse;

  @override
  void initState() {
    super.initState();
    // Load test results từ SharedPreferences (async, không block UI)
    _testingStore.load();
    // Stale data watchdog 500ms.
    _staleCheckTimer = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (!mounted) return;
      if (!_isConnected || _lastDataAt == null) {
        if (_staleWarn) setState(() => _staleWarn = false);
        return;
      }
      final stale =
          DateTime.now().difference(_lastDataAt!).inMilliseconds > 1500;
      if (stale != _staleWarn) {
        setState(() {
          _staleWarn = stale;
          if (stale) {
            // Banner-ize 1 lần, kèm vào SYS history.
            final m = SystemMessage.sys(
              'TÍN HIỆU TRỄ - không nhận telemetry > 1.5s. Kiểm tra ESP32.',
            );
            _bannerMsg = m;
            _sysMessages.insert(0, m);
            while (_sysMessages.length > 30) {
              _sysMessages.removeLast();
            }
            _bannerTimer?.cancel();
            _bannerTimer = Timer(const Duration(seconds: 5), () {
              if (mounted) setState(() => _bannerMsg = null);
            });
          }
        });
      }
    });
  }

  @override
  void dispose() {
    _bannerTimer?.cancel();
    _staleCheckTimer?.cancel();
    _dataSub?.cancel();
    _conn?.dispose();
    _history.dispose();
    _testingStore.dispose();
    super.dispose();
  }

  void _pushSysMessage(String text, {bool banner = false}) {
    if (!mounted) return;
    final m = SystemMessage.sys(text);
    setState(() {
      if (banner) _bannerMsg = m;
      _sysMessages.insert(0, m);
      while (_sysMessages.length > 30) {
        _sysMessages.removeLast();
      }
    });
    if (banner) {
      _bannerTimer?.cancel();
      _bannerTimer = Timer(const Duration(seconds: 5), () {
        if (mounted) setState(() => _bannerMsg = null);
      });
    }
  }

  Future<void> _markBtDisconnected(String reason) {
    final wasConnected = _isConnected;
    final sub = _dataSub;
    _dataSub = null;
    if (sub != null) unawaited(sub.cancel());
    try {
      _conn?.dispose();
    } catch (_) {}
    _conn = null;
    _buffer = '';
    _inDiagBlock = false;
    _diagLines.clear();
    _lastDataAt = null;
    if (!mounted) return Future.value();
    setState(() {
      _isConnected = false;
      _devName = reason.isEmpty ? '' : 'MẤT KẾT NỐI';
      _staleWarn = false;
    });
    if (reason.isNotEmpty) {
      debugPrint('🔌 [BT] DISCONNECT: $reason (wasConnected=$wasConnected)');
    }
    if (wasConnected && reason.isNotEmpty) {
      _pushSysMessage('BT_DISCONNECT: $reason', banner: true);
    }
    return Future.value();
  }

  // ── Quét & Kết nối ──────────────────────────────────────

  Future<void> _openScanner() async {
    final enabled = await FlutterBluetoothSerial.instance.requestEnable();
    if (enabled != true || !mounted) return;
    final device = await Navigator.push<BluetoothDevice>(
      context,
      MaterialPageRoute(builder: (_) => const ScannerScreen()),
    );
    if (device != null) _connect(device);
  }

  void _connect(BluetoothDevice device) async {
    final session = ++_btSession;
    await _markBtDisconnected('');
    if (!mounted) return;
    setState(() => _devName = 'ĐANG KẾT NỐI...');
    try {
      final conn = await BluetoothConnection.toAddress(device.address);
      if (!mounted || session != _btSession) {
        conn.dispose();
        return;
      }
      setState(() {
        _conn = conn;
        _isConnected = true;
        _devName = device.name ?? device.address;
      });
      debugPrint('🔵 [BT] CONNECTED: ${device.name ?? device.address}');
      _pushSysMessage('BT_CONNECTED: ${device.name ?? device.address}');
      _dataSub = conn.input!.listen(
        _onData,
        onDone: () {
          if (session == _btSession) {
            _markBtDisconnected('remote closed stream');
          }
        },
        onError: (Object e, StackTrace st) {
          if (session == _btSession) {
            _markBtDisconnected('stream error: $e');
          }
        },
        cancelOnError: true,
      );
      sendCmd('GET:1');
    } catch (e) {
      final msg = _btConnectErrorMessage(e);
      debugPrint('🔴 [BT] CONNECT FAILED: $e');
      if (!mounted || session != _btSession) return;
      setState(() {
        _isConnected = false;
        _devName = 'LỖI KẾT NỐI';
      });
      _pushSysMessage('BT_CONNECT_FAIL: $msg', banner: true);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    }
  }

  String _btConnectErrorMessage(Object e) {
    final raw = e.toString();
    if (raw.contains('BluetoothSocket') || raw.contains('connect_error')) {
      return 'Kết nối Bluetooth thất bại. Hãy quên pair ESP cũ trên điện thoại, quét lại SmartMotorbike mới, và chắc ESP32 đã nạp firmware + đang bật SPP.';
    }
    return 'Kết nối Bluetooth thất bại: ${raw.split('\n').first}';
  }

  void _disconnect() {
    _btSession++;
    unawaited(_conn?.close());
    unawaited(_markBtDisconnected('user disconnect'));
  }

  // ── Nhận dữ liệu từ ESP32 ──────────────────────────────
  // Giao thức hiện tại giữ APPEND-ONLY: DATA có 62 phần tử (0..61).
  // 0 DATA; 1..39 là telemetry/safety/ToF; 40..49 là nhóm legacy/compat;
  // 50..54 estimator/turn assist; 55..61 thời gian, tốc độ lọc và trạng thái AUTO.
  // Không xoá/đổi thứ tự field nếu chưa làm protocol mới có version.
  // CFG append-only: 17 trường gốc + 18..21 nấc tốc độ + 22..28 độ nhạy cua.
  //   ...APPEND 18 stand,19 liftStart,20 liftEnd,21 lowerStart (km/h ngưỡng nấc AUTO) — app cũ bỏ qua.
  // DIAG,BEGIN  /  DIAG,<cat>,<name>,...  /  DIAG,END  ← multi-line từ ESP32_Ce
  // ARM,OK  /  ARM,FAIL,count=N,reason1,...  /  ARM,DISARMED

  void _onData(Uint8List data) {
    // Gói DATA mở rộng dài hơn bản cũ, giữ buffer rộng hơn nhưng vẫn chặn rác.
    if (_buffer.length > 4096) _buffer = '';

    try {
      _buffer += ascii.decode(data, allowInvalid: true);
    } catch (_) {
      _buffer = '';
      return;
    }

    if (!_buffer.contains('\n')) return;

    final lines = _buffer.split('\n');
    Telemetry? latest;
    TuningConfig? latestConfig;
    DiagnosticReport? newDiag;
    ArmResponse? newArm;
    bool ackModeManual = false;
    bool ackModeAuto = false;
    final List<SystemMessage> newMsgs = [];
    for (int i = 0; i < lines.length - 1; i++) {
      final line = lines[i].trim();
      if (line.isEmpty) continue;
      // Log mọi dòng KHÔNG phải telemetry (DATA) ra console để debug qua USB.
      if (!line.startsWith('DATA,')) debugPrint('📩 [BT RX] $line');

      // 1) Khung DIAG multi-line: tích lũy giữa BEGIN/END.
      if (line == 'DIAG,BEGIN') {
        _inDiagBlock = true;
        _diagLines.clear();
        _diagLines.add(line);
        continue;
      }
      if (_inDiagBlock) {
        _diagLines.add(line);
        if (line == 'DIAG,END') {
          newDiag = DiagnosticReport.buildFromLines(_diagLines);
          _diagLines.clear();
          _inDiagBlock = false;
        }
        continue;
      }

      // 2) ARM,...  (1 dòng đứng độc lập, không bọc trong DIAG)
      if (line.startsWith('ARM,')) {
        final arm = ArmResponse.tryParse(line);
        if (arm != null) {
          newArm = arm;
          final summary = arm.summary;
          if (summary.isNotEmpty) {
            newMsgs.add(SystemMessage.sys(summary));
          }
        }
        continue;
      }

      // 3) Khung cũ.
      if (line.startsWith('DATA,')) {
        final parsed = Telemetry.tryParseCsv(line.split(','));
        if (parsed != null) {
          latest = parsed;
        } else {
          newMsgs.add(SystemMessage.sys('DATA_PARSE_ERR'));
        }
      } else if (line.startsWith('CFG,')) {
        try {
          latestConfig = TuningConfig.fromCsv(line.split(','));
        } catch (_) {
          newMsgs.add(SystemMessage.sys('CFG_PARSE_ERR'));
        }
      } else if (line.startsWith('SYS:')) {
        newMsgs.add(SystemMessage.sys(line.substring(4)));
      } else if (line.startsWith('ACK:')) {
        final ack = line.substring(4);
        if (ack.startsWith('MOD_MANUAL')) ackModeManual = true;
        if (ack.startsWith('MOD_AUTO') ||
            ack.startsWith('MOD_DENIED_SAFE_BOOT') ||
            ack.startsWith('MANUAL_DENIED_SAFE_BOOT')) {
          ackModeAuto = true;
        }
        newMsgs.add(SystemMessage.ack(ack));
      }
    }
    _buffer = lines.last;

    if (!mounted) return;
    if (latest == null &&
        latestConfig == null &&
        newDiag == null &&
        newArm == null &&
        newMsgs.isEmpty) {
      return;
    }

    setState(() {
      if (latestConfig != null) {
        _cfg = latestConfig;
      }
      if (newDiag != null) {
        _latestDiag = newDiag;
      }
      if (newArm != null) {
        _latestArmResponse = newArm;
      }
      if (ackModeManual) {
        _isAutoMode = false;
        _lastModeToggleAt = DateTime.now();
      } else if (ackModeAuto) {
        _isAutoMode = true;
        _lastModeToggleAt = DateTime.now();
      }
      if (latest != null) {
        _tel = latest;
        _lastDataAt = DateTime.now();
        if (_staleWarn) _staleWarn = false;
        // Sync mode carefully. Manual is a user-held service mode; do not flip
        // the UI back to AUTO just because telemetry briefly reports HOMING,
        // BALANCE, or an AI overlay while a jog command is being tested.
        final canSync =
            _lastModeToggleAt == null ||
            DateTime.now().difference(_lastModeToggleAt!).inMilliseconds >
                _modeToggleBlackoutMs;
        if (canSync) {
          // Manual = chế độ DEV người dùng giữ chủ động. Firmware giờ luôn vào +
          // ở lại Manual kể cả khi có lỗi (bypass), nên CHỈ rời Manual khi MẤT ARM
          // thật (disarm). KHÔNG lật về Auto chỉ vì faultLevel/SHUTDOWN/SAFE_BOOT —
          // đó từng là nguyên nhân "bấm Manual lại tự về Auto".
          _isAutoMode = latest.sysMode != 'MANUAL' && latest.autoMode;
        }
        // Tự GHI NHẬT KÝ khi MỨC LỖI thay đổi — để mọi lỗi (kể cả lỗi suy ra từ
        // telemetry) đều xuất hiện trong nhật ký kèm nguyên nhân, bấm xem chi tiết.
        if (latest.faultLevel != _lastFaultLevel) {
          _lastFaultLevel = latest.faultLevel;
          final lvl = latest.faultLevel;
          final SystemMessage fm;
          if (lvl == FaultLevel.ok) {
            fm = SystemMessage.custom(
              'Hệ thống trở lại bình thường',
              SystemMessageType.info,
            );
          } else {
            final rsn = latest.faultReason.isEmpty
                ? 'không rõ'
                : latest.faultReason;
            final severe = lvl == FaultLevel.fault || lvl == FaultLevel.limp;
            fm = SystemMessage.custom(
              '${lvl.displayLabel}: $rsn',
              severe ? SystemMessageType.fault : SystemMessageType.warning,
            );
          }
          newMsgs.add(fm);
        }
        // Tích lũy vào history cho chart + CSV. KHÔNG add khi
        // disconnect — sample ngoài session có thể nhiễu trip log.
        _history.add(latest);
      }
      for (final m in newMsgs) {
        _sysMessages.insert(0, m);
      }
      while (_sysMessages.length > 30) {
        _sysMessages.removeLast();
      }
      // Banner ưu tiên hiện thông điệp KHÔNG phải ACK (ACK quá thường xuyên)
      final banner = newMsgs
          .where((m) => m.type != SystemMessageType.ack)
          .toList();
      if (banner.isNotEmpty) {
        _bannerMsg = banner.first;
        _bannerTimer?.cancel();
        _bannerTimer = Timer(const Duration(seconds: 5), () {
          if (mounted) setState(() => _bannerMsg = null);
        });
      }
    });
  }

  void _clearMessages() {
    setState(() {
      _sysMessages.clear();
      _bannerMsg = null;
      _bannerTimer?.cancel();
    });
  }

  // Mở nhật ký hệ thống từ AppBar (dùng được ở mọi tab, kể cả khi mất kết nối).
  void _openSysLog() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF0D1117),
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
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 8),
                  decoration: BoxDecoration(
                    color: const Color(0xFF30363D),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  controller: scrollCtrl,
                  child: SysLogPanel(
                    messages: _sysMessages,
                    onClear: () {
                      _clearMessages();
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

  // ── Gửi lệnh xuống ESP32 ───────────────────────────────
  // Giao thức gửi: CMD:VALUE\n  (ví dụ: "KP:1.5\n", "CLU:1\n")

  void sendCmd(String cmd) {
    if (_conn == null || !_isConnected) return;
    try {
      _conn!.output.add(utf8.encode('$cmd\n'));
      // CHỈ coi LỖI thật (sink đã đóng) là mất kết nối. KHÔNG tự ngắt chỉ vì
      // allSent chậm: jog heartbeat 150ms + telemetry stream làm buffer SPP dồn
      // lại (backpressure) là bình thường, không phải rớt sóng. Trước đây timeout
      // 1.5s ở đây gây dương tính giả → app tự cắt kết nối khi tải nặng.
      // Rớt thật đã được input.listen onDone/onError bắt riêng.
      unawaited(
        _conn!.output.allSent.catchError((Object e) {
          _markBtDisconnected('tx error: $e');
        }),
      );
    } catch (e) {
      unawaited(_markBtDisconnected('tx exception: $e'));
    }
  }

  void _toggleMode(bool auto) {
    setState(() {
      _isAutoMode = auto;
      // Đánh dấu thời điểm toggle để khóa sync mode từ telemetry trong 1.5s.
      // Tránh race: firmware chưa kịp đổi state, telemetry cũ vẫn báo state
      // cũ (vd "STANDBY") làm sysMode!='MANUAL' → switch tự flip về AUTO.
      _lastModeToggleAt = DateTime.now();
    });
    sendCmd('MOD:${auto ? 1 : 0}');
  }

  // ── Build ────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'SMARTMOTORBIKE',
          style: TextStyle(
            fontWeight: FontWeight.bold,
            letterSpacing: 2,
            fontSize: 15,
          ),
        ),
        actions: [
          _LogAppBarAction(messages: _sysMessages, onTap: _openSysLog),
          _BtBadge(isConnected: _isConnected, name: _devName),
          _isConnected
              ? IconButton(
                  icon: const Icon(
                    Icons.bluetooth_disabled,
                    color: Colors.redAccent,
                    size: 22,
                  ),
                  tooltip: 'Ngắt kết nối',
                  onPressed: _disconnect,
                )
              : IconButton(
                  icon: const Icon(Icons.bluetooth_searching, size: 22),
                  tooltip: 'Tìm thiết bị',
                  onPressed: _openScanner,
                ),
          const SizedBox(width: 4),
        ],
      ),
      body: switch (_tabIndex) {
        0 => DashboardScreen(
          telemetry: _tel,
          isAutoMode: _isAutoMode,
          isConnected: _isConnected,
          onToggleMode: _toggleMode,
          onSend: sendCmd,
          sysMessages: _sysMessages,
          bannerMsg: _bannerMsg,
          onClearMessages: _clearMessages,
          latestDiag: _latestDiag,
          latestArmResponse: _latestArmResponse,
        ),
        1 => GraphScreen(
          history: _history,
          isConnected: _isConnected,
          isAutoMode: _isAutoMode,
          currentTelemetry: _tel,
          onToggleMode: _toggleMode,
          onSend: sendCmd,
        ),
        2 => TestListScreen(
          store: _testingStore,
          history: _history,
          currentTelemetry: _tel,
          btDevice: _devName,
          isConnected: _isConnected,
          isAutoMode: _isAutoMode,
          onToggleMode: _toggleMode,
          onSend: sendCmd,
          scenarios: kTestScenarios,
          screenTitle: 'THỰC NGHIỆM / TESTING',
          guideTitle: 'Bộ thí nghiệm T00–T10 (khớp hệ thống hiện tại)',
          guideText:
              'Bấm vào từng bài → làm theo hướng dẫn → bấm GHI để thu dữ liệu (có biểu đồ thời gian thực) → DỪNG → xuất PDF + CSV RIÊNG cho bài đó. CSV kéo sang máy để vẽ biểu đồ chi tiết.',
          reportTitle: 'BIÊN BẢN THỰC NGHIỆM SMARTMOTORBIKE',
          reportNote:
              'Sinh tự động bởi SmartMotorbike App - dùng PDF này làm biên bản thực nghiệm, kèm checklist, số liệu đo, snapshot và đồ thị telemetry.',
        ),
        3 => BikeSimScreen(
          telemetry: _tel,
          isConnected: _isConnected,
          isAutoMode: _isAutoMode,
          onToggleMode: _toggleMode,
          onSend: sendCmd,
        ),
        _ => SettingsScreen(
          isConnected: _isConnected,
          onSend: sendCmd,
          config: _cfg,
          onGoToControl: () => setState(() => _tabIndex = 0),
        ),
      },
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tabIndex,
        onDestinationSelected: (i) => setState(() => _tabIndex = i),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.dashboard_outlined),
            selectedIcon: Icon(Icons.dashboard, color: Colors.cyanAccent),
            label: 'Điều Khiển',
          ),
          NavigationDestination(
            icon: Icon(Icons.show_chart_outlined),
            selectedIcon: Icon(Icons.show_chart, color: Colors.cyanAccent),
            label: 'Đồ Thị',
          ),
          NavigationDestination(
            icon: Icon(Icons.science_outlined),
            selectedIcon: Icon(Icons.science, color: Colors.cyanAccent),
            label: 'Testing',
          ),
          NavigationDestination(
            icon: Icon(Icons.threed_rotation_outlined),
            selectedIcon: Icon(Icons.threed_rotation, color: Colors.cyanAccent),
            label: 'Mô Phỏng',
          ),
          NavigationDestination(
            icon: Icon(Icons.tune_outlined),
            selectedIcon: Icon(Icons.tune, color: Colors.cyanAccent),
            label: 'Cài Đặt',
          ),
        ],
      ),
    );
  }
}

// Nút NHẬT KÝ trên AppBar — luôn hiển thị ở mọi tab, kèm badge đếm lỗi/cảnh báo.
class _LogAppBarAction extends StatelessWidget {
  final List<SystemMessage> messages;
  final VoidCallback onTap;
  const _LogAppBarAction({required this.messages, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final faults = messages
        .where((m) => m.type == SystemMessageType.fault)
        .length;
    final warns = messages
        .where((m) => m.type == SystemMessageType.warning)
        .length;
    final count = faults + warns;
    final badgeColor = faults > 0 ? Colors.redAccent : Colors.orangeAccent;

    return Stack(
      alignment: Alignment.center,
      children: [
        IconButton(
          icon: const Icon(Icons.receipt_long, size: 22),
          tooltip: 'Nhật ký hệ thống',
          onPressed: onTap,
        ),
        if (count > 0)
          Positioned(
            right: 4,
            top: 6,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
              constraints: const BoxConstraints(minWidth: 15),
              decoration: BoxDecoration(
                color: badgeColor,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                count > 99 ? '99+' : '$count',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Colors.black,
                  fontSize: 9,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

// Badge hiển thị trạng thái kết nối Bluetooth trên AppBar
class _BtBadge extends StatelessWidget {
  final bool isConnected;
  final String name;
  const _BtBadge({required this.isConnected, required this.name});

  @override
  Widget build(BuildContext context) {
    final color = isConnected ? Colors.greenAccent : Colors.redAccent;
    return Center(
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 4),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: color.withValues(alpha: 0.5)),
        ),
        child: Text(
          isConnected ? '● $name' : '○ OFFLINE',
          style: TextStyle(
            color: color,
            fontSize: 11,
            fontWeight: FontWeight.bold,
          ),
        ),
      ),
    );
  }
}
