import 'models.dart';
import 'store.dart';

/// Removal is monotonic for a group ID. Rejoining uses a new group invitation;
/// an older, correctly signed queued message cannot restore revoked members.
class GroupMembership {
  static ChatGroup resolve(ChatStore store, ChatGroup incoming) {
    final existing = store.groups[incoming.id];
    final removed = store.social.removedGroupMembers[incoming.id] ?? {};
    if (incoming.members.any(removed.contains)) {
      if (existing == null) {
        throw const FormatException('Revoked group snapshot');
      }
      return existing;
    }
    return incoming;
  }

  static void record(ChatStore store, ChatGroup? old, ChatGroup current) {
    if (old == null) return;
    final removed = old.members
        .where((id) => !current.members.contains(id))
        .toSet();
    if (removed.isEmpty) return;
    if (store.social.removedGroupMembers.length >= 100 &&
        !store.social.removedGroupMembers.containsKey(current.id)) {
      throw const FormatException('Group removal history limit reached');
    }
    final history = store.social.removedGroupMembers.putIfAbsent(
      current.id,
      () => {},
    );
    if (history.union(removed).length > 16) {
      throw const FormatException('Group removal limit reached');
    }
    history.addAll(removed);
  }
}
