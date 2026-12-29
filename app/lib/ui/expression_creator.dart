import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as image;
import '../platform/video_frames.dart';

/// Native decoding is deliberately bounded before any encoder receives pixels.
/// Only the small RGBA derivative crosses into the encoder isolate.
Future<Uint8List> createExpression(
  List<Uint8List> sources, {
  int size = 128,
  double aspectRatio = 1,
  double x = .5,
  double y = .5,
  bool crop = true,
  double start = 0,
  double end = 8,
  int fps = 6,
  int? sourceFrameMs,
  bool reverse = false,
  bool loop = true,
  int maxBytes = 8 * 1024 * 1024,
  int maxSourceBytes = 8 * 1024 * 1024,
}) async {
  if (sources.isEmpty ||
      sources.length > 48 ||
      maxSourceBytes < 1 ||
      maxSourceBytes > 20 * 1024 * 1024 ||
      sources.any((b) => b.isEmpty || b.length > maxSourceBytes) ||
      ![48, 64, 128, 256].contains(size) ||
      ![1.0, 4.0].contains(aspectRatio) ||
      ![3, 6, 12].contains(fps) ||
      !x.isFinite ||
      !y.isFinite ||
      x < 0 ||
      x > 1 ||
      y < 0 ||
      y > 1 ||
      !start.isFinite ||
      !end.isFinite ||
      start < 0 ||
      end <= start ||
      end - start > 8 ||
      maxBytes < 1 ||
      maxBytes > 8 * 1024 * 1024) {
    throw const FormatException('Invalid expression work budget');
  }
  final height = (size / aspectRatio).round();
  final outputMs = math.max(
    (1000 / fps).round(),
    ((end - start) * 1000 / 48).ceil(),
  );
  if (sourceFrameMs != null && (sourceFrameMs < 20 || sourceFrameMs > 8000)) {
    throw const FormatException("Invalid source duration");
  }
  final frames = <Uint8List>[];
  final durations = <int>[];
  var elapsed = 0;
  var decoded = 0;
  for (final source in sources) {
    final buffer = await ui.ImmutableBuffer.fromUint8List(source);
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    try {
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      final pixels = descriptor.width * descriptor.height;
      if (pixels > 16000000 || pixels < 1) {
        throw const FormatException('Image dimensions are too large');
      }
      final scale = math.min(
        1.0,
        512 / math.max(descriptor.width, descriptor.height),
      );
      codec = await descriptor.instantiateCodec(
        targetWidth: math.max(1, (descriptor.width * scale).round()),
        targetHeight: math.max(1, (descriptor.height * scale).round()),
      );
      if (codec.frameCount > 240 || codec.frameCount * pixels > 64000000) {
        throw const FormatException('Choose a smaller source animation');
      }
      for (var i = 0; i < codec.frameCount; i++) {
        if (++decoded > 240) {
          throw const FormatException('Too many source frames');
        }
        final frame = await codec.getNextFrame();
        final duration = sources.length > 1
            ? (sourceFrameMs ?? outputMs)
            : math.max(20, frame.duration.inMilliseconds);
        try {
          final single = codec.frameCount == 1 && sources.length == 1;
          if (!single && elapsed >= end * 1000) break;
          final overlap = math
              .max(
                0,
                math.min(elapsed + duration, (end * 1000).round()) -
                    math.max(elapsed, (start * 1000).round()),
              )
              .toInt();
          if (single ||
              elapsed + duration > start * 1000 &&
                  (frames.isEmpty ||
                      frames.length < 48 &&
                          elapsed >= start * 1000 + frames.length * outputMs)) {
            final recorder = ui.PictureRecorder();
            final canvas = Canvas(recorder);
            final w = frame.image.width.toDouble(),
                h = frame.image.height.toDouble();
            final cropWidth = math.min(w, h * aspectRatio),
                cropHeight = math.min(h, w / aspectRatio);
            final src = crop
                ? Rect.fromLTWH(
                    (w - cropWidth) * x,
                    (h - cropHeight) * y,
                    cropWidth,
                    cropHeight,
                  )
                : Rect.fromLTWH(0, 0, w, h);
            final fit = crop
                ? Size(size.toDouble(), height.toDouble())
                : Size(w, h) * (size / math.max(w, h));
            canvas.drawImageRect(
              frame.image,
              src,
              Rect.fromLTWH(
                (size - fit.width) / 2,
                (height - fit.height) / 2,
                fit.width,
                fit.height,
              ),
              Paint()..filterQuality = FilterQuality.medium,
            );
            final picture = recorder.endRecording();
            final output = await picture.toImage(size, height);
            picture.dispose();
            try {
              final data = await output.toByteData(
                format: ui.ImageByteFormat.rawRgba,
              );
              if (data == null) {
                throw const FormatException('Could not read expression pixels');
              }
              frames.add(
                data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
              );
              durations.add(single ? 100 : overlap);
            } finally {
              output.dispose();
            }
          } else if (overlap > 0 && durations.isNotEmpty) {
            durations[durations.length - 1] += overlap;
          }
          elapsed += duration;
        } finally {
          frame.image.dispose();
        }
      }
    } finally {
      codec?.dispose();
      descriptor?.dispose();
      buffer.dispose();
    }
  }
  if (frames.isEmpty) {
    throw const FormatException('No frames in the selected segment');
  }
  return compute(_encode, (
    frames,
    durations,
    size,
    height,
    reverse,
    loop,
    maxBytes,
  ));
}

Uint8List _encode((List<Uint8List>, List<int>, int, int, bool, bool, int) job) {
  final (raw, times, size, height, reverse, loop, budget) = job;
  image.Image frame(int index) => image.Image.fromBytes(
    width: size,
    height: height,
    bytes: raw[index].buffer,
    bytesOffset: raw[index].offsetInBytes,
    numChannels: 4,
  );
  if (raw.length == 1) {
    final png = image.encodePng(frame(0));
    if (png.length > budget) {
      throw const FormatException('Expression exceeds the byte budget');
    }
    return png;
  }
  final encoder = image.GifEncoder(repeat: loop ? 0 : 1, samplingFactor: 10);
  for (var i = 0; i < raw.length; i++) {
    final n = reverse ? raw.length - i - 1 : i;
    encoder.addFrame(frame(n), duration: math.max(2, times[n] ~/ 10));
  }
  final result = encoder.finish()!;
  if (result.length > budget) {
    throw const FormatException('Use a smaller size or shorter segment');
  }
  return result;
}

Future<Uint8List?> showExpressionCreator(
  BuildContext context,
  Uint8List bytes, {
  String? videoPath,
  double duration = 8,
}) => showDialog<Uint8List>(
  context: context,
  barrierDismissible: false,
  builder: (_) =>
      _Creator(bytes: bytes, videoPath: videoPath, duration: duration),
);

class _Creator extends StatefulWidget {
  final Uint8List bytes;
  final String? videoPath;
  final double duration;
  const _Creator({required this.bytes, this.videoPath, required this.duration});
  @override
  State<_Creator> createState() => _CreatorState();
}

class _CreatorState extends State<_Creator> {
  int _size = 128, _fps = 6;
  double _x = .5, _y = .5;
  bool _crop = true, _reverse = false, _loop = true, _busy = false;
  late RangeValues _range = RangeValues(0, math.min(8, widget.duration));
  Uint8List? _preview;
  String? _error;
  Future<void> _render() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      var sources = [widget.bytes];
      if (widget.videoPath != null) {
        final frames = await extractVideoFrames(
          path: widget.videoPath!,
          startMs: (_range.start * 1000).round(),
          endMs: (_range.end * 1000).round(),
          count: math.min(48, ((_range.end - _range.start) * _fps).ceil()),
        );
        sources = frames;
      }
      final result = await createExpression(
        sources,
        size: _size,
        x: _x,
        y: _y,
        crop: _crop,
        start: widget.videoPath == null ? _range.start : 0,
        end: widget.videoPath == null ? _range.end : _range.end - _range.start,
        sourceFrameMs: widget.videoPath == null
            ? null
            : ((_range.end - _range.start) * 1000 / sources.length).round(),
        fps: _fps,
        reverse: _reverse,
        loop: _loop,
      );
      if (mounted) setState(() => _preview = result);
    } catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _change(VoidCallback update) => setState(() {
    update();
    _preview = null;
  });
  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Create expression'),
    content: SizedBox(
      width: 430,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_preview != null || widget.videoPath == null)
              SizedBox(
                height: 160,
                child: Image.memory(
                  _preview ?? widget.bytes,
                  cacheWidth: 256,
                  fit: _crop ? BoxFit.cover : BoxFit.contain,
                  alignment: Alignment(_x * 2 - 1, _y * 2 - 1),
                  errorBuilder: (_, _, _) =>
                      const Icon(Icons.broken_image_outlined),
                ),
              ),
            Wrap(
              spacing: 8,
              children: [
                for (final size in [64, 128, 256])
                  ChoiceChip(
                    label: Text('$size px'),
                    selected: _size == size,
                    onSelected: _busy
                        ? null
                        : (_) => _change(() => _size = size),
                  ),
              ],
            ),
            SwitchListTile(
              title: const Text('Square crop'),
              value: _crop,
              onChanged: _busy ? null : (v) => _change(() => _crop = v),
            ),
            if (_crop) ...[
              const Text('Horizontal framing'),
              Slider(
                value: _x,
                onChanged: _busy ? null : (v) => _change(() => _x = v),
              ),
              const Text('Vertical framing'),
              Slider(
                value: _y,
                onChanged: _busy ? null : (v) => _change(() => _y = v),
              ),
            ],
            Text(
              'Segment ${_range.start.toStringAsFixed(1)}–${_range.end.toStringAsFixed(1)} s · maximum 8 s',
            ),
            RangeSlider(
              values: _range,
              min: 0,
              max: math.max(.1, widget.duration),
              onChanged: _busy
                  ? null
                  : (v) {
                      if (v.end - v.start >= .1 && v.end - v.start <= 8) {
                        _change(() => _range = v);
                      }
                    },
            ),
            Wrap(
              spacing: 8,
              children: [
                for (final fps in [3, 6, 12])
                  ChoiceChip(
                    label: Text('$fps fps'),
                    selected: _fps == fps,
                    onSelected: _busy ? null : (_) => _change(() => _fps = fps),
                  ),
              ],
            ),
            CheckboxListTile(
              title: const Text('Reverse'),
              value: _reverse,
              onChanged: _busy ? null : (v) => _change(() => _reverse = v!),
            ),
            CheckboxListTile(
              title: const Text('Loop'),
              value: _loop,
              onChanged: _busy ? null : (v) => _change(() => _loop = v!),
            ),
            if (_busy) const LinearProgressIndicator(),
            if (_preview != null)
              Text('${(_preview!.length / 1024).toStringAsFixed(0)} KB'),
            if (_error != null)
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: _busy ? null : () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      OutlinedButton(
        onPressed: _busy ? null : _render,
        child: const Text('Preview'),
      ),
      FilledButton(
        onPressed: _busy || _preview == null
            ? null
            : () => Navigator.pop(context, _preview),
        child: const Text('Use expression'),
      ),
    ],
  );
}
