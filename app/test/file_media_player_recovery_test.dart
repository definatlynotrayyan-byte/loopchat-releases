import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/controller.dart';
import 'package:loopchat/core/file_attachment.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/platform/online_directory.dart';
import 'package:loopchat/ui/file_media_player.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

class _Controller extends LoopController {
  final List<File> opened;
  Object? failure;
  int count = 0;
  _Controller(DeviceIdentity identity, this.opened)
    : super(MemoryChatStore(), identity);
  @override
  Future<File> openMediaFile(FileAttachment file) async {
    if (failure != null) throw failure!;
    return opened[count++];
  }
}

class _Players extends VideoPlayerPlatform {
  final streams = <int, StreamController<VideoEvent>>{};
  final played = <int>{}, disposed = <int>{};
  final volume = <int, double>{};
  bool initializeAutomatically = true;
  int created = 0;
  @override
  Future<void> init() async {}
  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final id = ++created;
    streams[id] = StreamController<VideoEvent>.broadcast();
    return id;
  }

  void initialized(int id) => streams[id]!.add(
    VideoEvent(
      eventType: VideoEventType.initialized,
      duration: const Duration(seconds: 3),
      size: const Size(320, 240),
    ),
  );
  @override
  Stream<VideoEvent> videoEventsFor(int playerId) {
    if (initializeAutomatically) scheduleMicrotask(() => initialized(playerId));
    return streams[playerId]!.stream;
  }

  @override
  Future<void> play(int playerId) async {
    played.add(playerId);
  }

  @override
  Future<void> pause(int playerId) async {}
  @override
  Future<void> dispose(int playerId) async {
    disposed.add(playerId);
    await streams[playerId]?.close();
  }

  @override
  Future<void> setLooping(int playerId, bool value) async {}
  @override
  Future<void> setVolume(int playerId, double value) async {
    volume[playerId] = value;
  }

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}
  @override
  Future<void> seekTo(int playerId, Duration position) async {}
  @override
  Future<Duration> getPosition(int playerId) async => Duration.zero;
  @override
  Widget buildViewWithOptions(VideoViewOptions options) => const SizedBox();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  Future<void> eventually(
    WidgetTester tester,
    Future<bool> Function() ready,
  ) async {
    for (var attempt = 0; attempt < 40; attempt++) {
      await tester.pump(const Duration(milliseconds: 20));
      if (await tester.runAsync(ready) == true) return;
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      });
    }
    fail('Playback cleanup or retry did not complete');
  }

  final identity = DeviceIdentity.generate();
  final file = FileAttachment(
    id: randomId(),
    name: 'camera.MOV',
    bytes: 1,
    sha256: 'a' * 64,
    key: 'x' * 44,
    nonce: 'x' * 12,
  );
  test(
    'Media errors distinguish download, integrity and codec failures; containers keep video presentation',
    () {
      expect(
        mediaPlaybackProblem(const SocketException('offline')),
        contains('connection'),
      );
      expect(
        mediaPlaybackProblem(OnlineServiceException(410, 'gone')),
        contains('share it again'),
      );
      expect(
        mediaPlaybackProblem(const FormatException('damaged')),
        contains('integrity'),
      );
      expect(
        mediaPlaybackProblem(PlatformException(code: 'codec')),
        contains('codec'),
      );
      for (final name in [
        'capture.MOV',
        'film.m4v',
        'clip.mkv',
        'camera.3gp',
      ]) {
        expect(
          FileAttachment.fromJson({
            ...file.toJson(),
            'name': name,
            'key': 'A' * 43 + '=',
            'nonce': 'A' * 11 + '=',
          }).videoCandidate,
          true,
        );
      }
      expect(
        FileAttachment.fromJson({
          ...file.toJson(),
          'name': 'film.mp4.exe',
          'key': 'A' * 43 + '=',
          'nonce': 'A' * 11 + '=',
        }).mediaCandidate,
        false,
      );
    },
  );

  testWidgets(
    'Explicit Play starts with sound; decoder failure offers retry and releases the previous playback file',
    (tester) async {
      late Directory root;
      await tester.runAsync(() async {
        root = await Directory.systemTemp.createTemp('loopchat-player-test-');
      });
      final files = [
        File('${root.path}/one.mov'),
        File('${root.path}/two.mov'),
      ];
      await tester.runAsync(() async {
        for (final f in files) {
          await f.writeAsBytes([1]);
        }
      });
      final previous = VideoPlayerPlatform.instance, players = _Players();
      final controller = _Controller(identity, files);
      VideoPlayerPlatform.instance = players;
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: FileMediaPlayer(file: file, controller: controller),
            ),
          ),
        );
        expect(players.created, 0);
        await tester.tap(find.text('Play video inside LoopChat'));
        await tester.pumpAndSettle();
        expect(players.played, {1});
        expect(players.volume[1], 1);
        players.streams[1]!.addError(
          PlatformException(code: 'decode', message: 'simulated codec failure'),
        );
        await tester.pumpAndSettle();
        expect(find.text('Retry playback'), findsOneWidget);
        await tester.tap(find.text('Retry playback'));
        await eventually(tester, () async => players.played.contains(2));
        await tester.pumpAndSettle();
        expect(players.disposed, contains(1));
        expect(players.played, {1, 2});
        expect(await tester.runAsync(() => files[0].exists()), false);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await eventually(
          tester,
          () async => !await files[0].exists() && !await files[1].exists(),
        );
        await tester.runAsync(() async {
          await controller.shutdown();
          expect(await files[1].exists(), false);
          await root.delete(recursive: true);
        });
        VideoPlayerPlatform.instance = previous;
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Leaving during decoder initialization prevents autoplay and cleans the temporary plaintext',
    (tester) async {
      late Directory root;
      await tester.runAsync(() async {
        root = await Directory.systemTemp.createTemp('loopchat-player-cancel-');
      });
      final temporary = File('${root.path}/cancel.mov');
      await tester.runAsync(() async {
        await temporary.writeAsBytes([1]);
      });
      final previous = VideoPlayerPlatform.instance,
          players = _Players()..initializeAutomatically = false;
      final controller = _Controller(identity, [temporary]);
      VideoPlayerPlatform.instance = players;
      try {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: FileMediaPlayer(file: file, controller: controller),
            ),
          ),
        );
        await tester.tap(find.text('Play video inside LoopChat'));
        await tester.pump();
        await tester.pump();
        expect(players.created, 1);
        await tester.pumpWidget(const SizedBox());
        players.initialized(1);
        await eventually(tester, () async => !await temporary.exists());
        await tester.pump();
        expect(players.played, isEmpty);
        expect(players.disposed, {1});
        expect(await tester.runAsync(() => temporary.exists()), false);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(() async {
          await controller.shutdown();
          await root.delete(recursive: true);
        });
        VideoPlayerPlatform.instance = previous;
      }
      expect(tester.takeException(), isNull);
    },
  );
}
