import 'package:flutter/material.dart';

abstract final class MotionTokens {
  static const press = Duration(milliseconds: 80);
  static const quick = Duration(milliseconds: 120);
  static const switchView = Duration(milliseconds: 120);
  static const dialog = Duration(milliseconds: 140);
  static const profile = Duration(milliseconds: 160);
  static const menu = AnimationStyle(
    duration: Duration(milliseconds: 120),
    reverseDuration: Duration(milliseconds: 90),
    curve: Curves.easeOutCubic,
  );
  static const curve = Curves.easeOutCubic;
  static Duration duration(BuildContext context, Duration value) =>
      MediaQuery.disableAnimationsOf(context) ? Duration.zero : value;
}

/// Used only for new events and changing panels, never for historical rows.
class MotionReveal extends StatelessWidget {
  final Widget child;
  final bool animate;
  const MotionReveal({super.key, required this.child, this.animate = true});
  @override
  Widget build(BuildContext context) {
    if (!animate || MediaQuery.disableAnimationsOf(context)) return child;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: MotionTokens.quick,
      curve: MotionTokens.curve,
      child: child,
      builder: (_, value, child) => Opacity(
        opacity: value,
        child: Transform.translate(
          offset: Offset(0, 5 * (1 - value)),
          child: child,
        ),
      ),
    );
  }
}

class MotionPress extends StatefulWidget {
  final Widget child;
  const MotionPress({super.key, required this.child});
  @override
  State<MotionPress> createState() => _MotionPressState();
}

class _MotionPressState extends State<MotionPress> {
  bool _pressed = false;
  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (_) => setState(() => _pressed = true),
    onPointerUp: (_) => setState(() => _pressed = false),
    onPointerCancel: (_) => setState(() => _pressed = false),
    child: AnimatedScale(
      scale: _pressed ? .96 : 1,
      duration: MotionTokens.duration(context, MotionTokens.press),
      curve: MotionTokens.curve,
      child: widget.child,
    ),
  );
}

class MotionPageTransitions extends PageTransitionsBuilder {
  const MotionPageTransitions();
  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (MediaQuery.disableAnimationsOf(context)) return child;
    final curved = animation.drive(CurveTween(curve: MotionTokens.curve));
    return FadeTransition(
      opacity: curved,
      child: SlideTransition(
        position: curved.drive(
          Tween(begin: const Offset(.012, 0), end: Offset.zero),
        ),
        child: child,
      ),
    );
  }
}
