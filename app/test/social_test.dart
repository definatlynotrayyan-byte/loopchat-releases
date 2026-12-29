import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/controller.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/session.dart';
import 'package:loopchat/core/social.dart';
import 'package:loopchat/core/store.dart';
import 'support/memory_link.dart';

class FailingStore extends MemoryChatStore {
  bool fail = false;
  @override
  Future<void> save() async {
    if (fail) throw StateError('Simulated disk failure');
  }
}

Future<void> until(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('Condition not reached');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DeviceIdentity alice, bob;
  setUpAll(() {
    alice = DeviceIdentity.generate();
    bob = DeviceIdentity.generate();
  });

  test(
    'Encrypted-vault social schema round trip keeps folders, decisions, read markers and privacy',
    () {
      final state = SocialState()
        ..shareActivity = true
        ..joinedAt = 123
        ..lastLogoutAt = 456;
      state.permissions[alice.id] = DmPermission.declined;
      state.folders['trip'] = ChatFolder('trip', 'Road trip', ['a', 'b']);
      state.readAt['a'] = 789;
      final decoded = SocialState.fromJson(state.toJson());
      expect(decoded.folders['trip']!.groups, {'a', 'b'});
      expect(decoded.permissions[alice.id], DmPermission.declined);
      expect(decoded.readAt['a'], 789);
      expect(decoded.shareActivity, true);
      expect(decoded.shareMutualFriends, false);
      expect(() => SocialState.fromJson({'joined': -1}), throwsFormatException);
      expect(
        () => ChatFolder.fromJson({'id': 'f', 'name': '', 'groups': []}),
        throwsFormatException,
      );
      final legacyFriend = Friend.fromJson({
        'id': alice.id,
        'name': 'Alice',
        'certificate': alice.certificate,
      });
      expect(legacyFriend.joinedAt, isNull);
      expect(legacyFriend.lastLogoutAt, isNull);
      expect(legacyFriend.sharedFriendIds, isNull);
    },
  );

  test(
    'Public summary never exposes private settings, inbox or unapproved friend identities',
    () {
      final state = SocialState()
        ..joinedAt = 123
        ..lastLogoutAt = 456;
      state.permissions[alice.id] = DmPermission.pending;
      expect(state.publicSummary([alice.id]), {
        'joined': 123,
        'logout': null,
        'friends': null,
      });
      state.shareMutualFriends = true;
      state.shareActivity = true;
      expect(state.publicSummary([alice.id]), {
        'joined': 123,
        'logout': 456,
        'friends': [alice.id],
      });
    },
  );

  test(
    'Failed request acceptance, folder write and privacy save roll back',
    () async {
      final store = FailingStore();
      store.social.permissions[bob.id] = DmPermission.pending;
      final controller = LoopController(store, alice);
      store.fail = true;
      await expectLater(
        controller.decideMessageRequest(bob.id, accept: false, block: true),
        throwsStateError,
      );
      expect(store.social.permissions[bob.id], DmPermission.pending);
      expect(store.blocked, isEmpty);
      await expectLater(
        controller.saveFolder(ChatFolder('folder', 'Friends', [])),
        throwsStateError,
      );
      expect(store.social.folders, isEmpty);
      await expectLater(
        controller.setSocialPrivacy(
          requests: false,
          mutual: true,
          activity: true,
        ),
        throwsStateError,
      );
      expect(store.social.allowMessageRequests, true);
      expect(store.social.shareMutualFriends, false);
      expect(store.social.shareActivity, false);
      store.fail = false;
      await controller.shutdown();
      controller.dispose();
    },
  );

  group('Real TLS over SIMULATED Bluetooth link: message inbox and social records', () {
    late MemoryChatStore sa, sb;
    late PeerSession a, b;
    setUp(() async {
      sa = MemoryChatStore()..profileName = 'Alice';
      sb = MemoryChatStore()..profileName = 'Bob';
      sa.friends[bob.id] = Friend(bob.id, 'Bob', bob.certificate);
      sb.friends[alice.id] = Friend(alice.id, 'Alice', alice.certificate);
      final (la, lb) = MemoryLink.pair();
      a = PeerSession(la, alice, sa);
      b = PeerSession(lb, bob, sb);
      await Future.wait([a.start(), b.start()]);
      await until(
        () => a.stage == FriendStage.trusted && b.stage == FriendStage.trusted,
      );
    });
    tearDown(() async {
      await a.close();
      await b.close();
    });
    Future<ChatMessage> send({String? group}) async {
      final message = ChatMessage(
        id: randomId(),
        peerId: bob.id,
        senderId: alice.id,
        text: 'Hello there',
        timestamp: DateTime.now().millisecondsSinceEpoch,
        groupId: group,
      );
      sa.messages.add(message);
      await a.sendMessage(message);
      await until(
        () =>
            message.delivery == Delivery.delivered ||
            message.delivery == Delivery.declined,
      );
      return message;
    }

    test(
      'Offline group creation queues invitation before group messages on reconnect',
      () async {
        final controller = LoopController(sa, alice);
        await controller.createGroup('Road trip', [bob.id]);
        final group = sa.groups.values.single;
        final message = ChatMessage(
          id: randomId(),
          peerId: bob.id,
          senderId: alice.id,
          text: 'Queued group hello',
          timestamp: DateTime.now().millisecondsSinceEpoch,
          groupId: group.id,
        );
        sa.messages.add(message);
        await a.flushPending();
        await until(() => message.delivery == Delivery.delivered);
        expect(sb.groups[group.id]!.name, 'Road trip');
        expect(sb.messages.single.groupId, group.id);
        expect(sb.social.permissions, isEmpty);
        await controller.shutdown();
        controller.dispose();
      },
    );

    test(
      'First incoming DM creates pending request; approval opens inbox; decline rejects subsequent packets',
      () async {
        await send();
        expect(sb.social.permissions[alice.id], DmPermission.pending);
        final controller = LoopController(sb, bob);
        expect(controller.messageRequests, [alice.id]);
        await controller.decideMessageRequest(alice.id, accept: true);
        expect(controller.messageRequests, isEmpty);
        await send();
        expect(sb.messages.length, 2);
        sb.social.permissions[alice.id] = DmPermission.declined;
        final rejected = await send();
        expect(rejected.delivery, Delivery.declined);
        expect(sb.messages.length, 2);
        await a.flushPending();
        expect(sb.messages.length, 2);
        await controller.shutdown();
        controller.dispose();
      },
    );

    test(
      'Disabled requests reject new DMs, while accepted chats and shared groups continue',
      () async {
        sb.social.allowMessageRequests = false;
        expect((await send()).delivery, Delivery.declined);
        expect(sb.messages, isEmpty);
        expect(sb.social.permissions, isEmpty);
        sb.social.permissions[alice.id] = DmPermission.accepted;
        expect((await send()).delivery, Delivery.delivered);
        sb.social.permissions.remove(alice.id);
        final group = ChatGroup(randomId(), alice.id, 'Trip', [
          alice.id,
          bob.id,
        ]);
        sb.groups[group.id] = group;
        expect((await send(group: group.id)).delivery, Delivery.delivered);
        expect(sb.social.permissions, isEmpty);
      },
    );

    test(
      'Pending request quota stops after 20 messages without claiming later delivery',
      () async {
        for (var i = 0; i < 20; i++) {
          expect((await send()).delivery, Delivery.delivered);
        }
        expect((await send()).delivery, Delivery.declined);
        expect(sb.messages.length, 20);
      },
    );

    test(
      'Social sharing is opt in; turning it off removes previously shared friends and logout date',
      () async {
        sa.social.joinedAt = 123;
        sa.social.lastLogoutAt = 456;
        sa.social.shareMutualFriends = true;
        sa.social.shareActivity = true;
        await a.sendSocial();
        await until(() => sb.friends[alice.id]!.lastLogoutAt == 456);
        expect(sb.friends[alice.id]!.sharedFriendIds, {bob.id});
        sa.social.shareActivity = false;
        sa.social.shareMutualFriends = false;
        await a.sendSocial();
        await until(() => sb.friends[alice.id]!.sharedFriendIds == null);
        expect(sb.friends[alice.id]!.lastLogoutAt, isNull);
        expect(sb.friends[alice.id]!.joinedAt, 123);
        await a.close();
        expect(sb.friends[alice.id]!.lastLogoutAt, isNull);
      },
    );

    test(
      'Malformed social claims close the channel and do not overwrite stored profile',
      () async {
        await a.channel.send({
          'type': 'social',
          'joined': -1,
          'logout': null,
          'friends': ['not an identity'],
        });
        await until(() => b.stage == FriendStage.closed);
        expect(sb.friends[alice.id]!.joinedAt, isNull);
        expect(sb.friends[alice.id]!.sharedFriendIds, isNull);
      },
    );
  });
}
