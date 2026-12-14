import 'dart:math';

import 'package:flutter/material.dart';

import '../theme.dart';

/// Thermostat-style dial: tick ring + cyan progress arc showing RH, with the
/// OFF and ON thresholds marked.
class RhDial extends StatelessWidget {
  const RhDial({super.key, required this.rh, required this.rhOn, required this.rhOff, this.size = 200});

  final double? rh;
  final double rhOn, rhOff, size;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
        tween: Tween<double>(end: rh ?? 0),
        duration: const Duration(milliseconds: 1400),
        curve: Curves.easeOutCubic,
        builder: (_, v, __) => SizedBox.square(
          dimension: size,
          child: CustomPaint(
            painter: _DialPainter(v, rhOn, rhOff),
            child: Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Text(rh == null ? '--' : v.toStringAsFixed(1),
                    style: const TextStyle(fontSize: 40, fontWeight: FontWeight.w300, height: 1, letterSpacing: -1.5)),
                const SizedBox(height: 4),
                const Text('% RH', style: TextStyle(color: AppColors.dim, fontSize: 12, letterSpacing: 1.5)),
              ]),
            ),
          ),
        ),
      );
}

class _DialPainter extends CustomPainter {
  _DialPainter(this.v, this.rhOn, this.rhOff);

  final double v, rhOn, rhOff;
  static const start = .75 * pi, sweep = 1.5 * pi;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final R = size.width / 2;
    final frac = (v / 100).clamp(0.0, 1.0);
    Offset at(double r, double a) => c + Offset(cos(a) * r, sin(a) * r);

    // Tick ring
    const n = 60;
    for (var i = 0; i <= n; i++) {
      final f = i / n;
      final a = start + sweep * f;
      final lit = f <= frac;
      canvas.drawLine(
        at(R - 2, a),
        at(R - 9, a),
        Paint()
          ..strokeWidth = 2
          ..strokeCap = StrokeCap.round
          ..color = lit ? AppColors.cyan.withValues(alpha: .55 + .45 * f) : Colors.white.withValues(alpha: .1),
      );
    }
    // Threshold markers
    for (final (val, col) in [(rhOff, AppColors.lime), (rhOn, AppColors.orange)]) {
      final a = start + sweep * val / 100;
      canvas.drawLine(at(R + 2, a), at(R - 13, a),
          Paint()..strokeWidth = 3..strokeCap = StrokeCap.round..color = col);
    }

    // Track + progress arc
    final ring = Rect.fromCircle(center: c, radius: R - 24);
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 10
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(ring, start, sweep, false, p..color = AppColors.card2);
    if (frac > 0) {
      canvas.drawArc(
        ring,
        start,
        sweep * frac,
        false,
        p
          ..color = Colors.white
          ..shader = const SweepGradient(
            colors: [AppColors.blue, AppColors.cyan, AppColors.cyan],
            stops: [0, .7, 1],
            transform: GradientRotation(start),
          ).createShader(ring),
      );
      final k = at(R - 24, start + sweep * frac);
      canvas.drawCircle(k, 11, Paint()..color = AppColors.cyan.withValues(alpha: .35)..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6));
      canvas.drawCircle(k, 7, Paint()..color = Colors.white);
    }

    // Face
    canvas.drawCircle(c, R - 36, Paint()..color = const Color(0xFF101312));
    canvas.drawCircle(
        c, R - 36, Paint()..style = PaintingStyle.stroke..color = Colors.white.withValues(alpha: .05));
  }

  @override
  bool shouldRepaint(covariant _DialPainter o) => o.v != v || o.rhOn != rhOn || o.rhOff != rhOff;
}
