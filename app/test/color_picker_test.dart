import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/color_effect.dart';
import 'package:loopchat/core/profile.dart';
import 'package:loopchat/ui/ambient_surface.dart';
import 'package:loopchat/ui/color_picker.dart';
import 'package:loopchat/ui/profile_widgets.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

class TestPaths extends PathProviderPlatform {
  final String path;
  TestPaths(this.path);
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class DelayedVideo extends VideoPlayerPlatform {
  final events = StreamController<VideoEvent>.broadcast();
  bool looping = false;
  double volume = 1;
  int plays = 0;
  @override
  Future<void> init() async {}
  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async => 1;
  @override
  Stream<VideoEvent> videoEventsFor(int playerId) {
    scheduleMicrotask(
      () => events.add(
        VideoEvent(
          eventType: VideoEventType.initialized,
          duration: const Duration(seconds: 3),
          size: const Size(320, 240),
        ),
      ),
    );
    return events.stream;
  }

  @override
  Future<void> setLooping(int playerId, bool value) async {
    looping = value;
  }

  @override
  Future<void> setVolume(int playerId, double value) async {
    volume = value;
  }

  @override
  Future<void> play(int playerId) async {
    plays++;
    events.add(
      VideoEvent(
        eventType: VideoEventType.isPlayingStateUpdate,
        isPlaying: false,
      ),
    );
  }

  @override
  Future<void> pause(int playerId) async {}
  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}
  @override
  Future<void> seekTo(int playerId, Duration position) async {}
  @override
  Future<Duration> getPosition(int playerId) async => Duration.zero;
  @override
  Future<void> dispose(int playerId) async {}
  @override
  Widget buildViewWithOptions(VideoViewOptions options) =>
      const ColoredBox(color: Colors.blue);
}

void main() {
  Future<void> open(
    WidgetTester tester, {
    int value = 0xfff0140c,
    ValueChanged<int>? changed,
    ValueChanged<ColorSelection>? selected,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ColorChoices(
            label: 'Theme',
            value: value,
            onChanged: changed ?? (_) {},
            onSelected: selected,
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('choose-Theme')));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'SIMULATED picker: exact RGB hex, one Apply, no saves during preview',
    (tester) async {
      final changes = <int>[];
      await open(tester, changed: changes.add);
      await tester.enterText(find.byKey(const Key('colorHex')), '#12Ab90');
      await tester.pump();
      expect(changes, isEmpty);
      await tester.tap(find.byKey(const Key('applyColor')));
      await tester.pumpAndSettle();
      expect(changes, [0xff12ab90]);
    },
  );

  testWidgets(
    'SIMULATED picker: invalid input cannot apply; cancel discards all changes',
    (tester) async {
      final changes = <int>[];
      await open(tester, changed: changes.add);
      await tester.enterText(find.byKey(const Key('colorHex')), 'ZZ12');
      await tester.pump();
      expect(
        tester
            .widget<FilledButton>(find.byKey(const Key('applyColor')))
            .onPressed,
        isNull,
      );
      expect(find.text('Enter six hex digits, like F0140C'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('colorHex')), '010203');
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(changes, isEmpty);
    },
  );

  testWidgets(
    'SIMULATED square: drag clamps at black and white, keyboard changes saturation',
    (tester) async {
      await open(tester);
      final square = find.byKey(const Key('colorSquare'));
      final rect = tester.getRect(square);
      final gesture = await tester.startGesture(rect.center);
      await gesture.moveTo(rect.bottomRight + const Offset(30, 30));
      await tester.pump();
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('colorHex')))
            .controller!
            .text,
        '000000',
      );
      await gesture.moveTo(rect.topLeft - const Offset(30, 30));
      await gesture.up();
      await tester.pump();
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('colorHex')))
            .controller!
            .text,
        'FFFFFF',
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('colorHex')))
            .controller!
            .text,
        isNot('FFFFFF'),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'SIMULATED hue strip: green selection and red at either endpoint',
    (tester) async {
      await open(tester, value: 0xffff0000);
      final slider = tester.widget<Slider>(find.byKey(const Key('colorHue')));
      slider.onChanged!(120);
      await tester.pump();
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('colorHex')))
            .controller!
            .text,
        '00FF00',
      );
      slider.onChanged!(360);
      await tester.pump();
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('colorHex')))
            .controller!
            .text,
        'FF0000',
      );
    },
  );

  testWidgets(
    'SIMULATED gradient: two independent stops, white base, intensity and rotation',
    (tester) async {
      ColorSelection? result;
      await open(tester, selected: (selection) => result = selection);
      await tester.tap(find.text('Ambient'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('colorStop1')));
      await tester.enterText(find.byKey(const Key('colorHex')), '8744FF');
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const ValueKey('colorStop0')));
      await tester.tap(find.byKey(const ValueKey('colorStop0')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('colorHex')), 'F0140C');
      await tester.ensureVisible(find.text('White'));
      await tester.tap(find.text('White'));
      tester.widget<Slider>(find.byKey(const Key('colorIntensity'))).onChanged!(
        .3,
      );
      tester.widget<Slider>(find.byKey(const Key('colorRotation'))).onChanged!(
        45,
      );
      await tester.pump();
      expect(result, isNull);
      await tester.tap(find.byKey(const Key('applyColor')));
      await tester.pumpAndSettle();
      expect(result!.color, 0xfff0140c);
      expect(result!.effect.secondColor, 0xff8744ff);
      expect(result!.effect.mode, ColorMode.ambient);
      expect(result!.effect.lightBase, true);
      expect(result!.effect.intensity, .3);
      expect(result!.effect.angle, 45);
    },
  );

  for (final size in [const Size(360, 640), const Size(667, 375)]) {
    testWidgets(
      'SIMULATED picker: all modes fit ${size.width}x${size.height}',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await open(tester, selected: (_) {});
        await tester.tap(find.text('Ambient'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.ensureVisible(find.byKey(const Key('colorHex')));
        await tester.enterText(find.byKey(const Key('colorHex')), '010203');
        await tester.ensureVisible(find.text('Rainbow'));
        await tester.tap(find.text('Rainbow'));
        await tester.pump(const Duration(milliseconds: 200));
        expect(tester.takeException(), isNull);
        expect(find.byKey(const Key('colorHex')), findsNothing);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
      },
    );
  }

  testWidgets(
    'SIMULATED rainbow: shifts without rebuilding content, respects reduced motion and lifecycle',
    (tester) async {
      var builds = 0;
      Future<void> show(bool reduced) => tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(disableAnimations: reduced),
            child: AmbientSurface(
              color: 0xff123456,
              effect: const ColorEffect(mode: ColorMode.rainbow),
              child: Builder(
                builder: (_) {
                  builds++;
                  return const SizedBox(width: 300, height: 200);
                },
              ),
            ),
          ),
        ),
      );
      AmbientPainter painter() => tester
          .widgetList<CustomPaint>(find.byType(CustomPaint))
          .map((w) => w.painter)
          .whereType<AmbientPainter>()
          .single;
      await show(false);
      await tester.pump();
      final initial = painter().colors;
      final initialBuilds = builds;
      await tester.pump(const Duration(seconds: 2));
      expect(painter().colors, isNot(initial));
      expect(builds, initialBuilds);
      await show(true);
      final reduced = painter().colors;
      await tester.pump(const Duration(seconds: 2));
      expect(painter().colors, reduced);
      await show(false);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      final paused = painter().colors;
      await tester.pump(const Duration(seconds: 2));
      expect(painter().colors, paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      expect(painter().colors, isNot(paused));
      await tester.pumpWidget(const SizedBox());
    },
  );

  test(
    'Appearance rejects unbounded or malformed remote styles and migrates old profiles',
    () {
      final legacy = UserProfile(backgroundColor: 0xff010203).toJson()
        ..remove('appearance');
      final restored = UserProfile.fromJson(legacy);
      expect(restored.avatarColor, 0xff010203);
      expect(restored.cardColor, 0xff202125);
      expect(
        restored
            .metadata(includeAppearance: false, includeStatus: false)
            .length,
        10,
      );
      expect(
        restored.metadata(
          includeAppearance: false,
          includeStatus: true,
        )['status'],
        'available',
      );
      for (final invalid in [
        {...const ColorEffect().toJson(), 'second': -1},
        {...const ColorEffect().toJson(), 'intensity': double.nan},
        {...const ColorEffect().toJson(), 'angle': 361},
        {...const ColorEffect().toJson(), 'mode': 'javascript'},
        {...const ColorEffect().toJson(), 'extra': 'unbounded'},
      ]) {
        expect(() => ColorEffect.fromJson(invalid), throwsFormatException);
      }
      final profile = UserProfile(
        cardColor: 0xff010203,
        avatarColor: 0xff040506,
        cardEffect: const ColorEffect(
          mode: ColorMode.ambient,
          secondColor: 0xff070809,
        ),
      );
      final decoded = UserProfile.fromJson(profile.toJson());
      expect(decoded.cardColor, 0xff010203);
      expect(decoded.avatarColor, 0xff040506);
      expect(decoded.cardEffect.secondColor, 0xff070809);
    },
  );

  testWidgets(
    'SIMULATED profile: handle, card, avatar and banner buttons save independent colors',
    (tester) async {
      UserProfile? saved;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ProfileEditor(
                name: 'Alice',
                note: '',
                profile: UserProfile(handle: 'alice'),
                onSave: (_, profile, _) async => saved = profile,
              ),
            ),
          ),
        ),
      );
      final colors = {
        'Handle color': 'AB1234',
        'Profile card': '345678',
        'Avatar background': '567890',
        'Background color': '789012',
      };
      for (final entry in colors.entries) {
        final button = find.byKey(ValueKey('choose-${entry.key}'));
        await tester.ensureVisible(button);
        await tester.tap(button);
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.byKey(const Key('colorHex')));
        await tester.enterText(find.byKey(const Key('colorHex')), entry.value);
        await tester.tap(find.byKey(const Key('applyColor')));
        await tester.pumpAndSettle();
      }
      await tester.ensureVisible(find.text('Save profile'));
      await tester.tap(find.text('Save profile'));
      await tester.pumpAndSettle();
      expect(saved!.handleColor, 0xffab1234);
      expect(saved!.cardColor, 0xff345678);
      expect(saved!.avatarColor, 0xff567890);
      expect(saved!.backgroundColor, 0xff789012);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'SIMULATED delayed video: avatar never gets play overlay; chat button follows player events',
    (tester) async {
      final originalVideo = VideoPlayerPlatform.instance,
          originalPaths = PathProviderPlatform.instance;
      late Directory temp;
      await tester.runAsync(() async {
        temp = await Directory.systemTemp.createTemp('loopchat-avatar-test-');
      });
      PathProviderPlatform.instance = TestPaths(temp.path);
      final video = DelayedVideo();
      VideoPlayerPlatform.instance = video;
      final asset = MediaAsset('synthetic.mp4', [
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
      await tester.pumpWidget(
        MaterialApp(
          home: SizedBox(
            width: 80,
            height: 80,
            child: ProfileAvatar(
              profile: UserProfile(avatar: asset),
              name: 'Alice',
            ),
          ),
        ),
      );
      for (var i = 0; i < 12 && video.plays == 0; i++) {
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        });
        await tester.pump();
      }
      expect(video.plays, greaterThan(0));
      expect(video.volume, 0);
      expect(video.looping, true);
      expect(find.byIcon(Icons.play_circle_fill), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpWidget(
        MaterialApp(
          home: SizedBox(
            width: 100,
            height: 100,
            child: InlineMedia(asset: asset, autoplay: true),
          ),
        ),
      );
      for (
        var i = 0;
        i < 12 && find.byIcon(Icons.play_circle_fill).evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        });
        await tester.pump();
      }
      expect(find.byIcon(Icons.play_circle_fill), findsOneWidget);
      video.events.add(
        VideoEvent(
          eventType: VideoEventType.isPlayingStateUpdate,
          isPlaying: true,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.play_circle_fill), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await video.events.close();
        await temp.delete(recursive: true);
      });
      VideoPlayerPlatform.instance = originalVideo;
      PathProviderPlatform.instance = originalPaths;
    },
  );
}
