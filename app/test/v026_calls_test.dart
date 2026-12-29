import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:loopchat/core/live_calls.dart';
import 'package:loopchat/core/social.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/platform/call_lifecycle.dart';
import 'package:loopchat/platform/live_call_media.dart';
import 'package:loopchat/platform/live_calls.dart';
import 'package:loopchat/platform/online_directory.dart';

const self = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const friend =
    'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const callId = 'abcdefghijklmnopqrstuvwx';
Map<String, dynamic> snapshot() => {
  'id': callId,
  'context': {'kind': 'direct', 'peer': friend},
  'owner': self,
  'createdAt': DateTime.now().millisecondsSinceEpoch,
  'expires': DateTime.now().millisecondsSinceEpoch + 60000,
  'ended': false,
  'incoming': false,
  'invited': [self, friend],
  'joined': [self],
  'declined': <String>[],
  'speakers': <String>[],
  'raised': <String>[],
  'revision': 1,
  'moderation': <String, dynamic>{},
  'security': 'transport-encrypted',
};

class FakeCallMedia extends CallMediaBridge {
  void dropConnection() {
    connected = false;
    notifyListeners();
  }

  @override
  bool connected = false;
  @override
  bool reconnecting = false;
  final List<String> events = [];
  bool failConnect = false;
  Completer<void>? microphoneWait;
  @override
  List<CallPeer> get peers =>
      connected ? [CallPeer(self, local: true), CallPeer(friend)] : [];
  @override
  Future<void> connect(
    String url,
    String token, {
    required bool lowPower,
  }) async {
    events.add('connect');
    if (failConnect) throw StateError('simulated SDK failure');
    connected = true;
    notifyListeners();
  }

  @override
  Future<void> microphone(bool enabled) async {
    events.add('microphone:$enabled');
    await microphoneWait?.future;
  }

  @override
  Future<void> camera(bool enabled) async {
    events.add('camera:$enabled');
  }

  @override
  Future<void> screen(bool enabled, {String? source}) async {
    events.add('screen:$enabled');
  }

  @override
  Future<void> deafen(bool enabled) async {
    events.add('deafen:$enabled');
  }

  @override
  Future<void> volume(String identity, double level) async {}
  @override
  Future<List<lk.MediaDevice>> devices() async => [];
  @override
  Future<void> selectDevice(lk.MediaDevice d) async {}
  @override
  Future<void> disconnect() async {
    events.add('disconnect');
    connected = false;
  }
}

class FakeLifecycle extends CallLifecycle {
  int stops = 0, starts = 0;
  Completer<void>? prepareWait;
  @override
  Future<void> prepare({
    bool microphone = false,
    bool camera = false,
    bool? screen,
  }) async {
    starts++;
    await prepareWait?.future;
  }

  @override
  Future<void> stop() async {
    stops++;
  }
}

class CallNetwork {
  Completer<void>? heartbeatWait;
  final operations = <String>[];
  String host = 'wss://fixture.livekit.cloud';
  int? heartbeatStatus;
  bool allowPublish = true;
  Map<String, dynamic> Function() snapshotFactory = snapshot;
  int joinConflicts = 0;
  Completer<void>? joinWait;
  Future<Map<String, dynamic>> request(Map<String, dynamic> d) async {
    operations.add(d['op']);
    if (d['op'] == 'join') {
      await joinWait?.future;
      if (joinConflicts > 0) {
        joinConflicts--;
        throw OnlineServiceException(409, 'Revocation cutoff is settling');
      }
      return {
        'call': snapshotFactory(),
        'url': host,
        'token': 'synthetic-not-a-real-token',
        'lease': callId,
        'leaseUntil': DateTime.now().millisecondsSinceEpoch + 45000,
        'leaseDurationMs': 45000,
        'publishSources': allowPublish
            ? ['microphone', 'camera', 'screen_share', 'screen_share_audio']
            : <String>[],
      };
    }
    if (d['op'] == 'heartbeat') {
      await heartbeatWait?.future;
      if (heartbeatStatus != null) {
        throw OnlineServiceException(heartbeatStatus!, 'simulated denial');
      }
      return {
        'call': snapshotFactory(),
        'leaseUntil': DateTime.now().millisecondsSinceEpoch + 45000,
        'leaseDurationMs': 45000,
      };
    }
    if (d['op'] == 'sync') {
      return {
        'configured': true,
        'calls': [snapshotFactory()..['incoming'] = true],
        'recent': [],
      };
    }
    return {'ok': true, 'call': snapshotFactory()};
  }
}

class StageNetwork extends CallNetwork {
  bool handRaised = false,
      needsRejoin = false,
      remoteRaised = false,
      remoteSpeaker = true;
  int revision = 1;
  StageNetwork() {
    allowPublish = false;
    snapshotFactory = () => snapshot()
      ..['context'] = {
        'kind': 'channel',
        'server': 's' * 24,
        'channel': 'c' * 24,
      }
      ..['owner'] = friend
      ..['stage'] = true
      ..['needsRejoin'] = needsRejoin
      ..['revision'] = revision
      ..['speakers'] = [if (remoteSpeaker) friend, if (allowPublish) self]
      ..['raised'] = [if (handRaised) self, if (remoteRaised) friend];
  }
  void changeRole(bool speaker) {
    allowPublish = speaker;
    handRaised = false;
    needsRejoin = true;
    heartbeatStatus = 409;
    revision++;
  }

  @override
  Future<Map<String, dynamic>> request(Map<String, dynamic> data) async {
    if (data['op'] == 'raise-hand') {
      operations.add('raise-hand');
      handRaised = data['enabled'];
      revision++;
      return {'call': snapshotFactory()};
    }
    if (data['op'] == 'moderate' && data['action'] == 'speaker') {
      operations.add('moderate');
      remoteSpeaker = data['enabled'];
      remoteRaised = false;
      revision++;
      return {'call': snapshotFactory()};
    }
    if (data['op'] == 'join' && joinConflicts == 0) {
      needsRejoin = false;
      heartbeatStatus = null;
    }
    return super.request(data);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'Screen sharing stays visible within the low-memory decode budget, even with muted cameras',
    () {
      final tracks = [
        (id: 'muted-camera', screen: false, active: false),
        for (var i = 0; i < 8; i++)
          (id: 'camera-$i', screen: false, active: true),
        (id: 'muted-screen', screen: true, active: false),
        (id: 'shared-screen', screen: true, active: true),
      ];
      expect(callVideoSubscriptions(tracks, lowPower: true), {
        'shared-screen',
        'camera-0',
      });
      final normal = callVideoSubscriptions(tracks, lowPower: false);
      expect(normal.length, 6);
      expect(normal, contains('shared-screen'));
      expect(normal, isNot(contains('muted-camera')));
      expect(normal, isNot(contains('muted-screen')));
    },
  );
  late FakeCallMedia media;
  late FakeLifecycle lifecycle;
  late CallNetwork network;
  late LiveCalls calls;
  late MemoryChatStore store;
  setUp(() {
    media = FakeCallMedia();
    lifecycle = FakeLifecycle();
    network = CallNetwork();
    store = MemoryChatStore();
    calls = LiveCalls(
      store,
      self,
      request: network.request,
      trustedOrigin: network.host,
      media: media,
      lifecycle: lifecycle,
    );
  });
  tearDown(() async => calls.close());
  test(
    'SIMULATED SDK: permanent transport disconnect closes the lease and devices',
    () async {
      await calls.join(CallSnapshot.fromJson(snapshot()));
      media.dropConnection();
      await Future<void>.delayed(Duration.zero);
      expect(calls.active, false);
      expect(calls.connected, false);
      expect(network.operations.last, 'leave');
    },
  );
  test(
    'A delayed denial for an old heartbeat cannot close a newer call',
    () async {
      await calls.join(CallSnapshot.fromJson(snapshot()));
      network.heartbeatWait = Completer();
      network.heartbeatStatus = 403;
      final old = calls.heartbeat();
      await Future<void>.delayed(Duration.zero);
      await calls.leave();
      await calls.join(CallSnapshot.fromJson(snapshot()));
      network.heartbeatWait!.complete();
      await old;
      expect(calls.connected, true);
      expect(calls.active, true);
      network.heartbeatStatus = null;
      network.heartbeatWait = null;
    },
  );
  test(
    'SIMULATED SDK: joins muted; video and screen require explicit controls; tokens never persist',
    () async {
      await calls.join(CallSnapshot.fromJson(snapshot()));
      expect(calls.connected, true);
      expect(media.events, ['connect']);
      expect(calls.muted, true);
      await calls.toggleMicrophone();
      await calls.toggleCamera();
      await calls.screen(true);
      expect(
        media.events,
        containsAllInOrder(['microphone:true', 'camera:true', 'screen:true']),
      );
      final json = store.social.toJson().toString();
      expect(json, isNot(contains('synthetic-not-a-real-token')));
      expect(json, isNot(contains('leaseUntil')));
      await calls.leave();
      expect(media.connected, false);
      expect(lifecycle.stops, greaterThan(0));
    },
  );
  test(
    'SIMULATED SDK: untrusted host never reaches SDK or captures devices',
    () async {
      network.host = 'wss://attacker.example';
      await expectLater(
        calls.join(CallSnapshot.fromJson(snapshot())),
        throwsFormatException,
      );
      expect(media.events, isNot(contains('connect')));
      expect(calls.active, false);
      expect(network.operations, contains('leave'));
    },
  );
  test(
    'SIMULATED SDK: leaving during delayed authorization fences the late result and releases its server lease',
    () async {
      network.joinWait = Completer();
      final pending = calls.join(CallSnapshot.fromJson(snapshot()));
      await Future<void>.delayed(Duration.zero);
      await calls.leave();
      network.joinWait!.complete();
      await pending;
      expect(media.events, isNot(contains('connect')));
      expect(calls.active, false);
      expect(network.operations.where((op) => op == 'leave').length, 2);
    },
  );
  test(
    'SIMULATED SDK: denied heartbeat closes capture instead of displaying a false connected state',
    () async {
      await calls.join(CallSnapshot.fromJson(snapshot()), microphone: true);
      network.heartbeatStatus = 403;
      await calls.heartbeat();
      expect(calls.connected, false);
      expect(calls.active, false);
      expect(media.connected, false);
      expect(calls.muted, true);
    },
  );
  test(
    'SIMULATED SDK: stage listener grants cannot publish even through controls',
    () async {
      network.allowPublish = false;
      await calls.join(CallSnapshot.fromJson(snapshot()), microphone: true);
      await calls.toggleMicrophone();
      await calls.toggleCamera();
      await calls.screen(true);
      await calls.pushToTalk(true);
      expect(media.events, ['connect']);
    },
  );
  test(
    'SIMULATED SDK: SDK failure releases backend access and stops foreground lifecycle',
    () async {
      media.failConnect = true;
      await expectLater(
        calls.join(CallSnapshot.fromJson(snapshot())),
        throwsStateError,
      );
      expect(network.operations, contains('leave'));
      expect(calls.active, false);
      expect(lifecycle.stops, greaterThan(0));
    },
  );
  test(
    'SIMULATED SDK: push-to-talk release arriving during mic startup is never lost',
    () async {
      await calls.join(CallSnapshot.fromJson(snapshot()));
      media.microphoneWait = Completer();
      final held = calls.pushToTalk(true);
      await Future<void>.delayed(Duration.zero);
      await calls.pushToTalk(false);
      media.microphoneWait!.complete();
      await held;
      expect(
        media.events,
        containsAllInOrder(['microphone:true', 'microphone:false']),
      );
      expect(calls.muted, true);
    },
  );
  test(
    'SIMULATED SDK: leaving during device permission request cannot re-enable capture',
    () async {
      await calls.join(CallSnapshot.fromJson(snapshot()));
      lifecycle.prepareWait = Completer();
      final enable = calls.toggleCamera();
      await Future<void>.delayed(Duration.zero);
      await calls.leave();
      lifecycle.prepareWait!.complete();
      await enable;
      expect(media.events, isNot(contains('camera:true')));
      expect(calls.cameraOn, false);
    },
  );
  test(
    'strict call metadata and additive preferences reject malformed account cache',
    () {
      expect(
        () => CallSnapshot.fromJson(snapshot()..['joined'] = ['invalid']),
        throwsFormatException,
      );
      expect(
        () => CallSnapshot.fromJson(snapshot()..['security'] = 'e2ee'),
        throwsFormatException,
      );
      expect(
        () => SocialState.fromJson({
          'callPreferences': {'token': 'bad'},
        }),
        throwsFormatException,
      );
      final state = SocialState.fromJson({
        'callPreferences': {'incoming': false, 'privacyReviewed': true},
      });
      expect(state.callPreferences['incoming'], false);
    },
  );
}
