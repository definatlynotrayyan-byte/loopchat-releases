import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/live_calls.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/platform/live_calls.dart';
import 'v026_calls_test.dart' as fixtures;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late fixtures.StageNetwork network;
  late fixtures.FakeCallMedia media;
  late LiveCalls calls;
  setUp(() {
    network = fixtures.StageNetwork();
    media = fixtures.FakeCallMedia();
    calls = LiveCalls(
      MemoryChatStore(),
      fixtures.self,
      request: network.request,
      trustedOrigin: 'wss://fixture.livekit.cloud',
      media: media,
      lifecycle: fixtures.FakeLifecycle(),
    );
  });
  tearDown(() async => calls.close());

  test(
    'Stage hand state is authenticated; speaker promotion and demotion refresh grants without enabling capture',
    () async {
      await calls.join(CallSnapshot.fromJson(network.snapshotFactory()));
      expect(calls.current!.stage, isTrue);
      expect(calls.publishSources, isEmpty);
      await calls.raiseHand(true);
      expect(calls.current!.raised, [fixtures.self]);
      await calls.raiseHand(false);
      expect(calls.current!.raised, isEmpty);
      network.changeRole(true);
      await calls.heartbeat();
      expect(calls.connected, isTrue);
      expect(calls.publishSources, contains('microphone'));
      expect(calls.current!.speakers, contains(fixtures.self));
      expect(calls.muted, isTrue);
      expect(media.events.where((v) => v == 'connect'), hasLength(2));
      expect(media.events, isNot(contains('microphone:true')));
      expect(media.events, isNot(contains('camera:true')));
      expect(media.events, isNot(contains('screen:true')));
      await calls.toggleMicrophone();
      expect(calls.muted, isFalse);
      network.changeRole(false);
      await calls.heartbeat();
      expect(calls.connected, isTrue);
      expect(calls.muted, isTrue);
      expect(calls.publishSources, isEmpty);
      expect(calls.current!.speakers, isNot(contains(fixtures.self)));
      expect(media.events.where((v) => v == 'microphone:true'), hasLength(1));
    },
  );

  test(
    'A genuine SFU disconnect during a role change refreshes authorization; a permanent disconnect still closes the lease',
    () async {
      await calls.join(CallSnapshot.fromJson(network.snapshotFactory()));
      network.changeRole(true);
      media.dropConnection();
      final deadline = DateTime.now().add(const Duration(seconds: 3));
      while ((!calls.connected ||
              media.events.where((v) => v == 'connect').length < 2) &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(calls.connected, isTrue);
      expect(calls.muted, isTrue);
      network.heartbeatStatus = 403;
      media.dropConnection();
      await Future<void>.delayed(Duration.zero);
      expect(calls.active, isFalse);
      expect(network.operations.last, 'leave');
    },
  );

  test(
    'Call metadata refresh updates genuine raised hands without reconnecting or faking activity',
    () async {
      await calls.join(CallSnapshot.fromJson(network.snapshotFactory()));
      network.handRaised = true;
      network.revision++;
      await calls.refresh(force: true);
      expect(calls.current!.raised, [fixtures.self]);
      expect(media.events.where((v) => v == 'connect'), hasLength(1));
      expect(
        () =>
            CallSnapshot.fromJson(network.snapshotFactory()..['stage'] = 'yes'),
        throwsFormatException,
      );
    },
  );

  test(
    'Leaving while fresh authorization is pending cannot rejoin or start capture afterward',
    () async {
      await calls.join(CallSnapshot.fromJson(network.snapshotFactory()));
      network.joinWait = Completer<void>();
      network.changeRole(true);
      final refresh = calls.heartbeat();
      while (network.operations.where((v) => v == 'join').length < 2) {
        await Future<void>.delayed(Duration.zero);
      }
      await calls.leave();
      network.joinWait!.complete();
      await refresh;
      expect(calls.active, isFalse);
      expect(media.connected, isFalse);
      expect(media.events.where((v) => v == 'connect'), hasLength(1));
      expect(media.events, isNot(contains('microphone:true')));
    },
  );

  test(
    'A fresh join waits for the server revocation cutoff instead of reusing old authorization',
    () async {
      network.joinConflicts = 1;
      await calls.join(CallSnapshot.fromJson(network.snapshotFactory()));
      expect(calls.connected, isTrue);
      expect(network.operations.where((v) => v == 'join'), hasLength(2));
      expect(media.events.where((v) => v == 'connect'), hasLength(1));
    },
  );
}
