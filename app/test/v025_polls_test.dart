import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/polls.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/core/social.dart';
import 'package:loopchat/platform/mailbox_engine.dart';
import 'mailbox_test.dart' show TestDirectory;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'Deterministic poll projection rejects nonmembers, duplicate/reordered votes and unauthorized closing',
    () {
      final owner = 'a' * 64,
          bob = 'b' * 64,
          eve = 'c' * 64,
          group = randomId(),
          poll = randomId();
      final original = ChatMessage(
        id: randomId(),
        peerId: bob,
        senderId: owner,
        text: PollEvent.encode('Poll', {
          'v': 1,
          'kind': 'poll',
          'poll': poll,
          'question': 'Play tonight?',
          'options': ['Yes', 'No'],
          'multiple': false,
          'closes': null,
        }),
        timestamp: 1,
        groupId: group,
      );
      ChatMessage vote(
        String actor,
        int counter,
        List<int> choices,
        int time,
      ) => ChatMessage(
        id: randomId(),
        peerId: owner,
        senderId: actor,
        text: PollEvent.encode('Voted', {
          'v': 1,
          'kind': 'vote',
          'poll': poll,
          'counter': counter,
          'choices': choices,
        }),
        timestamp: time,
        groupId: group,
      );
      ChatMessage close(String actor, int time) => ChatMessage(
        id: randomId(),
        peerId: owner,
        senderId: actor,
        text: PollEvent.encode('Closed', {
          'v': 1,
          'kind': 'close',
          'poll': poll,
        }),
        timestamp: time,
        groupId: group,
      );
      final first = vote(bob, 1, [0], 2),
          second = vote(bob, 2, [1], 3),
          invalid = vote(bob, 3, [0, 1], 4),
          outside = vote(eve, 999, [0], 4);
      final history = [
        original,
        first,
        second,
        second,
        invalid,
        outside,
        close(bob, 5),
      ];
      expect(PollResults.project(original, history, {owner, bob}).counts, [
        0,
        1,
      ]);
      expect(
        PollResults.project(original, history.reversed, {owner, bob}).counts,
        [0, 1],
      );
      expect(
        PollResults.project(original, history, {owner, bob}).closedByCreator,
        false,
      );
      history.addAll([
        close(owner, 6),
        vote(bob, 4, [0], 7),
      ]);
      final closed = PollResults.project(original, history, {owner, bob});
      expect(closed.closedByCreator, true);
      expect(closed.counts, [0, 1]);
    },
  );
  test(
    'REAL signed JWE / SIMULATED backend: group poll, offline votes and independent catch-up',
    () async {
      final alice = DeviceIdentity.generate(), bob = DeviceIdentity.generate();
      final a = MemoryChatStore(),
          b = MemoryChatStore(),
          rows = <String, List<Map<String, dynamic>>>{};
      a.friends[bob.id] = Friend(bob.id, 'Bob', bob.certificate);
      b.friends[alice.id] = Friend(alice.id, 'Alice', alice.certificate);
      b.social.permissions[alice.id] = DmPermission.accepted;
      a.social.permissions[bob.id] = DmPermission.accepted;
      final group = ChatGroup(randomId(), alice.id, 'Poll test', [
        alice.id,
        bob.id,
      ]);
      a.groups[group.id] = group;
      final poll = randomId(),
          record = ChatMessage(
            id: randomId(),
            peerId: bob.id,
            senderId: alice.id,
            text: PollEvent.encode('Poll', {
              'v': 1,
              'kind': 'poll',
              'poll': poll,
              'question': 'Minecraft?',
              'options': ['Yes', 'No'],
              'multiple': true,
              'closes': null,
            }),
            timestamp: 1770000000000,
            groupId: group.id,
          );
      a.messages.add(record);
      final send = MailboxEngine(
        a,
        alice,
        TestDirectory(alice, rows),
        live: (_) => false,
        received: (_) {},
        changed: () {},
      );
      await send.sync();
      expect(record.delivery, Delivery.sent);
      await send.close();
      final receive = MailboxEngine(
        b,
        bob,
        TestDirectory(bob, rows),
        live: (_) => false,
        received: (_) {},
        changed: () {},
      );
      await receive.sync();
      expect(b.groups[group.id], isNotNull);
      b.messages.add(
        ChatMessage(
          id: randomId(),
          peerId: alice.id,
          senderId: bob.id,
          text: PollEvent.encode('Voted', {
            'v': 1,
            'kind': 'vote',
            'poll': poll,
            'counter': 1,
            'choices': [0, 1],
          }),
          timestamp: 1770000000001,
          groupId: group.id,
        ),
      );
      await receive.sync();
      await receive.close();
      final resumed = MailboxEngine(
        a,
        alice,
        TestDirectory(alice, rows),
        live: (_) => false,
        received: (_) {},
        changed: () {},
      );
      await resumed.sync();
      await resumed.sync();
      expect(
        PollResults.project(record, a.messages, group.members.toSet()).counts,
        [1, 1],
      );
      await resumed.close();
    },
  );
}
