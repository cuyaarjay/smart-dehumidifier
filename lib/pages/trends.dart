import 'package:flutter/material.dart';

import '../controller.dart';
import '../export_excel.dart';
import '../models.dart';
import '../theme.dart';
import '../ui/chart.dart';
import '../ui/widgets.dart';

class TrendsPage extends StatefulWidget {
  const TrendsPage({super.key, required this.c});

  final DehumController c;

  @override
  State<TrendsPage> createState() => _TrendsPageState();
}

enum Period { live, day, month }

class _TrendsPageState extends State<TrendsPage> {
  Metric metric = Metric.rh;
  Period period = Period.live;
  DateTime day = DateTime.now();
  List<Reading>? _loaded; // readings of the chosen day / month (null while live)
  bool _loading = false;
  String? _msg;
  static final Map<String, List<Reading>> _cache = {}; // day files already downloaded (not today's)

  static const _months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September',
    'October', 'November', 'December'];
  static const _wd = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

  String _ym(DateTime d) => '${d.year}-${two(d.month)}';
  String _ymd(DateTime d) => '${_ym(d)}-${two(d.day)}';
  bool _isToday(DateTime d) => _ymd(d) == _ymd(DateTime.now());

  String get _label => period == Period.month
      ? '${_months[day.month - 1]} ${day.year}'
      : '${_wd[day.weekday - 1]} ${day.day} ${_months[day.month - 1].substring(0, 3)} ${day.year}';

  List<Reading> _fromCsv(String csv) => [
        for (final r in parseDeviceLog(csv))
          if (r.time != null) Reading(time: r.time!, rh: r.rh, temp: r.temp, relayOn: r.relayOn == true, rawRh: r.rawRh)
      ];

  Future<List<Reading>> _dayFile(DateTime d) async {
    final key = _ymd(d);
    if (_cache.containsKey(key)) return _cache[key]!;
    final list = _fromCsv(await widget.c.fetchFile('/data/${_ym(d)}/$key.csv'));
    if (!_isToday(d)) _cache[key] = list;
    return list;
  }

  /// One-minute readings are averaged into 10-minute steps for a whole month.
  List<Reading> _tenMin(List<Reading> r) {
    final out = <Reading>[];
    for (var i = 0; i < r.length;) {
      final slot = r[i].time.millisecondsSinceEpoch ~/ 600000;
      var j = i;
      while (j < r.length && r[j].time.millisecondsSinceEpoch ~/ 600000 == slot) {
        j++;
      }
      final g = r.sublist(i, j);
      out.add(Reading(
        time: g.first.time,
        rh: g.map((e) => e.rh).reduce((a, b) => a + b) / g.length,
        temp: g.map((e) => e.temp).reduce((a, b) => a + b) / g.length,
        relayOn: g.where((e) => e.relayOn).length * 2 >= g.length,
      ));
      i = j;
    }
    return out;
  }

  Future<void> _load() async {
    final c = widget.c;
    if (period == Period.live) {
      setState(() {
        _loaded = null;
        _msg = null;
      });
      return;
    }
    // Demo / Cloud: filter what the app already holds
    if (!c.isEsp) {
      final list = c.readings
          .where((r) => period == Period.day ? _ymd(r.time) == _ymd(day) : _ym(r.time) == _ym(day))
          .toList();
      setState(() {
        _loaded = list;
        _msg = list.isEmpty ? 'No readings for $_label in the loaded data.' : null;
      });
      return;
    }
    setState(() {
      _loading = true;
      _msg = null;
    });
    try {
      if (period == Period.day) {
        final list = await _dayFile(day);
        _loaded = list;
        _msg = list.isEmpty ? 'No readings saved for $_label.' : null;
      } else {
        final (_, items) = await c.listFiles('/data/${_ym(day)}');
        final names = [for (final it in items) if (it['dir'] != true) '${it['name']}']..sort();
        final all = <Reading>[];
        for (var i = 0; i < names.length; i++) {
          if (!mounted) return;
          setState(() => _msg = 'Loading day ${i + 1} of ${names.length}…');
          final d = DateTime.tryParse(names[i].replaceAll('.csv', ''));
          if (d != null) all.addAll(await _dayFile(d));
        }
        all.sort((a, b) => a.time.compareTo(b.time));
        _loaded = _tenMin(all);
        _msg = all.isEmpty ? 'No readings saved in $_label.' : null;
      }
    } catch (e) {
      _loaded = const [];
      _msg = '$e'.contains('404') || '$e'.contains('not found')
          ? 'No readings saved for $_label.'
          : 'Could not load $_label from ESP 2. Is the phone on "SmartDehum-ESP32"? ($e)';
    }
    if (mounted) setState(() => _loading = false);
  }

  void _step(int dir) {
    setState(() {
      day = period == Period.month ? DateTime(day.year, day.month + dir, 1) : day.add(Duration(days: dir));
    });
    _load();
  }

  Future<void> _pick() async {
    final now = DateTime.now();
    final d = await showDatePicker(
      context: context,
      initialDate: day.isAfter(now) ? now : day,
      firstDate: DateTime(2025),
      lastDate: now,
      helpText: period == Period.month ? 'Pick any day of the month' : 'Pick a day',
    );
    if (d == null) return;
    setState(() => day = d);
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final data = period == Period.live ? c.readings : (_loaded ?? const <Reading>[]);
    final st = Stats.of(data);
    final range = data.length < 2
        ? ''
        : period == Period.month
            ? ' · ${two(data.first.time.month)}/${two(data.first.time.day)}–${two(data.last.time.month)}/${two(data.last.time.day)}'
            : ' · ${hhmm(data.first.time)}–${hhmm(data.last.time)}';
    final now = DateTime.now();
    final atEnd = period == Period.month ? _ym(day) == _ym(now) : _isToday(day) || day.isAfter(now);

    return ListView(
      physics: const BouncingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(18, 10, 18, 120),
      children: [
        FadeSlideIn(
            child: PageTitle(
                title: 'Trends',
                subtitle: '${data.length} ${period == Period.month ? '10-min averages' : 'readings'}$range')),
        const SizedBox(height: 18),
        FadeSlideIn(
          delay: 30,
          child: PillTabs(
            labels: const ['Last 24 h', 'Day', 'Month'],
            icons: const [Icons.schedule_rounded, Icons.today_rounded, Icons.calendar_month_rounded],
            index: period.index,
            onChanged: (i) {
              setState(() => period = Period.values[i]);
              _load();
            },
          ),
        ),
        if (period != Period.live) ...[
          const SizedBox(height: 10),
          Row(children: [
            IconButton(onPressed: _loading ? null : () => _step(-1), icon: const Icon(Icons.chevron_left_rounded)),
            Expanded(
              child: GestureDetector(
                onTap: _loading ? null : _pick,
                child: Container(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  decoration: BoxDecoration(color: AppColors.card2, borderRadius: BorderRadius.circular(12)),
                  child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                    const Icon(Icons.event_rounded, size: 16, color: AppColors.dim),
                    const SizedBox(width: 8),
                    Text(_label, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                  ]),
                ),
              ),
            ),
            IconButton(
                onPressed: _loading || atEnd ? null : () => _step(1), icon: const Icon(Icons.chevron_right_rounded)),
          ]),
          if (_msg != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(children: [
                if (_loading) const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
                if (_loading) const SizedBox(width: 8),
                Expanded(child: Text(_msg!, style: const TextStyle(color: AppColors.dim, fontSize: 12))),
              ]),
            ),
        ],
        const SizedBox(height: 14),
        FadeSlideIn(
          delay: 60,
          child: PillTabs(
            labels: const ['Humidity', 'Temperature'],
            icons: const [Icons.water_drop_rounded, Icons.thermostat_rounded],
            index: metric.index,
            onChanged: (i) => setState(() => metric = Metric.values[i]),
          ),
        ),
        const SizedBox(height: 14),
        FadeSlideIn(
          delay: 120,
          child: AppCard(
            padding: const EdgeInsets.fromLTRB(12, 18, 14, 12),
            child: Column(children: [
              Padding(
                padding: const EdgeInsets.only(left: 6, bottom: 12),
                child: Row(children: [
                  AnimatedNumber(
                    value: period == Period.live
                        ? (metric == Metric.rh ? c.latest?.rh : c.latest?.temp)
                        : (metric == Metric.rh ? st?.mean : _meanTemp(data)),
                    style: const TextStyle(fontSize: 34, fontWeight: FontWeight.w300, letterSpacing: -1, height: 1),
                    suffix: metric == Metric.rh ? ' %RH' : ' °C',
                    suffixStyle: const TextStyle(fontSize: 13, color: AppColors.dim),
                  ),
                  const Spacer(),
                  Text(period == Period.live ? 'now' : 'mean', style: const TextStyle(color: AppColors.dim, fontSize: 12)),
                ]),
              ),
              if (_loading)
                const SizedBox(height: 250, child: Center(child: CircularProgressIndicator()))
              else
                TrendChart(data: data, metric: metric, rhOn: c.settings.rhOn, rhOff: c.settings.rhOff),
              const SizedBox(height: 8),
              Wrap(alignment: WrapAlignment.center, spacing: 14, children: [
                _legend(AppColors.lime, 'Relay ON'),
                if (metric == Metric.rh) ...[
                  _legend(AppColors.orange, 'ON threshold'),
                  _legend(AppColors.cyan, 'OFF threshold'),
                ] else
                  const Text('Drag on the chart to inspect', style: TextStyle(color: AppColors.dim, fontSize: 10.5)),
              ]),
            ]),
          ),
        ),
        const SizedBox(height: 24),
        const FadeSlideIn(delay: 180, child: SectionHeader('Statistics')),
        const SizedBox(height: 12),
        FadeSlideIn(
          delay: 220,
          child: GridView.count(
            crossAxisCount: 3,
            shrinkWrap: true,
            padding: EdgeInsets.zero,
            physics: const NeverScrollableScrollPhysics(),
            mainAxisSpacing: 10,
            crossAxisSpacing: 10,
            childAspectRatio: .98,
            children: [
              _stat('Mean RH', st?.mean, '%', AppColors.lime, 1),
              _stat('Std. dev.', st?.sd, '', AppColors.cyan, 2),
              _stat('In 40–60%', st?.inRangePct, '%', AppColors.lime, 0),
              _stat('Min RH', st?.min, '%', AppColors.cyan, 1),
              _stat('Max RH', st?.max, '%', AppColors.orange, 1),
              _stat('Duty cycle', c.hasRelay ? st?.dutyPct : null, '%', AppColors.amber, 0),
            ],
          ),
        ),
        if (st?.meanUnitRh != null) ...[
          const SizedBox(height: 14),
          FadeSlideIn(delay: 280, child: _ZoneCompare(st: st!)),
        ],
        const SizedBox(height: 14),
        FadeSlideIn(
          delay: 320,
          child: AppCard(
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const IconBadge(icon: Icons.school_rounded, color: AppColors.lime, size: 36),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  'Mean, SD and % within 40–60% are the descriptive statistics of Specific Problem 3. '
                  'The paired t-test (Specific Problem 4) uses daily means from the full pretest and posttest logs.',
                  style: TextStyle(color: AppColors.dim.withValues(alpha: 1), fontSize: 12, height: 1.45),
                ),
              ),
            ]),
          ),
        ),
      ],
    );
  }

  static double? _meanTemp(List<Reading> d) => d.isEmpty ? null : d.map((r) => r.temp).reduce((a, b) => a + b) / d.length;

  Widget _legend(Color c, String s) => Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 10, height: 4, decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(2))),
        const SizedBox(width: 5),
        Text(s, style: const TextStyle(color: AppColors.dim, fontSize: 10.5)),
      ]);

  Widget _stat(String label, double? v, String suffix, Color color, int dec) => AppCard(
        padding: const EdgeInsets.all(12),
        radius: 18,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
          Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
          AnimatedNumber(
            value: v,
            decimals: dec,
            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w300, letterSpacing: -.5),
            suffix: suffix,
            suffixStyle: const TextStyle(fontSize: 12, color: AppColors.dim),
          ),
          Text(label, style: const TextStyle(color: AppColors.dim, fontSize: 11)),
        ]),
      );
}

/// Occupied-zone sensor vs. sensor at the unit — supports the novelty claim.
class _ZoneCompare extends StatelessWidget {
  const _ZoneCompare({required this.st});

  final Stats st;

  @override
  Widget build(BuildContext context) {
    final unit = st.meanUnitRh!;
    final diff = st.mean - unit;
    return AppCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Classroom vs. at the unit', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
        const SizedBox(height: 2),
        const Text('Why the control sensor sits in the middle of the room',
            style: TextStyle(color: AppColors.dim, fontSize: 12)),
        const SizedBox(height: 16),
        _bar('Classroom · ESP 1', st.mean, AppColors.lime),
        const SizedBox(height: 12),
        _bar('At dehumidifier · ESP 2', unit, AppColors.cyan),
        const SizedBox(height: 14),
        Text(
          'The unit sensor reads ${diff.abs().toStringAsFixed(1)} points ${diff >= 0 ? 'lower' : 'higher'} on average — '
          'a built-in humidistat would ${diff >= 0 ? 'stop too early' : 'run too long'}.',
          style: const TextStyle(fontSize: 12, height: 1.4, color: Colors.white70),
        ),
      ]),
    );
  }

  Widget _bar(String label, double v, Color c) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text(label, style: const TextStyle(color: AppColors.dim, fontSize: 12))),
          Text('${v.toStringAsFixed(1)}%', style: TextStyle(color: c, fontWeight: FontWeight.w600)),
        ]),
        const SizedBox(height: 6),
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: v / 100),
            duration: const Duration(milliseconds: 1200),
            curve: Curves.easeOutCubic,
            builder: (_, f, __) => Stack(children: [
              Container(height: 8, color: AppColors.card2),
              FractionallySizedBox(
                widthFactor: f.clamp(0, 1),
                child: Container(height: 8, color: c),
              ),
            ]),
          ),
        ),
      ]);
}
