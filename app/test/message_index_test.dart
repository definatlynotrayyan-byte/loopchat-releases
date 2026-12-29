import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/ui/message_index.dart';

void main() {
  test(
    'cached history keeps row identity on receipts, invalidates mutable order, rollback and unread markers',
    () {
      final store = MemoryChatStore();
      ChatMessage row(String id, int order) => ChatMessage(
        id: id,
        peerId: 'alice',
        senderId: 'alice',
        text: id,
        timestamp: order,
        timelineOrder: order,
      );
      final a = row('a', 1), b = row('b', 2);
      store.messages.addAll([b, a]);
      final index = MessageIndex(store, 'me');
      final first = index.visible('alice');
      expect(first, [a, b]);
      b.delivery = Delivery.delivered;
      b.seenAt = 42;
      index.refresh(store, 'me');
      expect(index.visible('alice'), same(first));
      expect(index.visible('alice').last.seenAt, 42);
      a.timelineOrder = 3;
      index.refresh(store, 'me');
      expect(index.visible('alice'), [b, a]);
      // Same-length rollback/replacement must never return a stale message.
      final replacement = row('replacement', 4);
      store.messages[0] = replacement;
      index.refresh(store, 'me');
      expect(index.visible('alice'), [a, replacement]);
      store.social.hiddenMessages.add('alice:a');
      index.refresh(store, 'me');
      expect(index.visible('alice'), [replacement]);
      expect(index.unread['alice'], {'alice:replacement'});
      store.social.readOrder['alice'] = 4;
      index.refresh(store, 'me');
      expect(index.unread['alice'], isNull);
      store.social.hiddenMessages.clear();
      replacement.communityServerId = 'server';
      index.refresh(store, 'me');
      expect(index.visible('alice'), [a]);
      expect(index.copies(replacement), isEmpty);
      store.messages.clear();
      index.refresh(store, 'me');
      expect(index.visible('alice'), isEmpty);
    },
  );

  test(
    'history index scopes replies/receipts, deduplicates unread and respects hidden rows/read order',
    () {
      final store = MemoryChatStore();
      ChatMessage row(
        String id,
        String peer,
        String sender,
        int order, {
        String? group,
        String? reply,
      }) => ChatMessage(
        id: id,
        peerId: peer,
        senderId: sender,
        text: 'message $id',
        timestamp: order * 1000,
        timelineOrder: order,
        groupId: group,
        replyTo: reply,
      );
      final original = row('same', 'alice', 'me', 1),
          unrelated = row('same', 'bob', 'me', 2),
          reply = row('reply', 'alice', 'alice', 3, reply: 'same'),
          hidden = row('hidden', 'alice', 'alice', 4),
          copyA = row('group-message', 'alice', 'me', 5, group: 'group'),
          copyB = row('group-message', 'bob', 'me', 5, group: 'group');
      store.messages.addAll([
        unrelated,
        copyA,
        original,
        reply,
        hidden,
        copyB,
        reply,
      ]);
      store.social.hiddenMessages.add('alice:hidden');
      store.social.readOrder['alice'] = 1;
      final index = MessageIndex(store, 'me');
      expect(index.reply(reply), same(original));
      expect(index.copies(original), [original]);
      expect(index.copies(copyA), [copyA, copyB]);
      expect(index.latest['alice'], same(reply));
      expect(index.unread['alice']!.length, 1);
      expect(index.conversations['alice'], isNot(contains(hidden)));
      copyA.seenAt = 123;
      expect(index.copies(copyB).where((m) => m.seenAt != null), [copyA]);
      store.social.readOrder['alice'] = 3;
      expect(MessageIndex(store, 'me').unread['alice'], isNull);
    },
  );
}
