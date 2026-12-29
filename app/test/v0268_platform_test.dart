import 'dart:io';
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/controller.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/platform/chat_notifications.dart';
import 'package:loopchat/platform/clipboard_sharing.dart';
import 'package:loopchat/platform/notification_settings.dart';
import 'package:loopchat/platform/secure_storage.dart';
import 'package:loopchat/platform/video_frames.dart';

class ApplePushController extends LoopController {
  final registrations =
      <
        ({String? token, String? platform, Map<String, dynamic>? preferences})
      >[];
  ApplePushController(super.store, super.identity);
  Completer<void>? registrationGate;
  final registrationStarted = Completer<void>();
  @override
  Future<void> registerPushToken(
    String? token, {
    String? platform,
    Map<String, dynamic>? preferences,
  }) async {
    registrations.add((
      token: token,
      platform: platform,
      preferences: preferences,
    ));
    if (token != null && registrationGate != null) {
      if (!registrationStarted.isCompleted) registrationStarted.complete();
      await registrationGate!.future;
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(
      const MethodChannel('dev.loopchat/sharing'),
      null,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('dev.loopchat/push'),
      null,
    );
  });

  test(
    'Apple permission prompts are deferred; all five native platforms have settings',
    () {
      for (final apple in [
        loopNotificationSettings.iOS!,
        loopNotificationSettings.macOS!,
      ]) {
        expect(apple.requestAlertPermission, false);
        expect(apple.requestBadgePermission, false);
        expect(apple.requestSoundPermission, false);
      }
      expect(loopNotificationSettings.android, isNotNull);
      expect(loopNotificationSettings.windows, isNotNull);
      expect(
        loopNotificationSettings.linux!.defaultActionName,
        'Open LoopChat',
      );
      for (final sound in [true, false]) {
        final details = loopNotificationDetails(
          sound: sound,
          conversation: 'chat',
        );
        expect(details.iOS!.presentSound, sound);
        expect(details.macOS!.threadIdentifier, 'chat');
        expect(details.linux!.suppressSound, !sound);
        expect(details.android!.playSound, sound);
      }
    },
  );

  test(
    'Mac login Keychain is local; other established storage options are preserved',
    () {
      expect(
        loopSecureStorage.mOptions.toMap()['usesDataProtectionKeychain'],
        'false',
      );
      expect(loopSecureStorage.mOptions.synchronizable, false);
      expect(loopSecureStorage.iOptions.synchronizable, false);
    },
  );

  test(
    'Apple registration sends account preferences and never starts an Android background listener',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final methods = <String>[];
      messenger.setMockMethodCallHandler(
        const MethodChannel('dev.loopchat/push'),
        (call) async {
          methods.add(call.method);
          return call.method == 'token' ? 'synthetic_apple_fcm_token' : null;
        },
      );
      final identity = DeviceIdentity.generate();
      final store = MemoryChatStore();
      store.social.notifications = true;
      store.social.mutedConversations.add('b' * 64);
      final c = ApplePushController(store, identity);
      final notifications = ChatNotifications(c, openConversation: (_) {});
      try {
        await notifications.syncPush();
        expect(c.registrations.single.platform, 'apple');
        expect(c.registrations.single.preferences!['muted'], ['b' * 64]);
        expect(methods, isNot(contains('backgroundToken')));
        expect(methods, isNot(contains('backgroundConfigure')));
        expect(notifications.closedAppStatus, contains('registered'));
        store.social.doNotDisturb = true;
        c.notifyListeners();
        await notifications.syncPush();
        // Preference synchronization can finish at a later microtask boundary.
        await Future<void>.delayed(Duration.zero);
        await notifications.syncPush();
        expect(c.registrations.last.preferences!['doNotDisturb'], true);
        await notifications.setEnabled(false);
        expect(c.registrations.last.token, isNull);
      } finally {
        notifications.dispose();
        await c.shutdown();
        c.dispose();
      }
    },
  );

  test(
    'Unconfigured Apple push stays honest and does not block inbox startup',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      messenger.setMockMethodCallHandler(
        const MethodChannel('dev.loopchat/push'),
        (call) async => null,
      );
      final c = ApplePushController(
        MemoryChatStore(),
        DeviceIdentity.generate(),
      );
      c.store.social.notifications = true;
      final notifications = ChatNotifications(c, openConversation: (_) {});
      try {
        await notifications.syncPush();
        expect(c.registrations, isEmpty);
        expect(notifications.closedAppStatus, contains('not configured'));
      } finally {
        notifications.dispose();
        await c.shutdown();
        c.dispose();
      }
    },
  );

  test(
    'Apple mute preferences changed during registration are not dropped',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      messenger.setMockMethodCallHandler(
        const MethodChannel('dev.loopchat/push'),
        (call) async => call.method == 'token' ? 'synthetic_apple_token' : null,
      );
      final store = MemoryChatStore();
      store.social.notifications = true;
      final c = ApplePushController(store, DeviceIdentity.generate())
        ..registrationGate = Completer<void>();
      final notifications = ChatNotifications(c, openConversation: (_) {});
      try {
        final syncing = notifications.syncPush();
        await c.registrationStarted.future;
        expect(c.registrations.single.preferences!['doNotDisturb'], false);
        store.social.doNotDisturb = true;
        store.social.mutedConversations.add('c' * 64);
        c.notifyListeners();
        // Let preference synchronization run while the first request is blocked.
        await Future<void>.delayed(Duration.zero);
        c.registrationGate!.complete();
        await syncing;
        expect(c.registrations.length, 2);
        expect(c.registrations.last.preferences!['doNotDisturb'], true);
        expect(c.registrations.last.preferences!['muted'], ['c' * 64]);
      } finally {
        if (!c.registrationGate!.isCompleted) c.registrationGate!.complete();
        notifications.dispose();
        await c.shutdown();
        c.dispose();
      }
    },
  );

  test(
    'Clipboard image and paths survive the native boundary and reject malformed oversized lists',
    () async {
      messenger.setMockMethodCallHandler(
        const MethodChannel('dev.loopchat/sharing'),
        (_) async => {
          'png': Uint8List.fromList([137, 80, 78, 71]),
          'files': ['/tmp/chosen.png'],
        },
      );
      final read = await ClipboardSharing.readAttachments();
      expect(read.png, [137, 80, 78, 71]);
      expect(read.paths, ['/tmp/chosen.png']);
      messenger.setMockMethodCallHandler(
        const MethodChannel('dev.loopchat/sharing'),
        (_) async => {'files': List.filled(33, '/tmp/a')},
      );
      await expectLater(
        ClipboardSharing.readAttachments(),
        throwsFormatException,
      );
    },
  );

  test(
    'Video extraction rejects unbounded input before native decoding or starting a process',
    () async {
      final path = File('chosen-video.mp4').absolute.path;
      for (final request in [
        (0, 8001, 48),
        (-1, 100, 1),
        (100, 100, 1),
        (0, 100, 49),
      ]) {
        await expectLater(
          extractVideoFrames(
            path: path,
            startMs: request.$1,
            endMs: request.$2,
            count: request.$3,
          ),
          throwsFormatException,
        );
      }
      await expectLater(
        extractVideoFrames(
          path: 'relative.mp4',
          startMs: 0,
          endMs: 100,
          count: 1,
        ),
        throwsFormatException,
      );
    },
  );
}
