import 'dart:math';

import 'package:flutter/material.dart';

import '../theme.dart';

/// Fan that spins up while the relay is ON and coasts to a stop when OFF.
class DehumFan extends StatefulWidget {
  const DehumFan({super.key, required this.on, this.size = 64, this.color = AppColors.lime});

  final bool on;
  final double size;
  final Color color;

  @override
  State<DehumFan> createState() => _DehumFanState();
}

class _DehumFanState extends State<DehumFan> with SingleTickerProviderStateMixin {
  final _turns = ValueNotifier<double>(0);
  double _speed = 0; // turns per second
  Duration _last = Duration.zero;
  late final _ticker = createTicker((elapsed) {
    final dt = (elapsed - _last).inMicroseconds / 1e6;
    _last = elapsed;
    final target = widget.on ? 1.4 : 0.0;
    _speed += (target - _speed) * min(1.0, dt * 1.6);
    if (_speed.abs() > .002) _turns.value = (_turns.value + _speed * dt) % 1;
  });

  @override
  void initState() {
    super.initState();
    _speed = widget.on ? 1.4 : 0;
    _ticker.start();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _turns.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final col = widget.on ? widget.color : AppColors.dim;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 700),
      width: widget.size,
      height: widget.size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: Colors.white.withValues(alpha: .04),
        border: Border.all(color: col.withValues(alpha: .45), width: 1.5),
        boxShadow: [BoxShadow(color: col.withValues(alpha: widget.on ? .5 : 0), blurRadius: 24, spreadRadius: -2)],
      ),
      child: ValueListenableBuilder<double>(
        valueListenable: _turns,
        builder: (_, turns, __) => Transform.rotate(
          angle: turns * 2 * pi,
          child: CustomPaint(painter: _FanPainter(col)),
        ),
      ),
    );
  }
}

class _FanPainter extends CustomPainter {
  _FanPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.width * .36;
    canvas.save();
    canvas.translate(c.dx, c.dy);
    final paint = Paint()
      ..shader = LinearGradient(colors: [color, color.withValues(alpha: .35)])
          .createShader(Rect.fromCircle(center: Offset.zero, radius: r));
    for (var i = 0; i < 3; i++) {
      final blade = Path()
        ..moveTo(0, 0)
        ..cubicTo(r * .45, -r * .2, r * .95, -r * .12, r * .9, r * .28)
        ..cubicTo(r * .62, r * .42, r * .22, r * .28, 0, 0)
        ..close();
      canvas.drawPath(blade, paint);
      canvas.rotate(2 * pi / 3);
    }
    canvas.restore();
    canvas.drawCircle(c, size.width * .09, Paint()..color = Colors.white.withValues(alpha: .9));
  }

  @override
  bool shouldRepaint(covariant _FanPainter old) => old.color != color;
}
