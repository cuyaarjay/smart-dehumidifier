import 'dart:math' as math;

import 'package:shared_preferences/shared_preferences.dart';

/// One record from the Main ESP (Receiver).
/// ThingSpeak mapping: field1 RH (corrected), field2 temperature, field3 relay
/// state (0/1), field4 raw RH, field5 RH at the unit (optional 2nd DHT22),
/// status = device (RTC) timestamp or note.
class Reading {
  const Reading({
    required this.time,
    required this.rh,
    required this.temp,
    required this.relayOn,
    this.rawRh,
    this.unitRh,
    this.note = '',
  });

  final DateTime time;
  final double rh;
  final double temp;
  final bool relayOn;
  final double? rawRh;
  final double? unitRh;
  final String note;
}

enum EventKind { relayOn, relayOff, info, warning }

enum AlertLevel { danger, warning, info }

/// A problem shown on Home and sent once as a phone notification.
class AppAlert {
  const AppAlert(this.id, this.title, this.text, this.level, {this.target});

  final String id; // link, sensor, sd, cloud, clock
  final String title, text;
  final AlertLevel level;
  final int? target; // tab to open: 2 Files, 4 Settings

  static int idNum(String id) => switch (id) { 'link' => 11, 'sensor' => 12, 'sd' => 13, 'cloud' => 14, _ => 15 };
}

class LogEvent {
  const LogEvent(this.time, this.kind, this.title, [this.detail = '']);
  final DateTime time;
  final EventKind kind;
  final String title;
  final String detail;
}

enum DataSource { demo, esp32, thingSpeak }

class AppSettings {
  const AppSettings({
    this.source = DataSource.esp32,
    this.espHost = '192.168.4.1',
    this.channelId = '',
    this.readKey = '',
    this.refreshSeconds = 30,
    this.results = 200,
    this.rhOn = 60,
    this.rhOff = 55,
    this.classroom = 'My room · pre-prototype test',
  });

  final DataSource source;
  final String espHost;
  final String channelId;
  final String readKey;
  final int refreshSeconds;
  final int results;
  final double rhOn;
  final double rhOff;
  final String classroom;

  AppSettings copyWith({
    DataSource? source,
    String? espHost,
    String? channelId,
    String? readKey,
    int? refreshSeconds,
    int? results,
    double? rhOn,
    double? rhOff,
    String? classroom,
  }) =>
      AppSettings(
        source: source ?? this.source,
        espHost: espHost ?? this.espHost,
        channelId: channelId ?? this.channelId,
        readKey: readKey ?? this.readKey,
        refreshSeconds: refreshSeconds ?? this.refreshSeconds,
        results: results ?? this.results,
        rhOn: rhOn ?? this.rhOn,
        rhOff: rhOff ?? this.rhOff,
        classroom: classroom ?? this.classroom,
      );

  static AppSettings fromPrefs(SharedPreferences p) {
    const d = AppSettings();
    return AppSettings(
      source: switch (p.getString('source')) {
        'thingspeak' => DataSource.thingSpeak,
        'demo' => DataSource.demo,
        _ => DataSource.esp32,
      },
      espHost: p.getString('espHost') ?? d.espHost,
      channelId: p.getString('channelId') ?? d.channelId,
      readKey: p.getString('readKey') ?? d.readKey,
      refreshSeconds: p.getInt('refreshSeconds') ?? d.refreshSeconds,
      results: p.getInt('results') ?? d.results,
      rhOn: p.getDouble('rhOn') ?? d.rhOn,
      rhOff: p.getDouble('rhOff') ?? d.rhOff,
      classroom: p.getString('classroom') ?? d.classroom,
    );
  }

  Future<void> save(SharedPreferences p) async {
    await p.setString('source', switch (source) {
      DataSource.thingSpeak => 'thingspeak',
      DataSource.demo => 'demo',
      DataSource.esp32 => 'esp32',
    });
    await p.setString('espHost', espHost);
    await p.setString('channelId', channelId);
    await p.setString('readKey', readKey);
    await p.setInt('refreshSeconds', refreshSeconds);
    await p.setInt('results', results);
    await p.setDouble('rhOn', rhOn);
    await p.setDouble('rhOff', rhOff);
    await p.setString('classroom', classroom);
  }
}

/// Descriptive statistics used in the thesis (Specific Problem 3) plus duty cycle.
class Stats {
  const Stats({
    required this.n,
    required this.mean,
    required this.sd,
    required this.min,
    required this.max,
    required this.inRangePct,
    required this.dutyPct,
    required this.meanTemp,
    this.meanUnitRh,
  });

  final int n;
  final double mean, sd, min, max, inRangePct, dutyPct, meanTemp;
  final double? meanUnitRh;

  static Stats? of(List<Reading> r) {
    if (r.isEmpty) return null;
    final n = r.length;
    final rh = r.map((e) => e.rh).toList();
    final mean = rh.reduce((a, b) => a + b) / n;
    final sd = n > 1
        ? math.sqrt(rh.map((v) => (v - mean) * (v - mean)).reduce((a, b) => a + b) / (n - 1))
        : 0.0;
    final inRange = rh.where((v) => v >= 40 && v <= 60).length;
    final on = r.where((e) => e.relayOn).length;
    final unit = r.where((e) => e.unitRh != null).map((e) => e.unitRh!).toList();
    return Stats(
      n: n,
      mean: mean,
      sd: sd,
      min: rh.reduce(math.min),
      max: rh.reduce(math.max),
      inRangePct: inRange / n * 100,
      dutyPct: on / n * 100,
      meanTemp: r.map((e) => e.temp).reduce((a, b) => a + b) / n,
      meanUnitRh: unit.isEmpty ? null : unit.reduce((a, b) => a + b) / unit.length,
    );
  }
}

/// NOAA heat index (°C in, °C out).
double heatIndexC(double tC, double rh) {
  final t = tC * 9 / 5 + 32;
  var hi = 0.5 * (t + 61 + (t - 68) * 1.2 + rh * 0.094);
  if ((hi + t) / 2 >= 80) {
    hi = -42.379 +
        2.04901523 * t +
        10.14333127 * rh -
        .22475541 * t * rh -
        .00683783 * t * t -
        .05481717 * rh * rh +
        .00122874 * t * t * rh +
        .00085282 * t * rh * rh -
        .00000199 * t * t * rh * rh;
  }
  return (hi - 32) * 5 / 9;
}

/// Dew point (°C), Magnus formula.
double dewPointC(double tC, double rh) {
  const a = 17.62, b = 243.12;
  final g = math.log(rh.clamp(1, 100) / 100) + a * tC / (b + tC);
  return b * g / (a - g);
}

String two(int v) => v.toString().padLeft(2, '0');
String hhmm(DateTime t) => '${two(t.hour)}:${two(t.minute)}';
String hhmmss(DateTime t) => '${hhmm(t)}:${two(t.second)}';
String ymd(DateTime t) => '${t.year}-${two(t.month)}-${two(t.day)}';

String ago(DateTime t) {
  final d = DateTime.now().difference(t);
  if (d.inSeconds < 5) return 'just now';
  if (d.inSeconds < 60) return '${d.inSeconds}s ago';
  if (d.inMinutes < 60) return '${d.inMinutes} min ago';
  if (d.inHours < 24) return '${d.inHours} h ago';
  return '${d.inDays} d ago';
}
