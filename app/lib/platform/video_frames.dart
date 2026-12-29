import 'dart:async';
import 'dart:io';
import 'package:flutter/services.dart';

/// Bounded, local conversion. ffmpeg is already the Linux voice recorder's
/// system dependency; no video or account data is uploaded to a converter.
Future<List<Uint8List>> extractVideoFrames({
  required String path,
  required int startMs,
  required int endMs,
  required int count,
  int size = 256,
}) async {
  if (!File(path).isAbsolute ||
      path.length > 32767 ||
      startMs < 0 ||
      endMs <= startMs ||
      endMs - startMs > 8000 ||
      count < 1 ||
      count > 48 ||
      size < 32 ||
      size > 256) {
    throw const FormatException('Choose a clip of up to eight seconds.');
  }
  if (!Platform.isLinux) {
    final value = await const MethodChannel('dev.loopchat/sharing')
        .invokeMapMethod<String, dynamic>('videoFrames', {
          'path': path,
          'startMs': startMs,
          'endMs': endMs,
          'count': count,
          'size': size,
        });
    final frames = value?['frames'];
    if (frames is! List ||
        frames.isEmpty ||
        frames.length > count ||
        frames.any((v) => v is! Uint8List || v.length > 1024 * 1024)) {
      throw const FormatException('This clip could not be converted.');
    }
    return frames.cast<Uint8List>();
  }
  final temporary = await Directory.systemTemp.createTemp('loopchat-frames-');
  Process? process;
  try {
    final fps = count * 1000 / (endMs - startMs);
    process = await Process.start('ffmpeg', [
      '-nostdin',
      '-hide_banner',
      '-loglevel',
      'error',
      '-threads',
      '1',
      '-ss',
      (startMs / 1000).toStringAsFixed(3),
      '-i',
      path,
      '-t',
      ((endMs - startMs) / 1000).toStringAsFixed(3),
      '-an',
      '-vf',
      'fps=$fps,scale=$size:$size:force_original_aspect_ratio=decrease',
      '-frames:v',
      '$count',
      '-threads',
      '1',
      '${temporary.path}/frame-%03d.png',
    ], runInShell: false);
    // Drain diagnostics without keeping file names or attacker-sized logs.
    final drained = Future.wait([
      process.stdout.drain<void>(),
      process.stderr.drain<void>(),
    ]);
    final exit = await process.exitCode.timeout(const Duration(seconds: 20));
    await drained;
    if (exit != 0) throw StateError('This clip could not be converted.');
    final output = <Uint8List>[];
    for (var i = 1; i <= count; i++) {
      final frame = File(
        '${temporary.path}/frame-${i.toString().padLeft(3, '0')}.png',
      );
      if (!await frame.exists()) break;
      if (await frame.length() > 1024 * 1024) {
        throw const FormatException('This clip exceeds the preview budget.');
      }
      output.add(await frame.readAsBytes());
    }
    if (output.isEmpty) throw StateError('No frames were found in this clip.');
    return output;
  } on ProcessException {
    throw StateError(
      'Install ffmpeg to create video stickers on Linux. You can still use images and GIFs.',
    );
  } finally {
    if (process != null) {
      process.kill(ProcessSignal.sigkill);
      await process.exitCode;
    }
    await temporary.delete(recursive: true);
  }
}
