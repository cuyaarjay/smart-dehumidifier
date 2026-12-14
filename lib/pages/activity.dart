import 'package:flutter/material.dart';

import '../controller.dart';
import '../models.dart';
import '../theme.dart';
import '../ui/export_sheet.dart';
import '../ui/widgets.dart';

class ActivityPage extends StatefulWidget {
  const ActivityPage({super.key, required this.c});

  final DehumController c;

  @override
  State<ActivityPage> createState() => _ActivityPageState();
}

class _ActivityPageState extends State<ActivityPage> {
  int tab = 0;

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final rows = c.readings.reversed.take(150).toList();
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(18, 10, 18, 0),
        child: Column(children: [
          FadeSlideIn(
            child: PageTitle(
              title: 'Activity',
              subtitle: '${c.events.length} events · ${c.readings.length} readings',
              trailing: Material(
                color: AppColors.lime,
                shape: const CircleBorder(),
                child: IconButton(
                  tooltip: 'Export to Excel',
                  color: Colors.black,
                  onPressed: () => showExportSheet(context, c),
                  icon: const Icon(Icons.table_view_rounded),
                ),
              ),
            ),
          ),
          const SizedBox(height: 16),
          FadeSlideIn(
            delay: 60,
            child: PillTabs(
              labels: const ['Events', 'Readings'],
              icons: const [Icons.bolt_rounded, Icons.table_rows_rounded],
              index: tab,
              onChanged: (i) => setState(() => tab = i),
            ),
          ),
        ]),
      ),
      const SizedBox(height: 8),
      Expanded(
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 350),
          child: tab == 0
              ? _EventList(key: const ValueKey('e'), events: c.events)
              : _ReadingList(key: const ValueKey('r'), rows: rows, c: c),
        ),
      ),
    ]);
  }
}

class _EventList extends StatelessWidget {
  const _EventList({super.key, required this.events});

  final List<LogEvent> events;

  @override
  Widget build(BuildContext context) {
    if (events.isEmpty) {
      return const Center(child: Text('No events yet', style: TextStyle(color: AppColors.dim)));
    }
    return ListView.builder(
      physics: const BouncingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(18, 10, 18, 120),
      itemCount: events.length,
      itemBuilder: (context, i) {
        final e = events[i];
        final (icon, color) = switch (e.kind) {
          EventKind.relayOn => (Icons.power_rounded, AppColors.lime),
          EventKind.relayOff => (Icons.power_off_rounded, AppColors.cyan),
          EventKind.warning => (Icons.warning_amber_rounded, AppColors.amber),
          EventKind.info => (Icons.memory_rounded, AppColors.dim),
        };
        return FadeSlideIn(
          key: ValueKey('${e.time.microsecondsSinceEpoch}${e.title}'),
          delay: i < 10 ? i * 40 : 0,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: AppCard(
              padding: const EdgeInsets.all(14),
              radius: 18,
              child: Row(children: [
                IconBadge(icon: icon, color: color, size: 40, filled: e.kind == EventKind.relayOn),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(e.title, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                    if (e.detail.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(e.detail, style: const TextStyle(color: AppColors.dim, fontSize: 12)),
                    ],
                  ]),
                ),
                const SizedBox(width: 8),
                Text(hhmmss(e.time), style: const TextStyle(color: AppColors.dim, fontSize: 11.5)),
              ]),
            ),
          ),
        );
      },
    );
  }
}

class _ReadingList extends StatelessWidget {
  const _ReadingList({super.key, required this.rows, required this.c});

  final List<Reading> rows;
  final DehumController c;

  @override
  Widget build(BuildContext context) {
    if (rows.isEmpty) {
      return const Center(child: Text('No readings yet', style: TextStyle(color: AppColors.dim)));
    }
    return ListView.builder(
      physics: const BouncingScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(18, 10, 18, 120),
      itemCount: rows.length + 1,
      itemBuilder: (context, i) {
        if (i == 0) {
          return const Padding(
            padding: EdgeInsets.fromLTRB(14, 0, 14, 8),
            child: Row(children: [
              Expanded(flex: 3, child: Text('Time', style: _h)),
              Expanded(flex: 2, child: Text('RH %', style: _h)),
              Expanded(flex: 2, child: Text('Temp °C', style: _h)),
              Expanded(flex: 2, child: Text('Relay', style: _h, textAlign: TextAlign.right)),
            ]),
          );
        }
        final r = rows[i - 1];
        final z = zoneOf(r.rh, c.settings.rhOn, c.settings.rhOff);
        return Container(
          margin: const EdgeInsets.only(bottom: 6),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: AppColors.card,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppColors.border),
          ),
          child: Row(children: [
            Expanded(flex: 3, child: Text(hhmmss(r.time), style: const TextStyle(fontSize: 13))),
            Expanded(
              flex: 2,
              child: Row(children: [
                Container(width: 6, height: 6, decoration: BoxDecoration(color: z.color, shape: BoxShape.circle)),
                const SizedBox(width: 6),
                Text(r.rh.toStringAsFixed(1), style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
              ]),
            ),
            Expanded(flex: 2, child: Text(r.temp.toStringAsFixed(1), style: const TextStyle(fontSize: 13))),
            Expanded(
              flex: 2,
              child: Align(
                alignment: Alignment.centerRight,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                  decoration: BoxDecoration(
                    color: r.relayOn ? AppColors.lime : AppColors.card2,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(r.relayOn ? 'ON' : 'OFF',
                      style: TextStyle(
                          color: r.relayOn ? Colors.black : AppColors.dim, fontSize: 11, fontWeight: FontWeight.w700)),
                ),
              ),
            ),
          ]),
        );
      },
    );
  }

  static const _h = TextStyle(color: AppColors.dim, fontSize: 11.5, fontWeight: FontWeight.w500);
}
