import 'support/fonts.dart';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/controller.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/live_calls.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/platform/live_calls.dart';
import 'package:loopchat/ui/call_widgets.dart';
import 'package:loopchat/ui/loopchat_app.dart';
import 'v026_calls_test.dart' as fixtures;

class _CallController extends LoopController {
  final LiveCalls testCalls;
  @override
  LiveCalls get calls => testCalls;
  _CallController(super.store, super.identity, this.testCalls);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DeviceIdentity identity;
  setUpAll(() async {
    identity = DeviceIdentity.generate();
    for (final entry in {
      'Segoe UI': uiFont,
      'MaterialIcons':
          iconsFont,
    }.entries) {
      final font = File(entry.value);
      if (!await font.exists()) continue;
      await (FontLoader(entry.key)..addFont(
            Future.value(ByteData.sublistView(await font.readAsBytes())),
          ))
          .load();
    }
  });
  for (final sample in [
    (const Size(1100, 760), 1.0),
    (const Size(360, 800), 1.0),
    (const Size(320, 800), 2.0),
  ]) {
    testWidgets('SIMULATED call controls and accessible layout at $sample', (
      tester,
    ) async {
      final (size, scale) = sample;
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = MemoryChatStore()..profileName = 'Alex';
      store.friends[fixtures.friend] = Friend(fixtures.friend, 'Maya', '');
      store.friends[fixtures.self] = Friend(fixtures.self, 'Alex', '');
      final media = fixtures.FakeCallMedia(), network = fixtures.CallNetwork();
      final calls = LiveCalls(
        store,
        fixtures.self,
        request: network.request,
      trustedOrigin: 'wss://fixture.livekit.cloud',
        media: media,
        lifecycle: fixtures.FakeLifecycle(),
      );
      final controller = _CallController(store, identity, calls);
      await calls.join(CallSnapshot.fromJson(fixtures.snapshot()));
      final boundary = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: loopTheme(false),
            builder: (ctx, child) => MediaQuery(
              data: MediaQuery.of(ctx).copyWith(
                textScaler: TextScaler.linear(scale),
                disableAnimations: true,
              ),
              child: child!,
            ),
            home: LoopCallScreen(controller: controller),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Maya').first, findsOneWidget);
      expect(find.byTooltip('Unmute microphone'), findsOneWidget);
      await tester.tap(find.byTooltip('Call reactions & soundboard'));
      await tester.pumpAndSettle();
      expect(find.text('Hear soundboards'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Unmute microphone'));
      await tester.pumpAndSettle();
      expect(media.events, contains('microphone:true'));
      await tester.runAsync(() async {
        final render =
            boundary.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final image = await render.toImage();
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        final output = Directory('../reports/v026-previews');
        await output.create(recursive: true);
        await File(
          '${output.path}/call-${size.width.toInt()}-${scale.toStringAsFixed(1)}.png',
        ).writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
      });
      await tester.tap(find.text('Leave'));
      await tester.pumpAndSettle();
      expect(calls.active, false);
      expect(media.connected, false);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(controller.shutdown);
      controller.dispose();
    });
    for (final moderator in [false, true]) {
      testWidgets(
        'SIMULATED stage hand and moderator controls at $sample; moderator=$moderator',
        (tester) async {
          final (size, scale) = sample;
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          final store = MemoryChatStore()..profileName = 'Alex';
          store.friends[fixtures.friend] = Friend(fixtures.friend, 'Maya', '');
          store.friends[fixtures.self] = Friend(fixtures.self, 'Alex', '');
          final network = fixtures.StageNetwork()
            ..allowPublish = moderator
            ..remoteSpeaker = !moderator
            ..remoteRaised = moderator;
          final owner = moderator ? fixtures.self : fixtures.friend;
          final permissions = [
            'view',
            'history',
            'connect',
            if (moderator) ...['manageChannel', 'mute', 'move'],
          ];
          store.social.communities['servers'] = {
            's' * 24: {
              'id': 's' * 24,
              'owner': owner,
              'name': 'Open mic',
              'description': '',
              'revision': 1,
              'public': false,
              'rules': '',
              'permissions': permissions,
              'members': {
                for (final id in [fixtures.self, fixtures.friend])
                  id: {
                    'roles': <String>[],
                    'name': id == fixtures.self ? 'Alex' : 'Maya',
                    'username': id == fixtures.self ? 'alex' : 'maya',
                  },
              },
              'roles': {
                'everyone': {
                  'id': 'everyone',
                  'name': 'Everyone',
                  'position': 0,
                  'allow': ['view', 'connect'],
                  'deny': <String>[],
                },
              },
              'categories': <String, dynamic>{},
              'channels': {
                'c' * 24: {
                  'id': 'c' * 24,
                  'name': 'The stage',
                  'type': 'stage',
                  'topic': '',
                  'slowMode': 0,
                  'category': null,
                  'overrides': <String, dynamic>{},
                  'permissions': permissions,
                },
              },
            },
          };
          final media = fixtures.FakeCallMedia();
          final calls = LiveCalls(
            store,
            fixtures.self,
            request: network.request,
      trustedOrigin: 'wss://fixture.livekit.cloud',
            media: media,
            lifecycle: fixtures.FakeLifecycle(),
          );
          final controller = _CallController(store, identity, calls);
          await calls.join(CallSnapshot.fromJson(network.snapshotFactory()));
          final boundary = GlobalKey();
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundary,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: loopTheme(false),
                builder: (ctx, child) => MediaQuery(
                  data: MediaQuery.of(ctx).copyWith(
                    textScaler: TextScaler.linear(scale),
                    disableAnimations: true,
                  ),
                  child: child!,
                ),
                home: LoopCallScreen(controller: controller),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(
            find.text(moderator ? 'Audience · Hand raised' : 'Audience'),
            findsOneWidget,
          );
          expect(find.text('Speaker'), findsOneWidget);
          if (moderator) {
            await tester.runAsync(() async {
              final render =
                  boundary.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary;
              final image = await render.toImage();
              final bytes = await image.toByteData(
                format: ui.ImageByteFormat.png,
              );
              final output = Directory('../reports/v026-previews');
              await output.create(recursive: true);
              await File(
                '${output.path}/stage-${size.width.toInt()}-scale$scale.png',
              ).writeAsBytes(bytes!.buffer.asUint8List());
              image.dispose();
            });
          }
          if (!moderator) {
            await tester.tap(find.text('Raise hand'));
            await tester.pumpAndSettle();
            expect(calls.current!.raised, [fixtures.self]);
            await tester.tap(find.text('Lower hand'));
            await tester.pumpAndSettle();
            expect(calls.current!.raised, isEmpty);
          } else {
            await tester.tap(find.text('Raised hands (1)'));
            await tester.pumpAndSettle();
            await tester.tap(find.byTooltip('Invite to speak'));
            await tester.pumpAndSettle();
            expect(calls.current!.speakers, contains(fixtures.friend));
            expect(find.text('Nobody has raised a hand.'), findsOneWidget);
            await tester.tap(find.text('Done'));
            await tester.pumpAndSettle();
            await tester.tap(find.text('Maya'));
            await tester.pumpAndSettle();
            await tester.tap(find.text('Move to audience'));
            await tester.pumpAndSettle();
            expect(calls.current!.speakers, isNot(contains(fixtures.friend)));
          }
          expect(media.events, isNot(contains('microphone:true')));
          expect(tester.takeException(), isNull);
          await tester.tap(find.text('Leave'));
          await tester.pumpAndSettle();
          expect(calls.active, isFalse);
          await tester.pumpWidget(const SizedBox());
          await tester.runAsync(controller.shutdown);
          controller.dispose();
        },
      );
    }
  }
}
