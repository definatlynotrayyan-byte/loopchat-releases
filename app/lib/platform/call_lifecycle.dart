import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;

/// No Android service survives a process kill with capture enabled. Rejoining
/// requires a fresh, explicit user action and backend authorization.
class CallLifecycle {
  static const _channel = MethodChannel('dev.loopchat/calls');
  void Function()? onHangup;
  bool _screen = false;
  bool _started = false;
  CallLifecycle() {
    if (Platform.isAndroid) {
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'hangup') onHangup?.call();
      });
    }
  }
  Future<void> prepare({
    bool microphone = false,
    bool camera = false,
    bool? screen,
  }) async {
    if (!Platform.isAndroid) return;
    if (screen == true &&
        !_screen &&
        !await rtc.Helper.requestCapturePermission()) {
      throw StateError('Screen sharing was cancelled.');
    }
    final nextScreen = screen ?? _screen;
    await _channel.invokeMethod<void>('prepare', {
      'microphone': microphone,
      'camera': camera,
      'screen': nextScreen,
    });
    _screen = nextScreen;
    _started = true;
  }

  Future<void> stop() async {
    _screen = false;
    if (Platform.isAndroid && _started) {
      _started = false;
      await _channel.invokeMethod<void>('stop');
    }
  }
}
