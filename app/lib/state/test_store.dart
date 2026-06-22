import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/test_scenario.dart';

// ==========================================================
// TEST STORE — ChangeNotifier + SharedPreferences persistence
// ==========================================================
// Lưu trong RAM + đồng bộ vào SharedPreferences sau mỗi save().
// Snapshot CSV inline (≤5 dòng) lưu cùng kết quả; KHÔNG lưu full
// TelemetrySample list (size lớn, dễ vỡ prefs).
// ==========================================================

class TestStore extends ChangeNotifier {
  static const _kResultsKey = 'sm_test_results_v2';
  static const _kSessionKey = 'sm_test_session_v2';

  final String _resultsKey;
  final String _sessionKey;
  final Map<String, TestResult> _results = {};
  TestSession _session = TestSession(createdAt: DateTime.now());
  bool _loaded = false;

  TestStore({String? namespace})
    : _resultsKey = namespace == null
          ? _kResultsKey
          : 'sm_${namespace}_results_v1',
      _sessionKey = namespace == null
          ? _kSessionKey
          : 'sm_${namespace}_session_v1';

  Map<String, TestResult> get results => Map.unmodifiable(_results);
  TestSession get session => _session;
  bool get loaded => _loaded;

  TestResult? resultOf(String id) => _results[id];

  int countByStatus(TestResultStatus s) =>
      _results.values.where((r) => r.status == s).length;

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    // Results
    final j = prefs.getString(_resultsKey);
    if (j != null) {
      try {
        final m = jsonDecode(j) as Map<String, dynamic>;
        _results.clear();
        m.forEach((id, data) {
          _results[id] = TestResult.fromJson(data as Map<String, dynamic>);
        });
      } catch (_) {
        // Dữ liệu cũ corrupt — bỏ qua, dùng map rỗng
      }
    }
    // Session
    final sj = prefs.getString(_sessionKey);
    if (sj != null) {
      try {
        _session = TestSession.fromJson(jsonDecode(sj) as Map<String, dynamic>);
      } catch (_) {
        _session = TestSession(createdAt: DateTime.now());
      }
    }
    _loaded = true;
    notifyListeners();
  }

  Future<void> saveResult(TestResult r) async {
    _results[r.scenarioId] = r;
    await _persistResults();
    notifyListeners();
  }

  Future<void> _persistResults() async {
    final prefs = await SharedPreferences.getInstance();
    final m = _results.map((k, v) => MapEntry(k, v.toJson()));
    await prefs.setString(_resultsKey, jsonEncode(m));
  }

  Future<void> updateSession(TestSession s) async {
    _session = s;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_sessionKey, jsonEncode(s.toJson()));
    notifyListeners();
  }

  Future<void> clearAll() async {
    _results.clear();
    _session = TestSession(createdAt: DateTime.now());
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_resultsKey);
    await prefs.remove(_sessionKey);
    notifyListeners();
  }
}
