import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:loopchat/core/call_history.dart';
import 'package:loopchat/core/live_calls.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/social.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/platform/call_audio_input.dart';
import 'package:loopchat/platform/live_calls.dart';
import 'package:loopchat/ui/call_history_row.dart';
import 'v026_calls_test.dart' as f;

Map<String, dynamic> history({String id = f.callId, bool missed = true}) => {
  'id': id,
  'context': {'kind': 'direct', 'peer': f.self},
  'owner': f.friend,
  'createdAt': 200,
  'endedAt': 400,
  'missed': missed,
};

class _Store extends MemoryChatStore {
  bool fail = false;
  int writes = 0;
  @override
  Future<void> save() async {
    if (fail) throw StateError('disk unavailable');
    writes++;
  }
}

class _Mic extends f.FakeCallMedia {
  bool fail = true;
  @override
  Future<void> microphone(bool enabled) async {
    if (enabled && fail) {
      throw const CallMicrophoneException('Choose a microphone.');
    }
    await super.microphone(enabled);
  }
}

void main() {
  test(
    'Call history persists, deduplicates, rolls back on disk failure and routes incoming calls to their caller',
    () async {
      final store = _Store();
      var changes = 0;
      var recent = [history()];
      final calls = LiveCalls(
        store,
        f.self,
        media: f.FakeCallMedia(),
        lifecycle: f.FakeLifecycle(),
        historyChanged: () => changes++,
        request: (data) async => {
          'configured': true,
          'calls': [],
          'recent': recent,
        },
      );
      try {
        await calls.refresh(force: true);
        expect(store.social.callHistory.length, 1);
        expect(
          store.social.callHistory.values.single.conversation(f.self),
          f.friend,
        );
        expect(
          store.social.callHistory.values.single.label(f.self),
          'Missed call',
        );
        final restored = SocialState.fromJson(store.social.toJson());
        expect(restored.callHistory, store.social.callHistory);
        await calls.refresh(force: true);
        expect(store.writes, 1);
        expect(changes, 1);
        store.fail = true;
        recent = [history(id: 'z' * 24)];
        await calls.refresh(force: true);
        expect(store.social.callHistory.keys, [f.callId]);
        store.fail = false;
        await calls.refresh(force: true);
        expect(store.social.callHistory.length, 2);
        expect(changes, 2);
        expect(
          store.messages,
          isEmpty,
        ); // No synthetic messages, sends or receipts.
      } finally {
        await calls.close();
      }
    },
  );
  test(
    'Microphone capture failure leaves an established call connected and muted; retry can enable it',
    () async {
      final media = _Mic(), network = f.CallNetwork(), store = _Store();
      final calls = LiveCalls(
        store,
        f.self,
        request: network.request,
      trustedOrigin: 'wss://fixture.livekit.cloud',
        media: media,
        lifecycle: f.FakeLifecycle(),
      );
      try {
        await calls.join(CallSnapshot.fromJson(f.snapshot()), microphone: true);
        expect(calls.connected, true);
        expect(calls.muted, true);
        expect(calls.error, 'Choose a microphone.');
        expect(network.operations, isNot(contains('leave')));
        media.fail = false;
        await calls.toggleMicrophone();
        expect(calls.muted, false);
        expect(calls.error, isNull);
      } finally {
        await calls.close();
      }
    },
  );
  test(
    'Input routing uses the selected microphone, falls back from removed devices and rejects no input',
    () async {
      final mic = lk.MediaDevice('mic', 'Laptop microphone', 'audioinput', '');
      final headset = lk.MediaDevice('headset', 'Headset', 'audioinput', '');
      final camera = lk.MediaDevice('camera', 'Camera', 'videoinput', '');
      expect(
        await resolveCallInput(() async => [mic, headset, camera], 'headset'),
        same(headset),
      );
      expect(
        await resolveCallInput(() async => [mic, headset], null),
        same(mic),
      );
      var fallbacks = 0;
      expect(
        await resolveCallInput(
          () async => [mic],
          'removed',
          onFallback: () => fallbacks++,
        ),
        same(mic),
      );
      expect(fallbacks, 1);
      final system = lk.MediaDevice(
        'default',
        'System default',
        'audioinput',
        '',
      );
      expect(
        await resolveCallInput(() async => [mic, system], 'removed'),
        same(system),
      );
      expect(
        await resolveCallInput(
          () async => [mic, system],
          'mic',
          onFallback: () => fallbacks++,
        ),
        same(mic),
      );
      expect(fallbacks, 1);
      await expectLater(
        resolveCallInput(() async => [camera], null),
        throwsA(isA<CallMicrophoneException>()),
      );
      final store = SocialState()..callAudioInput = 'headset';
      expect(SocialState.fromJson(store.toJson()).callAudioInput, 'headset');
    },
  );
  test(
    'iPhone/iPad capture reaches the system audio route before input enumeration',
    () async {
      var enumerations = 0;
      final input = await resolveCallInput(
        () async {
          enumerations++;
          throw StateError('AVAudioSession has not been activated yet');
        },
        'microphone-from-another-device',
        systemManaged: true,
      );
      expect(input, isNull);
      expect(enumerations, 0);
    },
  );
  test(
    'Call timeline preserves authoritative message order and caches receipt-only rebuilds',
    () {
      final first = ChatMessage(
        id: 'a' * 24,
        peerId: f.friend,
        senderId: f.friend,
        text: 'First',
        timestamp: 100,
      );
      final last = ChatMessage(
        id: 'b' * 24,
        peerId: f.friend,
        senderId: f.self,
        text: 'Last',
        timestamp: 300,
      );
      final messages = [first, last],
          call = CallHistoryEntry.fromJson(history());
      final index = CallTimelineIndex();
      final rows = index.rows(messages, 2, [call]);
      expect(rows.map((e) => e.timestamp), [100, 200, 300]);
      first.delivery = Delivery.delivered;
      expect(
        index.rows(messages, 2, [CallHistoryEntry.fromJson(history())]),
        same(rows),
      );
      expect(callTimeline([], [call]).single.call, call);
      expect(
        () => CallHistoryEntry.fromJson(history()..['endedAt'] = 1),
        throwsFormatException,
      );
    },
  );
  testWidgets('Compact missed-call row exposes text and fits a narrow screen', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 500);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CallHistoryRow(
            entry: CallHistoryEntry.fromJson(history()),
            identity: f.self,
            time: '3:00 PM',
          ),
        ),
      ),
    );
    expect(find.text('Missed call'), findsOneWidget);
    expect(find.text('3:00 PM'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
