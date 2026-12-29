import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import '../core/profile.dart';

/// Reduced motion retains one bounded native frame, without a looping codec.
class StillGif extends StatefulWidget {
  final MediaAsset asset;
  final BoxFit fit;
  final Alignment alignment;
  const StillGif({
    super.key,
    required this.asset,
    required this.fit,
    required this.alignment,
  });
  @override
  State<StillGif> createState() => _StillGifState();
}

class _StillGifState extends State<StillGif> {
  ui.Image? _frame;
  int _generation = 0;
  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(StillGif oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.asset.id != widget.asset.id) _load();
  }

  Future<void> _load() async {
    final generation = ++_generation;
    ui.Codec? codec;
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    try {
      buffer = await ui.ImmutableBuffer.fromUint8List(widget.asset.bytes);
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      final longest = descriptor.width > descriptor.height
          ? descriptor.width
          : descriptor.height;
      final ratio = longest > 256 ? 256 / longest : 1.0;
      codec = await descriptor.instantiateCodec(
        targetWidth: (descriptor.width * ratio).round().clamp(1, 256),
        targetHeight: (descriptor.height * ratio).round().clamp(1, 256),
      );
      final frame = await codec.getNextFrame();
      if (!mounted || generation != _generation) {
        frame.image.dispose();
        return;
      }
      setState(() {
        _frame?.dispose();
        _frame = frame.image;
      });
    } catch (_) {
      /* InlineMedia validates the image before displaying it. */
    } finally {
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
    }
  }

  @override
  void dispose() {
    _generation++;
    _frame?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      RawImage(image: _frame, fit: widget.fit, alignment: widget.alignment);
}
