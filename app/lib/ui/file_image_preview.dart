import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import '../core/file_attachment.dart';

typedef ImagePreviewLoader =
    Future<Uint8List> Function(FileAttachment, bool Function());

/// Only the downsampled frame survives decoding. No plaintext file or global
/// encoded-image cache; scrolling the message away releases its frame.
class FileImagePreview extends StatefulWidget {
  final FileAttachment file;
  final ImagePreviewLoader load;
  final bool animate;
  const FileImagePreview({
    super.key,
    required this.file,
    required this.load,
    this.animate = false,
  });
  @override
  State<FileImagePreview> createState() => _FileImagePreviewState();
}

class _FileImagePreviewState extends State<FileImagePreview> {
  static Future<void> _decodeTail = Future.value();
  static int _animated = 0;
  ui.Image? _image;
  ui.Codec? _animation;
  Timer? _frameTimer;
  int _frameEpoch = 0;
  bool _motionAllowed = true;
  String? _error;
  int _generation = 0;
  bool _loading = false;
  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _motionAllowed =
        !MediaQuery.disableAnimationsOf(context) &&
        TickerMode.valuesOf(context).enabled;
    if (!_motionAllowed) _stopAnimation();
  }

  void _stopAnimation() {
    _frameEpoch++;
    _frameTimer?.cancel();
    _frameTimer = null;
    if (_animation != null) {
      _animated--;
      _animation!.dispose();
      _animation = null;
    }
  }

  void _schedule(Duration duration) {
    final epoch = _frameEpoch;
    _frameTimer = Timer(
      Duration(milliseconds: duration.inMilliseconds.clamp(50, 10000)),
      () async {
        final codec = _animation;
        if (!mounted ||
            !_motionAllowed ||
            codec == null ||
            epoch != _frameEpoch) {
          return;
        }
        try {
          final frame = await codec.getNextFrame();
          if (!mounted || codec != _animation || epoch != _frameEpoch) {
            frame.image.dispose();
            return;
          }
          setState(() {
            _image?.dispose();
            _image = frame.image;
          });
          _schedule(frame.duration);
        } catch (_) {
          _stopAnimation();
        }
      },
    );
  }

  @override
  void didUpdateWidget(covariant FileImagePreview old) {
    super.didUpdateWidget(old);
    if (old.file.id != widget.file.id ||
        old.file.sha256 != widget.file.sha256) {
      _image?.dispose();
      _image = null;
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    _stopAnimation();
    final generation = ++_generation;
    final previous = _decodeTail;
    final finished = Completer<void>();
    _decodeTail = finished.future;
    bool active() => mounted && generation == _generation;
    _loading = true;
    _error = null;
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    ui.Image? decoded;
    try {
      // Bound concurrent encoded originals instead of decoding an entire
      // screenful of 20 MiB photos at once on a budget tablet.
      await previous;
      if (!active()) return;
      final bytes = await widget.load(widget.file, active);
      if (!active()) return;
      if (bytes.length > 20 * 1024 * 1024) {
        throw StateError('Image exceeds preview limit');
      }
      buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      if (descriptor.width < 1 ||
          descriptor.height < 1 ||
          descriptor.width * descriptor.height > 16000000) {
        throw StateError('Image dimensions exceed preview limit');
      }
      final ratio = math.min(
        1.0,
        1280 / math.max(descriptor.width, descriptor.height),
      );
      codec = await descriptor.instantiateCodec(
        targetWidth: math.max(1, (descriptor.width * ratio).round()),
        targetHeight: math.max(1, (descriptor.height * ratio).round()),
      );
      if (codec.frameCount > 240 ||
          codec.frameCount > 1 &&
              codec.frameCount * descriptor.width * descriptor.height >
                  64000000) {
        throw StateError('Animation exceeds preview budget');
      }
      final frame = await codec.getNextFrame();
      decoded = frame.image;
      if (!active()) return;
      setState(() {
        _image?.dispose();
        _image = decoded;
        decoded = null;
      });
      if (widget.animate &&
          _motionAllowed &&
          codec.frameCount > 1 &&
          _animated < 2) {
        _animation = codec;
        codec = null;
        _animated++;
        _schedule(frame.duration);
      }
    } catch (_) {
      if (active()) {
        setState(() => _error = 'Couldn’t load photo. Tap to retry.');
      }
    } finally {
      decoded?.dispose();
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
      if (active()) setState(() => _loading = false);
      finished.complete();
    }
  }

  @override
  void dispose() {
    _generation++;
    _stopAnimation();
    _image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final image = _image;
    return Semantics(
      label: 'Photo ${widget.file.name}',
      image: true,
      child: image == null
          ? SizedBox(
              height: 160,
              child: Center(
                child: _loading
                    ? const SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : TextButton.icon(
                        onPressed: _load,
                        icon: const Icon(Icons.refresh),
                        label: Text(_error ?? 'Load photo'),
                      ),
              ),
            )
          : ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: widget.file.name.startsWith('loop-emoji.')
                      ? 64
                      : widget.file.name.startsWith('loop-sticker.')
                      ? 240
                      : 480,
                  maxHeight: widget.file.name.startsWith('loop-emoji.')
                      ? 64
                      : widget.file.name.startsWith('loop-sticker.')
                      ? 240
                      : 480,
                ),
                child: AspectRatio(
                  aspectRatio: image.width / image.height,
                  child: RawImage(
                    image: image,
                    fit: BoxFit.contain,
                    alignment: Alignment.topLeft,
                  ),
                ),
              ),
            ),
    );
  }
}
