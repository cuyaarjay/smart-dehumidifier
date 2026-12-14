import 'package:flutter/material.dart';

import '../controller.dart';
import '../pages/activity.dart';
import '../pages/dashboard.dart';
import '../pages/files.dart';
import '../pages/settings.dart';
import '../pages/trends.dart';
import '../theme.dart';

class Shell extends StatefulWidget {
  const Shell({super.key, required this.c});

  final DehumController c;

  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> {
  int index = 0;

  static const _items = [
    (Icons.home_rounded, 'Home'),
    (Icons.insights_rounded, 'Trends'),
    (Icons.folder_rounded, 'Files'),
    (Icons.receipt_long_rounded, 'Activity'),
    (Icons.tune_rounded, 'Settings'),
  ];

  void _go(int i) => setState(() => index = i);

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final page = switch (index) {
          0 => DashboardPage(c: c, onNavigate: _go),
          1 => TrendsPage(c: c),
          2 => FilesPage(c: c),
          3 => ActivityPage(c: c),
          _ => SettingsPage(c: c),
        };
        return Scaffold(
          extendBody: true,
          body: DecoratedBox(
            decoration: const BoxDecoration(
              gradient: RadialGradient(
                center: Alignment(.9, -1.1),
                radius: 1.3,
                colors: [Color(0x14C8F23A), Color(0x00C8F23A)],
              ),
            ),
            child: SafeArea(
              bottom: false,
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 380),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                transitionBuilder: (child, a) => FadeTransition(
                  opacity: a,
                  child: SlideTransition(
                    position: Tween(begin: const Offset(0, .02), end: Offset.zero).animate(a),
                    child: child,
                  ),
                ),
                child: KeyedSubtree(key: ValueKey(index), child: page),
              ),
            ),
          ),
          bottomNavigationBar: _NavBar(index: index, items: _items, onTap: _go),
        );
      },
    );
  }
}

class _NavBar extends StatelessWidget {
  const _NavBar({required this.index, required this.items, required this.onTap});

  final int index;
  final List<(IconData, String)> items;
  final ValueChanged<int> onTap;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Container(
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        height: 68,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        decoration: BoxDecoration(
          color: const Color(0xF2121514),
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: AppColors.border),
          boxShadow: const [BoxShadow(color: Colors.black87, blurRadius: 30, offset: Offset(0, 12))],
        ),
        child: LayoutBuilder(builder: (context, cons) {
          final w = cons.maxWidth / items.length;
          return Stack(children: [
            AnimatedPositioned(
              duration: const Duration(milliseconds: 450),
              curve: Curves.easeOutBack,
              left: index * w + w / 2 - 14,
              top: 0,
              width: 28,
              height: 3,
              child: Container(
                decoration: BoxDecoration(
                  color: AppColors.lime,
                  borderRadius: BorderRadius.circular(3),
                  boxShadow: [BoxShadow(color: AppColors.lime.withValues(alpha: .6), blurRadius: 10)],
                ),
              ),
            ),
            Row(children: [
              for (var i = 0; i < items.length; i++)
                Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => onTap(i),
                    child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                      AnimatedScale(
                        scale: i == index ? 1.12 : 1,
                        duration: const Duration(milliseconds: 300),
                        curve: Curves.easeOutBack,
                        child: Icon(items[i].$1, color: i == index ? AppColors.lime : AppColors.dim, size: 23),
                      ),
                      const SizedBox(height: 4),
                      AnimatedDefaultTextStyle(
                        duration: const Duration(milliseconds: 300),
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: i == index ? FontWeight.w600 : FontWeight.w400,
                          color: i == index ? AppColors.lime : AppColors.dim,
                        ),
                        child: Text(items[i].$2),
                      ),
                    ]),
                  ),
                ),
            ]),
          ]);
        }),
      ),
    );
  }
}
