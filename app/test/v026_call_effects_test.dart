import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:video_player/video_player.dart';
import 'package:loopchat/core/call_expressions.dart';
import 'package:loopchat/core/live_calls.dart';
import 'package:loopchat/core/social.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/platform/call_effects.dart';
import 'package:loopchat/platform/live_call_media.dart';
import 'v026_calls_test.dart' as fixtures;

class EffectsMedia extends fixtures.FakeCallMedia {
  final incoming = StreamController<CallData>.broadcast(sync: true);
  final sent = <List<int>>[];
  bool fail = false;
  @override
  Stream<CallData> get data => incoming.stream;
  @override
  String get localMetadata => jsonEncode({
    'v': 1,
    'call': fixtures.callId,
    'react': true,
    'sound': true,
  });
  @override
  Future<void> publishExpression(List<int> bytes) async {
    if (fail) throw StateError('Offline');
    sent.add(bytes);
  }
}

class _SlowPlayer extends VideoPlayerController {
  final Completer<void> ready;
  bool disposed = false;
  int starts = 0;
  _SlowPlayer(super.file, this.ready) : super.file();
  @override
  Future<void> initialize() async {
    await ready.future;
    value = const VideoPlayerValue(
      duration: Duration(milliseconds: 300),
      size: Size(1, 1),
      isInitialized: true,
    );
  }

  @override
  Future<void> setVolume(double volume) async {}
  @override
  Future<void> play() async {
    starts++;
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    await super.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late EffectsMedia media;
  late MemoryChatStore store;
  late CallEffects effects;
  CallSnapshot? current;
  bool deafened = false;
  setUp(() {
    media = EffectsMedia()..connected = true;
    store = MemoryChatStore();
    current = CallSnapshot.fromJson({
      ...fixtures.snapshot(),
      'joined': [fixtures.self, fixtures.friend],
    });
    deafened = false;
    effects = CallEffects(
      media,
      store,
      fixtures.self,
      current: () => current,
      connected: () => media.connected,
      deafened: () => deafened,
    );
  });
  tearDown(() async {
    await effects.close();
    await media.incoming.close();
    media.dispose();
  });
  test(
    'SIMULATED decoder / REAL temp files: sound bursts initialize one player; close drains and deletes pending playback',
    () async {
      await effects.close();
      final folder = await Directory.systemTemp.createTemp(
        'loopchat-call-sound-check-',
      );
      final ready = Completer<void>(), created = Completer<void>();
      final players = <_SlowPlayer>[];
      effects = CallEffects(
        media,
        store,
        fixtures.self,
        current: () => current,
        connected: () => media.connected,
        deafened: () => deafened,
        root: () async => Directory('${folder.path}/encrypted-files'),
        playerFactory: (file) {
          final player = _SlowPlayer(file, ready);
          players.add(player);
          if (!created.isCompleted) created.complete();
          return player;
        },
      );
      try {
        await effects.preferences(sounds: true);
        for (final packet in callExpressionPackets(
          fixtures.callId,
          bytes: builtInCallSound(),
          mime: 'audio/wav',
          sound: true,
        )) {
          media.incoming.add(
            CallData(fixtures.friend, media.localMetadata, packet),
          );
        }
        await created.future;
        for (final packet in callExpressionPackets(
          fixtures.callId,
          bytes: builtInCallSound(pop: true),
          mime: 'audio/wav',
          sound: true,
        )) {
          media.incoming.add(
            CallData(fixtures.self, media.localMetadata, packet),
          );
        }
        await Future<void>.delayed(Duration.zero);
        expect(players, hasLength(1));
        final reset = effects.reset();
        ready.complete();
        await reset;
        await effects.close();
        expect(players.single.starts, 0);
        expect(players.single.disposed, isTrue);
        expect(
          await folder.list(recursive: true).where((f) => f is File).length,
          0,
        );
      } finally {
        if (!ready.isCompleted) ready.complete();
        await effects.close();
        if (!folder.path.contains('loopchat-call-sound-check-')) {
          throw StateError('Unexpected test folder');
        }
        await folder.delete(recursive: true);
      }
    },
  );
  test(
    'Successful reaction is real submitted data, expires, and never starts capture',
    () async {
      await effects.send(emoji: '😂');
      expect(media.sent, hasLength(1));
      expect(effects.recent.single.value, '😂');
      expect(media.events, isEmpty);
      await effects.reset();
      expect(effects.recent, isEmpty);
    },
  );
  test('Failed submission shows no fabricated reaction', () async {
    media.fail = true;
    await expectLater(effects.send(emoji: '🔥'), throwsStateError);
    expect(effects.recent, isEmpty);
  });
  test(
    'Unknown participant, deafen, disabled effects and closed calls do not display data',
    () async {
      final packet = callExpressionPackets(fixtures.callId, emoji: '👏').single;
      media.incoming.add(CallData('c' * 64, media.localMetadata, packet));
      expect(effects.recent, isEmpty);
      deafened = true;
      media.incoming.add(
        CallData(fixtures.friend, media.localMetadata, packet),
      );
      expect(effects.recent, isEmpty);
      deafened = false;
      await effects.preferences(reactions: false);
      media.incoming.add(
        CallData(fixtures.friend, media.localMetadata, packet),
      );
      expect(effects.recent, isEmpty);
      current = null;
      await expectLater(effects.send(emoji: '🎉'), throwsStateError);
    },
  );
  test(
    'Soundboard is off by default and preferences survive account serialization',
    () async {
      expect(effects.sounds, isFalse);
      await effects.preferences(sounds: true, reactions: false, volume: .2);
      final restored = SocialState.fromJson(
        jsonDecode(jsonEncode(store.social.toJson())),
      );
      expect(restored.callPreferences['sounds'], isTrue);
      expect(restored.callPreferences['callReactions'], isFalse);
      expect(restored.soundboardVolume, .2);
      await effects.preferences(sounds: false);
      await effects.send(
        bytes: builtInCallSound(),
        mime: 'audio/wav',
        sound: true,
      );
      expect(effects.recent, isEmpty);
      await effects.preferences(sounds: false);
      expect(media.events, isEmpty);
    },
  );
}
