/// Weblytix app analytics for Flutter (Android and iOS).
///
/// ```dart
/// await Weblytix.init(androidKey: 'wxa_…', iosKey: 'wxa_…');           // main(), before runApp
/// MaterialApp(navigatorObservers: [WeblytixObserver()], …);            // screens, on their own
/// Weblytix.identify(user.id, {'plan': 'gold'});                         // after login (your internal id)
/// Weblytix.track('order_completed', props: {'order_id': 'A1'}, value: 1499);
/// Weblytix.reset();                                                     // on logout
/// ```
///
/// Safety promise (the SDK runs inside customers' apps): no method throws, nothing blocks the UI, every internal error
/// is swallowed (printed only with `debug: true`). Events wait in a small saved queue (max 1,000) and go in batches.
library weblytix_flutter;

import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

const String _version = '1.0.0';
const String _storeKey = 'weblytix_sdk';
const int _maxQueue = 1000;
const Duration _sessionGap = Duration(minutes: 30);

/// What a send returned: HTTP status (0 = network error) and the JSON reply, if any.
typedef WeblytixSender = Future<(int, Map<String, dynamic>?)> Function(String url, String body);

class Weblytix {
  Weblytix._();
  static final Weblytix _i = Weblytix._();

  bool _started = false, _ready = false, _debug = false, _sending = false, _optOut = false, _firstOpenDone = false;
  String _key = '', _appId = '', _appVersion = '', _endpoint = 'https://weblytix.in/api/app/collect';
  String _install = '', _session = '', _lastScreen = '';
  String? _user;
  DateTime _lastActive = DateTime.fromMillisecondsSinceEpoch(0);
  int _failures = 0, _pausedUntil = 0;
  DateTime _lastFailAt = DateTime.fromMillisecondsSinceEpoch(0);
  List<Map<String, dynamic>> _queue = [];
  final List<void Function()> _pending = [];
  Timer? _timer, _saveTimer;
  SharedPreferences? _prefs;
  WeblytixSender? _sender;
  final _rand = Random.secure();

  /// Starts the SDK once. Await it in main() before runApp (it reads a few saved values; it never throws).
  static Future<void> init({String? androidKey, String? iosKey, String? key, String? appId, String? appVersion, String? endpoint, bool debug = false}) =>
      _i._guardAsync(() => _i._init(androidKey: androidKey, iosKey: iosKey, key: key, appId: appId, appVersion: appVersion, endpoint: endpoint, debug: debug));

  /// The logged-in user: your own internal id (never email / phone; those are dropped by the server).
  static void identify(String userId, [Map<String, Object?> traits = const {}]) => _i._guard(() {
        final id = userId.trim();
        if (id.isEmpty) return;
        _i._run(() { _i._user = id.length > 64 ? id.substring(0, 64) : id; _i._enqueue('identify', props: traits); });
      });

  /// One action. Use the Weblytix standard names (order_completed, product_added, lead …) where they fit.
  static void track(String name, {Map<String, Object?> props = const {}, double? value}) => _i._guard(() {
        final n = _i._cleanName(name);
        if (n != null) _i._run(() => _i._enqueue(n, props: props, value: value));
      });

  /// A screen shown. [WeblytixObserver] calls this on its own for named routes.
  static void screen(String name) => _i._guard(() {
        final n = name.length > 120 ? name.substring(0, 120) : name;
        if (n.isNotEmpty && n != _i._lastScreen) _i._run(() => _i._enqueue('screen_view', screen: n));
      });

  /// On logout: forgets the user and starts a new device id, so the next person on this phone is counted apart.
  static void reset() => _i._guard(() => _i._run(() {
        _i._flush(force: true);
        _i._user = null;
        _i._install = _i._newId('i');
        _i._session = '';
        _i._save();
      }));

  /// Stops (true) or resumes (false) all collection on this device.
  static void optOut(bool out) => _i._guard(() => _i._run(() { _i._optOut = out; if (out) _i._queue = []; _i._save(); }));

  /// Sends what is queued now.
  static void flush() => _i._guard(() => _i._run(() => _i._flush(force: true)));

  @visibleForTesting
  static void debugSetSender(WeblytixSender sender) => _i._sender = sender;
  @visibleForTesting
  static Map<String, Object?> debugState() => {'install': _i._install, 'user': _i._user, 'queue': _i._queue.length, 'pausedUntil': _i._pausedUntil, 'ready': _i._ready};

  // ---------------------------------------------------------------- internals
  void _log(Object? m) { if (_debug) debugPrint('[Weblytix] $m'); }
  void _guard(void Function() f) { try { f(); } catch (e, st) { _log('internal error (ignored): $e\n$st'); } }
  Future<void> _guardAsync(Future<void> Function() f) async { try { await f(); } catch (e, st) { _log('internal error (ignored): $e\n$st'); } }
  void _run(void Function() f) { if (_ready) { _guard(f); } else if (_pending.length < 500) { _pending.add(f); } }

  String get _platform => kIsWeb ? 'web' : (Platform.isIOS ? 'ios' : Platform.isAndroid ? 'android' : 'other');

  Future<void> _init({String? androidKey, String? iosKey, String? key, String? appId, String? appVersion, String? endpoint, bool debug = false}) async {
    if (_started) return;
    _debug = debug;
    final k = key ?? (_platform == 'ios' ? iosKey : _platform == 'android' ? androidKey : null);
    if (k == null || !k.startsWith('wxa_')) { debugPrint('[Weblytix] no key for $_platform (copy it from Weblytix → Mobile App → Apps & install)'); return; }
    _started = true;
    _key = k;
    if (endpoint != null) _endpoint = endpoint;
    try {
      final info = await PackageInfo.fromPlatform();
      _appId = appId ?? info.packageName;
      _appVersion = appVersion ?? info.version;
    } catch (_) {
      _appId = appId ?? '';
      _appVersion = appVersion ?? '(unknown)';
    }
    String prevVersion = '';
    try {
      _prefs = await SharedPreferences.getInstance();
      final raw = _prefs!.getString(_storeKey);
      final d = raw == null ? <String, dynamic>{} : (jsonDecode(raw) as Map<String, dynamic>);
      _install = (d['install'] as String?) ?? _newId('i');
      _user = d['user'] as String?;
      _firstOpenDone = d['firstOpenDone'] == true;
      _optOut = d['optOut'] == true;
      _pausedUntil = (d['pausedUntil'] as num?)?.toInt() ?? 0;
      prevVersion = (d['version'] as String?) ?? '';
      _queue = ((d['queue'] as List?) ?? []).whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList();
      if (_queue.length > _maxQueue) _queue = _queue.sublist(_queue.length - _maxQueue);
    } catch (e) {
      _log('could not read saved state: $e');
      if (_install.isEmpty) _install = _newId('i');
    }
    _ready = true;
    if (prevVersion.isNotEmpty && prevVersion != _appVersion) _enqueue('app_update', props: {'from': prevVersion});
    if (!_firstOpenDone) { _firstOpenDone = true; _enqueue('first_open'); }
    _foreground();
    final p = List.of(_pending);
    _pending.clear();
    for (final f in p) { _guard(f); }
    _save();
    try {
      WidgetsBinding.instance.addObserver(_Lifecycle());
    } catch (_) { /* no binding (pure Dart test) */ }
    _installCrashHandler();
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 15), (_) => _guard(() => _flush()));
  }

  String _newId(String prefix) => '${prefix}_${List.generate(12, (_) => _rand.nextInt(256).toRadixString(16).padLeft(2, '0')).join()}';

  String? _cleanName(String name) {
    var n = name.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9_]'), '_');
    if (n.length > 40) n = n.substring(0, 40);
    if (!RegExp(r'^[a-z]').hasMatch(n)) { _log('event name "$name" ignored (use letters, digits, _)'); return null; }
    return n;
  }

  Object? _jsonSafe(Object? v) {
    if (v == null || v is String || v is num || v is bool) return v;
    if (v is Map) return v.map((k, x) => MapEntry(k.toString(), _jsonSafe(x)));
    if (v is Iterable) return v.take(20).map(_jsonSafe).toList();
    return v.toString();
  }

  void _enqueue(String name, {Map<String, Object?> props = const {}, double? value, String? screen}) {
    if (_optOut || DateTime.now().millisecondsSinceEpoch < _pausedUntil) return;
    if (_session.isEmpty) { _session = _newId('s'); _enqueue('session_start'); }
    _lastActive = DateTime.now();
    if (screen != null) _lastScreen = screen;
    final e = <String, dynamic>{'n': name, 't': DateTime.now().millisecondsSinceEpoch, 's': _session};
    if (_lastScreen.isNotEmpty) e['sc'] = _lastScreen;
    if (_user != null) e['u'] = _user;
    final p = <String, Object?>{};
    for (final entry in props.entries.take(15)) {
      if (entry.value != null) p[entry.key] = _jsonSafe(entry.value);
    }
    if (p.isNotEmpty) e['p'] = p;
    if (value != null && value.isFinite) e['v'] = value;
    _log('queued $e');
    _queue.add({'i': _install, 'e': e});
    if (_queue.length > _maxQueue) _queue.removeRange(0, _queue.length - _maxQueue);
    _save();
    if (_queue.length >= 20) _flush();
  }

  void _save({bool now = false}) {
    void write() {
      try {
        _prefs?.setString(_storeKey, jsonEncode({'install': _install, 'user': _user, 'version': _appVersion, 'firstOpenDone': _firstOpenDone, 'optOut': _optOut, 'pausedUntil': _pausedUntil, 'queue': _queue}));
      } catch (e) { _log('could not save: $e'); }
    }
    if (now) { _saveTimer?.cancel(); _saveTimer = null; write(); return; }
    _saveTimer ??= Timer(const Duration(milliseconds: 250), () { _saveTimer = null; write(); });
  }

  void _foreground() {
    _run(() {
      if (_session.isEmpty || DateTime.now().difference(_lastActive) > _sessionGap) { _session = _newId('s'); _enqueue('session_start'); }
      _enqueue('app_open');
    });
  }

  void _background() {
    _run(() { _enqueue('app_background'); _save(now: true); _flush(force: true); });
  }

  void _installCrashHandler() {
    try {
      final previous = PlatformDispatcher.instance.onError;
      PlatformDispatcher.instance.onError = (error, stack) {
        try {
          if (_ready && !_optOut) {
            final msg = '${error.runtimeType}: $error';
            _enqueue('app_crash', props: {'error': msg.length > 180 ? msg.substring(0, 180) : msg});
            _save(now: true);
          }
        } catch (_) { /* never make a crash worse */ }
        return previous?.call(error, stack) ?? false;
      };
    } catch (_) { /* older Flutter */ }
  }

  Map<String, dynamic> _device() {
    final d = <String, dynamic>{'app': _appVersion};
    try {
      d['os'] = _platform == 'ios' ? 'iOS' : _platform == 'android' ? 'Android' : 'Web';
      if (!kIsWeb) d['osv'] = RegExp(r'[\d.]+').firstMatch(Platform.operatingSystemVersion)?.group(0) ?? '';
      final view = PlatformDispatcher.instance.views.first;
      final size = view.physicalSize / view.devicePixelRatio;
      d['tablet'] = size.shortestSide >= 600;
      d['lang'] = PlatformDispatcher.instance.locale.toLanguageTag();
    } catch (_) { /* best effort */ }
    return d;
  }

  void _flush({bool force = false}) {
    final now = DateTime.now();
    if (!_ready || _sending || _queue.isEmpty || now.millisecondsSinceEpoch < _pausedUntil) return;
    if (!force && _failures > 0 && now.difference(_lastFailAt).inMilliseconds < pow(2, min(_failures, 6)) * 15000) return;
    final install = _queue.first['i'] as String;
    final batch = <Map<String, dynamic>>[];
    var bytes = 0;
    for (final q in _queue) {
      if (q['i'] != install || batch.length >= 50) break;
      final len = jsonEncode(q['e']).length;
      if (bytes + len > 56000 && batch.isNotEmpty) break;
      batch.add(Map<String, dynamic>.from(q['e'] as Map));
      bytes += len;
    }
    final body = jsonEncode({'k': _key, 'b': _appId, 'i': install, 'sdk': 'flutter/$_version', 'd': _device(), 'e': batch});
    final n = batch.length;
    _sending = true;
    (_sender ?? _httpSend)(_endpoint, body).then((r) {
      _sending = false;
      final (status, json) = r;
      if (status == 200) {
        _queue.removeRange(0, min(n, _queue.length));
        _failures = 0;
        if (json?['off'] == true) {
          _pausedUntil = DateTime.now().millisecondsSinceEpoch + ((json?['retryAfter'] as num?)?.toInt() ?? 86400) * 1000;
          _queue = [];
        }
        _save();
        if (_queue.isNotEmpty) _flush();
      } else if (status >= 400 && status < 500 && status != 429) {
        _queue.removeRange(0, min(n, _queue.length)); // a bad batch is never retried
        _save();
        _log('batch rejected: $status $json');
      } else {
        _failures++;
        _lastFailAt = DateTime.now();
        _log('send failed ($status), will retry');
      }
    }).catchError((Object e) {
      _sending = false;
      _failures++;
      _lastFailAt = DateTime.now();
      _log('send failed: $e');
    });
  }

  static Future<(int, Map<String, dynamic>?)> _httpSend(String url, String body) async {
    try {
      final r = await http.post(Uri.parse(url), headers: {'Content-Type': 'application/json'}, body: body).timeout(const Duration(seconds: 30));
      Map<String, dynamic>? j;
      try { j = jsonDecode(r.body) as Map<String, dynamic>; } catch (_) {}
      return (r.statusCode, j);
    } catch (_) {
      return (0, null);
    }
  }
}

class _Lifecycle extends WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    Weblytix._i._guard(() {
      if (state == AppLifecycleState.resumed) Weblytix._i._foreground();
      if (state == AppLifecycleState.paused) Weblytix._i._background();
    });
  }
}

/// Add to MaterialApp / CupertinoApp `navigatorObservers` to track screens on their own. Routes need a name:
/// `MaterialPageRoute(settings: const RouteSettings(name: 'Checkout'), builder: …)`, named routes and go_router names
/// work as they are. For anything else call `Weblytix.screen('Checkout')`.
class WeblytixObserver extends NavigatorObserver {
  void _report(Route<dynamic>? route) {
    if (route is! PageRoute) return;
    final name = route.settings.name;
    if (name != null && name.isNotEmpty) Weblytix.screen(name);
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => _report(route);
  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) => _report(newRoute);
  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => _report(previousRoute);
}
