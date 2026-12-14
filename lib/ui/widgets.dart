import 'dart:math';

import 'package:flutter/material.dart';

import '../theme.dart';

/// Flat charcoal card with a hairline border.
class AppCard extends StatelessWidget {
  const AppCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(18),
    this.highlight,
    this.radius = 24,
    this.color = AppColors.card,
  });

  final Widget child;
  final EdgeInsets padding;
  final Color? highlight;
  final double radius;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final h = highlight;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 500),
      curve: Curves.easeOut,
      padding: padding,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: h == null ? AppColors.border : h.withValues(alpha: .55)),
        boxShadow: [
          BoxShadow(
            color: (h ?? Colors.black).withValues(alpha: h == null ? .3 : .16),
            blurRadius: 26,
            spreadRadius: -10,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: child,
    );
  }
}

/// Fades and slides its child in once, after [delay] ms.
class FadeSlideIn extends StatefulWidget {
  const FadeSlideIn({super.key, required this.child, this.delay = 0, this.offset = 22});

  final Widget child;
  final int delay;
  final double offset;

  @override
  State<FadeSlideIn> createState() => _FadeSlideInState();
}

class _FadeSlideInState extends State<FadeSlideIn> with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 700));
  late final Animation<double> _a = CurvedAnimation(parent: _c, curve: Curves.easeOutCubic);

  @override
  void initState() {
    super.initState();
    Future.delayed(Duration(milliseconds: widget.delay), () {
      if (mounted) _c.forward();
    });
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _a,
        child: widget.child,
        builder: (_, child) => Opacity(
          opacity: _a.value,
          child: Transform.translate(offset: Offset(0, (1 - _a.value) * widget.offset), child: child),
        ),
      );
}

/// A number that counts smoothly to each new value.
class AnimatedNumber extends StatelessWidget {
  const AnimatedNumber({
    super.key,
    required this.value,
    this.decimals = 1,
    required this.style,
    this.suffix,
    this.suffixStyle,
  });

  final double? value;
  final int decimals;
  final TextStyle style;
  final String? suffix;
  final TextStyle? suffixStyle;

  @override
  Widget build(BuildContext context) {
    final v = value;
    Widget text(String s) => Text.rich(TextSpan(children: [
          TextSpan(text: s, style: style),
          if (suffix != null) TextSpan(text: suffix, style: suffixStyle ?? style),
        ]));
    if (v == null || v.isNaN) return text('--');
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(end: v),
      duration: const Duration(milliseconds: 900),
      curve: Curves.easeOutCubic,
      builder: (_, x, __) => text(x.toStringAsFixed(decimals)),
    );
  }
}

/// A dot with a ring that keeps pulsing outward.
class PulseDot extends StatefulWidget {
  const PulseDot({super.key, required this.color, this.size = 8});

  final Color color;
  final double size;

  @override
  State<PulseDot> createState() => _PulseDotState();
}

class _PulseDotState extends State<PulseDot> with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1600))..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.size;
    return SizedBox.square(
      dimension: s * 2.6,
      child: AnimatedBuilder(
        animation: _c,
        builder: (_, __) => Stack(alignment: Alignment.center, children: [
          Container(
            width: s + s * 1.6 * _c.value,
            height: s + s * 1.6 * _c.value,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: widget.color.withValues(alpha: .4 * (1 - _c.value)),
            ),
          ),
          Container(
            width: s,
            height: s,
            decoration: BoxDecoration(shape: BoxShape.circle, color: widget.color),
          ),
        ]),
      ),
    );
  }
}

/// Segmented control with a sliding lime pill.
class PillTabs extends StatelessWidget {
  const PillTabs({super.key, required this.labels, required this.index, required this.onChanged, this.icons});

  final List<String> labels;
  final List<IconData>? icons;
  final int index;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 48,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.border),
      ),
      child: LayoutBuilder(builder: (context, c) {
        final w = c.maxWidth / labels.length;
        return Stack(children: [
          AnimatedPositioned(
            duration: const Duration(milliseconds: 420),
            curve: Curves.easeOutBack,
            left: index * w,
            top: 0,
            bottom: 0,
            width: w,
            child: Container(
              decoration: BoxDecoration(color: AppColors.lime, borderRadius: BorderRadius.circular(12)),
            ),
          ),
          Row(children: [
            for (var i = 0; i < labels.length; i++)
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => onChanged(i),
                  child: Center(
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      if (icons != null) ...[
                        Icon(icons![i], size: 16, color: i == index ? Colors.black : AppColors.dim),
                        const SizedBox(width: 6),
                      ],
                      AnimatedDefaultTextStyle(
                        duration: const Duration(milliseconds: 250),
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: i == index ? Colors.black : AppColors.dim,
                        ),
                        child: Text(labels[i]),
                      ),
                    ]),
                  ),
                ),
              ),
          ]),
        ]);
      }),
    );
  }
}

class PageTitle extends StatelessWidget {
  const PageTitle({super.key, required this.title, required this.subtitle, this.trailing});

  final String title;
  final String subtitle;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(subtitle, style: const TextStyle(color: AppColors.dim, fontSize: 12.5)),
            const SizedBox(height: 2),
            Text(title, style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w700, letterSpacing: -.5)),
          ]),
        ),
        if (trailing != null) trailing!,
      ]);
}

class SectionHeader extends StatelessWidget {
  const SectionHeader(this.title, {super.key, this.action, this.onAction});

  final String title;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) => Row(children: [
        Expanded(child: Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600))),
        if (action != null)
          GestureDetector(
            onTap: onAction,
            child: Text(action!, style: const TextStyle(color: AppColors.dim, fontSize: 12.5)),
          ),
      ]);
}

/// Round icon holder: tinted (default) or filled.
class IconBadge extends StatelessWidget {
  const IconBadge({super.key, required this.icon, required this.color, this.size = 40, this.filled = false});

  final IconData icon;
  final Color color;
  final double size;
  final bool filled;

  @override
  Widget build(BuildContext context) => AnimatedContainer(
        duration: const Duration(milliseconds: 500),
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: filled ? color : color.withValues(alpha: .13),
        ),
        child: Icon(icon, color: filled ? Colors.black : color, size: size * .5),
      );
}

/// Display-only toggle that mirrors the relay state.
class StateToggle extends StatelessWidget {
  const StateToggle({super.key, required this.on});

  final bool on;

  @override
  Widget build(BuildContext context) => AnimatedContainer(
        duration: const Duration(milliseconds: 350),
        width: 46,
        height: 26,
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: on ? AppColors.lime : AppColors.card2,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: on ? AppColors.lime : AppColors.border),
        ),
        child: AnimatedAlign(
          duration: const Duration(milliseconds: 350),
          curve: Curves.easeOutBack,
          alignment: on ? Alignment.centerRight : Alignment.centerLeft,
          child: Container(
            width: 20,
            height: 20,
            decoration: BoxDecoration(shape: BoxShape.circle, color: on ? Colors.black : AppColors.dim),
          ),
        ),
      );
}

/// Small ring with a value in the middle (like a mini thermostat).
class MiniRing extends StatelessWidget {
  const MiniRing({super.key, required this.fraction, required this.label, required this.color, this.size = 50});

  final double? fraction;
  final String label;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
        tween: Tween<double>(end: (fraction ?? 0).clamp(0.0, 1.0)),
        duration: const Duration(milliseconds: 1100),
        curve: Curves.easeOutCubic,
        builder: (_, f, __) => SizedBox.square(
          dimension: size,
          child: CustomPaint(
            painter: _RingPainter(f, color),
            child: Center(
              child: Text(label, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600)),
            ),
          ),
        ),
      );
}

class _RingPainter extends CustomPainter {
  _RingPainter(this.f, this.color);

  final double f;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final r = Rect.fromLTWH(2, 2, size.width - 4, size.height - 4);
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(r, 0, 2 * pi, false, p..color = AppColors.border);
    canvas.drawArc(r, -pi / 2, 2 * pi * f, false, p..color = color);
  }

  @override
  bool shouldRepaint(covariant _RingPainter o) => o.f != f || o.color != color;
}
