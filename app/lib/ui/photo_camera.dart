import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:path_provider/path_provider.dart';
import '../core/identity.dart';
import '../core/profile.dart';

abstract interface class PhotoCameraSession {
  Future<void> start();
  Widget preview();
  Future<MediaAsset> capture();
  Future<void> close();
}

/// Reuses the already installed WebRTC camera components. No microphone or
/// network stream is requested. Capture's temporary PNG is removed immediately.
class WebRtcPhotoCamera implements PhotoCameraSession {
  final _renderer = RTCVideoRenderer();
  MediaStream? _stream;
  bool _closed = false, _initialized = false;
  Future<void>? _starting, _closing;
  @override
  Future<void> start() => _starting ??= _start();
  Future<void> _start() async {
    await _renderer.initialize();
    _initialized = true;
    if (_closed) return;
    _stream = await navigator.mediaDevices.getUserMedia({
      'audio': false,
      'video': {
        'facingMode': 'environment',
        'width': {'ideal': 1280, 'max': 1280},
        'height': {'ideal': 720, 'max': 720},
        'frameRate': {'ideal': 15, 'max': 15},
      },
    });
    if (!_closed) _renderer.srcObject = _stream;
  }

  @override
  Widget preview() => RTCVideoView(
    _renderer,
    objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitContain,
  );
  @override
  Future<MediaAsset> capture() async {
    final track = _stream?.getVideoTracks().firstOrNull;
    if (_closed || track == null) throw StateError('Camera is not ready');
    final directory = await getTemporaryDirectory();
    final file = File(
      '${directory.path}${Platform.pathSeparator}loopchat-camera-${randomId()}.png',
    );
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    ui.Image? image;
    try {
      // Public plugin entry point, with an app-owned unique path rather than
      // captureFrame()'s shared, persistent captureFrame.png cache file.
      final capture = WebRTC.invokeMethod('captureFrame', {
        'trackId': track.id,
        'peerConnectionId': 'local',
        'path': file.path,
      });
      try {
        await capture.timeout(const Duration(seconds: 10));
      } on TimeoutException {
        // Some native drivers finish after timeout. Remove that late result as
        // well, rather than leaving a plaintext photo in the app's temp folder.
        unawaited(
          capture
              .then((_) async {
                if (await file.exists()) await file.delete();
              }, onError: (Object _) {})
              .catchError((Object _) {}),
        );
        rethrow;
      }
      if (_closed || await file.length() > 20 * 1024 * 1024) {
        throw StateError('Camera capture unavailable');
      }
      buffer = await ui.ImmutableBuffer.fromUint8List(await file.readAsBytes());
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      if (descriptor.width * descriptor.height > 16000000) {
        throw StateError('Camera image is too large');
      }
      final factor = math.min(
        1.0,
        math.min(960 / descriptor.width, 540 / descriptor.height),
      );
      codec = await descriptor.instantiateCodec(
        targetWidth: math.max(1, (descriptor.width * factor).floor()),
        targetHeight: math.max(1, (descriptor.height * factor).floor()),
      );
      image = (await codec.getNextFrame()).image;
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      if (_closed || png == null) throw StateError('Camera capture cancelled');
      return MediaAsset(
        'Camera-${DateTime.now().millisecondsSinceEpoch}.png',
        png.buffer.asUint8List(),
      );
    } finally {
      image?.dispose();
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
      if (await file.exists()) await file.delete();
    }
  }

  @override
  Future<void> close() {
    _closed = true;
    return _closing ??= () async {
      try {
        await _starting;
      } catch (_) {
        /* Release partial initialization. */
      }
      _renderer.srcObject = null;
      final stream = _stream;
      _stream = null;
      if (stream != null) {
        for (final track in stream.getTracks()) {
          await track.stop();
        }
        await stream.dispose();
      }
      if (_initialized) await _renderer.dispose();
    }();
  }
}

class PhotoCamera extends StatefulWidget {
  final PhotoCameraSession Function()? createSession;
  const PhotoCamera({super.key, this.createSession});
  @override
  State<PhotoCamera> createState() => _PhotoCameraState();
}

class _PhotoCameraState extends State<PhotoCamera> with WidgetsBindingObserver {
  PhotoCameraSession? _session;
  MediaAsset? _photo;
  bool _busy = false, _ready = false;
  String? _error;
  int _generation = 0;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_start());
  }

  Future<void> _stop() async {
    final current = _session;
    _session = null;
    _ready = false;
    await current?.close();
  }

  Future<void> _start() async {
    final generation = ++_generation;
    PhotoCameraSession? starting;
    setState(() {
      _busy = true;
      _error = null;
      _photo = null;
    });
    try {
      await _stop();
      if (!mounted || generation != _generation) return;
      final session = (widget.createSession ?? WebRtcPhotoCamera.new)();
      starting = session;
      _session = session;
      await session.start();
      if (mounted && generation == _generation) setState(() => _ready = true);
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(
          () => _error =
              'Camera unavailable. You can choose a photo from your device instead.',
        );
      }
      if (identical(_session, starting)) _session = null;
      await starting?.close();
    } finally {
      if (mounted && generation == _generation) setState(() => _busy = false);
    }
  }

  Future<void> _capture() async {
    if (!_ready || _busy) return;
    final generation = _generation;
    setState(() => _busy = true);
    try {
      final photo = await _session!.capture();
      await _stop();
      if (mounted && generation == _generation) setState(() => _photo = photo);
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(() => _error = 'Couldn’t take photo. Try again.');
      }
    } finally {
      if (mounted && generation == _generation) setState(() => _busy = false);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Android's first camera permission prompt can temporarily make the app
    // inactive. Do not cancel the very permission request the user is granting.
    // A real pause/hidden/detached state still closes the camera immediately.
    if (state == AppLifecycleState.inactive &&
        _busy &&
        !_ready &&
        _photo == null) {
      return;
    }
    if (state != AppLifecycleState.resumed) {
      _generation++;
      unawaited(_stop().catchError((Object _) {}));
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _generation++;
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_stop().catchError((Object _) {}));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Take photo'),
    content: SizedBox(
      width: 560,
      height: math.min(330, MediaQuery.sizeOf(context).height * .42),
      child: _photo != null
          ? Image.memory(_photo!.bytes, fit: BoxFit.contain, cacheWidth: 960)
          : _ready
          ? _session!.preview()
          : Center(
              child: Text(
                _error ?? (_busy ? 'Opening camera…' : 'Camera paused'),
              ),
            ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      if (_photo != null)
        TextButton(
          onPressed: _busy ? null : _start,
          child: const Text('Retake'),
        ),
      FilledButton(
        onPressed: _busy
            ? null
            : _photo != null
            ? () => Navigator.pop(context, _photo)
            : _ready
            ? _capture
            : _start,
        child: Text(
          _photo != null
              ? 'Use photo'
              : _ready
              ? 'Capture'
              : 'Start camera',
        ),
      ),
    ],
  );
}
