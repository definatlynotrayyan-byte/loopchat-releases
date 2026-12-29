import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:loopchat/platform/app_version.dart';
import 'package:loopchat/platform/call_audio_input.dart';
import 'package:loopchat/ui/installed_version_label.dart';

class _NativeTrack implements rtc.MediaStreamTrack {
  @override
  bool enabled = false;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Audio implements lk.LocalAudioTrack {
  @override
  final mediaStreamTrack = _NativeTrack();
  @override
  bool isActive = true;
  @override
  bool muted = false;
  @override
  bool isDisposed = false;
  bool canEnable = true;
  int restarts = 0, enables = 0;
  @override
  Future<bool> dispose() async {
    isDisposed = true;
    return true;
  }

  @override
  Future<void> restartTrack([lk.LocalTrackOptions? options]) async {
    restarts++;
    isActive = true;
  }

  @override
  Future<bool> unmute({bool stopOnMute = true}) async {
    muted = false;
    return true;
  }

  @override
  Future<void> enable() async {
    enables++;
    mediaStreamTrack.enabled = canEnable;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Publication implements lk.LocalTrackPublication<lk.LocalAudioTrack> {
  @override
  final _Audio track;
  _Publication(this.track);
  // Intentionally stale signaling metadata: the SDK updates this asynchronously.
  @override
  bool get muted => true;
  @override
  lk.TrackSource get source => lk.TrackSource.microphone;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'A live local microphone is enabled despite stale server mute metadata',
    () async {
      final track = _Audio(), publication = _Publication(_Audio());
      await ensureCallMicrophoneCapture(_Publication(track));
      expect(track.mediaStreamTrack.enabled, true);
      expect(track.restarts, 0);
      expect(localMicrophoneCapturing([_Publication(track)]), true);
      expect(localMicrophoneCapturing([publication]), false);
      track.dispose();
      publication.track.dispose();
    },
  );
  test(
    'Stopped or muted capture restarts; a disabled native track never counts as live',
    () async {
      final track = _Audio()
        ..isActive = false
        ..muted = true;
      await ensureCallMicrophoneCapture(_Publication(track));
      expect(track.restarts, 1);
      expect(track.muted, false);
      track.canEnable = false;
      await expectLater(
        ensureCallMicrophoneCapture(_Publication(track)),
        throwsA(isA<CallMicrophoneException>()),
      );
      expect(localMicrophoneCapturing([_Publication(track)]), false);
      track.isDisposed = true;
      await expectLater(
        ensureCallMicrophoneCapture(_Publication(track)),
        throwsA(isA<CallMicrophoneException>()),
      );
      track.dispose();
    },
  );
  testWidgets(
    'Settings report the installed Android version, not the old preview label',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const channel = MethodChannel('dev.loopchat/updates');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => {'version': '0.26.13', 'versionCode': 2055},
      );
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: InstalledVersionLabel())),
      );
      await tester.pumpAndSettle();
      expect(find.text('LoopChat 0.26.13+55'), findsOneWidget);
      expect(find.textContaining('0.26.8'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      debugDefaultTargetPlatformOverride = null;
    },
  );
  test('Desktop version comes from the installed runner', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const channel = MethodChannel('dev.loopchat/capabilities');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => '0.26.13+55');
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    expect(await installedAppVersion(), '0.26.13+55');
  });
}
