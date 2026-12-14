import 'package:flutter/material.dart';

import '../controller.dart';
import '../models.dart';
import '../theme.dart';
import '../ui/share_app_sheet.dart';
import '../ui/widgets.dart';
import 'device.dart';

/// Settings. Everyone: connection, device status, share the app.
/// Admin (password checked by ESP 2): control, relay test, thresholds, cloud, device tools.
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, required this.c});

  final DehumController c;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late AppSettings d = widget.c.settings;
  late final _channel = TextEditingController(text: d.channelId);
  late final _key = TextEditingController(text: d.readKey);
  late final _room = TextEditingController(text: d.classroom);
  late final _host = TextEditingController(text: d.espHost);
  final _tsCh = TextEditingController(), _tsW = TextEditingController(), _tsR = TextEditingController();
  final _calA = TextEditingController(), _calB = TextEditingController(), _calT = TextEditingController();
  bool _calLoaded = false;  bool _cloudLoaded = false;
  bool _showKey = false;
  bool _saving = false;
  int _testCycles = 3;
  double _testInterval = 1;
  double? _on, _off; // admin threshold edits (ESP 2)

  DehumController get c => widget.c;

  @override
  void dispose() {
    for (final t in [_channel, _key, _room, _host, _tsCh, _tsW, _tsR, _calA, _calB, _calT]) {
      t.dispose();
    }
    super.dispose();
  }

  void _toast(String? err, String ok) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err ?? ok)));
  }

  Future<bool> _confirm(String title, String body, String yes, {String? typeToConfirm}) async {
    final ctl = TextEditingController();
    final r = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: Text(title),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(body),
            if (typeToConfirm != null) ...[
              const SizedBox(height: 12),
              Text('Type $typeToConfirm to confirm:', style: const TextStyle(color: AppColors.dim, fontSize: 12)),
              TextField(controller: ctl, autofocus: true, onChanged: (_) => set(() {})),
            ],
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(
              onPressed: typeToConfirm == null || ctl.text.trim().toUpperCase() == typeToConfirm
                  ? () => Navigator.pop(ctx, true)
                  : null,
              child: Text(yes),
            ),
          ],
        ),
      ),
    );
    ctl.dispose();
    return r == true;
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    final s = d.copyWith(
        channelId: _channel.text.trim(), readKey: _key.text.trim(), classroom: _room.text.trim(), espHost: _host.text.trim());
    final err = await c.saveSettings(s);
    if (!mounted) return;
    setState(() => _saving = false);
    _toast(
        err,
        switch (s.source) {
          DataSource.demo => 'Saved — demo simulator restarted',
          DataSource.esp32 => 'Connected to the ESP32 — live data on Home',
          DataSource.thingSpeak => 'Connected — ${c.readings.length} readings loaded',
        });
  }

  // ------------------------------------------------------------------ admin

  Future<void> _login() async {
    final pass = TextEditingController();
    var remember = false, hide = true;
    String? err;
    var busy = false;
    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: const Text('Admin login'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('The password is checked by ESP 2. Viewers can watch the data without it.',
                style: TextStyle(color: AppColors.dim, fontSize: 12.5)),
            const SizedBox(height: 12),
            TextField(
              controller: pass,
              autofocus: true,
              obscureText: hide,
              decoration: InputDecoration(
                labelText: 'Password',
                errorText: err,
                suffixIcon: IconButton(
                    icon: Icon(hide ? Icons.visibility_rounded : Icons.visibility_off_rounded),
                    onPressed: () => set(() => hide = !hide)),
              ),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: remember,
              onChanged: (v) => set(() => remember = v ?? false),
              title: const Text('Keep me signed in on this phone', style: TextStyle(fontSize: 13)),
              subtitle: const Text('Needed for automatic cloud upload', style: TextStyle(fontSize: 11)),
            ),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      set(() => busy = true);
                      final e = await c.login(pass.text, remember: remember);
                      if (e == null) {
                        if (ctx.mounted) Navigator.pop(ctx);
                      } else {
                        set(() {
                          err = e;
                          busy = false;
                        });
                      }
                    },
              child: busy
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Text('Sign in'),
            ),
          ],
        ),
      ),
    );
    pass.dispose();
    if (c.isAdmin) _toast(null, 'Signed in as admin');
  }

  Future<void> _changePassword() async {
    final p1 = TextEditingController(), p2 = TextEditingController();
    String? err;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: const Text('Change admin password'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: p1, obscureText: true, decoration: const InputDecoration(labelText: 'New password (4–32 characters)')),
            TextField(controller: p2, obscureText: true, decoration: InputDecoration(labelText: 'Repeat', errorText: err)),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(
              onPressed: () {
                if (p1.text.length < 4 || p1.text.length > 32) return set(() => err = '4–32 characters');
                if (p1.text != p2.text) return set(() => err = 'The two passwords differ');
                Navigator.pop(ctx, true);
              },
              child: const Text('Change'),
            ),
          ],
        ),
      ),
    );
    final np = p1.text;
    p1.dispose();
    p2.dispose();
    if (ok == true) _toast(await c.changePassword(np), 'Password changed. Write it down!');
  }

  Future<void> _setMode(String m) async {
    if (m == 'on' && !await _confirm('Turn the dehumidifier ON?', 'It stays ON whatever the humidity until you choose Auto or Off.', 'Turn ON')) {
      return;
    }
    final err = await c.setEspMode(m);
    _toast(err, switch (m) {
      'on' => 'Dehumidifier ON (manual)',
      'off' => 'Dehumidifier OFF (baseline)',
      _ => 'Auto: ON at ${c.settings.rhOn.toStringAsFixed(0)} %, OFF at ${c.settings.rhOff.toStringAsFixed(0)} %',
    });
  }

  Future<void> _relayTest() async {
    if (c.relayTesting) return _toast(await c.stopRelayTest(), 'Relay test stopped');
    if (!await _confirm(
        'Start relay test?',
        'Unplug the dehumidifier from the outlet first. Switching it ON and OFF every few seconds can damage its '
            'compressor. With nothing plugged in, only the relay clicks.',
        'It\'s unplugged — start')) {
      return;
    }
    _toast(await c.startRelayTest(cycles: _testCycles, intervalMs: (_testInterval * 1000).round()),
        'Relay test running: listen for the clicks');
  }

  // ------------------------------------------------------------------ build

  @override
  Widget build(BuildContext context) {
    final ts = d.source == DataSource.thingSpeak;
    final esp = d.source == DataSource.esp32;
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final admin = c.isAdmin && esp;
        if (admin && !_cloudLoaded && c.config.isNotEmpty) {
          _cloudLoaded = true;
          _tsCh.text = '${c.config['ts_channel'] ?? ''}';
          _tsW.text = '${c.config['ts_write'] ?? ''}';
          _tsR.text = '${c.config['ts_read'] ?? ''}';
        }
        if (admin && !_calLoaded && c.config.containsKey('cal_rh_gain')) {
          _calLoaded = true;
          _calA.text = c.calRhGain.toStringAsFixed(3);
          _calB.text = c.calRhOffset.toStringAsFixed(1);
          _calT.text = c.calTOffset.toStringAsFixed(1);
        }        return ListView(
          physics: const BouncingScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 120),
          children: [
            FadeSlideIn(
              child: PageTitle(
                title: 'Settings',
                subtitle: admin ? 'Admin' : 'Viewer — monitoring only',
                trailing: esp
                    ? IconBadge(
                        icon: admin ? Icons.admin_panel_settings_rounded : Icons.visibility_rounded,
                        color: admin ? AppColors.lime : AppColors.dim,
                        size: 40)
                    : null,
              ),
            ),
            const SizedBox(height: 18),
            _dataSource(),
            _expand(esp, _hotspot()),
            _expand(ts, _thingSpeakView()),
            if (esp) ...[
              const SizedBox(height: 14),
              _adminCard(admin),
              const SizedBox(height: 14),
              _deviceButton(),
            ],
            if (admin) ...[
              const SizedBox(height: 14),
              _control(),
              const SizedBox(height: 14),
              _thresholdsEsp(),
              const SizedBox(height: 14),
              _calibration(),
              const SizedBox(height: 14),
              _cloud(),
              const SizedBox(height: 14),
              _relayTestCard(),
              const SizedBox(height: 14),
              _tools(),
            ],
            if (!esp) ...[const SizedBox(height: 14), _thresholdsLocal()],
            if (!esp || admin) ...[
              const SizedBox(height: 14),
              _section(icon: Icons.meeting_room_rounded, color: AppColors.lime, title: 'Classroom', children: [
                TextField(
                    controller: _room,
                    decoration: const InputDecoration(labelText: 'Label', prefixIcon: Icon(Icons.location_on_rounded))),
              ]),
            ],
            const SizedBox(height: 20),
            _saveButton(),
            const SizedBox(height: 14),
            _section(icon: Icons.qr_code_2_rounded, color: AppColors.cyan, title: 'Share the app', children: [
              const Text('Show QR codes so another phone can join the ESP 2 hotspot and download this app from it.',
                  style: TextStyle(color: AppColors.dim, fontSize: 12, height: 1.4)),
              const SizedBox(height: 12),
              _outline(Icons.qr_code_rounded, 'Show QR codes', AppColors.cyan, () => ShareAppSheet.show(context, c)),
            ]),
            const SizedBox(height: 14),
            _about(),
          ],
        );
      },
    );
  }

  Widget _expand(bool show, Widget child) => AnimatedSize(
        duration: const Duration(milliseconds: 400),
        curve: Curves.easeOutCubic,
        child: show ? Padding(padding: const EdgeInsets.only(top: 14), child: child) : const SizedBox(width: double.infinity),
      );

  Widget _dataSource() => _section(icon: Icons.hub_rounded, color: AppColors.lime, title: 'Data source', children: [
        PillTabs(
          labels: const ['Demo', 'ESP32', 'Cloud'],
          icons: const [Icons.auto_awesome_rounded, Icons.wifi_tethering_rounded, Icons.cloud_rounded],
          index: d.source.index,
          onChanged: (i) => setState(() => d = d.copyWith(source: DataSource.values[i])),
        ),
        const SizedBox(height: 10),
        Text(
          switch (d.source) {
            DataSource.thingSpeak => 'Reads the ThingSpeak channel the app uploads ESP 2\'s log to (needs internet).',
            DataSource.esp32 => 'Live data straight from ESP 2 over its own Wi-Fi hotspot (in the classroom).',
            DataSource.demo => 'A built-in room simulator with accelerated time — no hardware needed.',
          },
          style: const TextStyle(color: AppColors.dim, fontSize: 12),
        ),
      ]);

  Widget _hotspot() => _section(icon: Icons.wifi_tethering_rounded, color: AppColors.cyan, title: 'ESP32 hotspot', children: [
        for (final (n, text) in const [
          ('1', 'Phone Wi-Fi → "SmartDehum-ESP32", password  dehumidify'),
          ('2', 'If Android says "no internet", choose Stay connected.'),
          ('3', 'Turn OFF this phone\'s own hotspot (it blocks Wi-Fi).'),
          ('4', 'Tap Save & connect. The app also sets the ESP32 clock.'),
        ])
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Container(
                width: 22,
                height: 22,
                alignment: Alignment.center,
                decoration: const BoxDecoration(color: AppColors.cyan, shape: BoxShape.circle),
                child: Text(n, style: const TextStyle(color: Colors.black, fontWeight: FontWeight.w700, fontSize: 12)),
              ),
              const SizedBox(width: 10),
              Expanded(child: Text(text, style: const TextStyle(fontSize: 12.5, height: 1.4))),
            ]),
          ),
        TextField(
          controller: _host,
          keyboardType: TextInputType.url,
          decoration: const InputDecoration(
              labelText: 'ESP32 address', prefixIcon: Icon(Icons.router_rounded), helperText: 'Default 192.168.4.1'),
        ),
      ]);

  Widget _thingSpeakView() => _section(icon: Icons.cloud_sync_rounded, color: AppColors.cyan, title: 'ThingSpeak channel', children: [
        const Text('Filled in automatically once this phone has connected to ESP 2.',
            style: TextStyle(color: AppColors.dim, fontSize: 12)),
        const SizedBox(height: 8),
        TextField(
            controller: _channel,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'Channel ID', prefixIcon: Icon(Icons.tag_rounded))),
        const SizedBox(height: 12),
        TextField(
          controller: _key,
          obscureText: !_showKey,
          decoration: InputDecoration(
            labelText: 'Read API key (private channels)',
            prefixIcon: const Icon(Icons.key_rounded),
            suffixIcon: IconButton(
              icon: Icon(_showKey ? Icons.visibility_off_rounded : Icons.visibility_rounded),
              onPressed: () => setState(() => _showKey = !_showKey),
            ),
          ),
        ),
        const SizedBox(height: 14),
        _slider('Refresh every', '${d.refreshSeconds} s', d.refreshSeconds.toDouble(), 15, 300, 19,
            (v) => setState(() => d = d.copyWith(refreshSeconds: v.round()))),
        _slider('Readings to load', '${d.results}', d.results.toDouble(), 50, 1000, 19,
            (v) => setState(() => d = d.copyWith(results: v.round()))),
      ]);

  Widget _adminCard(bool admin) => _section(
        icon: admin ? Icons.lock_open_rounded : Icons.lock_rounded,
        color: admin ? AppColors.lime : AppColors.dim,
        title: admin ? 'Signed in as admin' : 'Admin access',
        children: [
          Text(
            admin
                ? 'You can change the mode, thresholds, cloud and device settings.'
                : 'Viewers can see the readings, trends and files. Changing anything needs the admin password.',
            style: const TextStyle(color: AppColors.dim, fontSize: 12, height: 1.4),
          ),
          if (admin && c.defaultPassword) ...[
            const SizedBox(height: 10),
            _warn('The default password (admin1234) is still set. Change it below in Device tools.'),
          ],
          const SizedBox(height: 12),
          admin
              ? _outline(Icons.logout_rounded, 'Lock (sign out)', AppColors.dim, () => c.logout())
              : _filled(Icons.login_rounded, 'Admin login', AppColors.lime, _login),
        ],
      );

  Widget _deviceButton() => _outline(Icons.monitor_heart_rounded, 'Device status & console', AppColors.cyan,
      () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => DevicePage(c: c))));

  Widget _control() {
    final online = c.espConnected;
    final busy = c.commandBusy;
    final modes = ['auto', 'off', 'on'];
    final idx = modes.indexOf(c.espMode.toLowerCase());
    final on = c.relayOut;
    const note = TextStyle(color: AppColors.dim, fontSize: 12, height: 1.4);
    return _section(icon: Icons.power_settings_new_rounded, color: AppColors.lime, title: 'Dehumidifier control', children: [
      Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(!online ? 'Not connected' : (on ? 'Dehumidifier ON' : 'Dehumidifier OFF'),
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16, color: on ? AppColors.lime : AppColors.text)),
            const SizedBox(height: 2),
            Text(!online ? 'Connect to "SmartDehum-ESP32" first' : c.relayTesting ? 'Relay test running…' : 'Mode ${c.espMode}',
                style: note),
          ]),
        ),
        busy
            ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
            : StateToggle(on: online && on),
      ]),
      const SizedBox(height: 14),
      _enabled(
        online && !busy,
        PillTabs(
          labels: const ['Auto', 'Off', 'On'],
          icons: const [Icons.autorenew_rounded, Icons.power_off_rounded, Icons.power_rounded],
          index: idx < 0 ? 0 : idx,
          onChanged: (i) => _setMode(modes[i]),
        ),
      ),
      const SizedBox(height: 10),
      Text(
        switch (c.espMode) {
          'OFF' => 'Off (baseline): the relay stays OFF while readings are still logged. Use it for the "without dehumidifier" days.',
          'ON' => 'On (manual): the dehumidifier runs non-stop, whatever the humidity.',
          _ => 'Auto: ON at ≥ ${c.settings.rhOn.toStringAsFixed(0)} %, OFF at ≤ ${c.settings.rhOff.toStringAsFixed(0)} %. '
              'At least ${c.device['min_switch_s'] ?? 60} s between switches; OFF if ESP 1 goes silent for 3 min.',
        },
        style: note,
      ),
    ]);
  }

  Widget _thresholdsEsp() {
    final on = _on ?? c.settings.rhOn, off = _off ?? c.settings.rhOff;
    final changed = _on != null || _off != null;
    return _section(icon: Icons.swap_vert_rounded, color: AppColors.orange, title: 'Humidity thresholds (ESP 2)', children: [
      _slider('Switch ON at', '≥ ${on.toStringAsFixed(0)} %', on, 40, 90, 50, (v) {
        setState(() {
          _on = v;
          if ((_off ?? off) > v - 2) _off = v - 2;
        });
      }, AppColors.orange),
      _slider('Switch OFF at', '≤ ${off.toStringAsFixed(0)} %', off, 35, 88, 53, (v) {
        setState(() {
          _off = v;
          if ((_on ?? on) < v + 2) _on = v + 2;
        });
      }, AppColors.cyan),
      const Text('Study setting: ON 60 / OFF 55 (DepEd comfort band 40–60 %). Keep a 3–5 % gap.',
          style: TextStyle(color: AppColors.dim, fontSize: 11.5)),
      const SizedBox(height: 10),
      Row(children: [
        Expanded(
          child: _enabled(changed && !c.commandBusy, _filled(Icons.upload_rounded, 'Apply to ESP 2', AppColors.orange, () async {
            final err = await c.setThresholds(on, off);
            if (err == null) {
              setState(() {
                _on = null;
                _off = null;
              });
            }
            _toast(err, 'Thresholds saved on ESP 2: ON ${on.toStringAsFixed(0)} / OFF ${off.toStringAsFixed(0)}');
          })),
        ),
        const SizedBox(width: 10),
        _enabled(
            !c.commandBusy,
            _outline(Icons.restart_alt_rounded, '60 / 55', AppColors.dim, () => setState(() {
                  _on = 60;
                  _off = 55;
                }))),
      ]),
    ]);
  }

  Widget _thresholdsLocal() => _section(icon: Icons.swap_vert_rounded, color: AppColors.orange, title: 'Hysteresis thresholds', children: [
        _slider('Switch ON at', '≥ ${d.rhOn.toStringAsFixed(0)} %', d.rhOn, 45, 80, 35, (v) {
          setState(() => d = d.copyWith(rhOn: v, rhOff: d.rhOff >= v ? v - 1 : d.rhOff));
        }, AppColors.orange),
        _slider('Switch OFF at', '≤ ${d.rhOff.toStringAsFixed(0)} %', d.rhOff, 40, 75, 35, (v) {
          setState(() => d = d.copyWith(rhOff: v, rhOn: d.rhOn <= v ? v + 1 : d.rhOn));
        }, AppColors.cyan),
        const Text('Used by the demo and cloud views. With ESP32, the thresholds live on ESP 2.',
            style: TextStyle(color: AppColors.dim, fontSize: 11.5)),
      ]);

  Widget _calibration() {
    final a = double.tryParse(_calA.text.trim()), b = double.tryParse(_calB.text.trim()), t = double.tryParse(_calT.text.trim());
    final raw = (c.device['rh_raw'] as num?)?.toDouble(), rawT = (c.device['temp_raw'] as num?)?.toDouble();
    final valid = a != null && b != null && t != null && a >= .7 && a <= 1.3 && b.abs() <= 25 && t.abs() <= 5;
    Widget field(TextEditingController ctl, String label, String help) => Expanded(
          child: TextField(
            controller: ctl,
            keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(labelText: label, helperText: help),
          ),
        );
    void preset(double ga, double of, double to) => setState(() {
          _calA.text = ga.toStringAsFixed(3);
          _calB.text = of.toStringAsFixed(1);
          _calT.text = to.toStringAsFixed(1);
        });
    return _section(icon: Icons.tune_rounded, color: AppColors.amber, title: 'Sensor calibration', children: [
      const Text(
          'RH = gain × DHT22 raw + offset.  Temperature = raw + offset.\n'
          'Each change is recorded as a CALIBRATION event, and the raw DHT22 values stay in the log.',
          style: TextStyle(color: AppColors.dim, fontSize: 12, height: 1.4)),
      const SizedBox(height: 10),
      Text(
          'On ESP 2 now: RH = ${c.calRhGain.toStringAsFixed(3)} × raw ${c.calRhOffset < 0 ? '−' : '+'} '
          '${c.calRhOffset.abs().toStringAsFixed(1)}  ·  T ${c.calTOffset >= 0 ? '+' : '−'}${c.calTOffset.abs().toStringAsFixed(1)} °C',
          style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
      const SizedBox(height: 8),
      Row(children: [
        field(_calA, 'RH gain', '1.000 = none'),
        const SizedBox(width: 10),
        field(_calB, 'RH offset (%)', 'e.g. −7.4'),
        const SizedBox(width: 10),
        field(_calT, 'Temp offset (°C)', 'e.g. 0.0'),
      ]),
      if (raw != null && valid) ...[
        const SizedBox(height: 10),
        Text(
            'Preview: DHT22 ${raw.toStringAsFixed(1)} % → ${(a * raw + b).clamp(0, 100).toStringAsFixed(1)} %'
            '${rawT == null ? '' : '   ·   ${rawT.toStringAsFixed(1)} °C → ${(rawT + t).toStringAsFixed(1)} °C'}',
            style: const TextStyle(color: AppColors.amber, fontSize: 12.5, fontWeight: FontWeight.w600)),
      ],
      const SizedBox(height: 10),
      Wrap(spacing: 8, runSpacing: 8, children: [
        ActionChip(label: const Text('Video test 10 Dec: −7.4 %'), onPressed: () => preset(1, -7.4, 0)),
        ActionChip(label: const Text('No correction'), onPressed: () => preset(1, 0, 0)),
      ]),
      const SizedBox(height: 12),
      _enabled(
          valid && !c.commandBusy,
          _filled(Icons.upload_rounded, 'Apply calibration to ESP 2', AppColors.amber, () async {
            if (!await _confirm(
                'Apply calibration?',
                'From now on the readings, OLED and relay use RH = ${a!.toStringAsFixed(3)} × raw '
                    '${b! < 0 ? '−' : '+'} ${b.abs().toStringAsFixed(1)}. A CALIBRATION event records the change.',
                'Apply')) {
              return;
            }
            _toast(await c.setCalibration(a, b, t!), 'Calibration saved on ESP 2');
          })),
    ]);
  }

  Widget _cloud() {
    final pending = ((c.device['cloud_pending_bytes'] as num? ?? 0) / 45).round();
    return _section(icon: Icons.cloud_upload_rounded, color: AppColors.cyan, title: 'Cloud (ThingSpeak)', children: [
      const Text(
          'ESP 2 keeps every row in a queue. A signed-in admin phone uploads it to ThingSpeak over mobile data '
          'while connected to the hotspot (keep mobile data ON).',
          style: TextStyle(color: AppColors.dim, fontSize: 12, height: 1.4)),
      const SizedBox(height: 12),
      TextField(
          controller: _tsCh,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(labelText: 'Channel ID', prefixIcon: Icon(Icons.tag_rounded))),
      const SizedBox(height: 10),
      TextField(
          controller: _tsW,
          decoration: const InputDecoration(labelText: 'Write API key', prefixIcon: Icon(Icons.edit_note_rounded))),
      const SizedBox(height: 10),
      TextField(
          controller: _tsR,
          decoration: const InputDecoration(labelText: 'Read API key', prefixIcon: Icon(Icons.key_rounded))),
      const SizedBox(height: 12),
      _enabled(
          !c.commandBusy,
          _filled(Icons.save_rounded, 'Save cloud keys on ESP 2', AppColors.cyan, () async {
            _toast(await c.setCloudKeys(_tsCh.text, _tsW.text, _tsR.text), 'Cloud keys saved on ESP 2');
          })),
      const SizedBox(height: 8),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: c.cloudUploadOn,
        onChanged: (v) => c.setCloudUpload(v),
        title: const Text('Upload from this phone', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
        subtitle: const Text('Every 2 minutes while connected. Turn on for ONE phone only.', style: TextStyle(fontSize: 11.5)),
      ),
      Row(children: [
        Expanded(
          child: Text(
            '$pending rows waiting${c.cloudStatus == null ? '' : '\n${c.cloudStatus}'}',
            style: const TextStyle(fontSize: 12, height: 1.4),
          ),
        ),
        _enabled(
          !c.cloudBusy,
          _outline(c.cloudBusy ? Icons.hourglass_top_rounded : Icons.cloud_upload_rounded, c.cloudBusy ? 'Uploading…' : 'Upload now',
              AppColors.cyan, () async {
            final m = await c.uploadCloudNow();
            _toast(null, m);
          }),
        ),
      ]),
      const SizedBox(height: 8),
      _enabled(
        !c.cloudBusy,
        _outline(Icons.network_check_rounded, 'Test cloud (adds no data)', AppColors.dim, () async {
          _toast(null, await c.testCloud());
        }),
      ),
    ]);
  }

  Widget _relayTestCard() {
    final online = c.espConnected && !c.commandBusy;
    return _section(icon: Icons.science_rounded, color: AppColors.orange, title: 'Relay test', children: [
      _warn('Unplug the dehumidifier first. The test clicks the relay ON/OFF quickly, which is bad for a compressor.'),
      const SizedBox(height: 12),
      _slider('ON/OFF cycles', '$_testCycles', _testCycles.toDouble(), 1, 10, 9, (v) => setState(() => _testCycles = v.round()),
          AppColors.orange),
      _slider('Each step lasts', '${_testInterval.toStringAsFixed(1)} s', _testInterval, 0.5, 5, 9,
          (v) => setState(() => _testInterval = v), AppColors.orange),
      _enabled(
          online,
          _filled(c.relayTesting ? Icons.stop_rounded : Icons.play_arrow_rounded,
              c.relayTesting ? 'Stop test · ${c.relayTestSteps} clicks left' : 'Start relay test', AppColors.orange, _relayTest)),
    ]);
  }

  Widget _tools() {
    final online = c.espConnected && !c.commandBusy;
    Widget tool(IconData i, String t, String sub, Future<String?> Function() run, String ok, {String? confirm, String? type}) =>
        ListTile(
          contentPadding: EdgeInsets.zero,
          enabled: online,
          leading: IconBadge(icon: i, color: AppColors.cyan, size: 36),
          title: Text(t, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
          subtitle: Text(sub, style: const TextStyle(fontSize: 11.5, color: AppColors.dim)),
          onTap: () async {
            if (confirm != null && !await _confirm(t, confirm, t, typeToConfirm: type)) return;
            _toast(await run(), ok);
          },
        );
    return _section(icon: Icons.build_rounded, color: AppColors.cyan, title: 'Device tools', children: [
      tool(Icons.schedule_rounded, 'Set clock now', 'Copies this phone\'s time to ESP 2 and its RTC', c.setClockNow, 'Clock set'),
      tool(Icons.sd_card_rounded, 'Re-check SD card', 'After inserting a card; moves flash data to it', c.sdRetry, 'SD card checked'),
      tool(Icons.link_rounded, 'Re-pair ESP 1', 'ESP 1 forgets ESP 2 and pairs again (within 1 min)',
          () => c.esp1Command('repair'), 'Sent to ESP 1'),
      tool(Icons.radar_rounded, 'ESP 1: find channel', 'ESP 1 scans for the hotspot again', () => c.esp1Command('rescan'),
          'Sent to ESP 1'),
      tool(Icons.restart_alt_rounded, 'Restart ESP 1', 'Within 1 min; its unsent readings are kept by ESP 2 only if already sent',
          () => c.esp1Command('restart'), 'Sent to ESP 1', confirm: 'ESP 1 restarts at its next reading.'),
      tool(Icons.power_settings_new_rounded, 'Restart ESP 2', 'The logs and settings are kept', c.restartEsp2, 'ESP 2 is restarting',
          confirm: 'The hotspot disappears for about 15 s. The relay is OFF until readings resume.'),
      tool(Icons.password_rounded, 'Change admin password', 'Stored on ESP 2', () async {
        await _changePassword();
        return null;
      }, ''),
      tool(Icons.delete_forever_rounded, 'Erase all logs', 'Deletes every data and event file (SD and flash)', c.clearLogs,
          'All logs erased',
          confirm: 'This deletes ALL recorded data on ESP 2. Download what you need first.', type: 'ERASE'),
    ]);
  }

  Widget _about() => _section(icon: Icons.info_outline_rounded, color: AppColors.dim, title: 'About', children: const [
        Text('Smart Dehumidifier System', style: TextStyle(fontSize: 12.5, height: 1.4)),
        SizedBox(height: 6),
        Text('M. Factor · MS Electronics Engineering · Bulacan State University',
            style: TextStyle(color: AppColors.dim, fontSize: 11.5)),
      ]);

  // ------------------------------------------------------------------ helpers

  Widget _warn(String t) => Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: AppColors.orange.withValues(alpha: .1),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppColors.orange.withValues(alpha: .4)),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Icon(Icons.warning_amber_rounded, color: AppColors.orange, size: 18),
          const SizedBox(width: 8),
          Expanded(child: Text(t, style: const TextStyle(fontSize: 12, height: 1.4))),
        ]),
      );

  Widget _enabled(bool on, Widget child) => Opacity(opacity: on ? 1 : .4, child: IgnorePointer(ignoring: !on, child: child));

  Widget _filled(IconData i, String t, Color col, VoidCallback onTap) => SizedBox(
        width: double.infinity,
        height: 48,
        child: FilledButton.icon(
          style: FilledButton.styleFrom(
            backgroundColor: col,
            foregroundColor: Colors.black,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          ),
          onPressed: onTap,
          icon: Icon(i),
          label: Text(t, style: const TextStyle(fontWeight: FontWeight.w700)),
        ),
      );

  Widget _outline(IconData i, String t, Color col, VoidCallback onTap) => SizedBox(
        height: 48,
        child: OutlinedButton.icon(
          style: OutlinedButton.styleFrom(
            foregroundColor: col,
            side: BorderSide(color: col),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          ),
          onPressed: onTap,
          icon: Icon(i),
          label: Text(t, style: const TextStyle(fontWeight: FontWeight.w700)),
        ),
      );

  Widget _saveButton() => GestureDetector(
        onTap: _saving ? null : _save,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 300),
          height: 56,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            color: _saving ? AppColors.limeDeep : AppColors.lime,
            boxShadow: [BoxShadow(color: AppColors.lime.withValues(alpha: .35), blurRadius: 24, spreadRadius: -6)],
          ),
          child: Center(
            child: _saving
                ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.black))
                : const Row(mainAxisSize: MainAxisSize.min, children: [
                    Icon(Icons.check_circle_rounded, color: Colors.black),
                    SizedBox(width: 8),
                    Text('Save & connect', style: TextStyle(color: Colors.black, fontWeight: FontWeight.w700, fontSize: 15.5)),
                  ]),
          ),
        ),
      );

  Widget _section({required IconData icon, required Color color, required String title, required List<Widget> children}) =>
      AppCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            IconBadge(icon: icon, color: color, size: 34),
            const SizedBox(width: 12),
            Expanded(child: Text(title, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15))),
          ]),
          const SizedBox(height: 16),
          ...children,
        ]),
      );

  Widget _slider(String label, String value, double v, double min, double max, int div, ValueChanged<double> onChanged,
          [Color color = AppColors.lime]) =>
      Column(children: [
        Row(children: [
          Expanded(child: Text(label, style: const TextStyle(color: AppColors.dim, fontSize: 12.5))),
          Text(value, style: TextStyle(color: color, fontWeight: FontWeight.w800)),
        ]),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            activeTrackColor: color,
            thumbColor: Colors.white,
            inactiveTrackColor: Colors.white.withValues(alpha: .1),
            overlayColor: color.withValues(alpha: .2),
            trackHeight: 5,
          ),
          child: Slider(value: v.clamp(min, max), min: min, max: max, divisions: div, onChanged: onChanged),
        ),
      ]);
}
