import 'dart:io';

import 'package:excel/excel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_dehumidifier/export_excel.dart';
import 'package:smart_dehumidifier/models.dart';

const sampleLog = '''timestamp,uptime_s,rh_percent,temp_c,rh_raw,temp_raw,samples,time_source
,300,74.2,30.1,74.2,30.1,60,none
2026-12-06 09:00:00,600,73.0,30.4,73.0,30.4,60,app
2026-12-06 09:05:00,900,59.5,30.6,59.5,30.6,60,app
2026-12-07 09:00:00,87000,55.0,29.8,55.0,29.8,60,app
''';

void main() {
  test('parses the ESP32 log, including rows logged before the clock was set', () {
    final rows = parseDeviceLog(sampleLog);
    expect(rows.length, 4);
    expect(rows[0].time, isNull);
    expect(rows[1].time, DateTime(2026, 12, 6, 9));
    expect(rows[2].rh, 59.5);
    expect(rows[3].samples, 60);
  });

  test('builds a valid workbook with Summary, Data log and Daily means', () {
    final rows = parseDeviceLog(sampleLog);
    final minute = [
      Reading(time: DateTime(2026, 12, 6, 9, 1), rh: 72.9, temp: 30.4, relayOn: false),
      Reading(time: DateTime(2026, 12, 6, 9, 2), rh: 72.7, temp: 30.5, relayOn: false),
    ];
    final bytes = buildWorkbook(log: rows, minute: minute, info: {'Location': 'My room'});

    final out = Platform.environment['XLSX_OUT'];
    if (out != null) File(out).writeAsBytesSync(bytes);

    final x = Excel.decodeBytes(bytes);
    expect(x.tables.keys, containsAll(['Summary', 'Data log', 'Daily means', '1-min readings']));

    final log = x.tables['Data log']!;
    expect(log.maxRows, 5); // header + 4 records
    expect(_n(log.rows[2][2]!.value), 73.0);
    expect(log.rows[1][1]!.value.toString(), '(clock not set)');

    final days = x.tables['Daily means']!;
    expect(days.maxRows, 3); // header + 2 days (row without time excluded)
    expect(_n(days.rows[1][1]!.value), 2);
    expect(_n(days.rows[1][2]!.value), closeTo(66.25, 1e-9));
  });
}

double _n(CellValue? v) => switch (v) {
      DoubleCellValue(:final value) => value,
      IntCellValue(:final value) => value.toDouble(),
      _ => double.nan,
    };
