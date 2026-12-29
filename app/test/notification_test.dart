import 'dart:convert';
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:loopchat/controller.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/social.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/core/time_labels.dart';
import 'package:loopchat/platform/chat_notifications.dart';

class PushRegistrationController extends LoopController {
  final tokens = <String?>[];
  final registrations = <Map<String, dynamic>>[];
  bool failBackground = false;
  Completer<void>? registrationGate;
  final registrationStarted = Completer<void>();
  PushRegistrationController(super.store, super.identity);
  @override
  Future<String> registerBackgroundToken(String token) async {
    if (failBackground) throw StateError('Synthetic listener unavailable');
    return 'wss://relay.example.org/v2/directory/alerts/${identity.id}';
  }

  @override
  Future<void> registerPushToken(
    String? token, {
    String? platform,
    Map<String, dynamic>? preferences,
  }) async {
    if (token != null && registrationGate != null) {
      if (!registrationStarted.isCompleted) registrationStarted.complete();
      await registrationGate!.future;
    }
    tokens.add(token);
    registrations.add({'platform': platform, 'preferences': preferences});
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DeviceIdentity identity;
  setUpAll(() => identity = DeviceIdentity.generate());
  for (final listenerWorks in [true, false]) {
    test(
      'SIMULATED Android/directory: real SDK token is registered and rotated even when listener works=$listenerWorks',
      () async {
        const push = MethodChannel('dev.loopchat/push');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        var sdkToken = 'synthetic_fcm_token_first';
        messenger.setMockMethodCallHandler(
          push,
          (call) async => switch (call.method) {
            'backgroundToken' => 'synthetic_background_token',
            'token' => sdkToken,
            _ => null,
          },
        );
        addTearDown(() => messenger.setMockMethodCallHandler(push, null));
        final store = MemoryChatStore();
        store.social.notifications = true;
        final c = PushRegistrationController(store, identity)
          ..failBackground = !listenerWorks;
        final n = ChatNotifications(c, openConversation: (_) {}, android: true);
        addTearDown(() async {
          n.dispose();
          await c.shutdown();
          c.dispose();
        });
        await n.syncPush();
        expect(c.tokens, [sdkToken]);
        expect(c.registrations.single, {
          'platform': 'android',
          'preferences': {'callAlerts': true},
        });
        expect(n.closedAppStatus, contains('Push alerts registered'));
        await n.syncPush();
        expect(c.tokens.length, 1);
        sdkToken = 'synthetic_fcm_token_rotated';
        await n.syncPush();
        expect(c.tokens, ['synthetic_fcm_token_first', sdkToken]);
        await n.setEnabled(false);
        expect(c.tokens.last, isNull);
        expect(store.social.notifications, false);
      },
    );
  }
  test(
    'SIMULATED in-flight SDK registration: disabling removes a token registered after the preference changed',
    () async {
      const push = MethodChannel('dev.loopchat/push');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        push,
        (call) async => switch (call.method) {
          'backgroundToken' => 'synthetic_background_token',
          'token' => 'synthetic_fcm_token_in_flight',
          _ => null,
        },
      );
      addTearDown(() => messenger.setMockMethodCallHandler(push, null));
      final store = MemoryChatStore();
      store.social.notifications = true;
      final c = PushRegistrationController(store, identity)
        ..registrationGate = Completer<void>();
      final n = ChatNotifications(c, openConversation: (_) {}, android: true);
      addTearDown(() async {
        n.dispose();
        await c.shutdown();
        c.dispose();
      });
      final syncing = n.syncPush();
      await c.registrationStarted.future;
      final disabling = n.setEnabled(false);
      c.registrationGate!.complete();
      await Future.wait([syncing, disabling]);
      expect(store.social.notifications, false);
      expect(c.tokens.last, isNull);
    },
  );
  test('AM/PM clock formats midnight, noon and afternoon', () {
    expect(chatTime(DateTime(2026, 10, 11, 0, 5)), '12:05 AM');
    expect(chatTime(DateTime(2026, 10, 11, 12, 0)), '12:00 PM');
    expect(chatTime(DateTime(2026, 10, 11, 19, 27)), '7:27 PM');
  });
  test(
    'Notification preferences and arrival read markers stay local in the vault',
    () {
      final state = SocialState()
        ..notifications = true
        ..notificationPreviews = true;
      state.readOrder['chat'] = 7;
      final copy = SocialState.fromJson(jsonDecode(jsonEncode(state.toJson())));
      expect(copy.readOrder['chat'], 7);
      expect(copy.notifications, true);
      expect(copy.notifyWhileViewing, true);
      expect(copy.publicSummary([]).containsKey('notifyWhileViewing'), false);
      expect(copy.publicSummary([]).containsKey('notificationPreviews'), false);
      expect(
        () => SocialState.fromJson({
          'readOrder': {'chat': -1},
        }),
        throwsFormatException,
      );
    },
  );
  test(
    'SIMULATED native notifications: generic default, opt-in preview, block/logout guards and account-bound click',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      AndroidFlutterLocalNotificationsPlugin.registerWith();
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final shown = <Map>[];
      String? launch;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      // Simulate the Android runner as well as the toast plugin. No Firebase
      // token is supplied in this local-notification/permission test.
      messenger.setMockMethodCallHandler(
        const MethodChannel('dev.loopchat/push'),
        (_) async => null,
      );
      addTearDown(
        () => messenger.setMockMethodCallHandler(
          const MethodChannel('dev.loopchat/push'),
          null,
        ),
      );
      messenger.setMockMethodCallHandler(
        const MethodChannel('dexterous.com/flutter/local_notifications'),
        (call) async {
          if (call.method == 'initialize') return true;
          if (call.method == 'show') {
            shown.add(call.arguments as Map);
            return null;
          }
          if (call.method == 'getNotificationAppLaunchDetails') {
            return {
              'notificationLaunchedApp': launch != null,
              'notificationResponse': {
                'payload': launch,
                'notificationResponseType': 0,
              },
            };
          }
          return null;
        },
      );
      addTearDown(
        () => messenger.setMockMethodCallHandler(
          const MethodChannel('dexterous.com/flutter/local_notifications'),
          null,
        ),
      );
      final store = MemoryChatStore();
      final peer = 'b' * 64;
      store.friends[peer] = Friend(peer, 'Maya', identity.certificate);
      store.social.notifications = true;
      final c = LoopController(store, identity);
      final opened = <String>[];
      var n = ChatNotifications(c, openConversation: opened.add);
      ChatMessage nextMessage() => ChatMessage(
        id: randomId(),
        peerId: peer,
        senderId: peer,
        text: 'private test message',
        timestamp: 1,
      );
      final message = nextMessage();
      await n.show(message);
      expect(shown.single['body'], isNot(contains(message.text)));
      expect(jsonDecode(shown.single['payload']), {
        'account': identity.id,
        'chat': peer,
      });
      await n.show(message);
      expect(
        shown,
        hasLength(1),
        reason: 'A repeated delivery cannot ding twice',
      );
      await n.setPreviews(true);
      await n.show(nextMessage());
      expect(shown.last['title'], 'Maya');
      expect(shown.last['body'], message.text);
      store.social.doNotDisturb = true;
      await n.show(nextMessage());
      expect(shown.length, 2);
      store.social.doNotDisturb = false;
      store.social.mutedConversations.add(peer);
      await n.show(nextMessage());
      expect(shown.length, 2);
      store.social.mutedConversations.clear();
      store.blocked.add(peer);
      await n.show(nextMessage());
      expect(shown.length, 2);
      n.dispose();
      store.blocked.clear();
      await n.show(nextMessage());
      expect(shown.length, 2);
      launch = jsonEncode({'account': 'another-account', 'chat': peer});
      n = ChatNotifications(c, openConversation: opened.add);
      await n.initialize();
      n.dispose();
      expect(opened, isEmpty);
      launch = jsonEncode({'account': identity.id, 'chat': peer});
      n = ChatNotifications(c, openConversation: opened.add);
      await n.initialize();
      n.dispose();
      expect(opened, [peer]);
      await c.shutdown();
      c.dispose();
    },
  );
  test(
    'SIMULATED Android permission: denial leaves alerts off; enable sends a generic test alert',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      AndroidFlutterLocalNotificationsPlugin.registerWith();
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final shown = <Map>[];
      var granted = false;
      const native = MethodChannel('dexterous.com/flutter/local_notifications');
      const push = MethodChannel('dev.loopchat/push');
      messenger.setMockMethodCallHandler(native, (call) async {
        if (call.method == 'initialize') return true;
        if (call.method == 'requestNotificationsPermission') return granted;
        if (call.method == 'show') shown.add(call.arguments as Map);
        return null;
      });
      messenger.setMockMethodCallHandler(push, (call) async => null);
      addTearDown(() {
        messenger.setMockMethodCallHandler(native, null);
        messenger.setMockMethodCallHandler(push, null);
      });
      final store = MemoryChatStore();
      final c = LoopController(store, identity);
      final n = ChatNotifications(c, openConversation: (_) {}, android: true);
      addTearDown(() async {
        n.dispose();
        await c.shutdown();
        c.dispose();
      });
      await expectLater(n.testNotification(), throwsStateError);
      expect(store.social.notifications, false);
      expect(store.social.notificationPromptDismissed, false);
      expect(shown, isEmpty);
      granted = true;
      await n.testNotification();
      expect(store.social.notifications, true);
      expect(store.social.notificationPromptDismissed, true);
      expect(shown.single['body'], 'Message notifications are enabled.');
      expect(n.closedAppStatus, contains('unavailable'));
      await n.setEnabled(false);
      expect(store.social.notificationPromptDismissed, true);
      final restored = SocialState.fromJson(store.social.toJson());
      expect(restored.notifications, false);
      expect(restored.notificationPromptDismissed, true);
    },
  );
}
