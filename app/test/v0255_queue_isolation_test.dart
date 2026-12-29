import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/platform/mailbox_engine.dart';
import 'package:loopchat/platform/online_directory.dart';
import 'mailbox_test.dart' show TestDirectory;

void main() {
  for (final deleted in [false, true]) {
    test(
      'A ${deleted ? 'deleted' : 'newly revoked'} group cannot block private outgoing or incoming mail',
      () async {
        final alice = DeviceIdentity.generate(),
            bob = DeviceIdentity.generate();
        final source = MemoryChatStore(), target = MemoryChatStore();
        source.friends[bob.id] = Friend(bob.id, 'Bob', bob.certificate)
          ..supportsMailbox = true;
        target.friends[alice.id] = Friend(alice.id, 'Alice', alice.certificate)
          ..supportsMailbox = true;
        final group = ChatGroup(randomId(), alice.id, 'Unavailable group', [
          alice.id,
          bob.id,
        ])..deleted = deleted;
        source.groups[group.id] = group;
        ChatMessage message(String peer, String sender, {String? groupId}) =>
            ChatMessage(
              id: randomId(),
              peerId: peer,
              senderId: sender,
              text: 'Queue isolation fixture',
              timestamp: 123,
              groupId: groupId,
            );
        final old = message(bob.id, alice.id, groupId: group.id),
            outgoing = message(bob.id, alice.id),
            incoming = message(alice.id, bob.id);
        source.messages.addAll([old, outgoing]);
        target.messages.add(incoming);
        final rows = <String, List<Map<String, dynamic>>>{};
        // A group can be deleted after a fetch has selected a packet but
        // before authorization. That stale row must not poison this batch.
        rows[alice.id] = [
          {
            'id': randomId(),
            'from': bob.id,
            'group': group.id,
            'envelope': 'stale encrypted group packet',
          },
        ];
        var lookups = 0;
        final a = MailboxEngine(
          source,
          alice,
          TestDirectory(alice, rows),
          received: (_) {},
          changed: () {},
          live: (_) => false,
          authorizeGroup: (id, {force = false}) async {
            lookups++;
            group.deleted = true;
            throw OnlineServiceException(410, 'Group was deleted');
          },
        );
        final b = MailboxEngine(
          target,
          bob,
          TestDirectory(bob, rows),
          received: (_) {},
          changed: () {},
          live: (_) => false,
        );
        try {
          await b.sync();
          await a.sync();
          await b.sync();
          await a.sync();
          expect(outgoing.delivery, Delivery.delivered);
          expect(
            source.messages.where((m) => m.id == incoming.id),
            hasLength(1),
          );
          expect(
            target.messages.where((m) => m.id == outgoing.id),
            hasLength(1),
          );
          expect(old.mailboxUploaded, isFalse);
          expect(target.messages.where((m) => m.id == old.id), isEmpty);
          expect(lookups, deleted ? 1 : 2);
        } finally {
          await a.close();
          await b.close();
        }
      },
    );
  }
}
