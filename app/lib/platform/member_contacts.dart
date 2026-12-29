import '../core/profile.dart';
import '../core/account.dart' show normalizeUsername;
import '../core/identity.dart';
import '../core/models.dart';
import '../core/store.dart';
import 'online_directory.dart';

/// Directory-authenticated introductions never promote a member to a friend.
/// The public key stays pinned and every received body is still JWS/JWE checked.
class MemberContacts {
  final ChatStore store;
  final DeviceIdentity identity;
  final OnlineDirectory directory;
  final void Function() changed;
  MemberContacts(this.store, this.identity, this.directory, this.changed);

  Future<void> sync() async => _apply(await directory.call('member-sync', {}));
  Future<void> open(
    String peer, {
    String? group,
    String? server,
    bool message = false,
  }) async {
    await _apply(
      await directory.call('member-open', {
        'peer': peer,
        'group': ?group,
        'server': ?server,
        'message': message,
      }),
    );
    if (!store.social.memberContacts.containsKey(peer)) {
      throw const FormatException('Member contact was not verified');
    }
  }

  Future<void> _writes = Future.value();
  Future<void> _apply(Map<String, dynamic> response) {
    final job = _writes.then((_) => _applyNow(response));
    _writes = job.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return job;
  }

  Future<void> _applyNow(Map<String, dynamic> response) async {
    final version = response['version'];
    if (version is! int || version < 0) {
      throw const FormatException('Invalid member contact version');
    }
    if (version < store.social.memberContactVersion) return;
    final rows = response['contacts'];
    if (rows is! List || rows.length > 128) {
      throw const FormatException('Invalid member contacts');
    }
    final staged = <String, Friend>{}, permissions = <String, bool>{};
    for (final row in rows) {
      if (row is! Map ||
          row['identity'] is! String ||
          row['certificate'] is! String ||
          row['dm'] is! bool ||
          row['name'] is! String ||
          row['name'].isEmpty ||
          row['name'].length > 48 ||
          row['identity'] == identity.id ||
          certificateId(row['certificate']) != row['identity']) {
        throw const FormatException('Invalid member identity');
      }
      final id = row['identity'] as String;
      if (permissions.containsKey(id)) {
        throw const FormatException('Duplicate member identity');
      }
      final username = normalizeUsername(row['username'] as String);
      final proof = row['proof'];
      var files = false, controls = false;
      if (proof != null) {
        final payload = verifyDirectoryProof(proof, 'register', id);
        if (payload['username'] != username ||
            payload['capabilities'] is! List) {
          throw const FormatException('Member registration changed');
        }
        files = payload['capabilities'].contains('files-v1');
        controls = payload['capabilities'].contains('communities-v1');
      }
      final known = store.friends[id];
      if (known != null && certificateId(known.certificate) != id) {
        throw const FormatException('Pinned member identity changed');
      }
      if (store.blocked.contains(id)) continue;
      if (known == null) {
        staged[id] =
            Friend(
                id,
                row['name'],
                row['certificate'],
                profile: UserProfile(handle: username),
              )
              ..groupContact = true
              ..supportsFiles = files
              ..supportsChatControls = controls
              ..supportsMailbox = true;
      }
      permissions[id] = row['dm'];
    }
    if (version == store.social.memberContactVersion &&
        staged.isEmpty &&
        permissions.length == store.social.memberContacts.length &&
        permissions.entries.every(
          (e) => store.social.memberContacts[e.key] == e.value,
        )) {
      return;
    }
    final old = Map<String, bool>.of(store.social.memberContacts),
        oldVersion = store.social.memberContactVersion;
    store.social.memberContactVersion = version;
    store.friends.addAll(staged);
    store.social.memberContacts
      ..clear()
      ..addAll(permissions);
    try {
      await store.save();
    } catch (_) {
      store.social.memberContactVersion = oldVersion;
      for (final id in staged.keys) {
        store.friends.remove(id);
      }
      store.social.memberContacts
        ..clear()
        ..addAll(old);
      rethrow;
    }
    changed();
  }
}
