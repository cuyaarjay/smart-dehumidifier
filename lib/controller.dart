import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';

/// Holds settings and readings, and refreshes them from the demo simulator,
/// the ESP32's own hotspot (local HTTP) or a ThingSpeak channel.
class DehumController extends ChangeNotifier {
  AppSettings settings = const AppSettings();
  final List<Reading> readings = [];
  final List<LogEvent> events = [];
  bool loading = false;
  String? error;
  String? channelName;
  DateTime? lastFetch;

  /// Latest live sample (ESP32 source); readings hold 1-minute averages.
  Reading? live;

  /// False when the device reports no relay (pre-prototype sensor-only build).
  bool hasRelay = true;

  /// Last /api/now payload from the ESP32.
  Map<String, dynamic> device = const {};

  Timer? _timer;
  bool _busy = false;
  final _rng = Random(7);
  static const _net = MethodChannel('smartdehum/network');

  // ESP32 state
  int _lastRecords = -1;
  DateTime? _lastTimeSync;
  bool _connected = false;
  bool _sensorOk = true;
  bool _bound = false;

  // Demo simulator state
  double _simRh = 63;
  double _simT = 30.2;
  bool _simRelay = false;
  int _simSinceSwitch = 99;

  bool get isDemo => settings.source == DataSource.demo;
  bool get isEsp => settings.source == DataSource.esp32;
  String get espHost => settings.espHost.trim().isEmpty ? '192.168.4.1' : settings.espHost.trim();
  Reading? get latest => live ?? (readings.isEmpty ? null : readings.last);

  /// True when the newest data is older than expected for the source.
  bool get isStale {
    if (isDemo) return false;
    final r = latest;
    if (r == null) return true;
    final limit = isEsp ? const Duration(seconds: 150) : const Duration(minutes: 40); // ESP 1 reports once a minute
    return DateTime.now().difference(r.time) > limit;
  }

  /// Time the relay entered its current state, as far back as the data goes.
  DateTime? get relaySince {
    if (readings.isEmpty || !hasRelay) return null;
    final state = readings.last.relayOn;
    for (var i = readings.length - 1; i > 0; i--) {
      if (readings[i - 1].relayOn != state) return readings[i].time;
    }
    return readings.first.time;
  }

  Future<void> init() async {
    final p = await SharedPreferences.getInstance();
    settings = AppSettings.fromPrefs(p);
    await _restoreAdmin();
    _resetData();
    start();
  }

  /// Saves settings, reloads data and returns an error message (or null).
  Future<String?> saveSettings(AppSettings s) async {
    settings = s;
    final p = await SharedPreferences.getInstance();
    await s.save(p);
    _resetData();
    _timer?.cancel();
    await refresh();
    _schedule();
    return error;
  }

  void start() {
    refresh();
    _schedule();
  }

  void _schedule() {
    _timer?.cancel();
    final secs = isDemo ? 3 : (isEsp ? 3 : settings.refreshSeconds);
    _timer = Timer.periodic(Duration(seconds: secs), (_) => refresh());
  }

  Future<void> refresh() async {
    if (_busy) return;
    _busy = true;
    try {
      switch (settings.source) {
        case DataSource.demo:
          _stepDemo(DateTime.now());
          lastFetch = DateTime.now();
          notifyListeners();
        case DataSource.esp32:
          await _serial(_fetchEsp);
        case DataSource.thingSpeak:
          await _fetchThingSpeak();
      }
    } finally {
      _busy = false;
    }
  }

  void _resetData() {
    readings.clear();
    events.clear();
    error = null;
    channelName = null;
    live = null;
    device = const {};
    alerts = const [];
    hasRelay = !isEsp;
    _lastRecords = -1;
    _lastTimeSync = null;
    _lastMode = null;
    _lastConfig = null;
    _connected = false;
    _sensorOk = true;
    if (!isEsp) _unbindWifi();
    if (isDemo) _seedDemo();
    notifyListeners();
  }

  // --------------------------------------------------------------- ESP32 ---

  Future<void> _bindWifi() async {
    try {
      _bound = (await _net.invokeMethod<bool>('bindWifi')) ?? false;
    } catch (_) {
      _bound = false; // not on Android (tests, desktop)
    }
  }

  /// Leave the ESP hotspot for internet requests: binds this app to a network that really has
  /// internet (mobile data while the phone is on the ESP hotspot). "Failed host lookup" happened
  /// because Android kept the internet-less hotspot as the default network.
  Future<void> _unbindWifi() async {
    try {
      await _net.invokeMethod<bool>('bindInternet');
    } catch (_) {
      try {
        await _net.invokeMethod('unbind');
      } catch (_) {}
    }
    _bound = false;
  }

  Future<Map<String, dynamic>> _getJson(String path, [Map<String, String>? q, int timeoutS = 5]) async {
    final res = await http.get(Uri.http(espHost, path, q)).timeout(Duration(seconds: timeoutS));
    if (res.statusCode != 200) {
      String msg = 'HTTP ${res.statusCode}';
      try {
        final e = (jsonDecode(res.body) as Map)['error'];
        if (e != null) msg = '$e';
      } catch (_) {}
      throw msg;
    }
    return (jsonDecode(res.body) as Map).cast<String, dynamic>();
  }

  // Requests to ESP 2 and to the internet must not overlap while the app switches networks.
  Future<void> _lock = Future.value();
  Future<T> _serial<T>(Future<T> Function() f) {
    final r = _lock.then((_) => f());
    _lock = r.then((_) {}, onError: (_) {});
    return r;
  }

  Future<void> _fetchEsp() async {
    try {
      if (!_bound || !_connected) await _bindWifi();
      final now = await _getJson('/api/now');
      final t = DateTime.now();
      device = now;
      hasRelay = (now['relay'] as num? ?? -1) >= 0;
      // The firmware's RH_ON / RH_OFF are what the relay really uses: show those.
      final fOn = _num(now['rh_on']), fOff = _num(now['rh_off']);
      if (fOn != null && fOff != null && (fOn != settings.rhOn || fOff != settings.rhOff)) {
        settings = settings.copyWith(rhOn: fOn, rhOff: fOff);
      }
      final mode = (now['mode'] ?? '').toString();
      if (_lastMode != null && mode.isNotEmpty && mode != _lastMode) {
        _addEvent(t, EventKind.info, 'Mode changed to $mode', _modeText(mode));
      }
      if (mode.isNotEmpty) _lastMode = mode;

      if (!_connected) {
        _addEvent(t, EventKind.info, 'Connected to ESP32', 'Hotspot · http://$espHost · ${now['fw'] ?? ''}');
        _connected = true;
      }

      // Give the ESP32 this phone's exact clock (it has no internet or RTC).
      // Checked every minute; the ESP32 corrects itself if off by ≥ 0.5 s.
      final espTime = (now['time'] ?? '').toString();
      if (espTime.isEmpty || _lastTimeSync == null || t.difference(_lastTimeSync!) >= const Duration(minutes: 1)) {
        final r = await _getJson(
            '/api/time', {'epoch_ms': '${DateTime.now().millisecondsSinceEpoch}', 'src': 'app'});
        if (r['applied'] == true) {
          final drift = (_num(r['drift_ms']) ?? 0) / 1000;
          _addEvent(
              t,
              EventKind.info,
              espTime.isEmpty ? 'ESP32 clock set' : 'ESP32 clock corrected',
              espTime.isEmpty
                  ? 'Philippine time from this phone · ${r['time'] ?? ''}'
                  : 'Was off by ${drift.toStringAsFixed(1)} s · now ${r['time'] ?? ''}');
        }
        _lastTimeSync = t;
      }

      final rh = _num(now['rh']), temp = _num(now['temp']);
      if (rh != null && temp != null) {
        final age = (_num(now['age_s']) ?? 0).toInt();
        live = Reading(
          time: t.subtract(Duration(seconds: age)),
          rh: rh,
          temp: temp,
          relayOn: (_num(now['relay_out'] ?? now['relay']) ?? 0) > 0,
          rawRh: _num(now['rh_raw']),
          note: 'live',
        );
        if (!_sensorOk) _addEvent(t, EventKind.info, 'Sensor recovered', 'DHT22 readings are back');
        _sensorOk = true;
      } else {
        live = null;
        if (_sensorOk) _addEvent(t, EventKind.warning, 'Sensor not responding', 'Check the DHT22 wiring (GPIO4)');
        _sensorOk = false;
      }

      final rec = (_num(now['records']) ?? 0).toInt();
      if (rec != _lastRecords) {
        await _loadEspHistory(t);
        _lastRecords = rec;
      }
      if (_lastConfig == null || t.difference(_lastConfig!) >= const Duration(minutes: 1)) await _loadConfig();
      _checkAlerts();
      error = null;
      lastFetch = t;
      if (isAdmin && cloudUploadOn && !cloudBusy &&
          (cloudLastTry == null || t.difference(cloudLastTry!) >= const Duration(minutes: 2))) {
        Future.microtask(uploadCloudNow);
      }
    } catch (e) {
      if (_connected) _addEvent(DateTime.now(), EventKind.warning, 'ESP32 connection lost', '$e');
      _connected = false;
      _bound = false;
      error = 'Can\'t reach the ESP32 at $espHost. Connect this phone to the "SmartDehum-ESP32" Wi-Fi '
          '(password dehumidify) and choose "Stay connected" if Android asks.';
    }
    notifyListeners();
  }

  Future<void> _loadEspHistory(DateTime t) async {
    final h = await _getJson('/api/history');
    final items = (h['items'] as List?) ?? const [];
    final list = <Reading>[];
    for (final it in items) {
      if (it is! List || it.length < 3) continue;
      final age = _num(it[0]), rh = _num(it[1]), temp = _num(it[2]);
      if (age == null || rh == null || temp == null) continue;
      list.add(Reading(
        time: t.subtract(Duration(seconds: age.toInt())),
        rh: rh,
        temp: temp,
        relayOn: it.length > 3 && (_num(it[3]) ?? 0) > 0,
        note: '1-min',
      ));
    }
    readings
      ..clear()
      ..addAll(list);
  }

  // ------------------------------------------------- ESP32 relay control ---

  String? _lastMode;
  bool commandBusy = false;

  /// AUTO (hysteresis), OFF (baseline, relay held off) or ON (relay held on).
  String get espMode => (device['mode'] ?? '').toString();
  bool get relayTesting => device['test'] == true;
  int get relayTestSteps => (_num(device['test_steps']) ?? 0).toInt();

  /// What the relay is physically doing right now (includes test clicks).
  bool get relayOut => (_num(device['relay_out'] ?? device['relay']) ?? 0) > 0;
  bool get espConnected => isEsp && _connected && device.isNotEmpty;

  static String _modeText(String m) => switch (m) {
        'AUTO' => 'Relay follows the humidity thresholds',
        'OFF' => 'Baseline: dehumidifier held OFF',
        'ON' => 'Dehumidifier held ON',
        _ => '',
      };

  Future<String?> _command(String path, Map<String, String> q, String title, String detail) async {
    if (!isEsp) return 'Switch the data source to ESP32 first.';
    if (!isAdmin) return 'Admin login required.';
    commandBusy = true;
    notifyListeners();
    try {
      await _serial(() async {
        if (!_bound) await _bindWifi();
        await _getJson(path, {...q, 'key': adminKey!}, 10);
        device = await _getJson('/api/now');
        await _loadConfig();
      });
      _addEvent(DateTime.now(), EventKind.info, title, detail);
      _lastMode = espMode;
      final l = live;
      if (l != null) {
        live = Reading(time: l.time, rh: l.rh, temp: l.temp, relayOn: relayOut, rawRh: l.rawRh, note: l.note);
      }
      return null;
    } catch (e) {
      if (e is String && !e.startsWith('HTTP')) return e;          // message from ESP 2 (e.g. bad value)
      return 'Can\'t reach the ESP32 ($e). Is the phone on "SmartDehum-ESP32"?';
    } finally {
      commandBusy = false;
      notifyListeners();
    }
  }

  // ----------------------------------------------------------- admin ---

  /// Admin password (checked by ESP 2). Null = view-only user.
  String? adminKey;
  bool get isAdmin => adminKey != null;
  bool get defaultPassword => device['default_pass'] == true;

  /// /api/config from ESP 2: thresholds and ThingSpeak keys (write key only for admin).
  Map<String, dynamic> config = const {};
  DateTime? _lastConfig;

  Future<void> _loadConfig() async {
    try {
      config = await _getJson('/api/config', {if (isAdmin) 'key': adminKey!});
      _lastConfig = DateTime.now();
      // Viewers get the cloud channel for the Cloud view automatically.
      final ch = (config['ts_channel'] ?? '').toString(), rk = (config['ts_read'] ?? '').toString();
      if (ch.isNotEmpty && (settings.channelId != ch || settings.readKey != rk)) {
        settings = settings.copyWith(channelId: ch, readKey: rk);
        await settings.save(await SharedPreferences.getInstance());
      }
    } catch (_) {}
  }

  /// Returns null on success, otherwise the reason.
  Future<String?> login(String pass, {bool remember = false}) async {
    if (!isEsp) return 'Switch the data source to ESP32 and connect first.';
    try {
      return await _serial(() async {
        if (!_bound) await _bindWifi();
        final r = await http.get(Uri.http(espHost, '/api/auth', {'key': pass})).timeout(const Duration(seconds: 5));
        if (r.statusCode == 401) return 'Wrong password';
        if (r.statusCode != 200) return 'ESP 2 answered HTTP ${r.statusCode} (old firmware?)';
        adminKey = pass;
        final p = await SharedPreferences.getInstance();
        if (remember) {
          await p.setString('adminKey', pass);
        } else {
          await p.remove('adminKey');
        }
        await _loadConfig();
        _addEvent(DateTime.now(), EventKind.info, 'Admin signed in', remember ? 'Remembered on this phone' : '');
        notifyListeners();
        return null;
      });
    } catch (e) {
      return 'Can\'t reach the ESP32. Is the phone on "SmartDehum-ESP32"?';
    }
  }

  Future<void> logout() async {
    adminKey = null;
    (await SharedPreferences.getInstance()).remove('adminKey');
    _lastConfig = null;
    notifyListeners();
  }

  Future<void> _restoreAdmin() async {
    final p = await SharedPreferences.getInstance();
    adminKey = p.getString('adminKey');
    cloudUploadOn = p.getBool('cloudUpload') ?? false;
  }

  Future<String?> setThresholds(double on, double off) => _command('/api/config/set',
      {'rh_on': on.toStringAsFixed(0), 'rh_off': off.toStringAsFixed(0)},
      'Thresholds changed', 'ON ≥ ${on.toStringAsFixed(0)}% · OFF ≤ ${off.toStringAsFixed(0)}%');

  /// Sensor calibration stored on ESP 2: RH = gain × raw + offset, T = raw + tOffset.
  /// Every change is logged by ESP 2 as a CALIBRATION event; raw values stay in the log.
  double get calRhGain => (config['cal_rh_gain'] as num?)?.toDouble() ?? 1.0;
  double get calRhOffset => (config['cal_rh_off'] as num?)?.toDouble() ?? 0.0;
  double get calTOffset => (config['cal_t_off'] as num?)?.toDouble() ?? 0.0;

  Future<String?> setCalibration(double gain, double rhOffset, double tOffset) => _command(
      '/api/config/set',
      {
        'cal_rh_gain': gain.toStringAsFixed(3),
        'cal_rh_off': rhOffset.toStringAsFixed(2),
        'cal_t_off': tOffset.toStringAsFixed(2),
      },
      'Sensor calibration changed',
      'RH = ${gain.toStringAsFixed(3)} × raw ${rhOffset < 0 ? '−' : '+'} ${rhOffset.abs().toStringAsFixed(2)} · '
          'T offset ${tOffset.toStringAsFixed(2)} °C');

  Future<String?> changePassword(String newPass) async {
    final err = await _command('/api/config/set', {'pass': newPass}, 'Admin password changed', '');
    if (err == null) {
      adminKey = newPass;
      final p = await SharedPreferences.getInstance();
      if (p.getString('adminKey') != null) await p.setString('adminKey', newPass);
    }
    return err;
  }

  Future<String?> setCloudKeys(String channel, String writeKey, String readKey) => _command('/api/config/set',
      {'ts_channel': channel.trim(), 'ts_write': writeKey.trim(), 'ts_read': readKey.trim()},
      'Cloud settings saved', 'ThingSpeak channel ${channel.trim()}');

  Future<String?> setClockNow() => _command('/api/time',
      {'epoch_ms': '${DateTime.now().millisecondsSinceEpoch}', 'src': 'app', 'force': '1'},
      'ESP 2 clock set', 'From this phone');

  Future<String?> sdRetry() => _command('/api/sd/retry', {}, 'SD card re-checked', '');
  Future<String?> restartEsp2() => _command('/api/reboot', {}, 'ESP 2 restarting', '');
  Future<String?> clearLogs() => _command('/log/clear', {'confirm': 'yes'}, 'All logs erased', '');

  /// cmd = repair, restart or rescan (ESP 1 gets it with its next reading, within 1 min).
  Future<String?> esp1Command(String cmd) =>
      _command('/api/esp1', {'cmd': cmd}, 'ESP 1: $cmd', 'Sent with the next reading (within 1 min)');

  // ------------------------------------------------- console & files ---

  /// Lines ESP 2 printed after [since]; returns (next index, lines).
  Future<(int, List<String>)> fetchConsole(int since) async {
    final r = await _serial(() => _getJson('/api/console', {'since': '$since'}));
    return ((_num(r['next']) ?? since).toInt(), [for (final l in (r['lines'] as List? ?? const [])) '$l']);
  }

  /// Folder listing on ESP 2's SD card (or flash): (fs, items).
  Future<(String, List<Map<String, dynamic>>)> listFiles(String dir) async {
    final r = await _serial(() => _getJson('/api/files', {'dir': dir}, 10));
    final items = [for (final i in (r['items'] as List? ?? const [])) (i as Map).cast<String, dynamic>()];
    items.sort((a, b) {
      if (a['dir'] != b['dir']) return a['dir'] == true ? -1 : 1;
      return '${b['name']}'.compareTo('${a['name']}');            // newest first
    });
    return ('${r['fs'] ?? ''}', items);
  }

  Future<String> fetchFile(String path) => _serial(() async {
        final res = await http.get(Uri.http(espHost, '/file', {'path': path})).timeout(const Duration(seconds: 30));
        if (res.statusCode != 200) throw 'HTTP ${res.statusCode}';
        return res.body;
      });

  // ------------------------------------------------- ThingSpeak upload ---

  bool cloudUploadOn = false, cloudBusy = false;
  String? cloudStatus;
  DateTime? cloudLastTry;

  Future<void> setCloudUpload(bool on) async {
    cloudUploadOn = on;
    (await SharedPreferences.getInstance()).setBool('cloudUpload', on);
    notifyListeners();
    if (on) uploadCloudNow();
  }

  /// Sends ESP 2's queued rows to ThingSpeak over mobile data, then tells ESP 2 they are done.
  Future<String> uploadCloudNow() async {
    if (cloudBusy) return cloudStatus ?? 'Upload running';
    if (!isAdmin) return 'Admin login required';
    final ch = (config['ts_channel'] ?? '').toString(), wk = (config['ts_write'] ?? '').toString();
    if (ch.isEmpty || wk.isEmpty) return cloudStatus = 'Enter the ThingSpeak Channel ID and Write API key first';
    cloudBusy = true;
    cloudLastTry = DateTime.now();
    notifyListeners();
    var total = 0;
    try {
      for (var round = 0; round < 30; round++) {
        final r = await _serial(() => _getJson('/api/rows', {'limit': '500'}, 15));
        final rows = (r['rows'] as List?) ?? const [];
        if (rows.isEmpty) break;
        final updates = [
          for (final x in rows)
            if (x is List && x.length >= 8)
              {
                'created_at':
                    DateTime.fromMillisecondsSinceEpoch((x[0] as num).toInt() * 1000, isUtc: true).toIso8601String(),
                'field1': x[1], 'field2': x[2], 'field3': x[5], 'field4': x[3],
                'field6': x[4], 'field7': x[6], 'field8': x[7],
              }
        ];
        await _serial(() async {
          await _unbindWifi(); // the hotspot has no internet: use mobile data for this request
          try {
            final res = await http
                .post(Uri.https('api.thingspeak.com', '/channels/$ch/bulk_update.json'),
                    headers: {'Content-Type': 'application/json'},
                    body: jsonEncode({'write_api_key': wk, 'updates': updates}))
                .timeout(const Duration(seconds: 25));
            if (res.statusCode != 200 && res.statusCode != 202) {
              throw res.statusCode == 401
                  ? 'ThingSpeak rejected the Write API key'
                  : 'ThingSpeak HTTP ${res.statusCode}';
            }
          } finally {
            await _bindWifi();
          }
        });
        await _serial(() => _getJson('/api/cloud/ack', {'next': '${r['next']}', 'rows': '${updates.length}', 'key': adminKey!}));
        total += updates.length;
        cloudStatus = 'Uploading… $total rows sent';
        notifyListeners();
        if (rows.length < 500) break;
        await Future.delayed(const Duration(seconds: 16)); // free ThingSpeak: one bulk update per 15 s
      }
      cloudStatus = total == 0 ? 'Up to date — nothing waiting' : 'Uploaded $total rows to ThingSpeak';
    } catch (e) {
      final s = '$e';
      cloudStatus = s.contains('ThingSpeak')
          ? 'Upload failed: $s'
          : 'Upload failed — no internet on mobile data? ($s)';
    } finally {
      cloudBusy = false;
      notifyListeners();
    }
    return cloudStatus!;
  }

  /// Checks the cloud path without adding a data point: mobile data → ThingSpeak → channel + read key.
  /// (The Write API key can only be proven by a real upload; ThingSpeak reports a wrong one as 401.)
  Future<String> testCloud() async {
    final ch = (config['ts_channel'] ?? '').toString(), rk = (config['ts_read'] ?? '').toString();
    if (ch.isEmpty) return cloudStatus = 'Test: enter and save the Channel ID first';
    cloudBusy = true;
    notifyListeners();
    try {
      final msg = await _serial(() async {
        await _unbindWifi();
        try {
          final res = await http
              .get(Uri.https('api.thingspeak.com', '/channels/$ch/feeds.json', {'results': '1', if (rk.isNotEmpty) 'api_key': rk}))
              .timeout(const Duration(seconds: 20));
          if (res.statusCode == 404) return 'Test: channel $ch not found — check the Channel ID';
          if (res.statusCode == 400 || res.statusCode == 401) {
            return 'Test: channel $ch is private and the Read API key is wrong or missing';
          }
          if (res.statusCode != 200) return 'Test: ThingSpeak answered HTTP ${res.statusCode}';
          final j = jsonDecode(res.body) as Map<String, dynamic>;
          final name = (j['channel'] as Map?)?['name'] ?? ch;
          final last = (j['channel'] as Map?)?['last_entry_id'];
          return 'Test OK: mobile data works · channel "$name" found · ${last ?? 0} entries so far';
        } finally {
          await _bindWifi();
        }
      });
      return cloudStatus = msg;
    } catch (e) {
      return cloudStatus = 'Test failed: no internet on mobile data? ($e)';
    } finally {
      cloudBusy = false;
      notifyListeners();
    }
  }

  // ------------------------------------------------------------ files & alerts ---

  /// Deletes one day file or a month folder on ESP 2 (admin). ESP 2 records a FILE_DELETED event.
  Future<String?> deleteFile(String path, String fs) =>
      _command('/api/file/delete', {'path': path, if (fs.isNotEmpty) 'fs': fs}, 'File deleted', path);

  /// SD card space in MB (null when there is no card).
  ({int total, int used, int free})? get sdSpace {
    final t = _num(device['sd_total_mb']), u = _num(device['sd_used_mb']);
    if (device['sd'] != true || t == null || u == null || t <= 0) return null;
    return (total: t.toInt(), used: u.toInt(), free: (t - u).toInt());
  }

  int get cloudPendingRows => ((_num(device['cloud_pending_bytes']) ?? 0) / 45).round();

  /// Problems the people in charge should act on. Shown on Home and sent as phone notifications.
  List<AppAlert> alerts = const [];
  final Set<String> _notified = {};
  bool _askedNotify = false;

  void _checkAlerts() {
    final d = device;
    final list = <AppAlert>[];
    final up = (_num(d['uptime_s']) ?? 0).toInt();
    if (d['link_ok'] == false && up > 180) {
      final last = (_num(d['esp1_last_s']) ?? -1).toInt();
      list.add(AppAlert(
        'link',
        'ESP 1 (sensor box) is not connected',
        '${last < 0 ? 'No reading from ESP 1 since ESP 2 started.' : 'No reading from ESP 1 for ${(last / 60).round()} min.'} '
            'Check the ESP 1 black box: is its adaptor plugged in and switched on (LED lights each minute)? '
            'Is the box still in place and within range of ESP 2? Unplug and replug its adaptor to restart it. '
            'Meanwhile the dehumidifier is kept OFF for safety.',
        AlertLevel.danger,
        target: 4,
      ));
    } else if (d['link_ok'] == true && d['ok'] == false) {
      list.add(const AppAlert('sensor', 'DHT22 sensor not reading',
          'ESP 1 is connected but its sensor gives no values. Check the DHT22 cable on the ESP 1 box (3V3, GPIO4, GND).',
          AlertLevel.warning,
          target: 4));
    }
    final sd = sdSpace;
    if (d.isNotEmpty && d['sd'] == false) {
      list.add(const AppAlert('sd', 'No SD card in ESP 2',
          'Readings are being saved to ESP 2\'s small internal memory. Insert the SD card, then Settings → Device tools → Re-check SD card.',
          AlertLevel.warning,
          target: 2));
    } else if (sd != null && sd.free <= 1024) {
      list.add(AppAlert('sd', 'SD card almost full: ${sd.free} MB left',
          'Download the old files (Files tab → open a day → Share/Excel), then delete them, or replace the SD card.',
          AlertLevel.warning,
          target: 2));
    }
    final pend = cloudPendingRows;
    final lastUp = (_num(d['cloud_last_upload']) ?? 0).toInt();
    final sinceUp = lastUp == 0 ? null : DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(lastUp * 1000));
    if ((d['cloud_channel'] ?? '').toString().isNotEmpty &&
        (pend >= 1440 || (pend >= 60 && (sinceUp == null || sinceUp > const Duration(hours: 24))))) {
      list.add(AppAlert(
        'cloud',
        'Upload the data to the cloud',
        '$pend readings (${(pend / 1440).toStringAsFixed(1)} days) are waiting on ESP 2'
            '${sinceUp == null ? '' : '; last upload ${sinceUp.inHours} h ago'}. '
            '${isAdmin ? 'Turn mobile data ON and tap Settings → Cloud → Upload now.' : 'Ask the admin to upload them (Settings → Cloud → Upload now).'}',
        AlertLevel.info,
        target: 4,
      ));
    }
    if (d['clock_trusted'] == false) {
      list.add(const AppAlert('clock', 'ESP 2 clock not confirmed',
          'Readings are kept in memory until the time is confirmed. Keep this app connected for a minute, or check that ESP 1 is running.',
          AlertLevel.warning,
          target: 4));
    }
    alerts = list;
    _notify(list);
  }

  Future<void> _notify(List<AppAlert> list) async {
    final now = list.map((a) => a.id).toSet();
    for (final id in _notified.difference(now).toList()) {       // problem solved: remove its notification
      _notified.remove(id);
      try {
        await _net.invokeMethod('cancelNotify', {'id': AppAlert.idNum(id)});
      } catch (_) {}
    }
    for (final a in list) {
      if (_notified.contains(a.id)) continue;                     // one notification per problem
      _notified.add(a.id);
      try {
        if (!_askedNotify) {
          _askedNotify = true;
          await _net.invokeMethod('askNotifyPermission');
        }
        await _net.invokeMethod('notify', {'id': AppAlert.idNum(a.id), 'title': a.title, 'text': a.text});
      } catch (_) {}
    }
  }

  /// m = 'auto', 'off' or 'on'.
  Future<String?> setEspMode(String m) =>
      _command('/api/mode', {'set': m}, 'Mode set to ${m.toUpperCase()}', _modeText(m.toUpperCase()));

  Future<String?> startRelayTest({int cycles = 3, int intervalMs = 1000}) => _command(
      '/api/relay/test',
      {'cycles': '$cycles', 'interval_ms': '$intervalMs'},
      'Relay test started',
      '$cycles ON/OFF cycles · ${(intervalMs / 1000).toStringAsFixed(1)} s each');

  Future<String?> stopRelayTest() => _command('/api/relay/test', {'stop': '1'}, 'Relay test stopped', '');

  /// The ESP32's flash log (the record for the paper), as CSV text.
  Future<String> fetchDeviceLog() async {
    final res = await http.get(Uri.http(espHost, '/log.csv')).timeout(const Duration(seconds: 15));
    if (res.statusCode != 200) throw 'HTTP ${res.statusCode}';
    return res.body;
  }

  /// CSV for the clipboard: the device log for ESP32, otherwise loaded readings.
  Future<(String, String)> exportCsv() async {
    if (isEsp) {
      final csv = await fetchDeviceLog();
      final lines = '\n'.allMatches(csv.trim()).length;
      return (csv, '$lines log lines from the ESP32 copied as CSV');
    }
    return (toCsv(), '${readings.length} readings copied as CSV');
  }

  // ---------------------------------------------------------------- demo ---

  void _seedDemo() {
    _simRh = 64;
    _simT = 30.2;
    _simRelay = false;
    _simSinceSwitch = 99;
    final now = DateTime.now();
    _addEvent(now.subtract(const Duration(seconds: 3 * 121)), EventKind.info, 'Main ESP booted',
        'Demo mode · CONTROL · relay OFF (fail-safe)');
    for (var i = 120; i > 0; i--) {
      _stepDemo(now.subtract(Duration(seconds: 3 * i)));
    }
  }

  /// Simple room model: moisture drifts toward a humid outdoor level through the
  /// open windows; the dehumidifier pulls it down while the relay is ON.
  void _stepDemo(DateTime t) {
    const outdoor = 72.0;
    var d = (outdoor - _simRh) * 0.03 + (_rng.nextDouble() - 0.5) * 0.6;
    if (_simRelay) d -= 0.9;
    _simRh = (_simRh + d).clamp(35.0, 90.0);
    _simT += (30.5 - _simT) * 0.05 + (_rng.nextDouble() - 0.5) * 0.08 + (_simRelay ? 0.015 : 0);
    _simSinceSwitch++;

    if (!_simRelay && _simRh >= settings.rhOn && _simSinceSwitch >= 4) {
      _simRelay = true;
      _simSinceSwitch = 0;
      _addEvent(t, EventKind.relayOn, 'Dehumidifier ON',
          'RH ${_simRh.toStringAsFixed(1)}% ≥ ${settings.rhOn.toStringAsFixed(0)}%');
    } else if (_simRelay && _simRh <= settings.rhOff && _simSinceSwitch >= 4) {
      _simRelay = false;
      _simSinceSwitch = 0;
      _addEvent(t, EventKind.relayOff, 'Dehumidifier OFF',
          'RH ${_simRh.toStringAsFixed(1)}% ≤ ${settings.rhOff.toStringAsFixed(0)}%');
    }
    final unit = _simRelay
        ? _simRh - 7 + (_rng.nextDouble() - 0.5) * 1.5
        : _simRh - 1.2 + (_rng.nextDouble() - 0.5) * 0.8;
    readings.add(Reading(
      time: t,
      rh: _simRh,
      temp: _simT,
      relayOn: _simRelay,
      rawRh: _simRh - 1.2,
      unitRh: unit,
      note: 'demo',
    ));
    if (readings.length > 300) readings.removeAt(0);
  }

  void _addEvent(DateTime t, EventKind k, String title, [String detail = '']) {
    events.insert(0, LogEvent(t, k, title, detail));
    if (events.length > 200) events.removeLast();
  }

  // ----------------------------------------------------------- ThingSpeak ---

  Future<void> _fetchThingSpeak() async {
    final id = settings.channelId.trim();
    if (id.isEmpty) {
      error = 'Add your ThingSpeak channel ID in Settings.';
      notifyListeners();
      return;
    }
    loading = true;
    notifyListeners();
    try {
      final q = <String, String>{'results': '${settings.results}', 'status': 'true'};
      if (settings.readKey.trim().isNotEmpty) q['api_key'] = settings.readKey.trim();
      final uri = Uri.https('api.thingspeak.com', '/channels/$id/feeds.json', q);
      await _unbindWifi(); // make sure this request goes over a network with internet
      final res = await http.get(uri).timeout(const Duration(seconds: 12));
      if (res.statusCode != 200) throw 'HTTP ${res.statusCode}';
      final body = jsonDecode(res.body);
      if (body is! Map) throw 'channel not found or wrong Read API key';
      channelName = (body['channel'] as Map?)?['name']?.toString();
      final feeds = (body['feeds'] as List?) ?? const [];
      final list = <Reading>[];
      for (final f in feeds) {
        if (f is! Map) continue;
        final rh = _num(f['field1']);
        final t = _num(f['field2']);
        final time = DateTime.tryParse('${f['created_at']}');
        if (rh == null || t == null || time == null) continue;
        list.add(Reading(
          time: time.toLocal(),
          rh: rh,
          temp: t,
          relayOn: (_num(f['field3']) ?? 0) >= 0.5,
          rawRh: _num(f['field4']),
          unitRh: _num(f['field5']),
          note: (f['status'] ?? '').toString(),
        ));
      }
      readings
        ..clear()
        ..addAll(list);
      _deriveEvents();
      error = list.isEmpty ? 'Connected, but the channel has no readings yet.' : null;
      lastFetch = DateTime.now();
    } catch (e) {
      error = 'Could not load ThingSpeak data ($e).';
    }
    loading = false;
    notifyListeners();
  }

  void _deriveEvents() {
    events.clear();
    for (var i = 0; i < readings.length; i++) {
      final r = readings[i];
      if (i == 0) {
        _addEvent(r.time, EventKind.info, 'Oldest loaded record',
            'Relay ${r.relayOn ? 'ON' : 'OFF'} · RH ${r.rh.toStringAsFixed(1)}%');
        continue;
      }
      final p = readings[i - 1];
      if (r.time.difference(p.time) > const Duration(minutes: 45)) {
        _addEvent(r.time, EventKind.warning, 'Data gap',
            'No cloud record from ${hhmm(p.time)} to ${hhmm(r.time)} — check the memory card');
      }
      if (r.relayOn != p.relayOn) {
        _addEvent(
            r.time,
            r.relayOn ? EventKind.relayOn : EventKind.relayOff,
            r.relayOn ? 'Dehumidifier ON' : 'Dehumidifier OFF',
            'RH ${r.rh.toStringAsFixed(1)}%');
      }
    }
  }

  static double? _num(Object? v) => v == null ? null : double.tryParse(v.toString());

  /// CSV of the loaded readings.
  String toCsv() {
    final b = StringBuffer('timestamp,rh_corrected,temp_corrected,rh_raw,relay_on,rh_at_unit\n');
    for (final r in readings) {
      b.writeln('${ymd(r.time)} ${hhmmss(r.time)},${r.rh.toStringAsFixed(1)},'
          '${r.temp.toStringAsFixed(1)},${r.rawRh?.toStringAsFixed(1) ?? ''},'
          '${r.relayOn ? 1 : 0},${r.unitRh?.toStringAsFixed(1) ?? ''}');
    }
    return b.toString();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}
