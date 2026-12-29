import 'support/fonts.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/controller.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/profile.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/ui/community_screen.dart';
import 'package:loopchat/ui/loopchat_app.dart';
import 'package:loopchat/ui/member_profile_dialog.dart';
import 'package:loopchat/ui/profile_widgets.dart';
import 'package:loopchat/ui/message_row.dart';

class _Controller extends LoopController {
  _Controller(super.store, super.identity);
  final opens = <String>[];
  @override
  bool get onlineNameRegistered => true;
  @override
  Future<void> refreshProfiles({String? peer}) async {}
  @override
  Future<void> openMemberContact(
    String id, {
    String? server,
    String? group,
    bool message = false,
  }) async {
    opens.add('$id:$message');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DeviceIdentity me, peer;
  setUpAll(() async {
    final identities =
        jsonDecode(
              await File(
                '../.tools/directory-test-identities.json',
              ).readAsString(),
            )
            as List;
    me = DeviceIdentity.fromJson(Map<String, dynamic>.from(identities[0]));
    peer = DeviceIdentity.fromJson(Map<String, dynamic>.from(identities[1]));
    final font = File(uiFont);
    final loader = FontLoader('Segoe UI')
      ..addFont(Future.value(ByteData.sublistView(await font.readAsBytes())));
    await loader.load();
    final glyph = FontLoader('MaterialIcons')
      ..addFont(
        File(
          iconsFont,
        ).readAsBytes().then(ByteData.sublistView),
      );
    await glyph.load();
  });
  testWidgets(
    'Server avatar is square and full profiles expose bio, roles and safe member actions on desktop and narrow tablet',
    (tester) async {
      final store = MemoryChatStore()..profileName = 'User A';
      store.profile = UserProfile(
        handle: 'user_a',
        about: 'Building a place for our friends.',
        statusMessage: 'Playing Minecraft',
      );
      store.friends[peer.id] = Friend(
        peer.id,
        'User B',
        peer.certificate,
        profile: UserProfile(handle: 'user_b', about: 'I bring the snacks.'),
      )..groupContact = true;
      final server = randomId(), channel = randomId(), role = randomId();
      const perms = [
        'view',
        'history',
        'send',
        'react',
        'manageRole',
        'kick',
        'ban',
        'timeout',
        'manageNickname',
      ];
      store.social.communities['servers'] = {
        server: {
          'id': server,
          'owner': me.id,
          'name': 'The after-school club',
          'description': 'Our place to hang out.',
          'revision': 1,
          'public': false,
          'rules': '',
          'permissions': perms,
          'roles': {
            'everyone': {
              'id': 'everyone',
              'name': 'Everyone',
              'position': 0,
              'allow': ['view', 'history', 'send'],
              'deny': [],
              'color': 0xff84c9b6,
            },
            role: {
              'id': role,
              'name': 'Minecraft players',
              'position': 1,
              'allow': ['view'],
              'deny': [],
              'color': 0xff84c9b6,
            },
          },
          'categories': <String, dynamic>{},
          'members': {
            me.id: {
              'name': 'User A',
              'username': 'user_a',
              'roles': [role],
            },
            peer.id: {
              'name': 'User B',
              'username': 'user_b',
              'roles': <String>[],
            },
          },
          'channels': {
            channel: {
              'id': channel,
              'name': 'general',
              'type': 'text',
              'topic': '',
              'slowMode': 0,
              'position': 0,
              'category': null,
              'overrides': <String, dynamic>{},
              'permissions': perms,
            },
          },
        },
      };
      store.messages.addAll([
        for (final who in [me, peer])
          ChatMessage(
            id: randomId(),
            peerId: me.id,
            senderId: who.id,
            groupId: channel,
            communityServerId: server,
            text: who == me ? 'Hello, everyone!' : 'Hi User A!',
            timestamp: DateTime(2026, 10, 20, 18, 19).millisecondsSinceEpoch,
            timelineOrder: who == me ? 1 : 2,
          ),
      ]);
      final c = _Controller(store, me), boundary = GlobalKey();
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      for (final size in [const Size(1280, 800), const Size(320, 800)]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: loopTheme(false),
              builder: (ctx, child) => MediaQuery(
                data: MediaQuery.of(ctx).copyWith(disableAnimations: true),
                child: child!,
              ),
              home: CommunityScreen(
                controller: c,
                initialChannel: channel,
                onMessageMember: (id) => c.opens.add('navigate:$id'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final row = find.byWidgetPredicate(
          (w) =>
              w is ChatMessageRow &&
              w.key == ValueKey('${me.id}:${store.messages.first.id}'),
        );
        final avatar = find.descendant(
          of: row,
          matching: find.byType(ProfileAvatar),
        );
        expect(tester.getSize(avatar), const Size(38, 38));
        await tester.tap(
          find.descendant(of: row, matching: find.byType(ProfileAvatar)),
        );
        await tester.pumpAndSettle();
        expect(find.byType(MemberProfileDialog), findsOneWidget);
        expect(find.text('About me'), findsOneWidget);
        expect(find.text('Building a place for our friends.'), findsOneWidget);
        expect(find.text('Server owner'), findsOneWidget);
        expect(find.text('Minecraft players'), findsOneWidget);
        expect(find.text('Remove member'), findsNothing);
        expect(find.text('Ban member'), findsNothing);
        expect(find.text('Edit profile'), findsOneWidget);
        expect(tester.takeException(), isNull);
        if (size.width > 1000) {
          final image = await tester.runAsync(
            () =>
                (boundary.currentContext!.findRenderObject()
                        as RenderRepaintBoundary)
                    .toImage(),
          );
          final png = await tester.runAsync(
            () => image!.toByteData(format: ui.ImageByteFormat.png),
          );
          await tester.runAsync(
            () => File(
              '../reports/v0262-member-profile.png',
            ).writeAsBytes(png!.buffer.asUint8List()),
          );
          image!.dispose();
        }
        await tester.tap(find.byTooltip('Close profile'));
        await tester.pumpAndSettle();
        final peerRow = find.byWidgetPredicate(
          (w) =>
              w is ChatMessageRow &&
              w.key == ValueKey('${peer.id}:${store.messages.last.id}'),
        );
        await tester.tap(
          find.descendant(of: peerRow, matching: find.byType(ProfileAvatar)),
        );
        await tester.pumpAndSettle();
        expect(find.text('I bring the snacks.'), findsOneWidget);
        expect(find.text('Add Friend'), findsOneWidget);
        expect(find.text('Message'), findsOneWidget);
        expect(find.text('Kick member'), findsOneWidget);
        expect(find.text('Timeout / remove timeout'), findsOneWidget);
        expect(find.text('Change server nickname'), findsOneWidget);
        expect(find.text('Ban member'), findsOneWidget);
        // Scroll within the profile, not the conversation behind it.
        await tester.ensureVisible(find.text('Message'));
        await tester.tap(find.text('Message'));
        await tester.pumpAndSettle();
        expect(c.opens, contains('navigate:${peer.id}'));
        expect(c.opens, contains('${peer.id}:true'));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      }
      c.dispose();
    },
  );
}
