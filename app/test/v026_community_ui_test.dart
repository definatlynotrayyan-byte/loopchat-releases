import 'support/fonts.dart';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/controller.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/live_calls.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/ui/community_screen.dart';
import 'package:loopchat/ui/loopchat_app.dart';
import 'package:loopchat/ui/message_row.dart';

// Cached, synthetic community UI. No production account, microphone or network.
class _CachedController extends LoopController {
  _CachedController(super.store, super.identity);
  @override
  bool get onlineNameRegistered => true;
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
      final loader = FontLoader(entry.key)
        ..addFont(Future.value(ByteData.sublistView(await font.readAsBytes())));
      await loader.load();
    }
  });
  for (final sample in [
    (const Size(1280, 800), 1.0),
    (const Size(360, 800), 1.0),
    (const Size(320, 800), 2.0),
  ]) {
    testWidgets('SIMULATED community history, drafts and members at $sample', (
      tester,
    ) async {
      final (size, scale) = sample;
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = MemoryChatStore()..profileName = 'Alex';
      final server = randomId(), general = randomId(), plans = randomId();
      final forum = randomId(), post = randomId();
      final optionalRole = randomId(), voice = randomId();
      final category = randomId();
      final peer = 'b' * 64;
      const permissions = [
        'view',
        'history',
        'send',
        'react',
        'pin',
        'manageMessage',
        'createThread',
        'manageChannel',
        'manageServer',
        'connect',
      ];
      store.social.communities['features'] = [
        'controls-v1',
        'threads-v1',
        'events-v1',
        'onboarding-v1',
      ];
      store.social.communities['servers'] = {
        server: {
          'id': server,
          'owner': identity.id,
          'name': 'The after-school club',
          'description': 'A little space to hang out and make plans.',
          'revision': 1,
          'public': false,
          'rules': '',
          'rulesVersion': 1,
          'onboarding': {
            'recommended': [general, voice],
            'roles': [optionalRole],
          },
          'events': {
            'abcdefghijklmnopqrstuvwx': {
              'id': 'abcdefghijklmnopqrstuvwx',
              'creator': identity.id,
              'host': peer,
              'name': 'Saturday game night',
              'description': 'Bring your best playlist.',
              'channel': plans,
              'startsAt': DateTime.now()
                  .add(const Duration(hours: 1))
                  .millisecondsSinceEpoch,
              'cancelled': false,
              'interested': [identity.id],
            },
          },
          'permissions': permissions,
          'members': {
            identity.id: {
              'name': 'Alex',
              'username': 'alex',
              'roles': [optionalRole],
              'rulesVersion': 1,
            },
            peer: {'name': 'Maya', 'username': 'maya', 'roles': []},
          },
          'roles': {
            optionalRole: {
              'id': optionalRole,
              'name': 'Minecraft players',
              'position': 999,
              'allow': ['view'],
              'deny': <String>[],
              'selfAssignable': true,
            },
            'everyone': {
              'id': 'everyone',
              'name': 'Everyone',
              'position': 0,
              'allow': permissions,
              'deny': [],
            },
          },
          'categories': {
            category: {'id': category, 'name': 'Hanging out', 'position': 0},
          },
          'channels': {
            voice: {
              'id': voice,
              'name': 'Voice lounge',
              'userLimit': 3,
              'type': 'voice',
              'topic': '',
              'slowMode': 0,
              'category': null,
              'overrides': <String, dynamic>{},
              'permissions': ['view', 'connect'],
            },
            forum: {
              'id': forum,
              'name': 'Projects',
              'type': 'forum',
              'topic': '',
              'slowMode': 0,
              'category': null,
              'overrides': <String, dynamic>{},
              'permissions': permissions,
            },
            post: {
              'id': post,
              'name': 'Weekend Minecraft build',
              'type': 'text',
              'topic': '',
              'slowMode': 0,
              'category': null,
              'overrides': <String, dynamic>{},
              'permissions': ['view', 'history', 'react'],
              'parent': forum,
              'creator': peer,
              'closed': true,
              'threadPrivate': false,
              'members': [identity.id, peer],
              'tags': ['Minecraft'],
              'createdAt': 1,
            },
            for (final entry in {
              general: 'general',
              plans: 'weekend-plans',
            }.entries)
              entry.key: {
                'id': entry.key,
                'name': entry.value,
                'type': 'text',
                'topic': 'Good conversations start here',
                'slowMode': 0,
                'category': category,
                'overrides': <String, dynamic>{},
                'permissions': permissions,
              },
          },
        },
      };
      store.social.readOrder[general] = 1000;
      store.social.drafts[general] = 'Saturday works for me';
      for (var i = 0; i < 1000; i++) {
        store.messages.add(
          ChatMessage(
            id: randomId(),
            peerId: identity.id,
            senderId: i % 6 < 3 ? identity.id : peer,
            groupId: general,
            communityServerId: server,
            text: i == 999
                ? 'See you Saturday. Bring your best playlist!'
                : i == 998
                ? 'I can bring the snacks.'
                : 'Conversation message $i',
            timestamp:
                DateTime(2026, 10, 16, 15).millisecondsSinceEpoch + i * 1000,
            timelineOrder: i + 1,
            delivery: Delivery.delivered,
            mailboxUploaded: true,
            pinnedAt: i == 998 ? 1770000000000 : null,
            pinnedBy: i == 998 ? identity.id : null,
          ),
        );
      }
      final controller = _CachedController(store, identity);
      final callNow = DateTime.now().millisecondsSinceEpoch;
      controller.calls.calls.add(
        CallSnapshot.fromJson({
          'id': randomId(),
          'owner': peer,
          'context': {'kind': 'channel', 'server': server, 'channel': voice},
          'createdAt': callNow,
          'expires': callNow + 60000,
          'ended': false,
          'incoming': false,
          'invited': [identity.id, peer],
          'joined': [peer],
          'declined': <String>[],
          'speakers': <String>[],
          'raised': <String>[],
          'revision': 1,
          'moderation': <String, dynamic>{},
          'security': 'transport-encrypted',
        }),
      );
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
            home: CommunityScreen(
              controller: controller,
              initialChannel: general,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        tester.getSize(find.byKey(const Key('communityChannelName'))).width,
        greaterThan(40 * scale),
        reason: 'Channel name must keep readable space on narrow screens',
      );
      Future<void> toolbarAction(String label) async {
        if (size.width < 600) {
          await tester.tap(find.byTooltip('Channel settings'));
          await tester.pumpAndSettle();
          await tester.tap(find.text(label));
        } else {
          await tester.tap(find.byTooltip(label));
        }
        await tester.pumpAndSettle();
      }

      expect(
        find.text('See you Saturday. Bring your best playlist!'),
        findsOneWidget,
      );
      expect(find.byType(ChatMessageRow).evaluate().length, lessThan(50));
      final composer = find.byKey(const Key('communityComposer'));
      expect(
        tester.widget<TextField>(composer).controller!.text,
        'Saturday works for me',
      );
      expect(
        tester.getSize(find.byKey(const Key('communitySend'))),
        const Size(42, 42),
      );

      await tester.enterText(composer, 'Keep this unfinished message');
      if (size.width < 900) {
        await tester.tap(find.byTooltip('Channels'));
        await tester.pumpAndSettle();
      }
      final voiceTile = find.byKey(Key('channel:$voice'));
      await tester.ensureVisible(voiceTile);
      final border =
          (tester
                          .widget<Container>(
                            find.byKey(Key('voice-occupancy:$voice')),
                          )
                          .decoration
                      as BoxDecoration)
                  .border
              as Border;
      expect(border.top.width, 1);
      expect(border.top.color, Colors.white);
      expect(find.text('1/3'), findsOneWidget);
      await tester.tap(voiceTile, buttons: kSecondaryMouseButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text("See who's here"));
      await tester.pumpAndSettle();
      expect(find.text("Who's in Voice lounge?"), findsOneWidget);
      expect(find.text('Maya'), findsWidgets);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      await tester.longPress(voiceTile);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Amount of members'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('voice-user-limit')), '5');
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('voice-user-limit')))
            .controller!
            .text,
        '5',
      );
      await tester.enterText(find.byKey(const Key('voice-user-limit')), '');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.text('Choose a whole number from 1 to 64.'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(Key('category:$category')));
      await tester.tap(find.byKey(Key('category:$category')));
      await tester.pumpAndSettle();
      expect(find.byKey(Key('channel:$plans')), findsNothing);
      final channelSearch = find.widgetWithText(TextField, 'Find a channel');
      await tester.enterText(channelSearch, 'weekend');
      await tester.pumpAndSettle();
      expect(
        find.byKey(Key('channel:$plans')),
        findsOneWidget,
        reason: 'Search reveals matches inside a collapsed category',
      );
      await tester.enterText(channelSearch, '');
      await tester.pumpAndSettle();
      expect(find.byKey(Key('channel:$plans')), findsNothing);
      await tester.tap(find.byKey(Key('category:$category')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('weekend-plans'));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(composer).controller!.text, isEmpty);
      if (size.width < 900) {
        await tester.tap(find.byTooltip('Channels'));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text('general').last);
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(composer).controller!.text,
        'Keep this unfinished message',
      );
      expect(tester.takeException(), isNull);
      await tester.tap(find.byTooltip('Search messages'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('communityMessageSearch')),
        'snacks',
      );
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(find.text('I can bring the snacks.'), findsOneWidget);
      expect(find.byType(ChatMessageRow), findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('communityMessageSearch')),
        'no such conversation',
      );
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(find.text('No messages found.'), findsOneWidget);
      await tester.tap(find.byTooltip('Search messages'));
      await tester.pumpAndSettle();
      await toolbarAction('Pinned messages');
      expect(find.text('I can bring the snacks.'), findsOneWidget);
      expect(find.byType(ChatMessageRow), findsOneWidget);
      await toolbarAction('Show all messages');
      await toolbarAction('Members');
      expect(find.text('Maya').last, findsOneWidget);
      expect(tester.takeException(), isNull);
      if (size.width < 900) {
        Navigator.of(tester.element(find.text('Members').last)).pop();
        await tester.pumpAndSettle();
      }
      if (size.width < 900) {
        await tester.tap(find.byTooltip('Channels'));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text('Projects').last);
      await tester.pumpAndSettle();
      expect(find.text('Create post'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('forumSearch')), 'Minecraft');
      await tester.pumpAndSettle();
      expect(find.byKey(Key('forumPost:$post')), findsOneWidget);
      await tester.tap(find.text('Create post'));
      await tester.pumpAndSettle();
      final titleField = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == 'Title',
      );
      final bodyField = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == 'Post',
      );
      await tester.enterText(titleField, 'Preserve this title');
      await tester.enterText(bodyField, 'Keep my post if the network fails');
      await tester.ensureVisible(find.text('Create').last);
      await tester.tap(find.text('Create').last);
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(bodyField).controller!.text,
        'Keep my post if the network fails',
      );
      expect(
        find.text('Create'),
        findsOneWidget,
        reason: 'An unavailable service must not fake a successful post',
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(Key('forumPost:$post')));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(composer).enabled, isFalse);
      await tester.tap(find.byTooltip('Channel settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Back to parent channel'));
      await tester.pumpAndSettle();
      expect(find.text('Create post'), findsOneWidget);
      if (size.width < 900) {
        await tester.tap(find.byTooltip('Channels'));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text('general').last);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      if (size.width < 900) {
        await tester.tap(find.byTooltip('Channels'));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byTooltip('Server menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Events'));
      await tester.pumpAndSettle();
      expect(find.text('Saturday game night'), findsOneWidget);
      expect(
        tester.widget<FilterChip>(find.byType(FilterChip)).selected,
        isTrue,
      );
      await tester.tap(find.text('Schedule event'));
      await tester.pumpAndSettle();
      final eventName = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == 'Event name',
      );
      await tester.enterText(eventName, 'Keep my event draft');
      await tester.ensureVisible(find.text('Create event'));
      await tester.tap(find.text('Create event'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(eventName).controller!.text,
        'Keep my event draft',
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      if (size.width < 900) {
        Navigator.of(tester.element(find.byTooltip('Server menu'))).pop();
        await tester.pumpAndSettle();
      }
      expect(tester.takeException(), isNull);
      if (size.width < 900) {
        await tester.tap(find.byTooltip('Channels'));
        await tester.pumpAndSettle();
      }
      Future<void> showWelcome() async {
        await tester.tap(find.byTooltip('Server menu'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Welcome & roles'));
        await tester.pumpAndSettle();
      }

      await showWelcome();
      final optional = find.widgetWithText(
        CheckboxListTile,
        'Minecraft players',
      );
      expect(tester.widget<CheckboxListTile>(optional).value, isTrue);
      await tester.ensureVisible(optional);
      await tester.tap(optional);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(tester.widget<CheckboxListTile>(optional).value, isFalse);
      expect(
        find.text('Done'),
        findsOneWidget,
        reason: 'Failed role updates must keep the choice dialog open',
      );
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      await showWelcome();
      expect(
        tester.widget<CheckboxListTile>(optional).value,
        isTrue,
        reason: 'A failed update must not change saved roles',
      );
      final metadata = controller.communities.servers.single.data;
      metadata['rules'] = 'Please review this new rule';
      metadata['rulesVersion'] = 2;
      controller.notifyListeners();
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<CheckboxListTile>(
              find.widgetWithText(CheckboxListTile, 'I agree to these rules'),
            )
            .value,
        isFalse,
      );
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'Done'))
            .onPressed,
        isNull,
        reason: 'Changed rules require explicit consent again',
      );
      metadata['rules'] = '';
      metadata['rulesVersion'] = 1;
      controller.notifyListeners();
      await tester.pumpAndSettle();
      final voiceRecommendation = find.byKey(ValueKey('welcomeChannel:$voice'));
      await tester.ensureVisible(voiceRecommendation);
      await tester.tap(voiceRecommendation);
      await tester.pumpAndSettle();
      controller.notifyListeners();
      await tester.pumpAndSettle();
      expect(find.text('Open voice channel'), findsOneWidget);
      expect(
        find.byKey(const Key('communityComposer')),
        findsNothing,
        reason: 'Voice recommendations must not open a text composer',
      );
      if (size.width < 900) {
        await tester.tap(find.byTooltip('Channels'));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text('general').last);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.runAsync(() async {
        final output = Directory('../reports/v026-previews');
        await output.create(recursive: true);
        final render =
            boundary.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final image = await render.toImage(pixelRatio: 1);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await File(
          '${output.path}/community-${size.width.toInt()}-scale$scale.png',
        ).writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
      });
      if (size.width == 360) {
        await tester.tap(composer);
        tester.testTextInput.updateEditingValue(
          const TextEditingValue(
            text: 'Still choosing a character',
            selection: TextSelection.collapsed(offset: 25),
            composing: TextRange(start: 0, end: 25),
          ),
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(
          store.messages.length,
          1000,
          reason: 'Enter must not send while the IME is composing',
        );
        tester.testTextInput.updateEditingValue(
          const TextEditingValue(
            text: 'Send this once',
            selection: TextSelection.collapsed(offset: 14),
          ),
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(store.messages.length, 1001);
        expect(store.messages.last.text, 'Send this once');
        expect(tester.widget<TextField>(composer).controller!.text, isEmpty);
        await tester.pump(const Duration(seconds: 1));
        expect(
          store.social.drafts[general] ?? '',
          isEmpty,
          reason: 'The saved draft must not bring a sent message back',
        );
        expect(tester.takeException(), isNull);
      }
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(controller.shutdown);
      controller.dispose();
    });
  }
}
