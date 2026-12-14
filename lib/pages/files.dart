import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../controller.dart';
import '../export_excel.dart';
import '../models.dart';
import '../theme.dart';
import '../ui/chart.dart';
import '../ui/widgets.dart';

const _net = MethodChannel('smartdehum/network');
const _xlsxMime = 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';

/// Asks before deleting; the admin types DELETE. ESP 2 records the deletion as a FILE_DELETED event.
Future<bool?> confirmDelete(BuildContext context, String name, bool folder) {
  final ctl = TextEditingController();
  return showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, set) => AlertDialog(
        title: Text(folder ? 'Delete folder $name?' : 'Delete $name?'),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(
            '${folder ? 'Every file in this folder' : 'This file'} is removed from ESP 2 for good. '
            'Download it first (open it → Share or Excel) if you still need it.\n\n'
            'The deletion is recorded in the Events log. The all-days file log.csv is not changed.',
            style: const TextStyle(fontSize: 13, height: 1.4),
          ),
          const SizedBox(height: 12),
          const Text('Type DELETE to confirm:', style: TextStyle(color: AppColors.dim, fontSize: 12)),
          TextField(controller: ctl, autofocus: true, onChanged: (_) => set(() {})),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.orange, foregroundColor: Colors.black),
            onPressed: ctl.text.trim().toUpperCase() == 'DELETE' ? () => Navigator.pop(ctx, true) : null,
            child: const Text('Delete'),
          ),
        ],
      ),
    ),
  );
}

/// "File explorer" of ESP 2's SD card: data/ and events/ → months → one CSV per day.
class FilesPage extends StatefulWidget {
  const FilesPage({super.key, required this.c});

  final DehumController c;

  @override
  State<FilesPage> createState() => _FilesPageState();
}

class _FilesPageState extends State<FilesPage> {
  final List<String> _path = [];
  List<Map<String, dynamic>> _items = [];
  String _fs = '';
  bool _loading = false;
  String? _error;

  String get _dir => _path.isEmpty ? '/' : '/${_path.join('/')}';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (!widget.c.isEsp) {
      setState(() => _error = 'The file explorer reads ESP 2\'s SD card. Choose ESP32 as the data source in Settings.');
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final (fs, items) = await widget.c.listFiles(_dir);
      if (!mounted) return;
      setState(() {
        _fs = fs;
        _items = items;
      });
    } catch (e) {
      if (mounted) setState(() => _error = 'Can\'t read the files ($e). Is the phone on "SmartDehum-ESP32"?');
    }
    if (mounted) setState(() => _loading = false);
  }

  void _open(Map<String, dynamic> it) {
    final name = '${it['name']}';
    if (it['dir'] == true) {
      _path.add(name);
      _load();
    } else {
      Navigator.of(context)
          .push(MaterialPageRoute(
              builder: (_) => FileViewPage(c: widget.c, path: '$_dir/$name', isEvents: _path.first == 'events', fs: _fs)))
          .then((deleted) {
        if (deleted == true) _load();
      });
    }
  }

  bool _back() {
    if (_path.isEmpty) return false;
    _path.removeLast();
    _load();
    return true;
  }

  static String _size(num b) =>
      b >= 1048576 ? '${(b / 1048576).toStringAsFixed(1)} MB' : b >= 1024 ? '${(b / 1024).toStringAsFixed(0)} KB' : '$b B';

  String _label(String name) {
    if (_path.isEmpty) return name == 'data' ? 'Readings (1 per minute)' : 'Events (relay, link, settings)';
    return name;
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _path.isEmpty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: RefreshIndicator(
        onRefresh: _load,
        color: AppColors.lime,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 120),
          children: [
            FadeSlideIn(
              child: PageTitle(
                title: 'Files',
                subtitle: _fs == 'flash' ? 'ESP 2 internal flash (no SD card)' : 'ESP 2 SD card',
                trailing: IconButton(onPressed: _load, icon: const Icon(Icons.refresh_rounded, color: AppColors.dim)),
              ),
            ),
            const SizedBox(height: 14),
            _storage(),
            const SizedBox(height: 12),
            // breadcrumb
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(children: [
                _crumb('SD card', () {
                  _path.clear();
                  _load();
                }),
                for (var i = 0; i < _path.length; i++) ...[
                  const Icon(Icons.chevron_right_rounded, size: 18, color: AppColors.dim),
                  _crumb(_path[i], () {
                    _path.removeRange(i + 1, _path.length);
                    _load();
                  }),
                ],
              ]),
            ),
            const SizedBox(height: 12),
            if (_loading) const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator()))
            else if (_error != null)
              AppCard(child: Text(_error!, style: const TextStyle(color: AppColors.amber, fontSize: 13)))
            else if (_items.isEmpty)
              const AppCard(
                  child: Text('Empty. Readings appear here after the first minute with a clock and ESP 1 data.',
                      style: TextStyle(color: AppColors.dim, fontSize: 13)))
            else
              AppCard(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Column(children: [
                  if (_path.isNotEmpty)
                    ListTile(
                      leading: const Icon(Icons.arrow_upward_rounded, color: AppColors.dim),
                      title: const Text('Back', style: TextStyle(color: AppColors.dim)),
                      onTap: _back,
                    ),
                  for (final it in _items)
                    ListTile(
                      leading: IconBadge(
                        icon: it['dir'] == true
                            ? Icons.folder_rounded
                            : (_path.isNotEmpty && _path.first == 'events' ? Icons.receipt_long_rounded : Icons.table_chart_rounded),
                        color: it['dir'] == true ? AppColors.amber : AppColors.cyan,
                        size: 38,
                      ),
                      title: Text(_label('${it['name']}'), style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                      subtitle: it['dir'] == true
                          ? null
                          : Text(_size(it['size'] as num? ?? 0), style: const TextStyle(color: AppColors.dim, fontSize: 12)),
                      trailing: _path.isNotEmpty && widget.c.isAdmin
                          ? Row(mainAxisSize: MainAxisSize.min, children: [
                              IconButton(
                                tooltip: 'Delete',
                                icon: const Icon(Icons.delete_outline_rounded, color: AppColors.dim),
                                onPressed: () => _delete(it),
                              ),
                              const Icon(Icons.chevron_right_rounded, color: AppColors.dim),
                            ])
                          : const Icon(Icons.chevron_right_rounded, color: AppColors.dim),
                      onTap: () => _open(it),
                      onLongPress: _path.isNotEmpty && widget.c.isAdmin ? () => _delete(it) : null,
                    ),
                ]),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _delete(Map<String, dynamic> it) async {
    final name = '${it['name']}', dir = it['dir'] == true, path = '$_dir/$name';
    if (await confirmDelete(context, name, dir) != true) return;
    final err = await widget.c.deleteFile(path, _fs);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err ?? 'Deleted $name')));
    _load();
  }

  Widget _storage() {
    final c = widget.c, sd = c.sdSpace;
    final num total, used;
    final String label;
    if (sd != null) {
      total = sd.total;
      used = sd.used;
      label = 'SD card';
    } else {
      total = (c.device['flash_total_kb'] as num? ?? 0) / 1024;
      used = (c.device['flash_used_kb'] as num? ?? 0) / 1024;
      label = c.device['sd'] == false ? 'Internal flash (no SD card)' : 'Storage';
    }
    if (total <= 0) return const SizedBox.shrink();
    final free = total - used, frac = (used / total).clamp(0.0, 1.0).toDouble();
    final low = sd != null ? free <= 1024 : frac > .85;
    final col = low ? AppColors.orange : AppColors.lime;
    String gb(num mb) => mb >= 1024 ? '${(mb / 1024).toStringAsFixed(2)} GB' : '${mb.toStringAsFixed(mb < 10 ? 1 : 0)} MB';
    return AppCard(
      padding: const EdgeInsets.all(14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(Icons.sd_card_rounded, color: col, size: 20),
          const SizedBox(width: 8),
          Text(label, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5)),
          const Spacer(),
          Text('${gb(free)} free', style: TextStyle(color: col, fontWeight: FontWeight.w700, fontSize: 13)),
        ]),
        const SizedBox(height: 10),
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: LinearProgressIndicator(
              value: frac, minHeight: 8, color: col, backgroundColor: Colors.white.withValues(alpha: .08)),
        ),
        const SizedBox(height: 6),
        Text('${gb(used)} used of ${gb(total)}  ·  room for about ${(free * 1024 / 280).floor()} more days',
            style: const TextStyle(color: AppColors.dim, fontSize: 11.5)),
        if (low)
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text('Almost full: download old files, then delete them.',
                style: TextStyle(color: AppColors.orange, fontSize: 12, fontWeight: FontWeight.w600)),
          ),
      ]),
    );
  }

  Widget _crumb(String t, VoidCallback onTap) => GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(color: AppColors.card2, borderRadius: BorderRadius.circular(10)),
          child: Text(t, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
        ),
      );
}

/// One day file: summary, chart and table (readings) or a list (events), plus export.
class FileViewPage extends StatefulWidget {
  const FileViewPage({super.key, required this.c, required this.path, required this.isEvents, this.fs = ''});

  final DehumController c;
  final String path;
  final bool isEvents;
  final String fs; // sd or flash

  @override
  State<FileViewPage> createState() => _FileViewPageState();
}

class _FileViewPageState extends State<FileViewPage> {
  String? _csv;
  String? _error;
  List<LogRow> _rows = [];
  Metric _metric = Metric.rh;
  String? _msg;

  String get _name => widget.path.split('/').last;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final csv = await widget.c.fetchFile(widget.path);
      final rows = widget.isEvents ? <LogRow>[] : parseDeviceLog(csv); // time order, one row per minute
      if (mounted) {
        setState(() {
          _csv = csv;
          _rows = rows;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not open the file ($e)');
    }
  }

  Future<void> _shareCsv() async {
    final dir = await getTemporaryDirectory();
    final f = File('${dir.path}/$_name');
    await f.writeAsString(_csv!, flush: true);
    await SharePlus.instance.share(ShareParams(files: [XFile(f.path, mimeType: 'text/csv')], subject: _name));
  }

  Future<void> _saveExcel() async {
    try {
      final c = widget.c;
      final bytes = buildWorkbook(log: _rows, minute: const [], info: {
        'Location': c.settings.classroom,
        'File': 'ESP 2 ${widget.path}',
        'Sensor': 'DHT22 (AM2302), one reading per minute',
        'Control thresholds': 'ON ≥ ${c.settings.rhOn.toStringAsFixed(0)}%  ·  OFF ≤ ${c.settings.rhOff.toStringAsFixed(0)}%',
        'Acceptable range': '40–60% RH',
      });
      final name = 'SmartDehum_${_name.replaceAll('.csv', '')}.xlsx';
      final path = await _net.invokeMethod<String>('saveToDownloads', {'name': name, 'bytes': bytes, 'mime': _xlsxMime});
      setState(() => _msg = 'Saved to $path');
    } catch (e) {
      setState(() => _msg = 'Could not save: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        title: Text(_name, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        actions: [
          if (_csv != null) IconButton(onPressed: _shareCsv, icon: const Icon(Icons.share_rounded), tooltip: 'Share CSV'),
          if (_csv != null && !widget.isEvents)
            IconButton(onPressed: _saveExcel, icon: const Icon(Icons.table_view_rounded), tooltip: 'Save as Excel'),
          if (c.isAdmin)
            IconButton(
              tooltip: 'Delete',
              icon: const Icon(Icons.delete_outline_rounded),
              onPressed: () async {
                if (await confirmDelete(context, _name, false) != true) return;
                final err = await c.deleteFile(widget.path, widget.fs);
                if (!context.mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err ?? 'Deleted $_name')));
                if (err == null) Navigator.of(context).pop(true);
              },
            ),
        ],
      ),
      body: _error != null
          ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(_error!)))
          : _csv == null
              ? const Center(child: CircularProgressIndicator())
              : widget.isEvents
                  ? _events()
                  : _readings(c),
    );
  }

  Widget _events() {
    final lines = _csv!.split(RegExp(r'\r?\n')).where((l) => l.trim().isNotEmpty && !l.startsWith('timestamp')).toList()
      ..sort((a, b) => b.compareTo(a));
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
      itemCount: lines.length,
      itemBuilder: (_, i) {
        final f = lines[i].split(',');
        final ev = f.length > 2 ? f[2] : '';
        final color = ev.contains('RELAY_ON')
            ? AppColors.lime
            : ev.contains('LOST') || ev.contains('FAIL') || ev.contains('FULL')
                ? AppColors.amber
                : AppColors.cyan;
        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: AppCard(
            padding: const EdgeInsets.all(12),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Container(width: 4, height: 38, decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2))),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Expanded(child: Text(ev, style: TextStyle(color: color, fontWeight: FontWeight.w700, fontSize: 13))),
                    Text(f[0].length > 11 ? f[0].substring(11) : f[0], style: const TextStyle(color: AppColors.dim, fontSize: 12)),
                  ]),
                  if (f.length > 4 && f.sublist(4).join(',').trim().isNotEmpty)
                    Text(f.sublist(4).join(','), style: const TextStyle(fontSize: 12.5, height: 1.35)),
                  if (f.length > 3 && f[3].isNotEmpty)
                    Text('RH ${f[3]} %', style: const TextStyle(color: AppColors.dim, fontSize: 11.5)),
                ]),
              ),
            ]),
          ),
        );
      },
    );
  }

  Widget _readings(DehumController c) {
    if (_rows.isEmpty) return const Center(child: Text('No readings in this file.'));
    final rh = _rows.map((r) => r.rh).toList();
    final mean = rh.reduce((a, b) => a + b) / rh.length;
    final inRange = rh.where((v) => v >= 40 && v <= 60).length / rh.length * 100;
    final on = _rows.where((r) => r.relayOn == true).length;
    final data = [
      for (final r in _rows)
        if (r.time != null) Reading(time: r.time!, rh: r.rh, temp: r.temp, relayOn: r.relayOn == true, rawRh: r.rawRh)
    ];
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
      children: [
        Row(children: [
          _stat('Readings', '${_rows.length}', '/ 1440'),
          _stat('Mean RH', mean.toStringAsFixed(1), '%'),
          _stat('In 40–60%', inRange.toStringAsFixed(0), '%'),
          _stat('Relay ON', '$on', 'min'),
        ]),
        const SizedBox(height: 6),
        Text('Min ${rh.reduce((a, b) => a < b ? a : b).toStringAsFixed(1)} %  ·  Max ${rh.reduce((a, b) => a > b ? a : b).toStringAsFixed(1)} %',
            style: const TextStyle(color: AppColors.dim, fontSize: 12)),
        if (_rows.any((r) => r.backfill != null)) ...[
          const SizedBox(height: 4),
          Builder(builder: (_) {
            final k = completeness(_rows);
            return Text.rich(TextSpan(style: const TextStyle(fontSize: 12), children: [
              TextSpan(text: '${k.live} live  ·  '),
              TextSpan(text: '${k.backfill} backfill', style: const TextStyle(color: AppColors.amber, fontWeight: FontWeight.w700)),
              TextSpan(
                  text: '  ·  ${k.missing} missing',
                  style: TextStyle(color: k.missing > 0 ? AppColors.orange : AppColors.dim, fontWeight: FontWeight.w700)),
              TextSpan(
                  text: '  (${k.expected == 0 ? 0 : ((k.live + k.backfill) / k.expected * 100).toStringAsFixed(1)} % complete)',
                  style: const TextStyle(color: AppColors.dim)),
            ]));
          }),
        ],
        const SizedBox(height: 12),
        AppCard(
          child: Column(children: [
            PillTabs(
              labels: const ['Humidity', 'Temperature'],
              index: _metric.index,
              onChanged: (i) => setState(() => _metric = Metric.values[i]),
            ),
            const SizedBox(height: 12),
            if (data.length > 1)
              TrendChart(data: data, metric: _metric, rhOn: c.settings.rhOn, rhOff: c.settings.rhOff, height: 220),
          ]),
        ),
        if (_msg != null) Padding(padding: const EdgeInsets.only(top: 10), child: Text(_msg!, style: const TextStyle(fontSize: 12.5))),
        const SizedBox(height: 14),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 4),
          child: Row(children: [
            Expanded(flex: 3, child: Text('Time', style: TextStyle(color: AppColors.dim, fontSize: 12))),
            Expanded(flex: 2, child: Text('RH %', style: TextStyle(color: AppColors.dim, fontSize: 12))),
            Expanded(flex: 2, child: Text('Temp °C', style: TextStyle(color: AppColors.dim, fontSize: 12))),
            Expanded(flex: 2, child: Text('Relay', style: TextStyle(color: AppColors.dim, fontSize: 12))),
          ]),
        ),
        const Divider(color: AppColors.border),
        for (final r in _rows.reversed)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 4),
            child: Row(children: [
              Expanded(
                flex: 3,
                child: Row(children: [
                  Text(r.time == null ? '--' : hhmm(r.time!), style: const TextStyle(fontSize: 13)),
                  if (r.backfill == true) ...[
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                      decoration: BoxDecoration(color: AppColors.amber.withValues(alpha: .18), borderRadius: BorderRadius.circular(6)),
                      child: const Text('backfill', style: TextStyle(fontSize: 9.5, color: AppColors.amber, fontWeight: FontWeight.w700)),
                    ),
                  ],
                ]),
              ),
              Expanded(flex: 2, child: Text(r.rh.toStringAsFixed(1), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600))),
              Expanded(flex: 2, child: Text(r.temp.toStringAsFixed(1), style: const TextStyle(fontSize: 13))),
              Expanded(
                flex: 2,
                child: Text(r.relayOn == true ? 'ON' : 'OFF',
                    style: TextStyle(fontSize: 12, color: r.relayOn == true ? AppColors.lime : AppColors.dim, fontWeight: FontWeight.w700)),
              ),
            ]),
          ),
      ],
    );
  }

  Widget _stat(String label, String v, String unit) => Expanded(
        child: Container(
          margin: const EdgeInsets.only(right: 6),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(color: AppColors.card, borderRadius: BorderRadius.circular(14), border: Border.all(color: AppColors.border)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: const TextStyle(color: AppColors.dim, fontSize: 10.5)),
            const SizedBox(height: 2),
            Text.rich(TextSpan(children: [
              TextSpan(text: v, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
              TextSpan(text: ' $unit', style: const TextStyle(color: AppColors.dim, fontSize: 10)),
            ])),
          ]),
        ),
      );
}
