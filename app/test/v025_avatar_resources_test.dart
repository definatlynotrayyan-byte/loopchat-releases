import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/profile.dart';
import 'package:loopchat/ui/profile_widgets.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

class _Paths extends PathProviderPlatform {
  final String path;
  _Paths(this.path);
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Players extends VideoPlayerPlatform {
  final streams = <int, StreamController<VideoEvent>>{};
  final playing = <int>{}, disposed = <int>{};
  int created = 0;
  @override
  Future<void> init() async {}
  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final id = ++created;
    streams[id] = StreamController<VideoEvent>.broadcast();
    return id;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) {
    scheduleMicrotask(
      () => streams[playerId]!.add(
        VideoEvent(
          eventType: VideoEventType.initialized,
          duration: const Duration(seconds: 3),
          size: const Size(320, 240),
        ),
      ),
    );
    return streams[playerId]!.stream;
  }

  @override
  Future<void> play(int playerId) async {
    playing.add(playerId);
  }

  @override
  Future<void> pause(int playerId) async {
    playing.remove(playerId);
  }

  @override
  Future<void> dispose(int playerId) async {
    playing.remove(playerId);
    disposed.add(playerId);
    await streams[playerId]?.close();
  }

  @override
  Future<void> setLooping(int playerId, bool value) async {}
  @override
  Future<void> setVolume(int playerId, double value) async {}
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
  testWidgets(
    'SIMULATED decoders / REAL disk: repeated clip avatars share one player, pause for reduced motion and release last reference',
    (tester) async {
      final previousVideo = VideoPlayerPlatform.instance,
          previousPaths = PathProviderPlatform.instance;
      final players = _Players();
      late Directory temp;
      await tester.runAsync(() async {
        temp = await Directory.systemTemp.createTemp('loopchat-avatar-pool-');
      });
      VideoPlayerPlatform.instance = players;
      PathProviderPlatform.instance = _Paths(temp.path);
      final clip = MediaAsset('test.mp4', [
        0,
        0,
        0,
        20,
        102,
        116,
        121,
        112,
        109,
        112,
        52,
        50,
        0,
        0,
        0,
        0,
        0,
        0,
        0,
        0,
      ]);
      Future<void> drain() async {
        for (var i = 0; i < 24; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump();
        }
      }

      Future<void> show(
        int count, {
        bool reduced = false,
        MediaAsset? asset,
      }) async {
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(disableAnimations: reduced),
              child: Row(
                children: [
                  for (var i = 0; i < count; i++)
                    ProfileAvatar(
                      key: ValueKey(i),
                      profile: UserProfile(avatar: asset ?? clip),
                      name: 'User $i',
                    ),
                ],
              ),
            ),
          ),
        );
        await drain();
      }

      try {
        await show(8);
        expect(
          players.created,
          1,
          reason: find
              .byType(Text)
              .evaluate()
              .map((e) => (e.widget as Text).data)
              .join(', '),
        );
        expect(players.playing, {1});
        expect(find.byIcon(Icons.play_circle_fill), findsNothing);
        await show(1);
        expect(players.created, 1);
        expect(players.disposed, isEmpty);
        await show(1, reduced: true);
        expect(players.playing, isEmpty);
        await show(1);
        expect(players.playing, {1});
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await drain();
        expect(players.playing, isEmpty);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await drain();
        expect(players.playing, {1});
        await show(1, asset: MediaAsset('updated.mp4', [...clip.bytes, 1]));
        expect(players.created, 2);
        expect(players.disposed, {1});
        await tester.pumpWidget(const SizedBox());
        await drain();
        expect(players.disposed, {1, 2});
        expect(players.playing, isEmpty);
        await tester.runAsync(() async {
          expect(
            await temp
                .list(recursive: true)
                .where((entry) => entry is File)
                .length,
            0,
          );
        });
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await drain();
        VideoPlayerPlatform.instance = previousVideo;
        PathProviderPlatform.instance = previousPaths;
        await tester.runAsync(() => temp.delete(recursive: true));
      }
    },
  );
}
