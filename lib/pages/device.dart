import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../controller.dart';
import '../theme.dart';
import '../ui/widgets.dart';

/// Everything the Serial Monitor used to show: status of both boards and a live console.
class DevicePage extends StatefulWidget {
  const DevicePage({super.key, required this.c});

  final DehumController c;

  @override
  State<DevicePage> createState() => _DevicePageState();
}

class _DevicePageState extends State<DevicePage> {
  int _tab = 0;
  final List<String> _lines = [];
  int _next = 0;
  Timer? _timer;
  String? _conError;
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => _poll());
    _poll();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _poll() async {
    if (_tab != 1 || !widget.c.isEsp) return;
    try {
      final (next, lines) = await widget.c.fetchConsole(_next);
      if (!mounted) return;
      final atEnd = !_scroll.hasClients || _scroll.position.pixels >= _scroll.position.maxScrollExtent - 40;
      setState(() {
        _conError = null;
        if (next < _next) _lines.clear();      // ESP 2 restarted
        _next = next;
        _lines.addAll(lines);
        if (_lines.length > 600) _lines.removeRange(0, _lines.length - 600);
      });
      if (atEnd && lines.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
        });
      }
    } catch (e) {
      if (mounted) setState(() => _conError = 'Not connected to ESP 2');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        title: const Text('Device', style: TextStyle(fontWeight: FontWeight.w600)),
        actions: [
          if (_tab == 1)
            IconButton(
              tooltip: 'Copy console',
              icon: const Icon(Icons.copy_all_rounded),
              onPressed: () {
                Clipboard.setData(ClipboardData(text: _lines.join('\n')));
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Console copied')));
              },
            ),
        ],
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
          child: PillTabs(
            labels: const ['Status', 'Console'],
            icons: const [Icons.monitor_heart_rounded, Icons.terminal_rounded],
            index: _tab,
            onChanged: (i) {
              setState(() => _tab = i);
              _poll();
            },
          ),
        ),
        Expanded(child: _tab == 0 ? ListenableBuilder(listenable: widget.c, builder: (_, __) => _status()) : _console()),
      ]),
    );
  }

  Widget _console() => Container(
        margin: const EdgeInsets.fromLTRB(12, 0, 12, 16),
        decoration: BoxDecoration(color: Colors.black, borderRadius: BorderRadius.circular(16), border: Border.all(color: AppColors.border)),
        child: _conError != null && _lines.isEmpty
            ? Center(child: Text(_conError!, style: const TextStyle(color: AppColors.dim)))
            : ListView.builder(
                controller: _scroll,
                padding: const EdgeInsets.all(10),
                itemCount: _lines.length,
                itemBuilder: (_, i) => Text(
                  _lines[i],
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 10.5,
                    height: 1.35,
                    color: _lines[i].contains('EVENT')
                        ? AppColors.lime
                        : (_lines[i].contains('fail') || _lines[i].contains('LOST') || _lines[i].contains('NOT'))
                            ? AppColors.amber
                            : const Color(0xFFCFD6D1),
                  ),
                ),
              ),
      );

  static String _dur(num? s) {
    if (s == null || s < 0) return '—';
    final d = Duration(seconds: s.toInt());
    if (d.inDays > 0) return '${d.inDays} d ${d.inHours % 24} h';
    if (d.inHours > 0) return '${d.inHours} h ${d.inMinutes % 60} min';
    if (d.inMinutes > 0) return '${d.inMinutes} min';
    return '${d.inSeconds} s';
  }

  Widget _status() {
    final d = widget.c.device;
    if (d.isEmpty) {
      return const Center(
          child: Padding(
              padding: EdgeInsets.all(30),
              child: Text('Not connected. Join "SmartDehum-ESP32" and tap Save & connect in Settings.',
                  textAlign: TextAlign.center, style: TextStyle(color: AppColors.dim))));
    }
    bool b(String k) => d[k] == true;
    final sd = b('sd')
        ? 'OK · ${d['sd_used_mb'] ?? '?'} / ${d['sd_total_mb'] ?? '?'} MB used'
        : 'No card — saving to internal flash';
    final lastUp = (d['cloud_last_upload'] as num? ?? 0).toInt();
    return ListView(padding: const EdgeInsets.fromLTRB(16, 0, 16, 40), children: [
      _card('ESP 2 · main controller', Icons.developer_board_rounded, AppColors.lime, [
        ('Firmware', '${d['fw'] ?? '—'}', true),
        ('Running for', _dur(d['uptime_s'] as num?), true),
        ('Last restart', '${d['reset_reason'] ?? '—'}', !('${d['reset_reason']}'.contains('BROWNOUT') || '${d['reset_reason']}'.contains('crash') || '${d['reset_reason']}'.contains('watchdog'))),
        ('Clock', '${(d['time'] ?? '').toString().isEmpty ? 'NOT SET' : d['time']}  (${d['time_source'] ?? ''})', (d['time'] ?? '').toString().isNotEmpty),
        (
          'Clock confirmed',
          d['clock_trusted'] == false
              ? 'NO — ${d['held_rows'] ?? 0} readings held until ESP 1 or this app confirms the time'
              : 'Yes — rows are being saved',
          d['clock_trusted'] != false
        ),
        ('RTC DS3231', b('rtc') ? 'OK' : 'Not found', b('rtc')),
        ('SD card', sd, b('sd')),
        ('Internal flash', '${d['flash_used_kb'] ?? '?'} / ${d['flash_total_kb'] ?? '?'} KB', true),
        ('OLED', b('oled') ? 'OK' : 'Not found', b('oled')),
        ('I2C devices', '${d['i2c'] ?? ''}'.trim().isEmpty ? 'none' : '${d['i2c']}', '${d['i2c'] ?? ''}'.trim().isNotEmpty),
        ('Phones on hotspot', '${d['clients'] ?? 0}', true),
      ]),
      _card('ESP 1 · sensor', Icons.sensors_rounded, AppColors.cyan, [
        ('Link', b('link_ok') ? 'OK · ${d['esp1_rssi']} dBm' : 'LOST', b('link_ok')),
        ('Signal', _signal((d['esp1_rssi'] as num? ?? 0).toInt()), (d['esp1_rssi'] as num? ?? -100) > -85),
        ('Last reading', (d['esp1_last_s'] as num? ?? -1) < 0 ? 'never' : '${_dur(d['esp1_last_s'] as num?)} ago', (d['esp1_last_s'] as num? ?? 999) < 90),
        ('MAC', '${d['esp1_mac'] ?? '—'}', true),
        ('Firmware', 'esp1-tx ${d['esp1_fw'] ?? '?'}', true),
        ('Running for', _dur(d['esp1_uptime_s'] as num?), true),
        ('Power-ons / resets', '${d['esp1_boots'] ?? 0}', true),
        ('Readings received', '${d['esp1_packets'] ?? 0}  (late/backfilled ${d['esp1_backfilled'] ?? 0})', true),
        ('Waiting on ESP 1', '${d['esp1_buffered'] ?? 0} readings', (d['esp1_buffered'] as num? ?? 0) < 3),
        ('DHT22 reads', '${d['reads_ok'] ?? 0} ok · ${d['reads_fail'] ?? 0} failed', (d['reads_fail'] as num? ?? 0) == 0),
        ('Wi-Fi channel', '${d['esp1_channel'] ?? '—'}', true),
      ]),
      _card('Control', Icons.power_settings_new_rounded, AppColors.orange, [
        ('Dehumidifier', (d['relay'] as num? ?? 0) > 0 ? 'ON' : 'OFF', true),
        ('Mode', '${d['mode'] ?? '—'}', true),
        ('Thresholds', 'ON ≥ ${d['rh_on']} % · OFF ≤ ${d['rh_off']} %', true),
        ('Relay switches', '${d['switches'] ?? 0} since restart', true),
      ]),
      _card('Data', Icons.storage_rounded, AppColors.amber, [
        ('Rows saved today', '${d['rows_today'] ?? 0} of 1440', true),
        ('Rows in memory (24 h)', '${d['records'] ?? 0}', true),
        ('Cloud channel', '${d['cloud_channel'] ?? ''}'.isEmpty ? 'not set' : '${d['cloud_channel']}', true),
        ('Waiting for cloud', '${((d['cloud_pending_bytes'] as num? ?? 0) / 45).round()} rows', true),
        ('Last cloud upload', lastUp == 0 ? 'never' : _ago(lastUp), true),
      ]),
    ]);
  }

  static String _signal(int rssi) => rssi == 0
      ? '—'
      : rssi > -70
          ? 'Strong'
          : rssi > -80
              ? 'Good'
              : rssi > -88
                  ? 'Weak — move closer / raise the boxes'
                  : 'Very weak — link drops likely';

  static String _ago(int epoch) {
    final d = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(epoch * 1000));
    return d.inMinutes < 60 ? '${d.inMinutes} min ago' : d.inHours < 48 ? '${d.inHours} h ago' : '${d.inDays} d ago';
  }

  Widget _card(String title, IconData icon, Color color, List<(String, String, bool)> rows) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: AppCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              IconBadge(icon: icon, color: color, size: 34),
              const SizedBox(width: 12),
              Text(title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
            ]),
            const SizedBox(height: 10),
            for (final (k, v, ok) in rows)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Expanded(flex: 4, child: Text(k, style: const TextStyle(color: AppColors.dim, fontSize: 12.5))),
                  Expanded(
                    flex: 6,
                    child: Text(v,
                        textAlign: TextAlign.right,
                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: ok ? AppColors.text : AppColors.amber)),
                  ),
                ]),
              ),
          ]),
        ),
      );
}
