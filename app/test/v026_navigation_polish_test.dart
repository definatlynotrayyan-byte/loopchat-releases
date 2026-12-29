import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/controller.dart';
import 'package:loopchat/core/communities.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/polls.dart';
import 'package:loopchat/core/server_invite.dart';
import 'package:loopchat/core/social.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/core/usage_agreement.dart';
import 'package:loopchat/ui/community_screen.dart';
import 'package:loopchat/ui/loopchat_app.dart';
import 'package:loopchat/ui/message_index.dart';
import 'package:loopchat/ui/poll_card.dart';

class _CachedController extends LoopController {
  _CachedController(super.store, super.identity);
  @override
  bool get onlineNameRegistered => true;
}

Map<String, dynamic> _server(
  String server,
  String channel,
  String owner,
  String peer,
) {
  const permissions = ['view', 'history', 'send', 'invite'];
  return {
    'id': server,
    'owner': owner,
    'name': 'The club',
    'description': '',
    'revision': 1,
    'public': false,
    'rules': '',
    'rulesVersion': 1,
    'permissions': permissions,
    'members': {
      owner: {'roles': [], 'name': 'Alex', 'username': 'alex'},
      peer: {'roles': [], 'name': 'Maya', 'username': 'maya'},
    },
    'roles': {
      'everyone': {
        'id': 'everyone',
        'name': 'Everyone',
        'position': 0,
        'allow': permissions,
        'deny': [],
      },
    },
    'categories': <String, dynamic>{},
    'channels': {
      channel: {
        'id': channel,
        'name': 'general',
        'type': 'text',
        'topic': '',
        'slowMode': 0,
        'category': null,
        'overrides': <String, dynamic>{},
        'permissions': permissions,
      },
    },
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DeviceIdentity identity;
  setUpAll(() => identity = DeviceIdentity.generate());
  test('Invite links accept only our exact HTTPS host and legacy codes', () {
    final code = randomId();
    expect(ServerInvite.parse(ServerInvite.link(code)), code);
    expect(ServerInvite.parse(code), code);
    for (final invalid in [
      'https://${ServerInvite.host}.evil.example/invite/$code',
      'https://${ServerInvite.host}@evil.example/invite/$code',
      'http://${ServerInvite.host}/invite/$code',
      'https://${ServerInvite.host}/invite/$code?redirect=bad',
      'https://${ServerInvite.host}:444/invite/$code',
      'https://${ServerInvite.host}/invite/short',
    ]) {
      expect(ServerInvite.parse(invalid), isNull);
    }
  });
  test('Client server projection accepts 72 members', () {
    final raw = _server(randomId(), randomId(), identity.id, 'b' * 64);
    for (var n = 1; n <= 70; n++) {
      (raw['members'] as Map)[n.toRadixString(16).padLeft(64, '0')] = {
        'roles': <String>[],
        'name': 'Member $n',
        'username': 'member_$n',
      };
    }
    expect(CommunityServer.fromJson(raw).members.length, 72);
  });

  test(
    'DM poll controls stay hidden and other conversations cannot change its result',
    () {
      final peer = 'b' * 64, stranger = 'c' * 64, poll = randomId();
      final original = ChatMessage(
        id: randomId(),
        peerId: peer,
        senderId: identity.id,
        timestamp: 1,
        text: PollEvent.encode('Poll', {
          'v': 1,
          'kind': 'poll',
          'poll': poll,
          'question': 'Play tonight?',
          'options': ['Yes', 'No'],
          'multiple': false,
          'closes': null,
        }),
      );
      ChatMessage vote(String conversation, {String? group}) => ChatMessage(
        id: randomId(),
        peerId: conversation,
        senderId: peer,
        timestamp: 2,
        groupId: group,
        text: PollEvent.encode('Voted', {
          'v': 1,
          'kind': 'vote',
          'poll': poll,
          'counter': 1,
          'choices': [0],
        }),
      );
      final valid = vote(peer),
          unrelated = vote(stranger),
          groupVote = vote(peer, group: randomId());
      final store = MemoryChatStore()
        ..messages.addAll([original, valid, unrelated, groupVote]);
      expect(
        PollResults.project(original, store.messages, {
          identity.id,
          peer,
        }).counts,
        [1, 0],
      );
      final index = MessageIndex(store, identity.id);
      expect(index.visible(peer), [original]);
      expect(index.visible(stranger), isEmpty);
    },
  );

  test(
    '15-person group limit rejects growth without changing a saved roster',
    () async {
      final store = MemoryChatStore();
      final c = _CachedController(store, identity);
      final peers = [
        for (var n = 1; n <= 15; n++) n.toRadixString(16).padLeft(64, '0'),
      ];
      for (final peer in peers) {
        store.friends[peer] = Friend(peer, 'Friend', identity.certificate);
      }
      await expectLater(c.createGroup('Too many', peers), throwsStateError);
      expect(store.groups, isEmpty);
      final group = ChatGroup(randomId(), identity.id, 'Full group', [
        identity.id,
        ...peers.take(14),
      ]);
      store.groups[group.id] = group;
      final before = group.toJson();
      await expectLater(
        c.addGroupMembers(group.id, {peers.last}),
        throwsStateError,
      );
      expect(group.toJson(), before);
      await c.shutdown();
      c.dispose();
    },
  );

  for (final width in [1280.0, 360.0]) {
    testWidgets(
      'Group DMs share the inbox and server icon opens embedded navigation at $width',
      (tester) async {
        tester.view.physicalSize = Size(width, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final store = MemoryChatStore()
          ..profileName = 'Alex'
          ..agreementVersion = usageAgreementVersion
          ..agreementAcceptedAt = 1;
        final peer = 'b' * 64,
            group = randomId(),
            server = randomId(),
            channel = randomId();
        store.social.notificationPromptDismissed = true;
        store.friends[peer] = Friend(peer, 'Maya', identity.certificate);
        store.social.permissions[peer] = DmPermission.accepted;
        store.groups[group] = ChatGroup(group, identity.id, 'Game night', [
          identity.id,
          peer,
        ]);
        store.social.communities['servers'] = {
          server: _server(server, channel, identity.id, peer),
        };
        final c = _CachedController(store, identity);
        await tester.pumpWidget(LoopChatApp(controller: c));
        await tester.pumpAndSettle();
        expect(find.text('Game night'), findsOneWidget);
        expect(find.text('Maya'), findsOneWidget);
        expect(find.byTooltip('Groups'), findsNothing);
        expect(find.byTooltip('Servers'), findsNothing);
        expect(find.byTooltip('Create server'), findsOneWidget);
        expect(find.byTooltip('Discover servers'), findsOneWidget);
        await tester.tap(find.text('Maya').first);
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField).last, 'Keep this draft');
        await tester.pump(const Duration(milliseconds: 600));
        if (width < 820) {
          await tester.tap(find.byTooltip('Back to conversations'));
          await tester.pumpAndSettle();
        }
        await tester.tap(find.byTooltip('The club'));
        await tester.pumpAndSettle();
        expect(find.byType(CommunityScreen), findsOneWidget);
        expect(
          tester.widget<CommunityScreen>(find.byType(CommunityScreen)).embedded,
          isTrue,
        );
        expect(find.byKey(const Key('communityComposer')), findsOneWidget);
        expect(store.social.drafts[peer], 'Keep this draft');
        await tester.tap(find.byTooltip('Attach files'));
        await tester.pumpAndSettle();
        expect(find.text('Create a poll'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(c.shutdown);
        c.dispose();
      },
    );
  }

  testWidgets(
    'Server voter details use current member names and group votes cannot cross into DMs',
    (tester) async {
      final store = MemoryChatStore()..profileName = 'Alex';
      final peer = 'b' * 64,
          server = randomId(),
          channel = randomId(),
          poll = randomId();
      store.social.communities['servers'] = {
        server: _server(server, channel, identity.id, peer),
      };
      final c = _CachedController(store, identity);
      final original = ChatMessage(
        id: randomId(),
        peerId: identity.id,
        senderId: identity.id,
        groupId: channel,
        communityServerId: server,
        timestamp: 1,
        text: PollEvent.encode('Poll', {
          'v': 1,
          'kind': 'poll',
          'poll': poll,
          'question': 'Play tonight?',
          'options': ['Yes', 'No'],
          'multiple': false,
          'closes': null,
        }),
      );
      final vote = ChatMessage(
        id: randomId(),
        peerId: identity.id,
        senderId: peer,
        groupId: channel,
        communityServerId: server,
        timestamp: 2,
        text: PollEvent.encode('Voted', {
          'v': 1,
          'kind': 'vote',
          'poll': poll,
          'counter': 1,
          'choices': [0],
        }),
      );
      store.messages.addAll([original, vote]);
      final otherServer = ChatMessage(
        id: randomId(),
        peerId: identity.id,
        senderId: peer,
        groupId: channel,
        communityServerId: randomId(),
        timestamp: 3,
        text: PollEvent.encode('Voted', {
          'v': 1,
          'kind': 'vote',
          'poll': poll,
          'counter': 2,
          'choices': [1],
        }),
      );
      expect(
        PollResults.project(
          original,
          [vote, otherServer],
          {identity.id, peer},
        ).counts,
        [1, 0],
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PollCard(controller: c, message: original),
          ),
        ),
      );
      await tester.tap(find.text('1 voters'));
      await tester.pumpAndSettle();
      expect(find.text('Who voted'), findsOneWidget);
      expect(find.text('Maya'), findsOneWidget);
      expect(find.text('No votes yet'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(c.shutdown);
      c.dispose();
    },
  );
}
