import 'package:flutter/material.dart';

import '../models.dart';
import '../theme.dart';

/// Lime bar chart of recent RH readings; bars are lime while the dehumidifier
/// was ON and grey while it was OFF. Bars grow in on first show.
class RhBars extends StatelessWidget {
  const RhBars({super.key, required this.data, this.bars = 30, this.height = 120, this.byZone = false});

  final List<Reading> data;
  final int bars;
  final double height;

  /// Sensor-only builds: colour by humidity zone instead of relay state.
  final bool byZone;

  @override
  Widget build(BuildContext context) {
    final pick = <Reading>[];
    if (data.isNotEmpty) {
      final n = data.length < bars ? data.length : bars;
      for (var i = 0; i < n; i++) {
        pick.add(data[((data.length - 1) * (n == 1 ? 1 : i / (n - 1))).round()]);
      }
    }
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: const Duration(milliseconds: 1300),
      curve: Curves.easeOutCubic,
      builder: (_, g, __) => SizedBox(
        height: height,
        width: double.infinity,
        child: CustomPaint(painter: _BarsPainter(pick, g, byZone)),
      ),
    );
  }
}

class _BarsPainter extends CustomPainter {
  _BarsPainter(this.data, this.grow, this.byZone);

  final List<Reading> data;
  final double grow;
  final bool byZone;

  @override
  void paint(Canvas canvas, Size size) {
    // Scale to the data, always keeping the 40/60% guides in view.
    var lo = 40.0, hi = 62.0;
    for (final r in data) {
      if (r.rh < lo) lo = r.rh;
      if (r.rh > hi) hi = r.rh;
    }
    lo -= 6;
    hi += 2;
    double y(double v) => size.height - ((v - lo) / (hi - lo)).clamp(0.0, 1.0) * size.height;
    for (final v in [40.0, 60.0]) {
      for (var x = 0.0; x < size.width; x += 7) {
        canvas.drawLine(Offset(x, y(v)), Offset(x + 3, y(v)), Paint()..color = Colors.white.withValues(alpha: .1));
      }
    }
    if (data.isEmpty) return;
    const gap = 4.0;
    final bw = (size.width - gap * (data.length - 1)) / data.length;
    for (var i = 0; i < data.length; i++) {
      final r = data[i];
      final top = size.height - (size.height - y(r.rh)) * grow;
      final x = i * (bw + gap);
      canvas.drawRRect(
        RRect.fromRectAndCorners(
          Rect.fromLTRB(x, top, x + bw, size.height),
          topLeft: const Radius.circular(3),
          topRight: const Radius.circular(3),
        ),
        Paint()
          ..color = byZone
              ? (r.rh > 60 ? AppColors.orange : (r.rh < 40 ? AppColors.amber : AppColors.lime))
              : (r.relayOn ? AppColors.lime : AppColors.offBar),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _BarsPainter o) => o.grow != grow || o.data != data;
}
