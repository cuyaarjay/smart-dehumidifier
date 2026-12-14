import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../models.dart';
import '../theme.dart';

enum Metric { rh, temp }

/// Animated line chart with the 40–60% band, ON/OFF threshold lines,
/// a relay-ON strip and drag-to-inspect tooltip.
/// Zoom: pinch with two fingers (two-finger drag pans), or the − / + / reset buttons and ◀ ▶.
class TrendChart extends StatefulWidget {
  const TrendChart({
    super.key,
    required this.data,
    required this.metric,
    required this.rhOn,
    required this.rhOff,
    this.height = 250,
    this.zoomable = true,
  });

  final List<Reading> data;
  final Metric metric;
  final double rhOn, rhOff, height;
  final bool zoomable;

  @override
  State<TrendChart> createState() => _TrendChartState();
}

class _TrendChartState extends State<TrendChart> with SingleTickerProviderStateMixin {
  late final AnimationController _draw =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 1500))..forward();
  int? _touch;
  double _v0 = 0, _v1 = 1; // visible part of the data (0..1)
  double _s0 = 0, _s1 = 1, _focal0 = 0; // at the start of a pinch
  static const _maxPoints = 600; // more points than this are averaged into buckets

  bool get _zoomed => _v1 - _v0 < .999;

  @override
  void didUpdateWidget(covariant TrendChart old) {
    super.didUpdateWidget(old);
    if (old.metric != widget.metric) _draw.forward(from: 0);
    if (old.data.isNotEmpty && widget.data.isNotEmpty &&
        (old.data.first.time != widget.data.first.time || widget.data.length < old.data.length ~/ 2)) {
      _v0 = 0; // a different period was loaded: show all of it
      _v1 = 1;
      _draw.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _draw.dispose();
    super.dispose();
  }

  /// Visible readings, averaged down to at most [_maxPoints] points.
  List<Reading> _visible() {
    final d = widget.data;
    if (d.length < 2) return d;
    final a = (_v0 * (d.length - 1)).floor(), b = (_v1 * (d.length - 1)).ceil();
    final part = d.sublist(a, max(a + 2, b + 1).clamp(0, d.length));
    if (part.length <= _maxPoints) return part;
    final size = (part.length / _maxPoints).ceil();
    return [
      for (var i = 0; i < part.length; i += size)
        () {
          final g = part.sublist(i, min(i + size, part.length));
          return Reading(
            time: g[g.length ~/ 2].time,
            rh: g.map((r) => r.rh).reduce((x, y) => x + y) / g.length,
            temp: g.map((r) => r.temp).reduce((x, y) => x + y) / g.length,
            relayOn: g.where((r) => r.relayOn).length * 2 >= g.length,
          );
        }(),
    ];
  }

  void _setTouch(double dx, double w, int n) {
    if (n < 2) return;
    final f = ((dx - _ChartPainter.padL) / (w - _ChartPainter.padL - _ChartPainter.padR)).clamp(0.0, 1.0);
    setState(() => _touch = (f * (n - 1)).round());
  }

  void _zoom(double factor, [double center = .5]) {
    final span = ((_v1 - _v0) / factor).clamp(_minSpan, 1.0);
    final mid = _v0 + (_v1 - _v0) * center;
    var a = mid - span * center, b = a + span;
    if (a < 0) {
      a = 0;
      b = span;
    }
    if (b > 1) {
      b = 1;
      a = 1 - span;
    }
    setState(() {
      _v0 = a;
      _v1 = b;
      _touch = null;
    });
  }

  void _pan(double frac) {
    final span = _v1 - _v0;
    var a = (_v0 + frac * span).clamp(0.0, 1 - span);
    setState(() {
      _v0 = a;
      _v1 = a + span;
    });
  }

  // zoom in no further than ~20 readings on screen
  double get _minSpan => widget.data.length < 40 ? 1.0 : 20 / widget.data.length;

  @override
  Widget build(BuildContext context) {
    final vis = _visible();
    final chart = LayoutBuilder(builder: (context, cons) {
      final plotW = cons.maxWidth - _ChartPainter.padL - _ChartPainter.padR;
      return GestureDetector(
        onScaleStart: (d) {
          _s0 = _v0;
          _s1 = _v1;
          _focal0 = d.localFocalPoint.dx;
          if (d.pointerCount < 2) _setTouch(d.localFocalPoint.dx, cons.maxWidth, vis.length);
        },
        onScaleUpdate: (d) {
          if (d.pointerCount < 2 || !widget.zoomable) {
            _setTouch(d.localFocalPoint.dx, cons.maxWidth, vis.length);
            return;
          }
          final span0 = _s1 - _s0;
          final span = (span0 / d.horizontalScale).clamp(_minSpan, 1.0);
          final fx = ((_focal0 - _ChartPainter.padL) / plotW).clamp(0.0, 1.0);
          final anchor = _s0 + span0 * fx; // data point under the fingers
          final drag = (d.localFocalPoint.dx - _focal0) / plotW * span;
          var a = anchor - span * fx - drag;
          a = a.clamp(0.0, 1 - span);
          setState(() {
            _touch = null;
            _v0 = a;
            _v1 = a + span;
          });
        },
        onScaleEnd: (_) => setState(() => _touch = null),
        child: AnimatedBuilder(
          animation: _draw,
          builder: (_, __) => CustomPaint(
            size: Size(cons.maxWidth, widget.height),
            painter: _ChartPainter(
              data: vis,
              metric: widget.metric,
              rhOn: widget.rhOn,
              rhOff: widget.rhOff,
              progress: Curves.easeInOutCubic.transform(_draw.value),
              touch: _touch,
            ),
          ),
        ),
      );
    });
    if (!widget.zoomable || widget.data.length < 40) return chart;
    Widget btn(IconData i, String tip, VoidCallback? onTap) => IconButton(
          visualDensity: VisualDensity.compact,
          tooltip: tip,
          onPressed: onTap,
          icon: Icon(i, size: 20, color: onTap == null ? AppColors.dim.withValues(alpha: .3) : AppColors.dim),
        );
    return Column(children: [
      chart,
      Row(children: [
        btn(Icons.chevron_left_rounded, 'Earlier', _zoomed && _v0 > 0 ? () => _pan(-.5) : null),
        btn(Icons.zoom_out_rounded, 'Zoom out', _zoomed ? () => _zoom(1 / 2) : null),
        Expanded(
          child: Text(
            _zoomed ? '${(100 / (_v1 - _v0)).round()} % · pinch or use − +' : 'Pinch to zoom',
            textAlign: TextAlign.center,
            style: const TextStyle(color: AppColors.dim, fontSize: 10.5),
          ),
        ),
        btn(Icons.zoom_in_rounded, 'Zoom in', _v1 - _v0 > _minSpan + 1e-6 ? () => _zoom(2) : null),
        btn(Icons.fit_screen_rounded, 'Show all', _zoomed ? () => _zoom(0.0001) : null),
        btn(Icons.chevron_right_rounded, 'Later', _zoomed && _v1 < 1 ? () => _pan(.5) : null),
      ]),
    ]);
  }
}

class _ChartPainter extends CustomPainter {
  _ChartPainter({
    required this.data,
    required this.metric,
    required this.rhOn,
    required this.rhOff,
    required this.progress,
    required this.touch,
  });

  final List<Reading> data;
  final Metric metric;
  final double rhOn, rhOff, progress;
  final int? touch;

  static const padL = 34.0, padR = 6.0, padT = 10.0, padB = 26.0;

  @override
  void paint(Canvas canvas, Size size) {
    final plot = Rect.fromLTRB(padL, padT, size.width - padR, size.height - padB);
    final n = data.length;
    if (n < 2) {
      _text(canvas, 'Waiting for data…', plot.center, const TextStyle(color: AppColors.dim), center: true);
      return;
    }
    final isRh = metric == Metric.rh;
    final vals = [for (final r in data) isRh ? r.rh : r.temp];
    var lo = vals.reduce(min), hi = vals.reduce(max);
    if (isRh) {
      lo = min(lo, 40) - 3;
      hi = max(hi, 62) + 3;
    } else {
      lo -= 1;
      hi += 1;
    }
    double y(double v) => plot.bottom - (v - lo) / (hi - lo) * plot.height;
    double x(int i) => plot.left + i / (n - 1) * plot.width;

    // Grid
    for (var k = 0; k <= 4; k++) {
      final v = lo + (hi - lo) * k / 4;
      final gy = y(v);
      canvas.drawLine(Offset(plot.left, gy), Offset(plot.right, gy), Paint()..color = Colors.white.withValues(alpha: .05));
      _text(canvas, v.toStringAsFixed(0), Offset(0, gy - 7), const TextStyle(color: AppColors.dim, fontSize: 10));
    }

    if (isRh) {
      final band = Rect.fromLTRB(plot.left, y(60), plot.right, y(40));
      canvas.drawRect(band, Paint()..color = AppColors.lime.withValues(alpha: .05));
      _text(canvas, 'ACCEPTABLE 40–60%', Offset(plot.left + 6, band.top + 4),
          TextStyle(color: AppColors.lime.withValues(alpha: .6), fontSize: 9, fontWeight: FontWeight.w700, letterSpacing: 1));
      _dashed(canvas, y(rhOn), plot, AppColors.orange);
      _dashed(canvas, y(rhOff), plot, AppColors.cyan);
      _text(canvas, 'ON', Offset(plot.right - 20, y(rhOn) - 14),
          const TextStyle(color: AppColors.orange, fontSize: 9, fontWeight: FontWeight.w800));
      _text(canvas, 'OFF', Offset(plot.right - 22, y(rhOff) + 2),
          const TextStyle(color: AppColors.cyan, fontSize: 9, fontWeight: FontWeight.w800));
    }

    // Relay-ON strip along the bottom
    final strip = Paint()..color = AppColors.lime.withValues(alpha: .9);
    for (var i = 0; i < n - 1; i++) {
      if (!data[i].relayOn) continue;
      if (x(i) > plot.left + plot.width * progress) break;
      canvas.drawRRect(
          RRect.fromRectAndRadius(Rect.fromLTRB(x(i), plot.bottom - 4, x(i + 1) + .5, plot.bottom), const Radius.circular(2)), strip);
    }

    // Line + area (revealed left-to-right)
    final pts = [for (var i = 0; i < n; i++) Offset(x(i), y(vals[i]))];
    final path = Path()..moveTo(pts[0].dx, pts[0].dy);
    for (var i = 1; i < n; i++) {
      final p0 = pts[i - 1], p1 = pts[i];
      final mx = (p0.dx + p1.dx) / 2;
      path.cubicTo(mx, p0.dy, mx, p1.dy, p1.dx, p1.dy);
    }
    final lineColors = isRh
        ? const [AppColors.orange, AppColors.lime, AppColors.lime, AppColors.cyan]
        : const [AppColors.rose, AppColors.orange, AppColors.amber];
    final main = isRh ? AppColors.lime : AppColors.orange;

    canvas.save();
    canvas.clipRect(Rect.fromLTRB(0, 0, plot.left + plot.width * progress + 2, size.height));
    final area = Path.from(path)
      ..lineTo(pts.last.dx, plot.bottom)
      ..lineTo(pts.first.dx, plot.bottom)
      ..close();
    canvas.drawPath(
        area,
        Paint()
          ..shader = ui.Gradient.linear(plot.topCenter, plot.bottomCenter,
              [main.withValues(alpha: .32), main.withValues(alpha: 0)]));
    final lineShader = LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: lineColors)
        .createShader(plot);
    canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 7
          ..shader = lineShader
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 7));
    canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.6
          ..strokeCap = StrokeCap.round
          ..shader = lineShader);
    canvas.restore();

    if (progress >= 1) {
      canvas.drawCircle(pts.last, 9, Paint()..color = main.withValues(alpha: .3));
      canvas.drawCircle(pts.last, 4.5, Paint()..color = Colors.white);
    }

    // Time labels
    final hours = data.last.time.difference(data.first.time).inHours;
    final multiDay = hours >= 20;
    String lab(DateTime t) =>
        hours >= 96 ? '${two(t.month)}/${two(t.day)}' : (multiDay ? '${two(t.month)}/${two(t.day)} ${hhmm(t)}' : hhmm(t));
    for (final i in [0, n ~/ 2, n - 1]) {
      final align = i == 0 ? 0.0 : (i == n - 1 ? 1.0 : .5);
      _text(canvas, lab(data[i].time), Offset(x(i), plot.bottom + 8),
          const TextStyle(color: AppColors.dim, fontSize: 10), anchor: align);
    }

    // Tooltip
    final ti = touch;
    if (ti != null && ti < n) {
      final p = pts[ti];
      canvas.drawLine(Offset(p.dx, plot.top), Offset(p.dx, plot.bottom), Paint()..color = Colors.white.withValues(alpha: .35));
      canvas.drawCircle(p, 7, Paint()..color = main.withValues(alpha: .4));
      canvas.drawCircle(p, 4, Paint()..color = Colors.white);
      final r = data[ti];
      final valueText = isRh ? '${r.rh.toStringAsFixed(1)} %RH' : '${r.temp.toStringAsFixed(1)} °C';
      final tp = TextPainter(
        text: TextSpan(children: [
          TextSpan(text: '$valueText\n', style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w800, fontSize: 13)),
          TextSpan(
              text: '${multiDay ? '${two(r.time.month)}/${two(r.time.day)} ' : ''}${hhmmss(r.time)} · relay ${r.relayOn ? 'ON' : 'OFF'}',
              style: const TextStyle(color: AppColors.dim, fontSize: 10)),
        ]),
        textDirection: TextDirection.ltr,
      )..layout();
      final w = tp.width + 20, h = tp.height + 14;
      final bx = (p.dx - w / 2).clamp(plot.left, plot.right - w);
      final by = (p.dy - h - 14).clamp(0.0, plot.bottom - h);
      final box = RRect.fromRectAndRadius(Rect.fromLTWH(bx, by, w, h), const Radius.circular(12));
      canvas.drawRRect(box, Paint()..color = const Color(0xF01C201E));
      canvas.drawRRect(box, Paint()..style = PaintingStyle.stroke..color = main.withValues(alpha: .6));
      tp.paint(canvas, Offset(bx + 10, by + 7));
    }
  }

  void _dashed(Canvas c, double y, Rect plot, Color col) {
    final p = Paint()
      ..color = col.withValues(alpha: .7)
      ..strokeWidth = 1.2;
    for (var x = plot.left; x < plot.right; x += 9) {
      c.drawLine(Offset(x, y), Offset(min(x + 5, plot.right), y), p);
    }
  }

  void _text(Canvas c, String s, Offset o, TextStyle st, {bool center = false, double anchor = 0}) {
    final tp = TextPainter(text: TextSpan(text: s, style: st), textDirection: TextDirection.ltr)..layout();
    final dx = center ? o.dx - tp.width / 2 : o.dx - tp.width * anchor;
    final dy = center ? o.dy - tp.height / 2 : o.dy;
    tp.paint(c, Offset(dx, dy));
  }

  @override
  bool shouldRepaint(covariant _ChartPainter o) => true;
}
