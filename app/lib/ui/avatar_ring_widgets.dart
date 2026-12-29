import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../core/avatar_ring.dart';
import '../core/profile.dart';

Path avatarPath(Size size, AvatarShape shape) {
  final p = Path();
  switch (shape) {
    case AvatarShape.circle:
      p.addOval(Offset.zero & size);
    case AvatarShape.square:
      p.addRect(Offset.zero & size);
    case AvatarShape.oval:
      p.addOval(
        Rect.fromLTWH(0, size.height * .12, size.width, size.height * .76),
      );
    case AvatarShape.pentagon:
      for (var i = 0; i < 5; i++) {
        final a = -math.pi / 2 + i * 2 * math.pi / 5;
        final x = size.width / 2 + math.cos(a) * size.width / 2;
        final y = size.height / 2 + math.sin(a) * size.height / 2;
        i == 0 ? p.moveTo(x, y) : p.lineTo(x, y);
      }
      p.close();
  }
  return p;
}

double outlineWidth(double size, RingStyle style) => style == RingStyle.classic
    ? (size * .027).clamp(1.8, 3.4)
    : (size * .075).clamp(3.2, 7.5);

/// Static vector decoration: no assets, video players or animation timers.
class AvatarRingFrame extends StatelessWidget {
  final AvatarRing ring;
  final AvatarShape shape;
  final double size;
  final Widget child;
  const AvatarRingFrame({
    super.key,
    required this.ring,
    required this.shape,
    required this.size,
    required this.child,
  });
  @override
  Widget build(BuildContext context) => SizedBox(
    width: size,
    height: size,
    child: CustomPaint(
      foregroundPainter: AvatarRingPainter(ring, shape),
      child: Padding(
        padding: EdgeInsets.all(outlineWidth(size, ring.style) + 1),
        child: child,
      ),
    ),
  );
}

class AvatarRingPainter extends CustomPainter {
  final AvatarRing ring;
  final AvatarShape shape;
  const AvatarRingPainter(this.ring, this.shape);
  @override
  void paint(Canvas canvas, Size size) {
    final w = outlineWidth(size.shortestSide, ring.style);
    final inset = w / 2 + 1;
    final inner = Size(size.width - inset * 2, size.height - inset * 2);
    final path = avatarPath(inner, shape).shift(Offset(inset, inset));
    final c = Color(ring.color);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = w
      ..color = c;
    final metallic = [
      RingStyle.metal,
      RingStyle.gold,
      RingStyle.roman,
      RingStyle.ironMan,
    ].contains(ring.style);
    if (metallic) {
      paint.shader = SweepGradient(
        colors: [
          Color.lerp(c, Colors.black, .6)!,
          c,
          Color.lerp(c, Colors.white, .8)!,
          c,
          Color.lerp(c, Colors.black, .6)!,
        ],
      ).createShader(Offset.zero & size);
    }
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.drawPath(path, paint);
    if (ring.style == RingStyle.classic) {
      canvas.restore();
      return;
    }
    final metric = path.computeMetrics().first;
    final count = switch (ring.style) {
      RingStyle.cloud => 18,
      RingStyle.football => 12,
      RingStyle.constellation => 16,
      _ => 24,
    };
    Offset point(double t) =>
        metric.getTangentForOffset((t % 1) * metric.length)!.position;
    for (var i = 0; i < count; i++) {
      final t = i / count;
      final tangent = metric.getTangentForOffset(t * metric.length)!;
      final p = tangent.position;
      final v = tangent.vector;
      final n = Offset(-v.dy, v.dx);
      final ink = Paint()
        ..strokeWidth = math.max(.7, w * .16)
        ..color = c;
      switch (ring.style) {
        case RingStyle.classic:
          break;
        case RingStyle.metal:
        case RingStyle.gold:
          ink.color = Colors.white.withValues(alpha: .55);
          canvas.drawLine(p - n * w * .28, p + n * w * .28, ink);
        case RingStyle.roman:
          ink.color = Color.lerp(c, Colors.white, .55)!;
          canvas.save();
          canvas.translate(p.dx, p.dy);
          canvas.rotate(math.atan2(v.dy, v.dx));
          canvas.drawOval(
            Rect.fromCenter(
              center: Offset.zero,
              width: w * 1.2,
              height: w * .45,
            ),
            ink,
          );
          canvas.restore();
        case RingStyle.cyber:
        case RingStyle.hacker:
          ink.color = Colors.black87;
          canvas.drawLine(p - n * w * .5, p + n * w * .5, ink);
          if (i.isEven) {
            ink.color = Color.lerp(c, Colors.white, .65)!;
            canvas.drawCircle(p, w * .19, ink);
            canvas.drawLine(p, p + v * w, ink);
          } else if (ring.style == RingStyle.hacker) {
            final text = TextPainter(
              text: TextSpan(
                text: i % 3 == 0 ? '0' : '1',
                style: TextStyle(
                  color: Colors.black,
                  fontSize: w * .8,
                  fontWeight: FontWeight.w900,
                ),
              ),
              textDirection: TextDirection.ltr,
            )..layout();
            text.paint(canvas, p - Offset(text.width / 2, text.height / 2));
          }
        case RingStyle.football:
          final patch = Path();
          for (var j = 0; j < 5; j++) {
            final a = j * math.pi * 2 / 5;
            final q = p + Offset(math.cos(a), math.sin(a)) * w * .45;
            j == 0 ? patch.moveTo(q.dx, q.dy) : patch.lineTo(q.dx, q.dy);
          }
          patch.close();
          ink.color = Colors.black;
          canvas.drawPath(patch, ink);
        case RingStyle.basketball:
          ink.color = Colors.black87;
          canvas.drawLine(p - n * w * .45, p + n * w * .45, ink);
          ink.color = Colors.white70;
          if (i.isEven) {
            canvas.drawLine(
              p + n * w * .15,
              point(t + 1 / count) + n * w * .4,
              ink,
            );
          }
        case RingStyle.cloud:
          ink.color = Color.lerp(c, Colors.white, i.isEven ? .6 : .25)!;
          canvas.drawCircle(p, w * (i.isEven ? .58 : .45), ink);
        case RingStyle.constellation:
          ink.color = Color.lerp(c, Colors.white, .6)!;
          canvas.drawLine(p, point(t + 1 / count), ink);
          canvas.drawLine(p - v * w * .35, p + v * w * .35, ink);
          canvas.drawLine(p - n * w * .35, p + n * w * .35, ink);
          canvas.drawCircle(p, w * .16, ink);
        case RingStyle.spiderMan:
          ink.color = const Color(0xff132e74);
          canvas.drawLine(p - n * w * .5, p + n * w * .5, ink);
          ink.style = PaintingStyle.stroke;
          canvas.drawArc(
            Rect.fromCircle(center: p, radius: w * .4),
            0,
            math.pi,
            false,
            ink,
          );
        case RingStyle.ironMan:
          ink.color = const Color(0xff8f1d23);
          canvas.drawLine(
            p - n * w * .48,
            p + n * w * .48,
            ink..strokeWidth = w * .35,
          );
          if (i == 6 || i == 18) {
            canvas.drawCircle(
              p,
              w * .35,
              Paint()..color = const Color(0xffbafcff),
            );
          }
        case RingStyle.hulk:
          ink.color = i % 4 == 0
              ? const Color(0xff64287a)
              : const Color(0xff163d18);
          final crack = Path()
            ..moveTo((p - n * w * .48).dx, (p - n * w * .48).dy)
            ..lineTo((p + v * w * .2).dx, (p + v * w * .2).dy)
            ..lineTo((p + n * w * .48).dx, (p + n * w * .48).dy);
          ink.style = PaintingStyle.stroke;
          canvas.drawPath(crack, ink);
        case RingStyle.ocean:
          ink.color = Colors.white.withValues(alpha: .8);
          ink.style = PaintingStyle.stroke;
          canvas.drawArc(
            Rect.fromCircle(center: p, radius: w * .3),
            .3,
            math.pi,
            false,
            ink,
          );
      }
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(AvatarRingPainter old) =>
      old.shape != shape ||
      old.ring.style != ring.style ||
      old.ring.color != ring.color;
}

class OutlineChoices extends StatelessWidget {
  final AvatarRing ring;
  final AvatarShape shape;
  final ValueChanged<AvatarRing> onChanged;
  const OutlineChoices({
    super.key,
    required this.ring,
    required this.shape,
    required this.onChanged,
  });
  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 8,
    runSpacing: 8,
    children: [
      for (final style in RingStyle.values)
        Semantics(
          selected: ring.style == style,
          button: true,
          label: '${style.label} avatar outline',
          child: OutlinedButton(
            key: ValueKey('outline-${style.name}'),
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.all(8),
              side: BorderSide(
                color: ring.style == style
                    ? Theme.of(context).colorScheme.primary
                    : Theme.of(context).colorScheme.outline,
              ),
            ),
            onPressed: () =>
                onChanged(AvatarRing(style: style, color: style.defaultColor)),
            child: SizedBox(
              width: 90,
              child: Column(
                children: [
                  AvatarRingFrame(
                    ring: AvatarRing(
                      style: style,
                      color: ring.style == style
                          ? ring.color
                          : style.defaultColor,
                    ),
                    shape: shape,
                    size: 42,
                    child: const Icon(Icons.person_outline, size: 24),
                  ),
                  const SizedBox(height: 5),
                  Text(
                    style.label,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 11),
                  ),
                ],
              ),
            ),
          ),
        ),
    ],
  );
}
