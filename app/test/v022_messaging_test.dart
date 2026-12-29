import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/controller.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/session.dart';
import 'package:loopchat/core/social.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/platform/mailbox_engine.dart';
import 'mailbox_test.dart' show TestDirectory;
import 'support/memory_link.dart';
import 'v020_experience_test.dart' show untilV020;

class SequencedDirectory extends TestDirectory {
  SequencedDirectory(super.identity, super.rows);
  bool online = true;
  @override
  Future<Map<String, dynamic>> call(
    String action,
    Map<String, dynamic> data,
  ) async {
    if (!online) throw StateError('SIMULATED sender offline');
    final result = await super.call(action, data);
    if (action == 'mail-send') {
      final row = rows[data['peer']]!.firstWhere((r) => r['id'] == data['id']);
      row['receivedAt'] ??= DateTime(2026, 10, 12, 12).millisecondsSinceEpoch;
      row['sequence'] ??= rows[data['peer']]!.length;
      return {
        'ok': true,
        'receivedAt': row['receivedAt'],
        'sequence': row['sequence'],
      };
    }
    return result;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'REAL JWE / SIMULATED backend: ten-member group queues nine offline recipients, later sync and honest receipts',
    () async {
      final sender = DeviceIdentity.generate(),
          peers = List.generate(9, (_) => DeviceIdentity.generate());
      final source = MemoryChatStore(),
          rows = <String, List<Map<String, dynamic>>>{};
      final group = ChatGroup(randomId(), sender.id, 'Nine friends asleep', [
        sender.id,
        ...peers.map((p) => p.id),
      ]);
      source.groups[group.id] = group;
      final id = randomId(),
          originalTime = DateTime(2026, 10, 11, 23).millisecondsSinceEpoch;
      for (final peer in peers) {
        source.friends[peer.id] = Friend(peer.id, 'Friend', peer.certificate);
        source.messages.add(
          ChatMessage(
            id: id,
            peerId: peer.id,
            senderId: sender.id,
            text: 'Read this tomorrow',
            timestamp: originalTime,
            groupId: group.id,
          ),
        );
      }
      final directory = SequencedDirectory(sender, rows);
      final engine = MailboxEngine(
        source,
        sender,
        directory,
        live: (_) => false,
        eligible: (_) => true,
        received: (_) {},
        changed: () {},
      );
      directory.online = false;
      await expectLater(engine.sync(), throwsStateError);
      expect(source.messages.every((m) => !m.mailboxUploaded), true);
      directory.online = true;
      await engine.sync();
      expect(rows.keys.toSet(), peers.map((p) => p.id).toSet());
      expect(
        source.messages.every(
          (m) => m.delivery == Delivery.sent && m.serverSequence == 1,
        ),
        true,
      );
      final persisted = MemoryChatStore();
      persisted.friends.addAll(source.friends);
      persisted.messages.addAll(
        source.messages.map((m) => ChatMessage.fromJson(m.toJson())),
      );
      await engine.close();
      // Sender exits before any recipient starts. Each device is independent.
      for (final peer in peers) {
        final target = MemoryChatStore();
        target.friends[sender.id] = Friend(
          sender.id,
          'Sender',
          sender.certificate,
        );
        target.social.permissions[sender.id] = DmPermission.accepted;
        var alerts = 0;
        final receiver = MailboxEngine(
          target,
          peer,
          SequencedDirectory(peer, rows),
          live: (_) => false,
          eligible: (_) => true,
          received: (_) => alerts++,
          changed: () {},
        );
        await receiver.sync();
        expect(target.messages.single.timestamp, originalTime);
        expect(target.messages.single.serverReceivedAt, isNotNull);
        expect(target.messages.single.serverSequence, 1);
        expect(alerts, 1);
        final controller = LoopController(target, peer);
        expect(controller.unreadCount(group.id), 1);
        await receiver.sync();
        expect(target.messages, hasLength(1));
        expect(alerts, 1);
        await controller.markRead(group.id);
        expect(controller.unreadCount(group.id), 0);
        await receiver.sync();
        await receiver.close();
        await controller.shutdown();
        controller.dispose();
      }
      final resumed = MailboxEngine(
        persisted,
        sender,
        SequencedDirectory(sender, rows),
        live: (_) => false,
        eligible: (_) => true,
        received: (_) {},
        changed: () {},
      );
      await resumed.sync();
      expect(
        persisted.messages.every(
          (m) =>
              m.delivery == Delivery.delivered &&
              m.seenAt != null &&
              m.recipientDeliveredAt != null,
        ),
        true,
        reason:
            '${persisted.messages.map((m) => '${m.delivery}/${m.seenAt}/${m.recipientDeliveredAt}').toList()}',
      );
      await resumed.close();
    },
  );

  test(
    'REAL TLS / SIMULATED carrier: live typing expires, stop is immediate, server Sent survives disconnection',
    () async {
      final alice = DeviceIdentity.generate(), bob = DeviceIdentity.generate();
      final aStore = MemoryChatStore(), bStore = MemoryChatStore();
      aStore.friends[bob.id] = Friend(bob.id, 'Bob', bob.certificate);
      bStore.friends[alice.id] = Friend(alice.id, 'Alice', alice.certificate);
      final (aLink, bLink) = MemoryLink.pair();
      final a = PeerSession(aLink, alice, aStore),
          b = PeerSession(bLink, bob, bStore);
      addTearDown(() async {
        await a.close();
        await b.close();
      });
      await Future.wait([a.start(), b.start()]);
      await untilV020(
        () => a.stage == FriendStage.trusted && b.stage == FriendStage.trusted,
      );
      expect(a.supportsTyping, true);
      await a.sendTyping(true);
      await untilV020(() => b.isTyping);
      await a.sendTyping(false);
      await untilV020(() => !b.isTyping);
      await a.sendTyping(true);
      await untilV020(() => b.isTyping);
      await untilV020(() => !b.isTyping);
      aStore.messages.add(
        ChatMessage(
          id: randomId(),
          peerId: bob.id,
          senderId: alice.id,
          text: 'Backend accepted',
          timestamp: 100,
          delivery: Delivery.sent,
          mailboxUploaded: true,
        ),
      );
      await a.close();
      expect(aStore.messages.single.delivery, Delivery.sent);
      expect(a.isTyping, false);
    },
  );

  test(
    'Legacy defaults and additive delivery fields preserve data, partial read never regresses',
    () async {
      final identity = DeviceIdentity.generate(), store = MemoryChatStore();
      final social = SocialState.fromJson({'requests': true});
      expect(social.animations, true);
      expect(social.lowPower, false);
      expect(social.ambientWorkspace, false);
      final first = ChatMessage(
        id: randomId(),
        peerId: 'a' * 64,
        senderId: 'a' * 64,
        text: 'first',
        timestamp: 100,
        timelineOrder: 1,
        serverReceivedAt: 200,
        serverSequence: 1,
        recipientDeliveredAt: 300,
      );
      expect(ChatMessage.fromJson(first.toJson()).serverReceivedAt, 200);
      store.messages.add(first);
      store.messages.add(
        ChatMessage(
          id: randomId(),
          peerId: first.peerId,
          senderId: first.senderId,
          text: 'second',
          timestamp: 101,
          timelineOrder: 2,
        ),
      );
      final controller = LoopController(store, identity);
      await controller.markRead(first.peerId, throughOrder: 1);
      expect(controller.unreadCount(first.peerId), 1);
      await controller.markRead(first.peerId, throughOrder: 2);
      await controller.markRead(first.peerId, throughOrder: 1);
      expect(controller.unreadCount(first.peerId), 0);
      await controller.shutdown();
      controller.dispose();
    },
  );
}
