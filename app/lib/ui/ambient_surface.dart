import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../core/color_effect.dart';

/// Solid workspace colors use the selected dark/light base so message text
/// stays readable. Profile/avatar colors continue using their exact RGB.
int workspaceThemeColor(int color, ColorEffect effect) {
  if (effect.mode != ColorMode.solid) return color;
  final base = effect.lightBase ? Colors.white : const Color(0xff080b10);
  return Color.lerp(base, Color(color), effect.intensity)!.toARGB32();
}

/// Animates only the painted background; messages and media do not rebuild.
class AmbientSurface extends StatefulWidget {
  final int color;
  final ColorEffect effect;
  final Widget child;
  const AmbientSurface({
    super.key,
    required this.color,
    required this.effect,
    required this.child,
  });
  @override
  State<AmbientSurface> createState() => _AmbientSurfaceState();
}

class _AmbientSurfaceState extends State<AmbientSurface>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final _motion = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 16),
  );

  bool _foreground = true;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _foreground =
        WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _sync();
  }

  void _sync() {
    final animate =
        widget.effect.mode == ColorMode.rainbow &&
        !MediaQuery.disableAnimationsOf(context) &&
        TickerMode.valuesOf(context).enabled &&
        _foreground;
    if (animate && !_motion.isAnimating) {
      _motion.repeat();
    } else if (!animate && _motion.isAnimating) {
      _motion.stop();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(AmbientSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: CustomPaint(
      painter: AmbientPainter(widget.color, widget.effect, _motion),
      child: widget.child,
    ),
  );
}

class AmbientPainter extends CustomPainter {
  final int color;
  final ColorEffect effect;
  final Animation<double> motion;
  AmbientPainter(this.color, this.effect, this.motion) : super(repaint: motion);

  List<Color> get colors {
    if (effect.mode == ColorMode.solid) return [Color(color), Color(color)];
    final base = effect.lightBase ? Colors.white : const Color(0xff080b10);
    final raw = effect.mode == ColorMode.rainbow
        ? List.generate(
            7,
            (i) => HSVColor.fromAHSV(
              1,
              (motion.value * 360 + i * 60) % 360,
              .85,
              1,
            ).toColor(),
          )
        : [
            Color(color),
            Color(effect.secondColor),
            ...effect.extraColors.map(Color.new),
          ];
    return raw.map((c) => Color.lerp(base, c, effect.intensity)!).toList();
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (effect.mode == ColorMode.solid) {
      canvas.drawRect(Offset.zero & size, Paint()..color = Color(color));
      return;
    }
    final angle = effect.angle * math.pi / 180;
    final direction = Alignment(math.cos(angle), math.sin(angle));
    final rect = Offset.zero & size;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: -direction,
          end: direction,
          colors: colors,
        ).createShader(rect),
    );
  }

  @override
  bool shouldRepaint(AmbientPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.effect != effect ||
      oldDelegate.motion != motion;
}
