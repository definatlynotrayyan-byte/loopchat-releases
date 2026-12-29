import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:video_player/video_player.dart';
import '../core/expressions.dart';

class InspectedExpression {
  final String mime;
  final ExpressionKind kind;
  final Uint8List? thumbnail;
  const InspectedExpression(this.mime, this.kind, this.thumbnail);
}

/// Decode only a bounded derivative, never a full library of animated frames.
Future<InspectedExpression> inspectExpression(
  Uint8List bytes,
  String filename,
  ExpressionKind requested, {
  File? source,
}) async {
  if (bytes.isEmpty || bytes.length > 8 * 1024 * 1024) {
    throw const FormatException('Choose media up to 8 MB.');
  }
  final extension = filename.split('.').last.toLowerCase();
  if (requested == ExpressionKind.clip || requested == ExpressionKind.sound) {
    final mime = const {
      'mp4': 'video/mp4',
      'webm': 'video/webm',
      'mp3': 'audio/mpeg',
      'm4a': 'audio/mp4',
      'ogg': 'audio/ogg',
      'wav': 'audio/wav',
    }[extension];
    if (source == null ||
        mime == null ||
        (requested == ExpressionKind.clip) != mime.startsWith('video/')) {
      throw const FormatException(
        'Choose MP4/WebM for clips or MP3/M4A/OGG/WAV for sounds.',
      );
    }
    final player = VideoPlayerController.file(source);
    try {
      await player.initialize().timeout(const Duration(seconds: 12));
      final value = player.value;
      if (value.duration <= Duration.zero ||
          value.duration > const Duration(seconds: 8)) {
        throw const FormatException('Import a clip of eight seconds or less.');
      }
      if (requested == ExpressionKind.clip &&
          (value.size.width < 1 ||
              value.size.height < 1 ||
              value.size.width * value.size.height > 1280 * 720)) {
        throw const FormatException('Choose a clip at 720p or lower.');
      }
    } finally {
      await player.dispose();
    }
    return InspectedExpression(mime, requested, null);
  }
  bool starts(List<int> header) =>
      bytes.length >= header.length &&
      List.generate(
        header.length,
        (i) => bytes[i] == header[i],
      ).every((v) => v);
  final detected = starts([137, 80, 78, 71, 13, 10, 26, 10])
      ? 'image/png'
      : starts([255, 216, 255])
      ? 'image/jpeg'
      : starts([71, 73, 70, 56, 55, 97]) || starts([71, 73, 70, 56, 57, 97])
      ? 'image/gif'
      : bytes.length >= 12 &&
            starts([82, 73, 70, 70]) &&
            bytes[8] == 87 &&
            bytes[9] == 69 &&
            bytes[10] == 66 &&
            bytes[11] == 80
      ? 'image/webp'
      : '';
  if (!{
    'image/png',
    'image/jpeg',
    'image/webp',
    'image/gif',
  }.contains(detected)) {
    throw const FormatException('Choose a PNG, JPEG, WebP or GIF image.');
  }
  if (requested == ExpressionKind.gif && detected != 'image/gif') {
    throw const FormatException('Choose a GIF image for My GIFs.');
  }
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  ui.Image? frame;
  try {
    buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final pixels = descriptor.width * descriptor.height;
    if (descriptor.width < 1 || descriptor.height < 1 || pixels > 16000000) {
      throw const FormatException('Image dimensions are too large.');
    }
    final scale = math.min(
      1.0,
      96 / math.max(descriptor.width, descriptor.height),
    );
    codec = await descriptor.instantiateCodec(
      targetWidth: math.max(1, (descriptor.width * scale).round()),
      targetHeight: math.max(1, (descriptor.height * scale).round()),
    );
    if (codec.frameCount > 240 || codec.frameCount * pixels > 64000000) {
      throw const FormatException(
        'Animation is too large to play smoothly. Choose a smaller GIF.',
      );
    }
    frame = (await codec.getNextFrame()).image;
    final png = await frame.toByteData(format: ui.ImageByteFormat.png);
    final thumbnail = png?.buffer.asUint8List();
    if (thumbnail == null || thumbnail.length > 64 * 1024) {
      throw const FormatException('Could not create a compact preview.');
    }
    return InspectedExpression(detected, requested, thumbnail);
  } finally {
    frame?.dispose();
    codec?.dispose();
    descriptor?.dispose();
    buffer?.dispose();
  }
}
