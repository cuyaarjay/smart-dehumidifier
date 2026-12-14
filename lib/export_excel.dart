import 'dart:math' as math;
import 'dart:typed_data';

import 'package:excel/excel.dart';

import 'models.dart';

/// One averaged record from the ESP32 flash log (/log.csv) or the app.
class LogRow {
  const LogRow({
    required this.time,
    required this.rh,
    required this.temp,
    this.uptimeS,
    this.rawRh,
    this.rawTemp,
    this.samples,
    this.relayOn,
    this.mode,
    this.backfill,
  });

  final DateTime? time; // null when the ESP32 clock was not set yet
  final double rh, temp;
  final int? uptimeS, samples;
  final double? rawRh, rawTemp;
  final bool? relayOn;
  final String? mode; // AUTO / OFF / ON
  /// true = sent late by ESP 1 after a link drop (stored with its real time);
  /// false = arrived live; null = older log without the column.
  final bool? backfill;
}

/// Parses the ESP 2 log:
/// timestamp,uptime_s,rh_percent,temp_c,rh_raw,temp_raw,samples,time_source,relay,relay_on_pct,mode,link,source
/// Rows are returned in time order (backfilled rows are written when they arrive, so they
/// can sit later in the file) and each minute appears once.
List<LogRow> parseDeviceLog(String csv) {
  final rows = <LogRow>[];
  for (final line in csv.split(RegExp(r'\r?\n'))) {
    final f = line.split(',');
    if (f.length < 7 || f[0] == 'timestamp') continue;
    final rh = double.tryParse(f[2]), t = double.tryParse(f[3]);
    if (rh == null || t == null) continue;
    final src = f.length > 12 ? f[12].trim().toLowerCase() : '';
    rows.add(LogRow(
      time: f[0].trim().isEmpty ? null : DateTime.tryParse(f[0].trim().replaceFirst(' ', 'T')),
      uptimeS: int.tryParse(f[1]),
      rh: rh,
      temp: t,
      rawRh: double.tryParse(f[4]),
      rawTemp: double.tryParse(f[5]),
      samples: int.tryParse(f[6]),
      relayOn: f.length > 8 ? f[8].trim() == 'ON' : null,
      mode: f.length > 10 && f[10].trim().isNotEmpty ? f[10].trim() : null,
      backfill: src.isEmpty ? null : src == 'backfill',
    ));
  }
  rows.sort((a, b) => (a.time ?? DateTime(0)).compareTo(b.time ?? DateTime(0)));
  final out = <LogRow>[];
  for (final r in rows) {
    final p = out.isEmpty ? null : out.last;
    if (r.time != null && p?.time != null && _minute(r.time!) == _minute(p!.time!)) continue; // same minute twice
    out.add(r);
  }
  return out;
}

int _minute(DateTime t) => t.millisecondsSinceEpoch ~/ 60000;

/// Data completeness of a 1-minute log: live, backfilled and missing minutes
/// between the first and the last time-stamped row.
({int live, int backfill, int missing, int expected}) completeness(List<LogRow> log) {
  final t = log.where((r) => r.time != null).toList();
  if (t.isEmpty) return (live: 0, backfill: 0, missing: 0, expected: 0);
  final mins = t.map((r) => _minute(r.time!)).toSet();
  final expected = _minute(t.last.time!) - _minute(t.first.time!) + 1;
  final bf = t.where((r) => r.backfill == true).length;
  return (live: t.length - bf, backfill: bf, missing: math.max(0, expected - mins.length), expected: expected);
}

List<LogRow> rowsFromReadings(List<Reading> r) => [
      for (final x in r)
        LogRow(time: x.time, rh: x.rh, temp: x.temp, rawRh: x.rawRh, relayOn: x.relayOn),
    ];

class _S {
  _S(List<double> v)
      : n = v.length,
        mean = v.isEmpty ? double.nan : v.reduce((a, b) => a + b) / v.length,
        min = v.isEmpty ? double.nan : v.reduce(math.min),
        max = v.isEmpty ? double.nan : v.reduce(math.max),
        sd = _sd(v);
  final int n;
  final double mean, sd, min, max;

  static double _sd(List<double> v) {
    if (v.length < 2) return 0;
    final m = v.reduce((a, b) => a + b) / v.length;
    return math.sqrt(v.map((x) => (x - m) * (x - m)).reduce((a, b) => a + b) / (v.length - 1));
  }
}

String zoneLabel(double rh) => rh < 40 ? 'Dry (<40%)' : (rh <= 60 ? 'Within 40–60%' : 'Humid (>60%)');

/// Builds the .xlsx workbook: Summary, Data log, Daily means, 1-min readings.
Uint8List buildWorkbook({
  required List<LogRow> log,
  required List<Reading> minute,
  required Map<String, String> info,
  String logTitle = 'Data log',
}) {
  final x = Excel.createExcel();
  x.rename(x.getDefaultSheet()!, 'Summary');

  const lime = 'FFC8F23A';
  final head = CellStyle(
    bold: true,
    backgroundColorHex: ExcelColor.fromHexString(lime),
    fontColorHex: ExcelColor.black,
    horizontalAlign: HorizontalAlign.Center,
  );
  final title = CellStyle(bold: true, fontSize: 14);
  final bold = CellStyle(bold: true);
  final dim = CellStyle(italic: true, fontColorHex: ExcelColor.fromHexString('FF6B7280'));
  final one = CellStyle(numberFormat: const CustomNumericNumFormat(formatCode: '0.0'));
  final two = CellStyle(numberFormat: const CustomNumericNumFormat(formatCode: '0.00'));
  final dt = CellStyle(numberFormat: const CustomDateTimeNumFormat(formatCode: 'yyyy-mm-dd hh:mm'));
  final day = CellStyle(numberFormat: const CustomDateTimeNumFormat(formatCode: 'yyyy-mm-dd'));

  void put(String s, int col, int row, CellValue? v, [CellStyle? st]) =>
      x.updateCell(s, CellIndex.indexByColumnRow(columnIndex: col, rowIndex: row), v, cellStyle: st);
  CellValue txt(String s) => TextCellValue(s);
  CellValue? dbl(double? v) => v == null || v.isNaN ? null : DoubleCellValue(v);
  CellValue date(DateTime t) =>
      DateTimeCellValue(year: t.year, month: t.month, day: t.day, hour: t.hour, minute: t.minute, second: t.second);
  void headers(String s, int row, List<String> h) {
    for (var i = 0; i < h.length; i++) {
      put(s, i, row, txt(h[i]), head);
    }
  }

  // ------------------------------------------------------------ Data log ---
  const sLog = 'Data log';
  final hasRelay = log.any((r) => r.relayOn != null);
  final hasMode = log.any((r) => r.mode != null);
  final hasSource = log.any((r) => r.backfill != null);
  final hasSamples = log.any((r) => (r.samples ?? 1) > 1); // older 5-minute averaged logs
  final cols = <(String, double)>[
    ('No.', 6), ('Date & time', 18), ('RH (%)', 9), ('Temperature (°C)', 16), ('RH raw (%)', 11), ('Temp raw (°C)', 13),
    if (hasSamples) ('Samples averaged', 16), ('Zone', 15), if (hasRelay) ('Relay', 8), if (hasMode) ('Mode', 8),
    if (hasSource) ('Source', 11), ('Uptime (s)', 11),
  ];
  headers(sLog, 0, [for (final c in cols) c.$1]);
  final late = CellStyle(backgroundColorHex: ExcelColor.fromHexString('FFFFF2CC')); // backfilled rows: light amber
  final lateOne = CellStyle(
      backgroundColorHex: ExcelColor.fromHexString('FFFFF2CC'), numberFormat: const CustomNumericNumFormat(formatCode: '0.0'));
  final lateDt = CellStyle(
      backgroundColorHex: ExcelColor.fromHexString('FFFFF2CC'),
      numberFormat: const CustomDateTimeNumFormat(formatCode: 'yyyy-mm-dd hh:mm'));
  for (var i = 0; i < log.length; i++) {
    final r = log[i], row = i + 1;
    final b = r.backfill == true;
    var c = 0;
    put(sLog, c++, row, IntCellValue(row), b ? late : null);
    put(sLog, c++, row, r.time == null ? txt('(clock not set)') : date(r.time!), r.time == null ? dim : (b ? lateDt : dt));
    for (final v in [r.rh, r.temp, r.rawRh, r.rawTemp]) {
      put(sLog, c++, row, dbl(v), b ? lateOne : one);
    }
    if (hasSamples) put(sLog, c++, row, r.samples == null ? null : IntCellValue(r.samples!), b ? late : null);
    put(sLog, c++, row, txt(zoneLabel(r.rh)), b ? late : null);
    if (hasRelay) put(sLog, c++, row, txt(r.relayOn == true ? 'ON' : 'OFF'), b ? late : null);
    if (hasMode) put(sLog, c++, row, txt(r.mode ?? ''), b ? late : null);
    if (hasSource) put(sLog, c++, row, txt(b ? 'Backfill' : 'Live'), b ? late : null);
    put(sLog, c++, row, r.uptimeS == null ? null : IntCellValue(r.uptimeS!), b ? late : null);
  }
  final logSheet = x[sLog];
  for (var i = 0; i < cols.length; i++) {
    logSheet.setColumnWidth(i, cols[i].$2);
  }

  // --------------------------------------------------------- Daily means ---
  const sDay = 'Daily means';
  headers(sDay, 0, ['Date', 'Records', 'Mean RH (%)', 'SD RH', 'Min RH (%)', 'Max RH (%)', '% within 40–60%', 'Mean temp (°C)']);
  final byDay = <DateTime, List<LogRow>>{};
  for (final r in log) {
    if (r.time == null) continue;
    byDay.putIfAbsent(DateTime(r.time!.year, r.time!.month, r.time!.day), () => []).add(r);
  }
  final days = byDay.keys.toList()..sort();
  for (var i = 0; i < days.length; i++) {
    final rs = byDay[days[i]]!;
    final s = _S([for (final r in rs) r.rh]);
    final t = _S([for (final r in rs) r.temp]);
    final inRange = rs.where((r) => r.rh >= 40 && r.rh <= 60).length / rs.length * 100;
    final row = i + 1;
    put(sDay, 0, row, DateTimeCellValue(year: days[i].year, month: days[i].month, day: days[i].day, hour: 0, minute: 0), day);
    put(sDay, 1, row, IntCellValue(s.n));
    put(sDay, 2, row, dbl(s.mean), two);
    put(sDay, 3, row, dbl(s.sd), two);
    put(sDay, 4, row, dbl(s.min), one);
    put(sDay, 5, row, dbl(s.max), one);
    put(sDay, 6, row, dbl(inRange), one);
    put(sDay, 7, row, dbl(t.mean), two);
  }
  if (days.isEmpty) put(sDay, 0, 1, txt('No time-stamped records yet (the ESP32 clock is set when the app connects).'), dim);
  final daySheet = x[sDay];
  for (var i = 0; i < 8; i++) {
    daySheet.setColumnWidth(i, i == 0 ? 13 : 15);
  }

  // ------------------------------------------------------ 1-min readings ---
  if (minute.isNotEmpty) {
    const sMin = '1-min readings';
    headers(sMin, 0, ['Date & time', 'RH (%)', 'Temperature (°C)', 'Zone']);
    for (var i = 0; i < minute.length; i++) {
      final r = minute[i], row = i + 1;
      put(sMin, 0, row, date(r.time), dt);
      put(sMin, 1, row, dbl(r.rh), one);
      put(sMin, 2, row, dbl(r.temp), one);
      put(sMin, 3, row, txt(zoneLabel(r.rh)));
    }
    final m = x[sMin];
    m.setColumnWidth(0, 18);
    m.setColumnWidth(1, 9);
    m.setColumnWidth(2, 16);
    m.setColumnWidth(3, 15);
  }

  // ------------------------------------------------------------- Summary ---
  const sSum = 'Summary';
  var row = 0;
  put(sSum, 0, row++, txt('Smart Dehumidifier — Room humidity log'), title);
  put(sSum, 0, row++, txt('Pre-prototype data (ESP32 + DHT22)'), dim);
  row++;
  for (final e in info.entries) {
    put(sSum, 0, row, txt(e.key), bold);
    put(sSum, 1, row++, txt(e.value));
  }
  row++;
  final rhS = _S([for (final r in log) r.rh]);
  final tS = _S([for (final r in log) r.temp]);
  final timed = log.where((r) => r.time != null).map((r) => r.time!).toList()..sort();
  put(sSum, 0, row, txt('Records in $logTitle'), bold);
  put(sSum, 1, row++, IntCellValue(log.length));
  if (timed.isNotEmpty) {
    put(sSum, 0, row, txt('First record'), bold);
    put(sSum, 1, row++, date(timed.first), dt);
    put(sSum, 0, row, txt('Last record'), bold);
    put(sSum, 1, row++, date(timed.last), dt);
    put(sSum, 0, row, txt('Days covered'), bold);
    put(sSum, 1, row++, IntCellValue(days.length));
  }
  if (log.any((r) => r.backfill != null)) {
    final k = completeness(log);
    row++;
    put(sSum, 0, row++, txt('Data completeness (1 reading per minute)'), title);
    for (final (label, v) in [
      ('Minutes from first to last record', k.expected),
      ('Live readings', k.live),
      ('Backfilled readings (sent late after a link drop)', k.backfill),
      ('Missing minutes', k.missing),
    ]) {
      put(sSum, 0, row, txt(label), bold);
      put(sSum, 1, row++, IntCellValue(v));
    }
    put(sSum, 0, row, txt('Completeness (%)'), bold);
    put(sSum, 1, row++, dbl(k.expected == 0 ? null : (k.live + k.backfill) / k.expected * 100), one);
  }
  row++;
  put(sSum, 0, row, txt('Descriptive statistics (Specific Problem 3)'), title);
  row++;
  headers(sSum, row++, ['Measure', 'RH (%)', 'Temperature (°C)']);
  for (final (label, a, b) in [
    ('Mean', rhS.mean, tS.mean),
    ('Standard deviation', rhS.sd, tS.sd),
    ('Minimum', rhS.min, tS.min),
    ('Maximum', rhS.max, tS.max),
  ]) {
    put(sSum, 0, row, txt(label), bold);
    put(sSum, 1, row, dbl(a), two);
    put(sSum, 2, row++, dbl(b), two);
  }
  if (log.isNotEmpty) {
    double pct(bool Function(LogRow) f) => log.where(f).length / log.length * 100;
    for (final (label, v) in [
      ('% of records within 40–60% RH', pct((r) => r.rh >= 40 && r.rh <= 60)),
      ('% of records above 60% RH', pct((r) => r.rh > 60)),
      ('% of records below 40% RH', pct((r) => r.rh < 40)),
    ]) {
      put(sSum, 0, row, txt(label), bold);
      put(sSum, 1, row++, dbl(v), one);
    }
  }
  row++;
  put(sSum, 0, row++, txt('Each Data log row is one DHT22 reading for that minute, taken by ESP 1.'), dim);
  put(sSum, 0, row++,
      txt('Source "Backfill" (amber rows): read on time by ESP 1 but delivered late after a radio link drop; stored with its real time.'),
      dim);
  put(sSum, 0, row++,
      txt('RH / Temperature: values used by the controller (calibration, if any, is recorded as a CALIBRATION event). '
          'RH raw / Temp raw: the DHT22 readings as measured.'),
      dim);
  final sum = x[sSum];
  sum.setColumnWidth(0, 34);
  sum.setColumnWidth(1, 30);
  sum.setColumnWidth(2, 18);

  x.setDefaultSheet(sSum);
  return Uint8List.fromList(x.encode()!);
}
