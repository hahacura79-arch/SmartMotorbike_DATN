import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_bluetooth_serial_plus/flutter_bluetooth_serial_plus.dart';

class ScannerScreen extends StatefulWidget {
  const ScannerScreen({super.key});
  @override
  State<ScannerScreen> createState() => _ScannerScreenState();
}

class _ScannerScreenState extends State<ScannerScreen> {
  StreamSubscription<BluetoothDiscoveryResult>? _sub;
  final List<BluetoothDiscoveryResult> _results = [];
  bool _isScanning = false;

  @override
  void initState() {
    super.initState();
    _startScan();
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  void _startScan() {
    setState(() {
      _results.clear();
      _isScanning = true;
    });
    _sub = FlutterBluetoothSerial.instance.startDiscovery().listen((r) {
      if (!mounted) {
        return;
      }
      setState(() {
        final idx = _results.indexWhere(
          (e) => e.device.address == r.device.address,
        );
        if (idx >= 0) {
          _results[idx] = r;
        } else {
          _results.add(r);
        }
      });
    });
    _sub!.onDone(() {
      if (mounted) setState(() => _isScanning = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0D1117),
      appBar: AppBar(
        title: const Text('Tìm Thiết Bị Bluetooth'),
        actions: [
          if (_isScanning)
            const Padding(
              padding: EdgeInsets.all(14),
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                  color: Colors.cyanAccent,
                  strokeWidth: 2,
                ),
              ),
            )
          else
            IconButton(
              icon: const Icon(Icons.refresh),
              tooltip: 'Quét lại',
              onPressed: _startScan,
            ),
        ],
      ),
      body: _results.isEmpty
          ? Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(
                    Icons.bluetooth_searching,
                    size: 64,
                    color: Colors.grey,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    _isScanning
                        ? 'Đang tìm kiếm...'
                        : 'Không tìm thấy thiết bị.\nNhấn nút làm mới để thử lại.',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.grey),
                  ),
                ],
              ),
            )
          : ListView.builder(
              padding: const EdgeInsets.all(8),
              itemCount: _results.length,
              itemBuilder: (context, i) {
                final device = _results[i].device;
                final rssi = _results[i].rssi;
                final name = device.name?.toUpperCase() ?? '';
                final isMotorbike =
                    name.contains('SMARTMOTORBIKE') || name.contains('ESP32');
                return Container(
                  margin: const EdgeInsets.symmetric(vertical: 4),
                  decoration: BoxDecoration(
                    color: const Color(0xFF161B22),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: isMotorbike
                          ? Colors.cyanAccent.withValues(alpha: 0.5)
                          : const Color(0xFF30363D),
                    ),
                  ),
                  child: ListTile(
                    leading: Icon(
                      Icons.bluetooth,
                      color: isMotorbike ? Colors.cyanAccent : Colors.grey,
                      size: 28,
                    ),
                    title: Text(
                      device.name ?? 'Thiết bị vô danh',
                      style: TextStyle(
                        fontWeight: isMotorbike
                            ? FontWeight.bold
                            : FontWeight.normal,
                        color: isMotorbike ? Colors.white : Colors.grey[300],
                      ),
                    ),
                    subtitle: Text(
                      '${device.address}  •  $rssi dBm',
                      style: const TextStyle(fontSize: 11, color: Colors.grey),
                    ),
                    trailing: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: isMotorbike
                            ? Colors.cyanAccent
                            : Colors.blueGrey,
                        foregroundColor: Colors.black,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      onPressed: () => Navigator.of(context).pop(device),
                      child: const Text(
                        'KẾT NỐI',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
    );
  }
}
