import '../core/models.dart';
import '../core/store.dart';
import '../core/identity.dart';
import '../core/group_authority.dart';
import '../core/profile.dart';
import 'online_directory.dart';
import 'dart:convert';

/// Group-authorized pins permit only messages in a signed group. They are not
/// an approval for direct messages or a bypass of the Add Friend workflow.
class GroupDirectory {
  final ChatStore store;
  final DeviceIdentity identity;
  final OnlineDirectory directory;
  final Map<String, int> _checked = {};
  GroupDirectory(this.store, this.identity, this.directory);
  static bool _same(List<String> a, List<String> b) =>
      a.length == b.length &&
      List.generate(a.length, (i) => a[i] == b[i]).every((v) => v);
  Future<void> ensureOwned({String? only}) async {
    for (final group
        in store.groups.values
            .where(
              (g) =>
                  g.ownerId == identity.id &&
                  !g.deleted &&
                  (only == null || g.id == only),
            )
            .toList()) {
      if (!group.members.contains(identity.id)) {
        // Older clients incorrectly treated an unpublished legacy group as a
        // removal. Repair only after an authenticated absence or valid proof.
        try {
          await load(group.id, force: true);
        } on OnlineServiceException catch (error) {
          if (error.status != 404) continue;
        }
        if (group.deleted ||
            group.ownerId != identity.id ||
            !group.members.contains(identity.id)) {
          continue;
        }
      }
      final members = group.members.toList()..sort(),
          admins = group.admins.toList()..sort();
      final prior = group.authorityProof == null
          ? null
          : GroupAuthority.verify(group.authorityProof, group);
      if (prior != null &&
          !group.authorityProof!.containsKey('root') &&
          _same(members, prior.members) &&
          _same(admins, prior.admins)) {
        continue;
      }
      try {
        final result = await directory.call('group-set', {
          'id': group.id,
          'owner': identity.id,
          'members': members,
          'admins': admins,
          'revision': group.authorityRevision + 1,
        });
        final authority = GroupAuthority.verify(result['proof'], identity.id);
        final oldRoot = group.authorityRootOwner;
        final oldProof = group.authorityProof,
            oldRevision = group.authorityRevision;
        final oldMembers = group.members.toList();
        group.members
          ..clear()
          ..addAll(authority.members);
        group.authorityProof = authority.proof;
        group.authorityRootOwner = identity.id;
        group.authorityRevision = authority.revision;
        try {
          await store.save();
        } catch (_) {
          group.authorityProof = oldProof;
          group.authorityRootOwner = oldRoot;
          group.authorityRevision = oldRevision;
          group.members
            ..clear()
            ..addAll(oldMembers);
          rethrow;
        }
      } on OnlineServiceException catch (error) {
        if (error.status == 409) {
          // A restored owner vault may have an older revision. Refresh the
          // authority while preserving the owner's pending membership edit.
          await load(group.id, force: true);
          // A stale restored vault must not undo a newer ban or role change.
          // The refreshed server-confirmed roster wins; the user can retry.
        } else if (![400, 403, 404, 426, 429].contains(error.status)) {
          rethrow;
        }
      }
    }
  }

  Future<void> load(String id, {bool force = false}) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!force && now - (_checked[id] ?? 0) < 10000) return;
    Map<String, dynamic> response;
    try {
      response = await directory.call('group-get', {'id': id});
    } on OnlineServiceException catch (error) {
      if ([403, 404, 410].contains(error.status) && store.groups[id] != null) {
        final group = store.groups[id]!;
        final old = group.members.toList();
        final wasDeleted = group.deleted;
        if (error.status == 404 &&
            group.ownerId == identity.id &&
            !group.deleted) {
          // No server group exists: a locally pinned legacy owner cannot have
          // been removed by a server-side role transition.
          if (!group.members.contains(identity.id)) {
            group.members.insert(0, identity.id);
          }
        } else if (error.status == 410) {
          group.deleted = true;
          group.members.remove(identity.id);
        } else if (error.status == 403 &&
            group.authorityProof != null &&
            group.ownerId != identity.id) {
          group.members.remove(identity.id);
        }
        if (_same(old, group.members) && wasDeleted == group.deleted) rethrow;
        try {
          await store.save();
        } catch (_) {
          group.members
            ..clear()
            ..addAll(old);
          group.deleted = wasDeleted;
          rethrow;
        }
      }
      rethrow;
    }
    final raw = response['proof'];
    if (raw is! Map || (raw['payload'] is! String && raw['root'] is! Map)) {
      throw const FormatException('Missing group authority');
    }
    final known = store.groups[id],
        owner =
            known?.ownerId ??
            certificateId((raw['root'] ?? raw)['certificate'] as String);
    final ownerFriend = store.friends[owner];
    if (known == null &&
        owner != identity.id &&
        (ownerFriend == null ||
            ownerFriend.groupContact && known == null ||
            store.blocked.contains(owner))) {
      throw const FormatException(
        'A group must be introduced by an approved owner',
      );
    }
    final authority = GroupAuthority.verify(raw, known ?? owner, latest: true);
    final rootOwner = certificateId(
      (raw['root'] ?? raw)['certificate'] as String,
    );
    if (authority.id != id ||
        !authority.members.contains(identity.id) ||
        authority.revision < (known?.authorityRevision ?? 0)) {
      throw const FormatException(
        'Group identity, membership or revision changed',
      );
    }
    final certificates = response['certificates'];
    if (certificates is! Map || certificates.length > 16) {
      throw const FormatException('Invalid member certificates');
    }
    final additions = <String, Friend>{};
    for (final member in authority.members) {
      final certificate = GroupAuthority.checkedCertificate(
        member,
        certificates[member],
      );
      if (member == identity.id) continue;
      final previous = store.friends[member];
      if (previous != null && certificateId(previous.certificate) != member) {
        throw const FormatException('Pinned group identity changed');
      }
      if (previous == null) {
        final registration = (response['registrations'] as Map?)?[member];
        final claim = registration == null
            ? null
            : verifyDirectoryProof(registration, 'register', member);
        final name = claim?['username'] is String
            ? claim!['username'] as String
            : 'Group member ${member.substring(0, 6)}';
        additions[member] =
            Friend(
                member,
                name,
                certificate,
                profile: UserProfile(
                  handle: claim?['username'] is String
                      ? claim!['username'] as String
                      : '',
                ),
              )
              ..groupContact = true
              ..supportsMailbox = true
              ..supportsChatControls = true
              ..supportsFiles =
                  (claim?['capabilities'] as List?)?.contains('files-v1') ??
                  false;
      }
    }
    final group =
        known ??
        ChatGroup(id, owner, 'Group conversation', authority.members.toList());
    if (known != null &&
        additions.isEmpty &&
        known.ownerId == authority.owner &&
        known.authorityRevision == authority.revision &&
        _same(known.members, authority.members) &&
        known.admins.length == authority.admins.length &&
        known.admins.containsAll(authority.admins) &&
        known.banned.length == (response['banned'] as List? ?? []).length &&
        known.banned.containsAll(List<String>.from(response['banned'] ?? [])) &&
        jsonEncode(known.authorityProof) == jsonEncode(raw)) {
      _checked[id] = now;
      return;
    }
    final oldMembers = group.members.toList(),
        oldOwner = group.ownerId,
        oldRoot = group.authorityRootOwner,
        oldBanned = group.banned.toSet(),
        oldOwners = group.authorityOwners.toSet(),
        oldAdmins = group.admins.toSet(),
        oldRevision = group.authorityRevision,
        oldProof = group.authorityProof;
    group.members
      ..clear()
      ..addAll(authority.members);
    group.admins
      ..clear()
      ..addAll(authority.admins);
    group.authorityRevision = authority.revision;
    group.authorityProof = authority.proof;
    group.ownerId = authority.owner;
    group.authorityOwners.addAll({oldOwner, authority.owner, rootOwner});
    group.authorityRootOwner = rootOwner;
    group.banned
      ..clear()
      ..addAll(List<String>.from(response['banned'] ?? []));
    store.groups[id] = group;
    store.friends.addAll(additions);
    try {
      await store.save();
    } catch (_) {
      for (final member in additions.keys) {
        store.friends.remove(member);
      }
      if (known == null) {
        store.groups.remove(id);
      } else {
        group.members
          ..clear()
          ..addAll(oldMembers);
        group.admins
          ..clear()
          ..addAll(oldAdmins);
        group.authorityRevision = oldRevision;
        group.authorityProof = oldProof;
        group.ownerId = oldOwner;
        group.authorityOwners
          ..clear()
          ..addAll(oldOwners);
        group.authorityRootOwner = oldRoot;
        group.banned
          ..clear()
          ..addAll(oldBanned);
      }
      rethrow;
    }
    _checked[id] = now;
  }

  Future<void> change(String id, String action, {String? member}) async {
    try {
      await load(id, force: true);
    } on OnlineServiceException catch (error) {
      final group = store.groups[id];
      if (error.status == 410 &&
          action == 'delete' &&
          group?.ownerId == identity.id) {
        return;
      }
      if (error.status != 404 || group?.ownerId != identity.id) rethrow;
      if (action == 'delete') {
        // Bootstrap retirement of an unpublished legacy group without requiring
        // every old peer to be registered/upgraded. Revision 1 cannot replace an
        // existing group; the service still verifies the authenticated owner.
        await directory.call('group-set', {
          'id': id,
          'owner': identity.id,
          'members': [identity.id],
          'admins': <String>[],
          'revision': 1,
        });
        await directory.call('group-change', {
          'id': id,
          'revision': 2,
          'action': 'delete',
        });
        return;
      } else {
        await ensureOwned(only: id);
      }
      await load(id, force: true);
    }
    final group = store.groups[id]!;
    await directory.call('group-change', {
      'id': id,
      'revision': group.authorityRevision + 1,
      'action': action,
      'member': ?member,
    });
    if (action != 'leave' && action != 'delete') {
      await load(id, force: true);
      // A current owner signs a compact checkpoint to bound proof sizes.
      if (store.groups[id]?.ownerId == identity.id) await ensureOwned();
    }
  }

  Future<void> addMembers(String id, Set<String> additions) async {
    try {
      await load(id, force: true);
    } on OnlineServiceException catch (error) {
      if (error.status != 404 || store.groups[id]?.ownerId != identity.id) {
        rethrow;
      }
      await ensureOwned(only: id);
      await load(id, force: true);
    }
    final group = store.groups[id]!;
    if (group.ownerId != identity.id) {
      throw StateError('Only the owner can invite members.');
    }
    final result = await directory.call('group-set', {
      'id': id,
      'owner': identity.id,
      'members': {...group.members, ...additions}.toList()..sort(),
      'admins': group.admins.toList()..sort(),
      'revision': group.authorityRevision + 1,
    });
    GroupAuthority.verify(result['proof'], identity.id);
    await load(id, force: true);
  }

  Future<void> refreshKnown() async {
    final groups = store.groups.values
        .where((g) => g.members.contains(identity.id))
        .toList();
    if (groups.isEmpty) return;
    // Rotate a bounded batch so a large workspace cannot starve text or hit
    // the directory's request quota just by sitting idle.
    for (final group in List.generate(
      groups.length.clamp(0, 4),
      (i) => groups[(_cursor + i) % groups.length],
    )) {
      if (!group.members.contains(identity.id)) continue;
      try {
        await load(group.id);
      } on OnlineServiceException catch (error) {
        if (![400, 403, 404, 409, 426, 429].contains(error.status)) rethrow;
      }
    }
    _cursor = (_cursor + 4) % groups.length;
  }

  int _cursor = 0;
}
