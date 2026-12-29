import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/controller.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/platform/chat_notifications.dart';
import 'package:loopchat/platform/live_calls.dart';
import 'package:loopchat/ui/call_widgets.dart';
import 'v026_calls_test.dart' as fixtures;

class _Controller extends LoopController {
  final LiveCalls testCalls;
  @override
  LiveCalls get calls => testCalls;
  _Controller(super.store, super.identity, this.testCalls);
}

Map<String, dynamic> invitation() => fixtures.snapshot()
  ..['owner'] = fixtures.friend
  ..['incoming'] = true;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    testWidgets(
      '$platform: foreground ping dings once without toast setup; mute and DND suppress it',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        final sounds = <String>[];
        final channel = MethodChannel(
          platform == TargetPlatform.android
              ? 'dev.loopchat/push'
              : 'dev.loopchat/background',
        );
        messenger.setMockMethodCallHandler(channel, (call) async {
          sounds.add(call.method);
          return null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        final store = MemoryChatStore()..social.notifications = true;
        final identity = DeviceIdentity.generate();
        final c = LoopController(store, identity);
        final n = ChatNotifications(
          c,
          openConversation: (_) {},
          android: platform == TargetPlatform.android,
        )..foreground = true;
        final message = ChatMessage(
          id: 'ping',
          peerId: fixtures.friend,
          senderId: fixtures.friend,
          text: '<@${identity.id}> hello',
          timestamp: 1,
        );
        await n.show(message);
        await n.show(message);
        expect(sounds.where((m) => m == 'messageSound'), hasLength(1));
        store.social.doNotDisturb = true;
        await n.playInAppMessageSound(
          ChatMessage(
            id: 'dnd',
            peerId: fixtures.friend,
            senderId: fixtures.friend,
            text: 'ping',
            timestamp: 2,
          ),
        );
        store.social.doNotDisturb = false;
        store.social.mutedConversations.add(fixtures.friend);
        await n.playInAppMessageSound(
          ChatMessage(
            id: 'muted',
            peerId: fixtures.friend,
            senderId: fixtures.friend,
            text: 'ping',
            timestamp: 3,
          ),
        );
        expect(sounds.where((m) => m == 'messageSound'), hasLength(1));
        n.dispose();
        await tester.runAsync(c.shutdown);
        c.dispose();
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }
  for (final size in [
    const Size(1100, 760),
    const Size(360, 640),
    const Size(320, 500),
  ]) {
    testWidgets(
      'Incoming call appears above another route and cancels at $size',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final store = MemoryChatStore()..profileName = 'Receiver';
        store.friends[fixtures.friend] = Friend(fixtures.friend, 'Maya', '');
        final slowPreferences = Completer<Map<String, dynamic>>();
        final calls = LiveCalls(
          store,
          fixtures.self,
          media: fixtures.FakeCallMedia(),
          lifecycle: fixtures.FakeLifecycle(),
          request: (data) async => data['op'] == 'sync'
              ? {
                  'configured': true,
                  'calls': [invitation()],
                  'recent': [],
                }
              : slowPreferences.future,
        );
        final c = _Controller(store, DeviceIdentity.generate(), calls);
        final nav = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: nav,
            builder: (_, child) => LoopIncomingCallHost(
              controller: c,
              navigatorKey: nav,
              child: child!,
            ),
            home: const Scaffold(body: Text('Inbox')),
          ),
        );
        nav.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('Settings')),
          ),
        );
        await tester.pumpAndSettle();
        final refreshing = calls.refresh(force: true);
        await tester.pumpAndSettle();
        expect(calls.incoming, hasLength(1));
        expect(find.byKey(const Key('incomingCallOverlay')), findsOneWidget);
        expect(find.text('Maya'), findsOneWidget);
        expect(find.text('Answer'), findsOneWidget);
        expect(find.text('Decline'), findsOneWidget);
        expect(tester.takeException(), isNull);
        expect(calls.active, false);
        expect((calls.media as fixtures.FakeCallMedia).events, isEmpty);
        // Cancelling the join choice restores the invitation; no capture starts.
        await tester.tap(find.text('Answer'));
        await tester.pumpAndSettle();
        expect(find.text('Join Maya'), findsOneWidget);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('incomingCallOverlay')), findsOneWidget);
        // End-of-ring notification removes UI without another successful RPC.
        calls.calls = [];
        calls.notifyListeners();
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('incomingCallOverlay')), findsNothing);
        slowPreferences.complete({'ok': true});
        await refreshing;
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(c.shutdown);
        c.dispose();
      },
    );
  }
  testWidgets(
    'Native ringing starts despite failed toast initialization and stops on call end',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const native = MethodChannel('dev.loopchat/background');
      final events = <String>[];
      Map? ringData;
      messenger.setMockMethodCallHandler(native, (call) async {
        events.add(call.method);
        if (call.method == 'ringCall') ringData = call.arguments as Map;
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(native, null));
      final store = MemoryChatStore()..social.notifications = true;
      final network = fixtures.CallNetwork()..snapshotFactory = invitation;
      final calls = LiveCalls(
        store,
        fixtures.self,
        request: network.request,
      trustedOrigin: 'wss://fixture.livekit.cloud',
        media: fixtures.FakeCallMedia(),
        lifecycle: fixtures.FakeLifecycle(),
      );
      final c = _Controller(store, DeviceIdentity.generate(), calls);
      final n = ChatNotifications(c, openConversation: (_) {}, android: false);
      await calls.refresh(force: true);
      await tester.pump();
      await tester.pump();
      expect(events.where((e) => e == 'ringCall'), hasLength(1));
      expect(ringData!['popup'], true);
      expect(ringData!['account'], c.identity.id);
      expect(ringData!['chat'], fixtures.friend);
      expect(ringData!['call'], fixtures.callId);
      expect(ringData!['durationMs'], inInclusiveRange(1, 60000));
      calls.calls = [];
      calls.notifyListeners();
      await tester.pump();
      expect(events, contains('cancelCall'));
      n.dispose();
      await tester.runAsync(c.shutdown);
      c.dispose();
      debugDefaultTargetPlatformOverride = null;
    },
  );
  testWidgets(
    'Hiding a ringing desktop app requests its popup; hidden delivery and DND stay correct',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const native = MethodChannel('dev.loopchat/background');
      final popups = <bool>[];
      messenger.setMockMethodCallHandler(native, (call) async {
        if (call.method == 'ringCall') {
          popups.add((call.arguments as Map)['popup'] as bool);
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(native, null));
      final store = MemoryChatStore()..social.notifications = true;
      final network = fixtures.CallNetwork()..snapshotFactory = invitation;
      final calls = LiveCalls(
        store,
        fixtures.self,
        request: network.request,
      trustedOrigin: 'wss://fixture.livekit.cloud',
        media: fixtures.FakeCallMedia(),
        lifecycle: fixtures.FakeLifecycle(),
      );
      final c = _Controller(store, DeviceIdentity.generate(), calls);
      final n = ChatNotifications(c, openConversation: (_) {}, android: false)
        ..foreground = true;
      await calls.refresh(force: true);
      await tester.pumpAndSettle();
      expect(popups, [false]);
      n.foreground = false;
      await tester.pumpAndSettle();
      expect(popups, [false, true]);
      n.foreground = false;
      await tester.pumpAndSettle();
      expect(popups, hasLength(2));
      n.foreground = true;
      await tester.pumpAndSettle();
      expect(popups, [false, true, false]);
      store.social.doNotDisturb = true;
      n.foreground = false;
      await tester.pumpAndSettle();
      expect(popups, hasLength(3));
      calls.calls = [];
      calls.notifyListeners();
      await tester.pumpAndSettle();
      store.social.doNotDisturb = false;
      network.snapshotFactory = () => invitation()..['id'] = 'z' * 24;
      await calls.refresh(force: true);
      await tester.pumpAndSettle();
      expect(popups, [false, true, false, true]);
      n.dispose();
      await tester.runAsync(c.shutdown);
      c.dispose();
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'Desktop popup buttons are account-bound and answer only a real current invitation',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const native = MethodChannel('dev.loopchat/background');
      messenger.setMockMethodCallHandler(native, (_) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(native, null));
      final store = MemoryChatStore()..social.notifications = true;
      store.friends[fixtures.friend] = Friend(fixtures.friend, 'Maya', '');
      final network = fixtures.CallNetwork()..snapshotFactory = invitation;
      final calls = LiveCalls(
        store,
        fixtures.self,
        request: network.request,
      trustedOrigin: 'wss://fixture.livekit.cloud',
        media: fixtures.FakeCallMedia(),
        lifecycle: fixtures.FakeLifecycle(),
      );
      final c = _Controller(store, DeviceIdentity.generate(), calls);
      final answers = <String>[];
      final n = ChatNotifications(
        c,
        openConversation: (_) {},
        android: false,
        answerCall: (call) async {
          answers.add(call.id);
        },
      );
      try {
        await n.initialize();
      } catch (_) {
        /* Toast API deliberately absent. */
      }
      await calls.refresh(force: true);
      Future<void> deliver(String account, String id, String action) async {
        final done = Completer<void>();
        messenger.handlePlatformMessage(
          'dev.loopchat/background',
          const StandardMethodCodec().encodeMethodCall(
            MethodCall('callAction', {
              'account': account,
              'chat': fixtures.friend,
              'call': id,
              'callAction': action,
            }),
          ),
          (_) => done.complete(),
        );
        await done.future;
      }

      await deliver('another-account', fixtures.callId, 'answer');
      await deliver(c.identity.id, 'z' * 24, 'answer');
      expect(answers, isEmpty);
      await deliver(c.identity.id, fixtures.callId, 'answer');
      await tester.pumpAndSettle();
      expect(answers, [fixtures.callId]);
      expect((calls.media as fixtures.FakeCallMedia).events, isEmpty);
      await deliver(c.identity.id, fixtures.callId, 'decline');
      expect(network.operations.where((op) => op == 'decline'), hasLength(1));
      n.dispose();
      await tester.runAsync(c.shutdown);
      c.dispose();
      debugDefaultTargetPlatformOverride = null;
    },
  );
}
