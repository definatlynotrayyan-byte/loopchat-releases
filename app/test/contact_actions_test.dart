import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/controller.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/social.dart';
import 'package:loopchat/core/store.dart';

class ContactStore extends MemoryChatStore {
  bool fail = false;
  @override
  Future<void> save() async {
    if (fail) throw StateError('Disk failed');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'Offline remove differs from block, persists server action across restart, and disk failure rolls back',
    () async {
      final identity = DeviceIdentity.generate(),
          peer = DeviceIdentity.generate(),
          store = ContactStore();
      final friend = Friend(peer.id, 'Friend', peer.certificate);
      store.friends[peer.id] = friend;
      final c = LoopController(store, identity);
      try {
        store.fail = true;
        await expectLater(c.removeFriend(peer.id), throwsStateError);
        expect(store.friends[peer.id], same(friend));
        expect(store.social.pendingContacts, isEmpty);
        store.fail = false;
        await c.removeFriend(peer.id);
        expect(store.friends.containsKey(peer.id), false);
        expect(store.blocked.contains(peer.id), false);
        expect(
          SocialState.fromJson(store.social.toJson()).pendingContacts[peer.id],
          'remove',
        );
        store.friends[peer.id] = friend;
        await c.blockFriend(peer.id);
        expect(store.blocked.contains(peer.id), true);
        expect(store.social.pendingContacts[peer.id], 'block');
        await c.unblock(peer.id);
        expect(store.blocked.contains(peer.id), false);
        expect(store.social.pendingContacts[peer.id], 'unblock');
      } finally {
        await c.shutdown();
        c.dispose();
      }
    },
  );
}
