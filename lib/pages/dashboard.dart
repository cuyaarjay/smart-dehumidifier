import 'package:flutter/material.dart';

import '../controller.dart';
import '../models.dart';
import '../theme.dart';
import '../ui/bars.dart';
import '../ui/dial.dart';
import '../ui/export_sheet.dart';
import '../ui/hero.dart';
import '../ui/widgets.dart';

class DashboardPage extends StatelessWidget {
  const DashboardPage({super.key, required this.c, required this.onNavigate});

  final DehumController c;
  final ValueChanged<int> onNavigate;

  @override
  Widget build(BuildContext context) {
    final r = c.latest;
    final s = c.settings;
    final zone = zoneOf(r?.rh, s.rhOn, s.rhOff);
    final linkOk = r != null && c.error == null && !c.isStale;

    return RefreshIndicator(
      onRefresh: c.refresh,
      color: Colors.black,
      backgroundColor: AppColors.lime,
      child: ListView(
        physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
        padding: const EdgeInsets.fromLTRB(18, 10, 18, 120),
        children: [
          FadeSlideIn(child: _TopBar(c: c)),
          if (c.error != null) ...[
            const SizedBox(height: 14),
            FadeSlideIn(child: _Banner(text: c.error!)),
          ],
          if (c.isEsp && c.error == null)
            for (final a in c.alerts) ...[
              const SizedBox(height: 12),
              FadeSlideIn(child: _AlertCard(alert: a, onTap: a.target == null ? null : () => onNavigate(a.target!))),
            ],
          const SizedBox(height: 16),
          FadeSlideIn(
            delay: 80,
            offset: 36,
            child: HeroCard(
              rh: r?.rh,
              temp: r?.temp,
              zone: zone,
              relayOn: r?.relayOn ?? false,
              hasRelay: c.hasRelay,
              status: _status(zone, r?.relayOn ?? false, s, c.hasRelay),
              place: c.channelName ?? s.classroom,
              linkLabel: r == null
                  ? 'Waiting'
                  : linkOk
                      ? 'Connected'
                      : (c.error != null ? 'Offline' : 'Stale'),
              linkOk: linkOk,
            ),
          ),
          const SizedBox(height: 24),
          const FadeSlideIn(delay: 140, child: SectionHeader('Quick actions')),
          const SizedBox(height: 12),
          FadeSlideIn(delay: 170, child: _QuickActions(c: c, onNavigate: onNavigate)),
          const SizedBox(height: 24),
          FadeSlideIn(
            delay: 200,
            child: SectionHeader('Devices', action: 'See trends', onAction: () => onNavigate(1)),
          ),
          const SizedBox(height: 12),
          FadeSlideIn(delay: 230, child: _DeviceGrid(c: c)),
          const SizedBox(height: 14),
          FadeSlideIn(delay: 280, child: _TrendCard(c: c, onNavigate: onNavigate)),
          const SizedBox(height: 14),
          FadeSlideIn(delay: 320, child: _DialCard(c: c, zone: zone)),
          const SizedBox(height: 14),
          FadeSlideIn(delay: 360, child: _HealthCard(c: c, onNavigate: onNavigate)),
          const SizedBox(height: 18),
          Center(
            child: Text(
              c.lastFetch == null ? 'Pull down to refresh' : 'Updated ${ago(c.lastFetch!)} · pull down to refresh',
              style: const TextStyle(color: AppColors.dim, fontSize: 11),
            ),
          ),
        ],
      ),
    );
  }

  static String _status(RhZone zone, bool on, AppSettings s, bool hasRelay) {
    final off = s.rhOff.toStringAsFixed(0);
    final onTxt = s.rhOn.toStringAsFixed(0);
    if (!hasRelay) {
      return switch (zone) {
        RhZone.none => 'Waiting for the DHT22…',
        RhZone.humid => 'Above $onTxt% — the dehumidifier would switch ON',
        RhZone.elevated => 'Inside the $off–$onTxt% control band',
        RhZone.comfort => 'Within the 40–60% range',
        RhZone.dry => 'Dry air — below 40%',
      };
    }
    return switch (zone) {
      RhZone.none => 'Waiting for the first reading…',
      RhZone.humid => on ? 'Too humid — drying the room' : 'Too humid — starting shortly',
      RhZone.elevated => on ? 'Drying down to $off%' : 'Inside the control band — holding',
      RhZone.comfort => 'Within the 40–60% range',
      RhZone.dry => 'Dry air — dehumidifier stays off',
    };
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({required this.c});

  final DehumController c;

  @override
  Widget build(BuildContext context) {
    final h = DateTime.now().hour;
    final greet = h < 12 ? 'Good morning' : (h < 18 ? 'Good afternoon' : 'Good evening');
    final (label, color) = c.isDemo
        ? ('Demo', AppColors.cyan)
        : c.error != null
            ? ('Offline', AppColors.rose)
            : c.isStale
                ? ('Stale', AppColors.amber)
                : ('Live', AppColors.lime);
    return Row(children: [
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(greet, style: const TextStyle(color: AppColors.dim, fontSize: 12.5)),
          Row(children: [
            Text(c.isEsp ? 'My Room' : 'My Classroom',
                style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700, letterSpacing: -.4)),
            const SizedBox(width: 2),
            const Icon(Icons.keyboard_arrow_down_rounded, color: AppColors.dim),
          ]),
        ]),
      ),
      Container(
        padding: const EdgeInsets.fromLTRB(2, 0, 12, 0),
        height: 34,
        decoration: BoxDecoration(
          color: AppColors.card,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: AppColors.border),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          PulseDot(color: color, size: 7),
          Text(label, style: TextStyle(color: color, fontWeight: FontWeight.w600, fontSize: 12.5)),
        ]),
      ),
      const SizedBox(width: 10),
      Container(
        width: 42,
        height: 42,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: AppColors.card2,
          border: Border.all(color: AppColors.lime, width: 1.5),
        ),
        child: const Icon(Icons.water_drop_rounded, color: AppColors.lime, size: 20),
      ),
    ]);
  }
}

class _AlertCard extends StatelessWidget {
  const _AlertCard({required this.alert, this.onTap});

  final AppAlert alert;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final (color, icon) = switch (alert.level) {
      AlertLevel.danger => (const Color(0xFFFF5A5F), Icons.link_off_rounded),
      AlertLevel.warning => (AppColors.amber, Icons.warning_amber_rounded),
      AlertLevel.info => (AppColors.cyan, Icons.cloud_upload_rounded),
    };
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: color.withValues(alpha: .10),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: color.withValues(alpha: .45)),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, color: color, size: 22),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(alert.title, style: TextStyle(color: color, fontWeight: FontWeight.w700, fontSize: 14)),
              const SizedBox(height: 4),
              Text(alert.text, style: const TextStyle(fontSize: 12.5, height: 1.4)),
            ]),
          ),
          if (onTap != null) const Icon(Icons.chevron_right_rounded, color: AppColors.dim),
        ]),
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) => AppCard(
        padding: const EdgeInsets.all(14),
        highlight: AppColors.amber,
        child: Row(children: [
          const Icon(Icons.cloud_off_rounded, color: AppColors.amber, size: 20),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: const TextStyle(fontSize: 12.5))),
        ]),
      );
}

class _QuickActions extends StatelessWidget {
  const _QuickActions({required this.c, required this.onNavigate});

  final DehumController c;
  final ValueChanged<int> onNavigate;

  @override
  Widget build(BuildContext context) {
    final items = <(IconData, String, VoidCallback, bool)>[
      (Icons.insights_rounded, 'View trends', () => onNavigate(1), true),
      (Icons.receipt_long_rounded, 'Activity log', () => onNavigate(2), false),
      (Icons.table_view_rounded, 'Export Excel', () => showExportSheet(context, c), false),
      (Icons.settings_input_antenna_rounded, 'Connection', () => onNavigate(3), false),
    ];
    return GridView.count(
      crossAxisCount: 2,
      shrinkWrap: true,
      padding: EdgeInsets.zero,
      physics: const NeverScrollableScrollPhysics(),
      mainAxisSpacing: 10,
      crossAxisSpacing: 10,
      childAspectRatio: 3.3,
      children: [
        for (final (icon, label, onTap, primary) in items)
          Material(
            color: primary ? AppColors.lime : AppColors.card,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: primary ? AppColors.lime : AppColors.border),
            ),
            child: InkWell(
              borderRadius: BorderRadius.circular(16),
              onTap: onTap,
              child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                Icon(icon, size: 18, color: primary ? Colors.black : AppColors.text),
                const SizedBox(width: 8),
                Text(label,
                    style: TextStyle(
                      color: primary ? Colors.black : AppColors.text,
                      fontWeight: FontWeight.w600,
                      fontSize: 13,
                    )),
              ]),
            ),
          ),
      ],
    );
  }
}

class _DeviceGrid extends StatelessWidget {
  const _DeviceGrid({required this.c});

  final DehumController c;

  @override
  Widget build(BuildContext context) {
    final r = c.latest;
    final on = r?.relayOn ?? false;
    final since = c.relaySince;
    final hi = r == null ? null : heatIndexC(r.temp, r.rh);
    final dew = r == null ? null : dewPointC(r.temp, r.rh);
    final dev = c.device;
    return GridView.count(
      crossAxisCount: 2,
      shrinkWrap: true,
      padding: EdgeInsets.zero,
      physics: const NeverScrollableScrollPhysics(),
      mainAxisSpacing: 12,
      crossAxisSpacing: 12,
      childAspectRatio: 1.18,
      children: [
        _Tile(
          icon: Icons.air_rounded,
          color: on ? AppColors.lime : AppColors.dim,
          title: 'Dehumidifier',
          sub: !c.hasRelay
              ? 'Not fitted yet'
              : (on ? 'On since ${since == null ? '--' : hhmm(since)}' : 'Standby'),
          trailing: StateToggle(on: on),
          highlight: on ? AppColors.lime : null,
        ),
        _Tile(
          icon: Icons.sensors_rounded,
          color: AppColors.cyan,
          title: c.isEsp ? 'Room sensor' : 'Classroom',
          sub: c.isEsp ? 'ESP32 · DHT22 · ${dev['reads_ok'] ?? 0} reads' : 'ESP 1 · DHT22',
          trailing: MiniRing(
            fraction: r == null ? null : r.temp / 45,
            label: r == null ? '--' : '${r.temp.toStringAsFixed(1)}°',
            color: AppColors.cyan,
          ),
        ),
        if (r?.unitRh != null)
          _Tile(
            icon: Icons.water_drop_rounded,
            color: AppColors.blue,
            title: 'At unit',
            sub: 'ESP 2 · DHT22',
            trailing: MiniRing(
              fraction: r!.unitRh! / 100,
              label: '${r.unitRh!.toStringAsFixed(0)}%',
              color: AppColors.blue,
            ),
          )
        else
          _Tile(
            icon: Icons.water_drop_rounded,
            color: AppColors.blue,
            title: 'Dew point',
            sub: 'Condensation temp.',
            trailing: MiniRing(
              fraction: dew == null ? null : dew / 40,
              label: dew == null ? '--' : '${dew.toStringAsFixed(0)}°',
              color: AppColors.blue,
            ),
          ),
        _Tile(
          icon: Icons.wb_sunny_rounded,
          color: AppColors.orange,
          title: 'Feels like',
          sub: 'Heat index',
          trailing: MiniRing(
            fraction: hi == null ? null : hi / 55,
            label: hi == null ? '--' : '${hi.toStringAsFixed(0)}°',
            color: AppColors.orange,
          ),
        ),
      ],
    );
  }
}

class _Tile extends StatelessWidget {
  const _Tile({
    required this.icon,
    required this.color,
    required this.title,
    required this.sub,
    required this.trailing,
    this.highlight,
  });

  final IconData icon;
  final Color color;
  final String title, sub;
  final Widget trailing;
  final Color? highlight;

  @override
  Widget build(BuildContext context) => AppCard(
        padding: const EdgeInsets.all(14),
        radius: 20,
        highlight: highlight,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            IconBadge(icon: icon, color: color, size: 38),
            const Spacer(),
            trailing,
          ]),
          const Spacer(),
          Text(title, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14.5)),
          const SizedBox(height: 2),
          Text(sub,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: AppColors.dim, fontSize: 11.5)),
        ]),
      );
}

class _TrendCard extends StatelessWidget {
  const _TrendCard({required this.c, required this.onNavigate});

  final DehumController c;
  final ValueChanged<int> onNavigate;

  @override
  Widget build(BuildContext context) {
    final st = Stats.of(c.readings);
    final d = c.readings;
    final delta = d.length < 2 ? null : d.last.rh - d.first.rh;
    final down = (delta ?? 0) <= 0;
    return AppCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Expanded(
            child: Text('Humidity trend', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
          ),
          GestureDetector(
            onTap: () => onNavigate(1),
            child: const Icon(Icons.north_east_rounded, color: AppColors.dim, size: 18),
          ),
        ]),
        Text(d.length < 2 ? 'Loaded readings' : '${hhmm(d.first.time)} – ${hhmm(d.last.time)}',
            style: const TextStyle(color: AppColors.dim, fontSize: 12)),
        const SizedBox(height: 12),
        AnimatedNumber(
          value: st?.mean,
          style: const TextStyle(fontSize: 38, fontWeight: FontWeight.w300, letterSpacing: -1.2, height: 1),
          suffix: ' %RH avg',
          suffixStyle: const TextStyle(fontSize: 13, color: AppColors.dim),
        ),
        const SizedBox(height: 6),
        if (delta != null)
          Row(children: [
            Icon(down ? Icons.south_east_rounded : Icons.north_east_rounded,
                size: 15, color: down ? AppColors.lime : AppColors.orange),
            const SizedBox(width: 4),
            Text('${delta.abs().toStringAsFixed(1)} pts ${down ? 'lower' : 'higher'} than the first reading',
                style: TextStyle(color: down ? AppColors.lime : AppColors.orange, fontSize: 12)),
          ]),
        const SizedBox(height: 16),
        RhBars(data: d, byZone: !c.hasRelay),
        const SizedBox(height: 10),
        Row(children: [
          if (c.hasRelay) ...[
            _legend(AppColors.lime, 'Dehumidifier ON'),
            const SizedBox(width: 14),
            _legend(AppColors.offBar, 'OFF'),
          ] else ...[
            _legend(AppColors.lime, '40–60%'),
            const SizedBox(width: 14),
            _legend(AppColors.orange, 'Above 60%'),
          ],
          const Spacer(),
          const Text('- - 40 / 60%', style: TextStyle(color: AppColors.dim, fontSize: 10.5)),
        ]),
      ]),
    );
  }

  Widget _legend(Color c, String s) => Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 9, height: 9, decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(2))),
        const SizedBox(width: 5),
        Text(s, style: const TextStyle(color: AppColors.dim, fontSize: 10.5)),
      ]);
}

class _DialCard extends StatelessWidget {
  const _DialCard({required this.c, required this.zone});

  final DehumController c;
  final RhZone zone;

  @override
  Widget build(BuildContext context) {
    final s = c.settings;
    final on = c.latest?.relayOn ?? false;
    final sub = !c.hasRelay
        ? 'Sensor only · would switch ON at ${s.rhOn.toStringAsFixed(0)}%'
        : on
            ? 'Drying to ${s.rhOff.toStringAsFixed(0)}%'
            : 'Starts at ${s.rhOn.toStringAsFixed(0)}%';
    final dev = c.device;
    final modes = c.hasRelay
        ? [
            (Icons.autorenew_rounded, 'Auto'),
            (Icons.schedule_rounded, '7–17 h'),
            (Icons.compress_rounded, '${(s.rhOn - s.rhOff).toStringAsFixed(0)} pt band'),
            (Icons.shield_moon_rounded, 'Fail-safe'),
          ]
        : [
            (Icons.timer_outlined, '5 s reads'),
            (Icons.save_outlined, 'Log ${dev['log_every_min'] ?? 5} min'),
            (Icons.wifi_tethering_rounded, 'Hotspot'),
            (Icons.schedule_rounded, (dev['time'] ?? '').toString().isEmpty ? 'No clock' : 'Clock OK'),
          ];
    return AppCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Control band', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
        const SizedBox(height: 2),
        Text(sub, style: const TextStyle(color: AppColors.cyan, fontSize: 13, fontWeight: FontWeight.w500)),
        const SizedBox(height: 12),
        Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          _setpoint('OFF', s.rhOff, AppColors.lime),
          RhDial(rh: c.latest?.rh, rhOn: s.rhOn, rhOff: s.rhOff, size: 190),
          _setpoint('ON', s.rhOn, AppColors.orange),
        ]),
        const SizedBox(height: 14),
        Row(children: [
          for (final (icon, label) in modes)
            Expanded(
              child: Column(children: [
                IconBadge(icon: icon, color: AppColors.cyan, size: 38),
                const SizedBox(height: 6),
                Text(label, style: const TextStyle(color: AppColors.dim, fontSize: 11)),
              ]),
            ),
        ]),
      ]),
    );
  }

  Widget _setpoint(String label, double v, Color col) => Container(
        width: 52,
        height: 52,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: AppColors.card2,
          border: Border.all(color: col.withValues(alpha: .6)),
        ),
        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          Text(label, style: TextStyle(color: col, fontSize: 9.5, fontWeight: FontWeight.w700, letterSpacing: .8)),
          Text(v.toStringAsFixed(0), style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
        ]),
      );
}

class _HealthCard extends StatelessWidget {
  const _HealthCard({required this.c, required this.onNavigate});

  final DehumController c;
  final ValueChanged<int> onNavigate;

  @override
  Widget build(BuildContext context) {
    final r = c.latest;
    final sensorOk = r != null && !c.isStale;
    final cloudOk = c.error == null;
    final healthy = sensorOk && cloudOk;
    final col = healthy ? AppColors.lime : AppColors.amber;
    return AppCard(
      child: Column(children: [
        Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('System', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
              const SizedBox(height: 10),
              const Text('Everything is', style: TextStyle(color: AppColors.dim, fontSize: 12.5)),
              Text(healthy ? 'Healthy' : 'Needs a check',
                  style: TextStyle(color: col, fontSize: 24, fontWeight: FontWeight.w600)),
            ]),
          ),
          Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: col, width: 2),
              boxShadow: [BoxShadow(color: col.withValues(alpha: .25), blurRadius: 24)],
            ),
            child: Icon(healthy ? Icons.verified_user_outlined : Icons.gpp_maybe_outlined, color: col, size: 34),
          ),
        ]),
        const SizedBox(height: 16),
        if (c.isEsp) ...[
          _row(Icons.sensors_rounded, 'DHT22 sensor',
              '${c.device['reads_ok'] ?? 0} good · ${c.device['reads_fail'] ?? 0} failed reads', sensorOk),
          _row(
              Icons.wifi_tethering_rounded,
              'ESP32 hotspot',
              cloudOk
                  ? 'Up ${(((c.device['uptime_s'] as num?) ?? 0) / 60).round()} min · '
                      '${c.device['clients'] ?? 0} phone(s) connected'
                  : 'Not reachable',
              cloudOk),
          _row(
              Icons.save_outlined,
              'Flash log',
              '${c.device['log_lines'] ?? 0} lines · every ${c.device['log_every_min'] ?? 5} min'
                  '${(c.device['time'] ?? '').toString().isEmpty ? ' · clock not set' : ''}',
              cloudOk && c.device['log_full'] != true),
        ] else ...[
          _row(Icons.sensors_rounded, 'Classroom sensor',
              r == null ? 'No reading yet' : 'Last reading ${ago(r.time)}', sensorOk),
          _row(Icons.memory_rounded, 'Main ESP', 'Relay · RTC · memory card', r != null),
          _row(Icons.cloud_done_rounded, c.isDemo ? 'Demo simulator' : 'ThingSpeak',
              c.error ?? (c.lastFetch == null ? 'Not synced yet' : 'Synced ${ago(c.lastFetch!)}'), cloudOk),
        ],
        const SizedBox(height: 14),
        SizedBox(
          width: double.infinity,
          height: 46,
          child: OutlinedButton(
            onPressed: () => onNavigate(2),
            style: OutlinedButton.styleFrom(
              foregroundColor: AppColors.text,
              backgroundColor: AppColors.card2,
              side: const BorderSide(color: AppColors.border),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            ),
            child: const Text('View activity', style: TextStyle(fontWeight: FontWeight.w600)),
          ),
        ),
      ]),
    );
  }

  Widget _row(IconData icon, String title, String sub, bool ok) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 7),
        child: Row(children: [
          Icon(icon, color: AppColors.dim, size: 20),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500)),
              Text(sub,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: AppColors.dim, fontSize: 11.5)),
            ]),
          ),
          Icon(ok ? Icons.check_circle_rounded : Icons.error_rounded,
              color: ok ? AppColors.lime : AppColors.amber, size: 20),
        ]),
      );
}
