import 'expression_creator.dart';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'dart:typed_data';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import '../core/server_branding.dart';

Future<({ServerBrandImage still, ServerBrandAnimation? animation})?>
pickServerBrand(BuildContext context, String kind) async {
  final selected = await openFile(
    acceptedTypeGroups: const [
      XTypeGroup(
        label: 'Server image',
        extensions: ['png', 'jpg', 'jpeg', 'webp', 'gif'],
        mimeTypes: ['image/*'],
        uniformTypeIdentifiers: [
          'public.jpeg',
          'public.png',
          'org.webmproject.webp',
          'com.compuserve.gif',
        ],
      ),
    ],
  );
  if (selected == null || !context.mounted) return null;
  if (await selected.length() > 20 * 1024 * 1024) {
    throw const FormatException('Choose an image up to 20 MB.');
  }
  final bytes = await selected.readAsBytes();
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  ui.Image? source;
  ServerBrandImage? result;
  Uint8List? originalPreview;
  var animated = false;
  try {
    buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    if (descriptor.width < 1 ||
        descriptor.height < 1 ||
        descriptor.width * descriptor.height > 16000000) {
      throw const FormatException('Choose an image up to 16 megapixels.');
    }
    final scale = math.min(
      1.0,
      1024 / math.max(descriptor.width, descriptor.height),
    );
    codec = await descriptor.instantiateCodec(
      targetWidth: math.max(1, (descriptor.width * scale).round()),
      targetHeight: math.max(1, (descriptor.height * scale).round()),
    );
    animated = codec.frameCount > 1;
    source = (await codec.getNextFrame()).image;
    final preview = await source.toByteData(format: ui.ImageByteFormat.png);
    originalPreview = preview?.buffer.asUint8List(
      preview.offsetInBytes,
      preview.lengthInBytes,
    );
    final ratio = kind == 'icon' ? 1.0 : 4.0;
    final cropWidth = math.min(source.width.toDouble(), source.height * ratio),
        cropHeight = math.min(source.height.toDouble(), source.width / ratio);
    for (var width = kind == 'icon' ? 128 : 512; width >= 16; width ~/= 2) {
      final height = (width / ratio).round();
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawImageRect(
        source,
        Rect.fromLTWH(
          (source.width - cropWidth) / 2,
          (source.height - cropHeight) / 2,
          cropWidth,
          cropHeight,
        ),
        Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
        Paint()..filterQuality = FilterQuality.high,
      );
      final picture = recorder.endRecording();
      final image = await picture.toImage(width, height);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      picture.dispose();
      if (data != null &&
          data.lengthInBytes <= (kind == 'icon' ? 16384 : 32768)) {
        result = ServerBrandImage(data.buffer.asUint8List(), kind);
        break;
      }
    }
  } finally {
    source?.dispose();
    codec?.dispose();
    descriptor?.dispose();
    buffer?.dispose();
  }
  if (result == null) {
    throw const FormatException('Could not create a compact server image.');
  }
  if (!context.mounted) return null;
  final ready = result;
  var x = .5, y = .5;
  final okay = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, update) => AlertDialog(
        title: Text('Use this server $kind?'),
        content: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AspectRatio(
                aspectRatio: kind == 'icon' ? 1 : 4,
                child: Image.memory(
                  originalPreview ?? ready.bytes,
                  fit: BoxFit.cover,
                  alignment: FractionalOffset(x, y),
                  cacheWidth: 512,
                ),
              ),
              Slider(
                value: x,
                onChanged: (v) => update(() => x = v),
                label: 'Horizontal crop',
              ),
              Slider(
                value: y,
                onChanged: (v) => update(() => y = v),
                label: 'Vertical crop',
              ),
              const SizedBox(height: 12),
              const Text(
                'A compact copy and a still fallback are stored on LoopChat’s backend. Animations pause in low-power and reduced-motion modes.',
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Use image'),
          ),
        ],
      ),
    ),
  );
  if (okay != true) return null;
  var still = ready;
  if (x != .5 || y != .5) {
    for (final size in kind == 'icon' ? [128, 64] : [256, 128, 64]) {
      try {
        final data = await createExpression(
          [bytes],
          size: size,
          aspectRatio: kind == 'icon' ? 1 : 4,
          x: x,
          y: y,
          end: .05,
          fps: 3,
          maxBytes: kind == 'icon' ? 16384 : 32768,
          maxSourceBytes: 20 * 1024 * 1024,
        );
        still = ServerBrandImage(data, kind);
        break;
      } on FormatException {
        if (size == 64) rethrow;
      }
    }
  }
  ServerBrandAnimation? animation;
  if (animated) {
    for (final size in [64, 48]) {
      try {
        final data = await createExpression(
          [bytes],
          size: size,
          aspectRatio: kind == 'icon' ? 1 : 4,
          x: x,
          y: y,
          end: 3,
          fps: 6,
          maxBytes: 16384,
          maxSourceBytes: 20 * 1024 * 1024,
        );
        animation = ServerBrandAnimation(data, kind);
        break;
      } on FormatException {
        // A difficult source still has a valid, bounded poster. Never discard
        // that poster just because its motion cannot fit the animation budget.
      }
    }
    if (animation == null && context.mounted) {
      final useStill = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Use a still image?'),
          content: const Text(
            'This animation is too complex to play safely in the sidebar. Your cropped still image is ready.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Use still image'),
            ),
          ],
        ),
      );
      if (useStill != true) return null;
    }
  }
  return (still: still, animation: animation);
}
