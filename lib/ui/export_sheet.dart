import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../controller.dart';
import '../export_excel.dart';
import '../models.dart';
import '../theme.dart';
import 'widgets.dart';

const _net = MethodChannel('smartdehum/network');
const _xlsxMime = 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';

/// Bottom sheet: export the log as an Excel workbook (save or share), or CSV.
Future<void> showExportSheet(BuildContext context, DehumController c) => showModalBottomSheet(
      context: context,
      backgroundColor: AppColors.card,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
      builder: (_) => _ExportSheet(c: c),
    );

class _ExportSheet extends StatefulWidget {
  const _ExportSheet({required this.c});

  final DehumController c;

  @override
  State<_ExportSheet> createState() => _ExportSheetState();
}

class _ExportSheetState extends State<_ExportSheet> {
  String? _busy; // which action is running
  String? _msg;
  bool _ok = true;

  DehumController get c => widget.c;

  String get _fileName {
    final t = DateTime.now();
    final kind = c.isEsp ? 'RoomLog' : (c.isDemo ? 'DemoLog' : 'CloudLog');
    return 'SmartDehum_${kind}_${ymd(t)}_${two(t.hour)}${two(t.minute)}.xlsx';
  }

  Future<(Uint8List, int)> _build() async {
    final List<LogRow> log;
    if (c.isEsp) {
      log = parseDeviceLog(await c.fetchDeviceLog());
    } else {
      log = rowsFromReadings(c.readings);
    }
    final now = DateTime.now();
    final d = c.device;
    final info = <String, String>{
      'Location': c.settings.classroom,
      'Data source': switch (c.settings.source) {
        DataSource.esp32 => 'ESP32 flash log (/log.csv) via hotspot ${c.espHost}',
        DataSource.thingSpeak => 'ThingSpeak channel ${c.settings.channelId}',
        DataSource.demo => 'Demo simulator (not real data)',
      },
      'Sensor': 'DHT22 (AM2302) on ESP 1, one reading per minute',
      if (c.isEsp) 'Log interval': 'Every 1 min (late readings after a link drop are filled in, marked "backfill")',
      if (c.isEsp && d['fw'] != null) 'Firmware': '${d['fw']}',
      'Control thresholds': 'ON ≥ ${c.settings.rhOn.toStringAsFixed(0)}%  ·  OFF ≤ ${c.settings.rhOff.toStringAsFixed(0)}%'
          '${c.hasRelay ? '' : '  (relay not fitted in this build)'}',
      'Acceptable range': '40–60% RH',
      'Exported': '${ymd(now)} ${hhmm(now)} (Philippine time, from the phone)',
    };
    final bytes = buildWorkbook(log: log, minute: c.isEsp ? c.readings : const [], info: info);
    return (bytes, log.length);
  }

  Future<void> _run(String which, Future<String> Function() action) async {
    setState(() {
      _busy = which;
      _msg = null;
    });
    try {
      final m = await action();
      setState(() {
        _ok = true;
        _msg = m;
      });
    } catch (e) {
      setState(() {
        _ok = false;
        _msg = e is PlatformException ? (e.message ?? e.code) : '$e';
      });
    }
    setState(() => _busy = null);
  }

  Future<String> _save() async {
    final (bytes, n) = await _build();
    final name = _fileName;
    final path = await _net.invokeMethod<String>('saveToDownloads', {'name': name, 'bytes': bytes, 'mime': _xlsxMime});
    return 'Saved $n records to $path';
  }

  Future<String> _share() async {
    final (bytes, n) = await _build();
    final dir = await getTemporaryDirectory();
    final f = File('${dir.path}/$_fileName');
    await f.writeAsBytes(bytes, flush: true);
    await SharePlus.instance.share(ShareParams(
      files: [XFile(f.path, mimeType: _xlsxMime)],
      subject: 'Smart Dehumidifier room log',
      text: 'Room humidity log ($n records) — Smart Dehumidifier pre-prototype.',
    ));
    return 'Shared $n records';
  }

  Future<String> _copyCsv() async {
    final (csv, msg) = await c.exportCsv();
    await Clipboard.setData(ClipboardData(text: csv));
    return msg;
  }

  @override
  Widget build(BuildContext context) {
    final lines = c.device['log_lines'];
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(22, 12, 22, 18),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Center(
            child: Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(color: AppColors.border, borderRadius: BorderRadius.circular(2)),
            ),
          ),
          const SizedBox(height: 18),
          Row(children: [
            const IconBadge(icon: Icons.table_view_rounded, color: AppColors.lime, size: 46, filled: true),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Text('Export to Excel', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700)),
                Text(
                  c.isEsp
                      ? '${lines ?? '…'} log records from the ESP32 + ${c.readings.length} one-minute readings'
                      : '${c.readings.length} readings${c.isDemo ? ' (demo data)' : ''}',
                  style: const TextStyle(color: AppColors.dim, fontSize: 12.5),
                ),
              ]),
            ),
          ]),
          const SizedBox(height: 16),
          for (final (icon, text) in const [
            (Icons.summarize_outlined, 'Summary — mean, SD, min, max, % within 40–60%'),
            (Icons.list_alt_rounded, 'Data log — every record with date & time'),
            (Icons.calendar_month_outlined, 'Daily means — ready for the paired t-test'),
          ])
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(children: [
                Icon(icon, size: 18, color: AppColors.lime),
                const SizedBox(width: 10),
                Expanded(child: Text(text, style: const TextStyle(fontSize: 13))),
              ]),
            ),
          const SizedBox(height: 12),
          _button('save', Icons.download_rounded, 'Save to phone (Downloads)', primary: true, onTap: () => _run('save', _save)),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(child: _button('share', Icons.share_rounded, 'Share…', onTap: () => _run('share', _share))),
            const SizedBox(width: 10),
            Expanded(child: _button('csv', Icons.copy_all_rounded, 'Copy CSV', onTap: () => _run('csv', _copyCsv))),
          ]),
          AnimatedSize(
            duration: const Duration(milliseconds: 300),
            child: _msg == null
                ? const SizedBox(width: double.infinity)
                : Padding(
                    padding: const EdgeInsets.only(top: 14),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Icon(_ok ? Icons.check_circle_rounded : Icons.error_rounded,
                          size: 18, color: _ok ? AppColors.lime : AppColors.amber),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(_msg!,
                            style: TextStyle(fontSize: 12.5, color: _ok ? AppColors.text : AppColors.amber)),
                      ),
                    ]),
                  ),
          ),
        ]),
      ),
    );
  }

  Widget _button(String id, IconData icon, String label, {bool primary = false, required VoidCallback onTap}) {
    final running = _busy == id;
    return SizedBox(
      height: 52,
      child: Material(
        color: primary ? AppColors.lime : AppColors.card2,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: primary ? AppColors.lime : AppColors.border),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: _busy == null ? onTap : null,
          child: Center(
            child: running
                ? SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2.4, color: primary ? Colors.black : AppColors.lime),
                  )
                : Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(icon, size: 19, color: primary ? Colors.black : AppColors.text),
                    const SizedBox(width: 8),
                    Text(label,
                        style: TextStyle(
                            color: primary ? Colors.black : AppColors.text, fontWeight: FontWeight.w600, fontSize: 13.5)),
                  ]),
          ),
        ),
      ),
    );
  }
}
