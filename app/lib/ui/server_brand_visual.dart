import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import '../core/server_branding.dart';

/// Sidebars stay still until hovered/selected. Only four live small decoders
/// may be claimed, and offscreen list children release their slot on disposal.
class ServerBrandVisual extends StatefulWidget {
  final ServerBrandImage poster;
  final ServerBrandAnimation? animation;
  final bool active, lowPower;
  final double? width, height;
  const ServerBrandVisual({
    super.key,
    required this.poster,
    this.animation,
    this.active = false,
    this.lowPower = false,
    this.width,
    this.height,
  });
  @override
  State<ServerBrandVisual> createState() => _BrandVisualState();
}

class _BrandVisualState extends State<ServerBrandVisual> {
  static int decoders = 0;
  bool hover = false, slot = false, visible = false, checking = false;
  ScrollPosition? position;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = Scrollable.maybeOf(context)?.position;
    if (next != position) {
      position?.removeListener(_checkAfterLayout);
      position = next;
      position?.addListener(_checkAfterLayout);
    }
    _checkAfterLayout();
  }

  void _checkAfterLayout() {
    if (checking) return;
    checking = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      checking = false;
      if (!mounted) return;
      final box = context.findRenderObject();
      final viewport = context.findAncestorRenderObjectOfType<RenderViewport>();
      if (box is! RenderBox || !box.hasSize) return;
      final bounds = box.localToGlobal(Offset.zero) & box.size;
      final screen = Offset.zero & MediaQuery.sizeOf(context);
      final clip = viewport == null || !viewport.hasSize
          ? screen
          : (viewport.localToGlobal(Offset.zero) & viewport.size).intersect(
              screen,
            );
      final next = bounds.overlaps(clip);
      if (next != visible) setState(() => visible = next);
    });
  }

  @override
  void dispose() {
    position?.removeListener(_checkAfterLayout);
    if (slot) decoders--;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final enabled =
        widget.animation != null &&
        visible &&
        (hover || widget.active) &&
        !widget.lowPower &&
        !MediaQuery.disableAnimationsOf(context) &&
        TickerMode.valuesOf(context).enabled;
    if (slot && !enabled) {
      slot = false;
      decoders--;
    }
    if (enabled && !slot && decoders < 4) {
      slot = true;
      decoders++;
    }
    _checkAfterLayout();
    return MouseRegion(
      onEnter: (_) => setState(() => hover = true),
      onExit: (_) => setState(() => hover = false),
      child: Image.memory(
        slot ? widget.animation!.bytes : widget.poster.bytes,
        width: widget.width,
        height: widget.height,
        fit: BoxFit.cover,
        cacheWidth: slot
            ? 64
            : widget.width == null
            ? 512
            : (widget.width! * 2).round(),
        errorBuilder: (_, _, _) => Image.memory(
          widget.poster.bytes,
          width: widget.width,
          height: widget.height,
          fit: BoxFit.cover,
        ),
      ),
    );
  }
}
