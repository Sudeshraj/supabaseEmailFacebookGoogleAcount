import 'dart:async';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// Smart network watcher.
///
/// How it works:
///  1. OS-level events (connectivity_plus) tell us instantly when WiFi /
///     mobile data is switched on/off. No constant polling needed.
///  2. When the OS says "connected", we verify by pinging OUR OWN Supabase
///     server (any HTTP response = reachable). No more ipify / 1.1.1.1.
///  3. "Offline" is only reported after 3 failed checks in a row AND after a
///     short start-up grace period -> no banner flicker when the app opens.
///  4. Online  -> quiet re-check every 45s.
///     Offline -> re-check every 4s so we recover quickly.
///  5. Any real API call that fails with a network error can call
///     `NetworkService().recheckNow()` to trigger an immediate verification.
///
/// It is a singleton: the first call (from MyApp) passes the Supabase
/// url + anon key, every later `NetworkService()` returns the same instance.
class NetworkService {
  // ---------------- Singleton ----------------
  static NetworkService? _instance;

  /// Safe getter for places that must not create the service (e.g. the
  /// app-lifecycle observer).
  static NetworkService? get instanceOrNull => _instance;

  factory NetworkService({String? supabaseUrl, String? apiKey}) {
    return _instance ??= NetworkService._(supabaseUrl ?? '', apiKey ?? '');
  }

  // ---------------- Tunables ----------------
  static const Duration _graceDuration = Duration(seconds: 4);
  static const Duration _timeout = Duration(seconds: 8);
  static const Duration _onlineInterval = Duration(seconds: 45);
  static const Duration _offlineInterval = Duration(seconds: 4);
  static const Duration _retryInterval = Duration(seconds: 3);
  static const int _failuresBeforeOffline = 3;

  // ---------------- State ----------------
  final String _supabaseUrl;
  final String _apiKey;

  final Connectivity _connectivity = Connectivity();
  final StreamController<bool> _controller = StreamController<bool>.broadcast();

  StreamSubscription<List<ConnectivityResult>>? _connSub;
  Timer? _timer;

  late final DateTime _graceUntil;
  bool _current = true; // assumed online until proven otherwise
  bool _checking = false;
  bool _pendingRecheck = false;
  bool _disposed = false;
  int _failures = 0;

  /// Emits ONLY when the status actually changes (true = online).
  Stream<bool> get onStatusChange => _controller.stream;

  /// Last known status (assumed online until a check says otherwise).
  bool get isOnline => _current;

  // ✅ Initializing formals (this._supabaseUrl / this._apiKey).
  // Private fields can't be used as NAMED initializing formals in Dart,
  // so this private constructor takes them as positional parameters.
  NetworkService._(this._supabaseUrl, this._apiKey) {
    _graceUntil = DateTime.now().add(_graceDuration);

    _connSub = _connectivity.onConnectivityChanged.listen(
      _onConnectivityChanged,
      onError: (_) {},
    );

    _schedule(Duration.zero); // first check right away
  }

  // ---------------- Public API ----------------

  /// Call this when a real API call fails with a network error
  /// (SocketException / ClientException / timeout), or when the app resumes.
  void recheckNow() {
    if (_disposed) return;
    if (_checking) {
      _pendingRecheck = true;
      return;
    }
    _schedule(Duration.zero);
  }

  /// One-off check (kept for backwards compatibility with old code).
  Future<bool> hasInternet() async {
    try {
      final conn = await _connectivity.checkConnectivity();
      if (_isNone(conn)) return false;
      return await _pingServer();
    } catch (_) {
      return false;
    }
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _connSub?.cancel();
    if (!_controller.isClosed) _controller.close();
    _instance = null;
  }

  // ---------------- Internals ----------------

  bool _isNone(List<ConnectivityResult> results) {
    return results.isEmpty ||
        results.every((r) => r == ConnectivityResult.none);
  }

  void _onConnectivityChanged(List<ConnectivityResult> results) {
    if (_disposed) return;
    if (_isNone(results)) {
      // Small debounce - WiFi <-> mobile data switching briefly reports "none".
      _schedule(const Duration(milliseconds: 1500));
    } else {
      _failures = 0;
      _schedule(const Duration(milliseconds: 500));
    }
  }

  void _schedule(Duration delay) {
    if (_disposed) return;
    _timer?.cancel();
    _timer = Timer(delay, _check);
  }

  Future<void> _check() async {
    if (_disposed) return;
    if (_checking) {
      _pendingRecheck = true;
      return;
    }
    _checking = true;

    Duration next = _retryInterval;

    try {
      final conn = await _connectivity.checkConnectivity();

      if (_isNone(conn)) {
        // OS itself says there is no network -> trust it immediately.
        _failures = _failuresBeforeOffline;
        _emit(false);
        next = _offlineInterval;
      } else {
        final ok = await _pingServer();

        if (ok) {
          _failures = 0;
          _emit(true);
          next = _onlineInterval;
        } else {
          _failures++;
          final pastGrace = DateTime.now().isAfter(_graceUntil);
          if (_failures >= _failuresBeforeOffline && pastGrace) {
            _emit(false);
            next = _offlineInterval;
          } else {
            // Not sure yet - quietly retry soon, no banner.
            next = _retryInterval;
          }
        }
      }
    } catch (e) {
      debugPrint('NetworkService check error: $e');
      next = _retryInterval;
    } finally {
      _checking = false;
    }

    if (_disposed) return;

    if (_pendingRecheck) {
      _pendingRecheck = false;
      next = Duration.zero;
    }
    _schedule(next);
  }

  /// Any HTTP response (200, 401, 404, 500...) means the internet works and
  /// the server is reachable. Only timeout / socket / DNS errors = failure.
  Future<bool> _pingServer() async {
    try {
      final Uri uri;
      final Map<String, String> headers;

      if (_supabaseUrl.isNotEmpty) {
        final base = _supabaseUrl.endsWith('/')
            ? _supabaseUrl.substring(0, _supabaseUrl.length - 1)
            : _supabaseUrl;
        uri = Uri.parse('$base/auth/v1/health');
        headers = {if (_apiKey.isNotEmpty) 'apikey': _apiKey};
      } else {
        // Fallback only if Supabase url was not provided.
        uri = Uri.parse('https://www.gstatic.com/generate_204');
        headers = const {};
      }

      final res = await http.get(uri, headers: headers).timeout(_timeout);
      return res.statusCode > 0;
    } catch (_) {
      return false;
    }
  }

  void _emit(bool online) {
    if (_current == online || _controller.isClosed) return;
    _current = online;
    debugPrint('🌐 NetworkService status changed: online=$online');
    _controller.add(online);
  }
}