import 'dart:math';

import 'package:flutter/material.dart';

import '../theme.dart';
import 'fan.dart';
import 'widgets.dart';

/// Hero card: big light-weight RH number over a moody scene of slowly moving
/// water whose level is the classroom RH, with a status strip at the bottom.
class HeroCard extends StatefulWidget {
  const HeroCard({
    super.key,
    required this.rh,
    required this.temp,
    required this.zone,
    required this.relayOn,
    required this.status,
    required this.place,
    required this.linkLabel,
    required this.linkOk,
    this.hasRelay = true,
  });

  final double? rh, temp;
  final RhZone zone;
  final bool relayOn, linkOk, hasRelay;
  final String status, place, linkLabel;

  @override
  State<HeroCard> createState() => _HeroCardState();
}

class _HeroCardState extends State<HeroCard> with SingleTickerProviderStateMixin {
  late final AnimationController _wave =
      AnimationController(vsync: this, duration: const Duration(seconds: 7))..repeat();

  @override
  void dispose() {
    _wave.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final col = widget.zone.color;
    return Container(
      height: 330,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(28),
        border: Border.all(color: AppColors.border),
      ),
      child: Stack(children: [
        Positioned.fill(
          child: TweenAnimationBuilder<double>(
            tween: Tween<double>(end: widget.rh ?? 0),
            duration: const Duration(milliseconds: 1500),
            curve: Curves.easeOutCubic,
            builder: (_, lvl, __) => TweenAnimationBuilder<Color?>(
              tween: ColorTween(end: col),
              duration: const Duration(milliseconds: 900),
              builder: (_, c, __) => RepaintBoundary(
                child: CustomPaint(painter: _HeroPainter(_wave, lvl, c!)),
              ),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(22, 20, 16, 16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(
                child: Text(widget.place,
                    overflow: TextOverflow.ellipsis, style: const TextStyle(color: AppColors.dim, fontSize: 12.5)),
              ),
              const Icon(Icons.thermostat_rounded, size: 15, color: AppColors.dim),
              AnimatedNumber(
                value: widget.temp,
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                suffix: '°C',
              ),
            ]),
            const SizedBox(height: 6),
            TweenAnimationBuilder<double>(
              tween: Tween<double>(end: widget.rh ?? 0),
              duration: const Duration(milliseconds: 1200),
              curve: Curves.easeOutCubic,
              builder: (_, v, __) => Text.rich(TextSpan(children: [
                TextSpan(
                  text: widget.rh == null ? '--' : v.floor().toString(),
                  style: const TextStyle(fontSize: 84, height: 1, fontWeight: FontWeight.w300, letterSpacing: -4),
                ),
                if (widget.rh != null)
                  TextSpan(
                    text: '.${((v - v.floor()) * 10).floor()}',
                    style: const TextStyle(fontSize: 34, fontWeight: FontWeight.w300),
                  ),
                const TextSpan(
                  text: ' %',
                  style: TextStyle(fontSize: 26, fontWeight: FontWeight.w300, color: AppColors.dim),
                ),
              ])),
            ),
            const SizedBox(height: 2),
            const Text('Relative humidity', style: TextStyle(color: AppColors.dim, fontSize: 12.5)),
            const SizedBox(height: 10),
            AnimatedContainer(
              duration: const Duration(milliseconds: 500),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
              decoration: BoxDecoration(color: col, borderRadius: BorderRadius.circular(8)),
              child: Text(widget.zone.label,
                  style: const TextStyle(color: Colors.black, fontWeight: FontWeight.w700, fontSize: 12)),
            ),
            const SizedBox(height: 8),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 450),
              child: Text(widget.status,
                  key: ValueKey(widget.status), style: const TextStyle(color: Colors.white70, fontSize: 13)),
            ),
            const Spacer(),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: .5),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: Colors.white.withValues(alpha: .07)),
              ),
              child: Row(children: [
                Expanded(
                  child: _HeroStat(
                    icon: DehumFan(on: widget.relayOn, size: 34),
                    title: 'Dehumidifier',
                    value: !widget.hasRelay ? 'Not fitted' : (widget.relayOn ? 'Running' : 'Standby'),
                    valueColor: widget.relayOn ? AppColors.lime : AppColors.text,
                  ),
                ),
                Container(width: 1, height: 30, color: Colors.white.withValues(alpha: .1)),
                const SizedBox(width: 12),
                Expanded(
                  child: _HeroStat(
                    icon: IconBadge(
                      icon: widget.linkOk ? Icons.verified_user_rounded : Icons.gpp_maybe_rounded,
                      color: widget.linkOk ? AppColors.lime : AppColors.amber,
                      size: 34,
                    ),
                    title: 'Sensor link',
                    value: widget.linkLabel,
                    valueColor: widget.linkOk ? AppColors.text : AppColors.amber,
                  ),
                ),
              ]),
            ),
          ]),
        ),
      ]),
    );
  }
}

class _HeroStat extends StatelessWidget {
  const _HeroStat({required this.icon, required this.title, required this.value, required this.valueColor});

  final Widget icon;
  final String title, value;
  final Color valueColor;

  @override
  Widget build(BuildContext context) => Row(children: [
        icon,
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: const TextStyle(color: AppColors.dim, fontSize: 11)),
            Text(value,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: valueColor, fontSize: 13.5, fontWeight: FontWeight.w600)),
          ]),
        ),
      ]);
}

class _HeroPainter extends CustomPainter {
  _HeroPainter(this.anim, this.level, this.color) : super(repaint: anim);

  final Animation<double> anim;
  final double level;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final rect = Offset.zero & size;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF1A1F1C), Color(0xFF0D100F)],
        ).createShader(rect),
    );
    // Soft accent glow, top right
    final g = Rect.fromCircle(center: Offset(w * .92, h * .08), radius: w * .75);
    canvas.drawCircle(
      g.center,
      g.width / 2,
      Paint()
        ..shader = RadialGradient(colors: [color.withValues(alpha: .16), color.withValues(alpha: 0)]).createShader(g),
    );

    double yOf(double v) => h - (v / 100) * h * .95;
    // 40% and 60% guide lines
    for (final v in [40.0, 60.0]) {
      final y = yOf(v);
      for (var x = w * .55; x < w - 14; x += 8) {
        canvas.drawLine(Offset(x, y), Offset(x + 4, y), Paint()..color = Colors.white.withValues(alpha: .09));
      }
      final tp = TextPainter(
        text: TextSpan(text: '${v.toInt()}%', style: TextStyle(color: Colors.white.withValues(alpha: .28), fontSize: 9)),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(w - tp.width - 12, y - tp.height - 2));
    }

    final t = anim.value * 2 * pi;
    final top = yOf(level.clamp(0, 100));
    _wave(canvas, size, top - 6, 9, t, 1.2, color.withValues(alpha: .08), color.withValues(alpha: .02));
    _wave(canvas, size, top, 7, -t * 2 + 1.3, .9, color.withValues(alpha: .14), color.withValues(alpha: .03));
    final front = _wave(canvas, size, top + 8, 5, t * 3 + 2.1, 1.6, color.withValues(alpha: .22), color.withValues(alpha: .04));
    canvas.drawPath(
      front,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..color = color.withValues(alpha: .65),
    );
    // Moisture particles drifting up from the surface
    for (var i = 0; i < 16; i++) {
      final p = (anim.value * 2 + i / 16) % 1;
      final x = w * ((i * .618 + .07) % 1) + sin(t * 2 + i) * 8;
      final y = top - p * h * .35;
      canvas.drawCircle(Offset(x, y), 1 + (i % 3) * .7, Paint()..color = color.withValues(alpha: .35 * (1 - p)));
    }
  }

  Path _wave(Canvas c, Size s, double y0, double amp, double phase, double k, Color top, Color bottom) {
    final crest = Path();
    final fill = Path()..moveTo(0, s.height);
    for (var x = 0.0; x <= s.width + 4; x += 4) {
      final y = y0 + sin(x / s.width * 2 * pi * k + phase) * amp;
      fill.lineTo(x, y);
      x == 0 ? crest.moveTo(x, y) : crest.lineTo(x, y);
    }
    fill
      ..lineTo(s.width, s.height)
      ..close();
    c.drawPath(
      fill,
      Paint()
        ..shader = LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [top, bottom])
            .createShader(Rect.fromLTRB(0, y0 - amp, s.width, s.height)),
    );
    return crest;
  }

  @override
  bool shouldRepaint(covariant _HeroPainter o) => o.level != level || o.color != color;
}
