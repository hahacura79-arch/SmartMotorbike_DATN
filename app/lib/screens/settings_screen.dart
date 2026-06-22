import 'package:flutter/material.dart';
import '../models/tuning_config.dart';

class SettingsScreen extends StatefulWidget {
  final bool isConnected;
  final void Function(String) onSend;
  final TuningConfig? config;
  final VoidCallback? onGoToControl;

  const SettingsScreen({
    super.key,
    required this.isConnected,
    required this.onSend,
    this.config,
    this.onGoToControl,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final Map<String, TextEditingController> _ctrl = {
    'VST': TextEditingController(),
    'VLS': TextEditingController(),
    'VLE': TextEditingController(),
    'VLO': TextEditingController(),
    'SCA': TextEditingController(),
    'TAD': TextEditingController(),
    'TLG': TextEditingController(),
    'TLM': TextEditingController(),
    'TPG': TextEditingController(),
    'TPM': TextEditingController(),
    'TAM': TextEditingController(),
    'RL': TextEditingController(),
    'SP': TextEditingController(),
    'KP': TextEditingController(),
    'KD': TextEditingController(),
    'PLm': TextEditingController(),
    'PLM': TextEditingController(),
    'PRm': TextEditingController(),
    'PRM': TextEditingController(),
  };

  TuningConfig? _shownConfig;

  @override
  void initState() {
    super.initState();
    _applyConfig(widget.config);
  }

  @override
  void didUpdateWidget(covariant SettingsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.config, _shownConfig)) {
      _applyConfig(widget.config);
    }
  }

  @override
  void dispose() {
    for (final c in _ctrl.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _applyConfig(TuningConfig? c) {
    if (c == null) return;
    _shownConfig = c;
    _ctrl['VST']!.text = c.standKmh.toStringAsFixed(1);
    _ctrl['VLS']!.text = c.liftStartKmh.toStringAsFixed(1);
    _ctrl['VLE']!.text = c.liftEndKmh.toStringAsFixed(1);
    _ctrl['VLO']!.text = c.lowerStartKmh.toStringAsFixed(1);
    _ctrl['SCA']!.text = c.steerCenterAngleDeg.toStringAsFixed(1);
    _ctrl['TAD']!.text = c.turnAngleDeadDeg.toStringAsFixed(1);
    _ctrl['TLG']!.text = c.turnLiftGainMmDeg.toStringAsFixed(2);
    _ctrl['TLM']!.text = c.turnLiftMaxMm.toStringAsFixed(1);
    _ctrl['TPG']!.text = c.turnPushGainMmDeg.toStringAsFixed(2);
    _ctrl['TPM']!.text = c.turnPushMaxMm.toStringAsFixed(1);
    _ctrl['TAM']!.text = c.turnAssistMaxKmh.toStringAsFixed(1);
    _ctrl['RL']!.text = c.rollMax.toStringAsFixed(2);
    _ctrl['KP']!.text = c.kp.toStringAsFixed(2);
    _ctrl['KD']!.text = c.kd.toStringAsFixed(2);
    _ctrl['SP']!.text = c.cylMaxPwm.toString();
    _ctrl['PLm']!.text = c.potLMinRaw.toString();
    _ctrl['PLM']!.text = c.potLMaxRaw.toString();
    _ctrl['PRm']!.text = c.potRMinRaw.toString();
    _ctrl['PRM']!.text = c.potRMaxRaw.toString();
  }

  void _snack(String msg, {int sec = 1}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        duration: Duration(seconds: sec),
      ),
    );
  }

  bool _ensureConnected() {
    if (widget.isConnected) return true;
    _snack('Chưa kết nối Bluetooth');
    return false;
  }

  void _send(String cmd) {
    if (!_ensureConnected()) return;
    widget.onSend(cmd);
  }

  void _sendGroup(List<String> cmds, String label) {
    if (!_ensureConnected()) return;
    int sent = 0;
    for (final cmd in cmds) {
      final value = _ctrl[cmd]!.text.trim();
      if (value.isEmpty) continue;
      widget.onSend('$cmd:$value');
      sent++;
    }
    _snack(sent == 0 ? 'Chưa có giá trị để gửi' : 'Đã gửi $label ($sent biến)');
  }

  void _sendSpeedThresholds() {
    if (!_ensureConnected()) return;
    double? valueOf(String key) =>
        double.tryParse(_ctrl[key]!.text.trim().replaceAll(',', '.'));
    final vst = valueOf('VST');
    final vls = valueOf('VLS');
    final vle = valueOf('VLE');
    final vlo = valueOf('VLO');
    if (vst == null || vls == null || vle == null || vlo == null) {
      _snack('Bốn ngưỡng tốc độ phải là số hợp lệ', sec: 2);
      return;
    }
    if (vst < 0 || !(vst < vls && vls < vle && vlo >= vle)) {
      _snack('Cần thỏa VST < VLS < VLE và VLO ≥ VLE', sec: 3);
      return;
    }
    _sendGroup(const ['VST', 'VLS', 'VLE', 'VLO'], 'ngưỡng nấc');
  }

  Future<void> _confirmCalibration({
    required String title,
    required String command,
    required String instruction,
  }) async {
    if (!_ensureConnected()) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xFF161B22),
        title: Text(title, style: const TextStyle(color: Colors.white)),
        content: Text(
          instruction,
          style: const TextStyle(color: Colors.white70, height: 1.35),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('HỦY'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text(
              'XÁC NHẬN',
              style: TextStyle(
                color: Colors.cyanAccent,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );
    if (!mounted || ok != true) return;
    widget.onSend(command);
    _snack('Đã gửi $command', sec: 2);
  }

  void _showInfo(String cmd) {
    final info = _kParamInfo[cmd];
    if (info == null) return;
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: const Color(0xFF161B22),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        titlePadding: const EdgeInsets.fromLTRB(20, 16, 12, 4),
        contentPadding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
        title: Row(
          children: [
            const Icon(Icons.info_outline, color: Colors.cyanAccent, size: 18),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                info.title,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _InfoBlock(label: 'Là gì', text: info.what),
            const SizedBox(height: 10),
            _InfoBlock(label: 'Chỉnh thế nào', text: info.howTo),
            const SizedBox(height: 10),
            _InfoBlock(
              label: info.rangeLabel,
              text: info.range,
              color: Colors.greenAccent,
            ),
            if (info.warn != null) ...[
              const SizedBox(height: 10),
              _InfoBlock(
                label: 'Lưu ý',
                text: info.warn!,
                color: Colors.orangeAccent,
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text(
              'ĐÓNG',
              style: TextStyle(color: Colors.cyanAccent),
            ),
          ),
        ],
      ),
    );
  }

  void _confirmReset() {
    showDialog(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: const Color(0xFF161B22),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        title: const Text(
          'Reset cấu hình?',
          style: TextStyle(color: Colors.white),
        ),
        content: const Text(
          'Lệnh RST:1 đưa các tham số firmware SmartMotorbike về mặc định rồi lưu lại NVS. Đây không phải lệnh khởi động lại ESP32.',
          style: TextStyle(color: Colors.grey),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('HỦY'),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              _send('RST:1');
              widget.onGoToControl?.call();
            },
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
  }

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Header(
            isConnected: widget.isConnected,
            hasConfig: widget.config != null,
            onRead: () => _send('GET:1'),
            onSave: () => _send('SAV:1'),
            onReadInfo: () => _showInfo('READ'),
            onSaveInfo: () => _showInfo('SAVE'),
          ),
          const SizedBox(height: 10),
          // ===== THÔNG SỐ ĐANG ĐƯỢC FIRMWARE SMARTMOTORBIKE SỬ DỤNG =====
          _Section(
            title: 'TỰ ĐỘNG — NÂNG/HẠ CHÂN THEO TỐC ĐỘ',
            icon: Icons.stairs,
            color: Colors.tealAccent,
            child: Column(
              children: [
                _row([
                  _field('VST', 'còn hạ chân'),
                  _field('VLS', 'bắt đầu rút'),
                ]),
                const SizedBox(height: 8),
                _row([
                  _field('VLE', 'rút gần hết'),
                  _field('VLO', 'bắt đầu hạ'),
                ]),
                const SizedBox(height: 8),
                const _LegacyHint(
                  'Xe chạy rất chậm thì chân hạ để đỡ xe. Khi tăng tốc từ VLS đến VLE, chân rút dần lên. '
                  'Khi giảm tốc xuống dưới VLO, chân bắt đầu hạ xuống để chuẩn bị đỡ xe. Cần VST < VLS < VLE và VLO ≥ VLE.',
                ),
                const SizedBox(height: 12),
                _SendButton(
                  label: 'GỬI NGƯỠNG NẤC',
                  icon: Icons.send,
                  color: Colors.tealAccent,
                  onPressed: _sendSpeedThresholds,
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          _Section(
            title: 'TỰ ĐỘNG — CUA / NHẠY LÁI',
            icon: Icons.turn_slight_right,
            color: Colors.lightBlueAccent,
            child: Column(
              children: [
                _row([
                  _field('SCA', 'nhận rẽ từ ± độ'),
                  _field('TAD', 'trễ chân đổi'),
                ]),
                const SizedBox(height: 8),
                _row([
                  _field('TLG', 'rút trong mm/độ'),
                  _field('TLM', 'rút trong tối đa'),
                ]),
                const SizedBox(height: 8),
                _row([
                  _field('TPG', 'đẩy ngoài mm/độ'),
                  _field('TPM', 'đẩy ngoài tối đa'),
                ]),
                const SizedBox(height: 8),
                _row([_field('TAM', 'trợ cua dưới km/h'), const SizedBox()]),
                const SizedBox(height: 8),
                const _LegacyHint(
                  'Khi bẻ lái đủ lớn, chân phía trong cua rút lên và chân phía ngoài cua đẩy xuống. '
                  'SCA quyết định lúc nào được xem là đang rẽ; TAD tránh chân nhúc nhích khi chỉ xoay lái rất ít.',
                ),
                const SizedBox(height: 12),
                _SendButton(
                  label: 'GỬI ĐỘ NHẠY CUA',
                  icon: Icons.send,
                  color: Colors.lightBlueAccent,
                  onPressed: () => _sendGroup(const [
                    'SCA',
                    'TAD',
                    'TLG',
                    'TLM',
                    'TPG',
                    'TPM',
                    'TAM',
                  ], 'độ nhạy cua'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          _Section(
            title: 'AN TOÀN — NGHIÊNG NGANG',
            icon: Icons.shield_outlined,
            color: Colors.orangeAccent,
            child: Column(
              children: [
                _row([_field('RL', 'nghiêng tối đa °'), const SizedBox()]),
                const SizedBox(height: 12),
                _SendButton(
                  label: 'GỬI GIỚI HẠN NGHIÊNG',
                  icon: Icons.send,
                  color: Colors.orangeAccent,
                  onPressed: () => _sendGroup(const ['RL'], 'giới hạn nghiêng'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          _Section(
            title: 'CÂN BẰNG — ĐỘ MẠNH / ĐỘ HÃM',
            icon: Icons.auto_graph,
            color: Colors.pinkAccent,
            child: Column(
              children: [
                _row([_field('KP', 'kéo thẳng'), _field('KD', 'hãm rung')]),
                const SizedBox(height: 8),
                const _LegacyHint(
                  'Đã ẩn KI: firmware cân bằng hiện chỉ dùng KP/KD, để KI trên app dễ làm tune nhầm.',
                ),
                const SizedBox(height: 12),
                _SendButton(
                  label: 'GỬI KP/KD CÂN BẰNG',
                  icon: Icons.send,
                  color: Colors.pinkAccent,
                  onPressed: () => _sendGroup(const ['KP', 'KD'], 'KP/KD'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          _Section(
            title: 'XI-LANH & CĂN BIẾN TRỞ',
            icon: Icons.straighten,
            color: Colors.greenAccent,
            child: Column(
              children: [
                _row([_field('SP', 'PWM max'), const SizedBox()]),
                const SizedBox(height: 8),
                _row([
                  _field('PLm', 'trái rút hết'),
                  _field('PLM', 'trái duỗi hết'),
                ]),
                const SizedBox(height: 8),
                _row([
                  _field('PRm', 'phải rút hết'),
                  _field('PRM', 'phải duỗi hết'),
                ]),
                const SizedBox(height: 12),
                _SendButton(
                  label: 'GỬI XI-LANH & BIẾN TRỞ',
                  icon: Icons.send,
                  color: Colors.greenAccent,
                  onPressed: () => _sendGroup(const [
                    'SP',
                    'PLm',
                    'PLM',
                    'PRm',
                    'PRM',
                  ], 'xi-lanh & calib'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          _Section(
            title: 'HIỆU CHỈNH TƯ THẾ VÀ GÓC LÁI',
            icon: Icons.explore_outlined,
            color: Colors.amberAccent,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const _LegacyHint(
                  'Thực hiện theo thứ tự: đặt xe thẳng và tay lái ở giữa → ZERO GÓC → TÂM LÁI → '
                  'xoay hết trái → HẾT TRÁI → xoay hết phải → HẾT PHẢI. Firmware tự tính hệ số hai chiều và lưu NVS.',
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: _ActionButton(
                        label: 'ZERO GÓC',
                        icon: Icons.center_focus_strong,
                        color: Colors.blueGrey,
                        onPressed: () => _confirmCalibration(
                          title: 'Đặt mốc tư thế thẳng',
                          command: 'AZER:1',
                          instruction:
                              'Đặt xe thẳng, đứng yên trên nền phẳng và giữ tay lái ở giữa. Lệnh này đặt mốc nghiêng thân, góc lái và góc chúi hiện tại về 0°.',
                        ),
                        onInfo: () => _showInfo('AZER'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _ActionButton(
                        label: 'TÂM LÁI',
                        icon: Icons.align_horizontal_center,
                        color: Colors.teal,
                        onPressed: () => _confirmCalibration(
                          title: 'Ghi nhận vị trí giữa tay lái',
                          command: 'SCM:1',
                          instruction:
                              'Giữ tay lái đúng vị trí giữa và xe đứng yên. Firmware sẽ lưu tín hiệu hiện tại làm mốc góc lái 0°.',
                        ),
                        onInfo: () => _showInfo('SCM'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: _ActionButton(
                        label: 'HẾT TRÁI',
                        icon: Icons.turn_left,
                        color: Colors.orange.shade800,
                        onPressed: () => _confirmCalibration(
                          title: 'Ghi nhận giới hạn lái trái',
                          command: 'ASL:1',
                          instruction:
                              'Xoay tay lái hết sang trái, giữ yên rồi xác nhận. Đây là bước thứ ba của quy trình hiệu chỉnh góc lái.',
                        ),
                        onInfo: () => _showInfo('ASL'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _ActionButton(
                        label: 'HẾT PHẢI',
                        icon: Icons.turn_right,
                        color: Colors.cyan.shade800,
                        onPressed: () => _confirmCalibration(
                          title: 'Ghi nhận giới hạn lái phải',
                          command: 'ASR:1',
                          instruction:
                              'Xoay tay lái hết sang phải, giữ yên rồi xác nhận. Firmware dùng hai giới hạn trái/phải để tính hệ số, sau đó tự lưu NVS.',
                        ),
                        onInfo: () => _showInfo('ASR'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: _ActionButton(
                  label: 'CAL MPU',
                  icon: Icons.sensors,
                  color: Colors.deepOrange,
                  onPressed: () {
                    _send('CAL:1');
                    widget.onGoToControl?.call();
                  },
                  onInfo: () => _showInfo('CAL'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _ActionButton(
                  label: 'RESET CFG',
                  icon: Icons.restart_alt,
                  color: Colors.red.shade800,
                  onPressed: _confirmReset,
                  onInfo: () => _showInfo('RESET'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _row(List<Widget> children) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (int i = 0; i < children.length; i++) ...[
          if (i > 0) const SizedBox(width: 8),
          Expanded(child: children[i]),
        ],
      ],
    );
  }

  Widget _field(String cmd, String label) {
    final hasInfo = _kParamInfo.containsKey(cmd);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Text(
                '$cmd  $label',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.grey,
                  fontSize: 10,
                  height: 1.15,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (hasInfo) ...[
              const SizedBox(width: 4),
              IconButton(
                padding: EdgeInsets.zero,
                visualDensity: VisualDensity.compact,
                constraints: const BoxConstraints(minWidth: 22, minHeight: 22),
                iconSize: 17,
                splashRadius: 16,
                tooltip: 'Giải thích thông số',
                icon: const Icon(Icons.info_outline, color: Colors.cyanAccent),
                onPressed: () => _showInfo(cmd),
              ),
            ],
          ],
        ),
        const SizedBox(height: 4),
        TextField(
          controller: _ctrl[cmd],
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          textAlign: TextAlign.center,
          style: const TextStyle(color: Colors.white, fontSize: 13),
          decoration: InputDecoration(
            isDense: true,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 10,
              vertical: 10,
            ),
            filled: true,
            fillColor: const Color(0xFF0D1117),
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: const BorderSide(color: Color(0xFF30363D)),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: const BorderSide(color: Colors.cyanAccent),
            ),
          ),
        ),
      ],
    );
  }
}

class _LegacyHint extends StatelessWidget {
  final String text;

  const _LegacyHint(this.text);

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFF0D1117),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: const Color(0xFF30363D)),
      ),
      child: Text(
        text,
        style: const TextStyle(
          color: Colors.white70,
          fontSize: 11,
          height: 1.25,
        ),
      ),
    );
  }
}

class _ParamInfo {
  final String title;
  final String what;
  final String howTo;
  final String range;
  final String? warn;
  final String rangeLabel;

  const _ParamInfo({
    required this.title,
    required this.what,
    required this.howTo,
    required this.range,
    this.warn,
    this.rangeLabel = 'Khoảng OK',
  });
}

const Map<String, _ParamInfo> _kParamInfo = {
  'VST': _ParamInfo(
    title: 'VST — tốc độ còn hạ chân đỡ xe',
    what:
        'Nếu xe chạy chậm hơn hoặc bằng VST, hai chân xi-lanh hạ xuống để đỡ xe và cân bằng. Đây là vùng đi rất chậm hoặc chuẩn bị dừng.',
    howTo:
        'Tăng nếu muốn chân còn hạ lâu hơn khi xe bắt đầu lăn bánh. Giảm nếu muốn chân rút lên sớm hơn.',
    range: '1.0 – 5.0  (phải nhỏ hơn VLS)',
    warn:
        'Dưới VST hệ thống ưu tiên đỡ xe, chưa ưu tiên trợ cua bằng rút/đẩy chân.',
  ),
  'VLS': _ParamInfo(
    title: 'VLS — tốc độ bắt đầu rút chân',
    what:
        'Khi xe tăng tốc tới mức này, chân bắt đầu rút lên. Nói đơn giản: đây là điểm bắt đầu nâng chân khỏi mặt đường.',
    howTo:
        'Tăng nếu muốn giữ chân thấp lâu hơn trước khi rút. Giảm nếu muốn rút chân sớm hơn.',
    range: '4.0 – 10.0  (giữa VST và VLE)',
    warn:
        'Cần giữ thứ tự VST < VLS < VLE để chân nâng đúng chiều khi xe tăng tốc.',
  ),
  'VLE': _ParamInfo(
    title: 'VLE — tốc độ rút chân gần hết',
    what:
        'Khi xe tăng tốc tới mức này, chân đã rút lên gần hết để không kéo lê khi xe chạy.',
    howTo:
        'Giảm nếu muốn rút chân gần hết ở tốc độ thấp hơn. Tăng nếu muốn quá trình rút chân diễn ra chậm và trải dài hơn.',
    range: '8.0 – 16.0  (phải lớn hơn VLS)',
  ),
  'VLO': _ParamInfo(
    title: 'VLO — tốc độ bắt đầu hạ chân khi giảm tốc',
    what:
        'Khi xe đang chạy rồi giảm tốc xuống dưới mức này, chân bắt đầu hạ dần xuống để chuẩn bị đỡ xe khi chậm hoặc dừng.',
    howTo:
        'Tăng nếu muốn chân hạ sớm khi vừa giảm tốc. Giảm nếu muốn giữ chân rút lên lâu hơn.',
    range: '8.0 – 18.0  (nên ≥ VLE)',
    warn: 'Nếu VLO quá cao, chân sẽ hạ khá sớm khi xe mới giảm tốc.',
  ),
  'SCA': _ParamInfo(
    title: 'SCA — góc bắt đầu nhận là đang rẽ',
    what:
        'Góc lái nhỏ hơn mức này thì xem như đang đi thẳng. Vượt mức này mới nhận là đang rẽ trái hoặc rẽ phải.',
    howTo:
        'Giảm để xe nhận rẽ sớm hơn. Tăng nếu xe rung hoặc lái hơi lệch mà app/OLED hay báo nhầm đang rẽ.',
    range: 'Nên thử 8.0–12.0°',
    warn:
        'SCA chỉ quyết định có xem là rẽ hay không; nó không quyết định chân rút lên bao nhiêu.',
  ),
  'TAD': _ParamInfo(
    title: 'TAD — góc trễ trước khi chân đổi vị trí',
    what:
        'Sau khi đã nhận rẽ, góc lái phải vượt thêm mức này thì chân mới bắt đầu rút hoặc đẩy. Mục đích là tránh chân nhúc nhích khi chỉ xoay lái rất ít.',
    howTo:
        'Giảm nếu muốn chân phản ứng sớm hơn khi vào cua. Tăng nếu chân hay nhấp nháy khi ghi-đông gần giữa.',
    range: 'Nên thử 3.0–6.0°',
    warn: 'SCA nhận đang rẽ; TAD quyết định khi nào chân bắt đầu đổi vị trí.',
  ),
  'TLG': _ParamInfo(
    title: 'TLG — mức rút chân phía trong cua',
    what:
        'Khi vào cua, chân phía trong cua rút lên thêm bao nhiêu mm cho mỗi 1° lái vượt TAD.',
    howTo:
        'Tăng nếu chân trong còn cản xe khi cua. Giảm nếu xe nghiêng vào cua quá nhanh.',
    range: 'Nên thử 1.0–1.8 mm/°',
    warn: 'Tăng từng bước nhỏ 0.1–0.2 và test khi có người giữ xe.',
  ),
  'TLM': _ParamInfo(
    title: 'TLM — giới hạn rút chân phía trong cua',
    what:
        'Đây là mức rút lên tối đa của chân phía trong cua. Dù bẻ lái nhiều hơn, chân cũng không rút cao quá mức này.',
    howTo:
        'Tăng nếu cua lớn vẫn còn cảm giác chân trong cản xe. Giảm nếu xe thiếu điểm tựa ở tốc độ thấp.',
    range: 'Nên thử 30–45 mm',
    warn: 'Không nên tăng quá cao khi chưa có người giữ xe trong lúc test.',
  ),
  'TPG': _ParamInfo(
    title: 'TPG — mức đẩy chân phía ngoài cua',
    what:
        'Khi vào cua, chân phía ngoài cua đẩy xuống thêm bao nhiêu mm cho mỗi 1° lái vượt TAD.',
    howTo:
        'Tăng nếu muốn xe nghiêng vào cua rõ hơn. Giảm nếu xe bị nghiêng vào cua quá mạnh.',
    range: 'Nên thử 0.6–1.2 mm/°',
    warn: 'Chỉnh chậm từng bước vì số này làm cảm giác cân bằng đổi khá rõ.',
  ),
  'TPM': _ParamInfo(
    title: 'TPM — giới hạn đẩy chân phía ngoài cua',
    what: 'Đây là mức đẩy xuống tối đa của chân phía ngoài cua.',
    howTo:
        'Tăng nếu cần thêm độ nghiêng vào cua khi góc lái lớn. Giảm nếu xe nghiêng vào cua quá gắt.',
    range: 'Nên thử 10–25 mm',
    warn:
        'TPM cao quá có thể ép chân ngoài xuống mạnh, nhất là nền xấu hoặc xe chạy rất chậm.',
  ),
  'TAM': _ParamInfo(
    title: 'TAM — tốc độ cao nhất còn trợ cua',
    what:
        'Chỉ khi tốc độ thấp hơn mức này thì mới bật trợ cua. Chạy nhanh hơn mức này thì không rút/đẩy chân theo góc lái nữa.',
    howTo:
        'Đặt cao hơn nếu muốn vẫn trợ cua khi xe chạy chậm-vừa. Đặt thấp hơn nếu chỉ muốn trợ cua lúc xe rất chậm.',
    range: 'Nên thử 7–12 km/h',
    warn: 'TAM không đổi trực tiếp các mức nâng/hạ VST, VLS, VLE, VLO.',
  ),
  'RL': _ParamInfo(
    title: 'RL — nghiêng ngang tối đa cho phép',
    what:
        'Nếu thân xe nghiêng ngang quá mức này khi chưa chống đất, firmware không hạ thêm chân để tránh làm xe đổ.',
    howTo:
        'Giảm để an toàn hơn nhưng xe có thể từ chối hạ chân trên nền hơi nghiêng. Tăng nếu cần hạ chân trên nền nghiêng hơn.',
    range: '8 – 15 °',
    warn: 'Chỉnh thận trọng vì đây là giới hạn an toàn.',
  ),
  'KP': _ParamInfo(
    title: 'KP — độ mạnh kéo xe về thẳng',
    what:
        'Khi xe đang nghiêng, KP quyết định xi-lanh sửa mạnh tới đâu để kéo xe về thẳng. KP lớn thì sửa nhanh và cứng hơn; KP nhỏ thì êm hơn nhưng chậm hơn.',
    howTo:
        'Tăng nếu cân bằng chậm. Giảm nếu xe rung hoặc sửa quá gắt. Chỉnh KP trước, sau đó mới chỉnh KD.',
    range: '1.5 – 4.0  (mm/độ)',
    warn: 'Đổi xong bấm GỬI + LƯU nếu muốn giữ giá trị.',
  ),
  'KD': _ParamInfo(
    title: 'KD — độ hãm rung khi cân bằng',
    what:
        'KD giúp hãm lại khi xe sắp sửa quá tay hoặc rung qua lại. KD lớn thì hãm mạnh hơn; quá lớn có thể làm xi-lanh giật.',
    howTo:
        'Tăng nhẹ nếu xe còn rung sau khi chỉnh KP. Giảm nếu xi-lanh giật hoặc phản ứng lố.',
    range: '0.0 – 0.8  (mm/(độ/giây))',
  ),
  'SP': _ParamInfo(
    title: 'SP — mức chạy mạnh nhất của xi-lanh',
    what:
        'Đây là mức PWM tối đa cho xi-lanh khi bấm tay hoặc chạy tới vị trí. 255 là mạnh nhất.',
    howTo:
        'Giảm để xi-lanh chạy êm hơn. Tăng nếu xi-lanh yếu hoặc phản ứng chậm khi có tải.',
    range: '150 – 255',
  ),
  'PLm': _ParamInfo(
    title: 'PLm — số đo trái khi rút hết',
    what: 'Số đọc từ biến trở bên trái khi xi-lanh trái rút hết về 0 mm.',
    howTo:
        'Khi calib, rút xi-lanh trái hết cỡ rồi nhập số đọc hiện tại vào đây.',
    range: '0 – ~100',
    warn: 'Sai số này sẽ làm vị trí xi-lanh trái đọc sai.',
  ),
  'PLM': _ParamInfo(
    title: 'PLM — số đo trái khi duỗi hết',
    what: 'Số đọc từ biến trở bên trái khi xi-lanh trái duỗi hết hành trình.',
    howTo:
        'Khi calib, duỗi xi-lanh trái hết cỡ rồi nhập số đọc hiện tại vào đây.',
    range: '~3500 – 4095',
    warn: 'PLm phải nhỏ hơn PLM.',
  ),
  'PRm': _ParamInfo(
    title: 'PRm — số đo phải khi rút hết',
    what: 'Số đọc từ biến trở bên phải khi xi-lanh phải rút hết về 0 mm.',
    howTo:
        'Khi calib, rút xi-lanh phải hết cỡ rồi nhập số đọc hiện tại vào đây.',
    range: '0 – ~100',
    warn: 'Sai số này sẽ làm vị trí xi-lanh phải đọc sai.',
  ),
  'PRM': _ParamInfo(
    title: 'PRM — số đo phải khi duỗi hết',
    what: 'Số đọc từ biến trở bên phải khi xi-lanh phải duỗi hết hành trình.',
    howTo:
        'Khi calib, duỗi xi-lanh phải hết cỡ rồi nhập số đọc hiện tại vào đây.',
    range: '~3500 – 4095',
    warn: 'PRm phải nhỏ hơn PRM.',
  ),
  'AZER': _ParamInfo(
    title: 'ZERO GÓC — đặt mốc tư thế nghỉ',
    what:
        'Gửi AZER:1 để firmware đặt nghiêng thân, góc lái và góc chúi hiện tại làm mốc 0°. Mốc được lưu trong NVS.',
    howTo:
        'Đặt xe thẳng trên nền phẳng, giữ xe và tay lái đứng yên ở giữa rồi mới xác nhận.',
    range: 'Thực hiện trước khi hiệu chỉnh hai giới hạn tay lái.',
    rangeLabel: 'Trình tự',
    warn:
        'Đặt mốc khi xe đang nghiêng sẽ làm toàn bộ góc hiển thị và điều khiển bị lệch.',
  ),
  'SCM': _ParamInfo(
    title: 'TÂM LÁI — ghi nhận vị trí giữa',
    what:
        'Gửi SCM:1 để firmware lưu tín hiệu hiện tại làm mốc giữa của tay lái.',
    howTo:
        'Canh bánh trước và tay lái thẳng theo thân xe, giữ yên rồi xác nhận.',
    range: 'Bước 2, sau ZERO GÓC.',
    rangeLabel: 'Trình tự',
  ),
  'ASL': _ParamInfo(
    title: 'HẾT TRÁI — ghi nhận giới hạn lái trái',
    what:
        'Gửi ASL:1 để firmware lưu giá trị cảm biến tại giới hạn cơ khí bên trái.',
    howTo:
        'Xoay tay lái hết trái, không ép quá chặn cơ khí, giữ yên rồi xác nhận.',
    range: 'Bước 3, sau khi đã ghi nhận tâm lái.',
    rangeLabel: 'Trình tự',
  ),
  'ASR': _ParamInfo(
    title: 'HẾT PHẢI — hoàn tất hiệu chỉnh góc lái',
    what:
        'Gửi ASR:1 để ghi nhận giới hạn phải. Firmware kết hợp hai giới hạn để tính hệ số riêng cho mỗi chiều và lưu NVS.',
    howTo:
        'Xoay tay lái hết phải, giữ yên rồi xác nhận; sau đó trả lái về giữa để kiểm tra.',
    range: 'Bước 4 và là bước cuối của quy trình.',
    rangeLabel: 'Trình tự',
    warn:
        'Nếu thực hiện nhầm bên hoặc chưa ghi ASL, hệ số góc lái có thể không hợp lệ.',
  ),
  'READ': _ParamInfo(
    title: 'ĐỌC CFG — Tải cấu hình từ xe',
    what:
        'Gửi lệnh GET:1. ESP32 vẫn trả đủ CFG cũ để tương thích, app mới đọc thêm mức tốc độ và nhóm Tự động - Cua / Nhạy lái.',
    howTo:
        'Bấm khi vừa kết nối Bluetooth, hoặc khi muốn biết ESP32 đang thực sự dùng giá trị nào. KHÔNG thay đổi gì trên ESP32 — chỉ là đọc.',
    range: 'Ngay sau khi kết nối, hoặc khi nghi ngờ giá trị đã bị sửa.',
    rangeLabel: 'Khi nào dùng',
  ),
  'SAVE': _ParamInfo(
    title: 'LƯU NVS — Ghi vĩnh viễn',
    what:
        'Gửi lệnh SAV:1 để yêu cầu firmware ghi cấu hình vào NVS/Preferences. Firmware SmartMotorbike cũng tự lưu khi nhận lệnh đặt tham số, nên nút này dùng để xác nhận lại cấu hình sau khi hiệu chỉnh.',
    howTo:
        'Bấm sau khi đã đọc/kiểm tra lại cấu hình và muốn chắc chắn firmware đã lưu vĩnh viễn.',
    range: 'Khi đã tinh chỉnh xong và muốn giữ luôn.',
    rangeLabel: 'Khi nào dùng',
    warn:
        'Flash NVS của ESP32 có giới hạn chu kỳ ghi — đừng spam nút này nhiều lần liên tiếp.',
  ),
  'CAL': _ParamInfo(
    title: 'CAL MPU — Hiệu chỉnh cảm biến',
    what:
        'Gửi lệnh CAL:1. ESP32 đo offset của con quay (gyro) và gia tốc kế MPU6050 trong vài giây để bù sai số khi nguội/nóng.',
    howTo:
        'Đặt xe ĐỨNG YÊN, NGANG BẰNG trên mặt phẳng cứng. Bấm CAL, giữ yên vài giây cho tới khi telemetry roll/pitch về gần 0.',
    range:
        'Mỗi lần khởi động sau khi nguội, hoặc khi thấy roll/pitch lệch khi xe đứng yên.',
    rangeLabel: 'Khi nào dùng',
    warn:
        'Nếu xe đang nghiêng khi calib, hệ thống sẽ coi mặt nghiêng là "thẳng" → cân bằng sai → NGUY HIỂM.',
  ),
  'RESET': _ParamInfo(
    title: 'RESET CFG — Đưa cấu hình về mặc định',
    what:
        'Gửi lệnh RST:1 để đưa cấu hình firmware SmartMotorbike về mặc định và lưu lại NVS/Preferences. Đây KHÔNG phải lệnh khởi động lại ESP32.',
    howTo:
        'Chỉ bấm khi muốn quay về bộ tham số mặc định của firmware. Nếu cần reboot phần cứng, firmware phải có lệnh riêng sau này.',
    range: 'Khi cấu hình bị chỉnh sai và cần quay về mặc định.',
    rangeLabel: 'Khi nào dùng',
    warn:
        'Lệnh này có thể làm mất các giá trị calib/tuning đang dùng. Ghi lại thông số trước khi reset.',
  ),
};

class _InfoBlock extends StatelessWidget {
  final String label;
  final String text;
  final Color color;

  const _InfoBlock({
    required this.label,
    required this.text,
    this.color = Colors.cyanAccent,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label.toUpperCase(),
          style: TextStyle(
            color: color,
            fontSize: 10,
            fontWeight: FontWeight.bold,
            letterSpacing: 1,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          text,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 12.5,
            height: 1.35,
          ),
        ),
      ],
    );
  }
}

class _Header extends StatelessWidget {
  final bool isConnected;
  final bool hasConfig;
  final VoidCallback onRead;
  final VoidCallback onSave;
  final VoidCallback onReadInfo;
  final VoidCallback onSaveInfo;

  const _Header({
    required this.isConnected,
    required this.hasConfig,
    required this.onRead,
    required this.onSave,
    required this.onReadInfo,
    required this.onSaveInfo,
  });

  @override
  Widget build(BuildContext context) {
    final statusColor = isConnected ? Colors.greenAccent : Colors.orangeAccent;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF161B22),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: const Color(0xFF30363D)),
      ),
      child: Column(
        children: [
          Row(
            children: [
              Icon(Icons.memory, color: statusColor, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  hasConfig ? 'CFG ĐÃ ĐỒNG BỘ' : 'CHƯA ĐỌC CFG',
                  style: TextStyle(
                    color: hasConfig ? Colors.cyanAccent : Colors.grey,
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              _MiniPill(
                label: isConnected ? 'ONLINE' : 'OFFLINE',
                color: statusColor,
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: _ActionButton(
                  label: 'ĐỌC CFG',
                  icon: Icons.download,
                  color: Colors.blueGrey.shade700,
                  onPressed: onRead,
                  onInfo: onReadInfo,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _ActionButton(
                  label: 'LƯU NVS',
                  icon: Icons.save,
                  color: Colors.green.shade700,
                  onPressed: onSave,
                  onInfo: onSaveInfo,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Section extends StatelessWidget {
  final String title;
  final IconData icon;
  final Color color;
  final Widget child;

  const _Section({
    required this.title,
    required this.icon,
    required this.color,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: Container(
        decoration: BoxDecoration(
          color: const Color(0xFF161B22),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: const Color(0xFF30363D)),
        ),
        child: ExpansionTile(
          initiallyExpanded: true,
          tilePadding: const EdgeInsets.symmetric(horizontal: 12),
          childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          iconColor: color,
          collapsedIconColor: Colors.grey,
          leading: Icon(icon, size: 16, color: color),
          title: Text(
            title,
            maxLines: 2,
            overflow: TextOverflow.visible,
            softWrap: true,
            style: const TextStyle(
              color: Colors.grey,
              fontSize: 11,
              fontWeight: FontWeight.bold,
              letterSpacing: 1,
            ),
          ),
          children: [child],
        ),
      ),
    );
  }
}

class _MiniPill extends StatelessWidget {
  final String label;
  final Color color;

  const _MiniPill({required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 10,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }
}

class _SendButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final Color color;
  final VoidCallback onPressed;

  const _SendButton({
    required this.label,
    required this.icon,
    required this.color,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      child: OutlinedButton.icon(
        style: OutlinedButton.styleFrom(
          side: BorderSide(color: color.withValues(alpha: 0.7)),
          padding: const EdgeInsets.symmetric(vertical: 12),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
        icon: Icon(icon, size: 16, color: color),
        label: Text(
          label,
          style: TextStyle(
            color: color,
            fontWeight: FontWeight.bold,
            fontSize: 12,
          ),
        ),
        onPressed: onPressed,
      ),
    );
  }
}

class _ActionButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final Color color;
  final VoidCallback onPressed;
  final VoidCallback? onInfo;

  const _ActionButton({
    required this.label,
    required this.icon,
    required this.color,
    required this.onPressed,
    this.onInfo,
  });

  @override
  Widget build(BuildContext context) {
    final button = ElevatedButton.icon(
      style: ElevatedButton.styleFrom(
        backgroundColor: color,
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 10),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
      icon: Icon(icon, color: Colors.white, size: 16),
      label: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 12,
          fontWeight: FontWeight.bold,
        ),
      ),
      onPressed: onPressed,
    );
    if (onInfo == null) return button;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        button,
        Positioned(
          top: 0,
          right: 0,
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: onInfo,
              customBorder: const CircleBorder(),
              child: const Padding(
                padding: EdgeInsets.all(6),
                child: Icon(Icons.info_outline, size: 14, color: Colors.white),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
