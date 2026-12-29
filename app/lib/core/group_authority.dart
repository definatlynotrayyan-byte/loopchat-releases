import 'identity.dart';
import 'models.dart';
import 'dart:convert';
import 'package:crypto/crypto.dart' show sha256;
import '../platform/online_directory.dart' show verifyDirectoryProof;

/// The already trusted owner signs stable member identity fingerprints. The
/// service can route ciphertext but cannot substitute another member's key.
class GroupAuthority {
  static final _verifiedProofs = <String, GroupAuthority>{};
  final String id, owner;
  final int revision;
  final List<String> members, admins;
  final Map<String, dynamic> proof;
  GroupAuthority._(
    this.id,
    this.owner,
    this.revision,
    this.members,
    this.admins,
    this.proof,
  );
  static GroupAuthority verify(
    dynamic raw,
    dynamic owner, {
    bool latest = false,
  }) {
    if (owner is ChatGroup) return _forGroup(raw, owner, latest: latest);
    if (owner is! String) {
      throw const FormatException('Invalid authority owner');
    }
    final encoded = jsonEncode(raw);
    if (encoded.length > 65536) {
      throw const FormatException('Group authority is too large');
    }
    final key = '$owner:${sha256.convert(utf8.encode(encoded))}';
    final cached = _verifiedProofs.remove(key);
    if (cached != null) {
      _verifiedProofs[key] = cached;
      return cached;
    }
    final result = _verify(raw, owner);
    _verifiedProofs[key] = result;
    while (_verifiedProofs.length > 32) {
      _verifiedProofs.remove(_verifiedProofs.keys.first);
    }
    return result;
  }

  static GroupAuthority _verify(dynamic raw, String owner) {
    if (raw is Map && raw.containsKey('root')) return _transitions(raw, owner);
    final data = verifyDirectoryProof(raw, 'group-set', owner);
    if (data.length != 5 ||
        data['id'] is! String ||
        !RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(data['id']) ||
        data['owner'] != owner ||
        data['revision'] is! int ||
        data['revision'] < 1 ||
        data['revision'] > 2147483647 ||
        data['members'] is! List ||
        data['members'].length < 1 ||
        data['members'].length > 16 ||
        data['members'].any(
          (m) => m is! String || !RegExp(r'^[a-f0-9]{64}$').hasMatch(m),
        ) ||
        data['members'].toSet().length != data['members'].length ||
        !data['members'].contains(owner) ||
        data['admins'] is! List ||
        data['admins'].toSet().length != data['admins'].length ||
        data['admins'].any((m) => m == owner || !data['members'].contains(m))) {
      throw const FormatException('Invalid signed group authority');
    }
    return GroupAuthority._(
      data['id'],
      owner,
      data['revision'],
      List<String>.from(data['members']),
      List<String>.from(data['admins']),
      Map<String, dynamic>.from(raw),
    );
  }

  static bool _same(List<String> a, List<String> b) {
    final x = a.toList()..sort(), y = b.toList()..sort();
    return x.join(',') == y.join(',');
  }

  static GroupAuthority _forGroup(
    dynamic raw,
    ChatGroup known, {
    required bool latest,
  }) {
    final roots = {
      known.ownerId,
      if (known.authorityRootOwner != null) known.authorityRootOwner!,
      ...known.authorityOwners,
    };
    GroupAuthority? result;
    String? signer;
    for (final root in roots) {
      try {
        result = verify(raw, root);
        signer = root;
        break;
      } on FormatException {
        /* Try another previously verified owner root. */
      }
    }
    if (result == null || result.id != known.id) {
      throw const FormatException('Untrusted group authority');
    }
    if (latest && known.authorityProof != null) {
      final prior = verify(known.authorityProof, known);
      final base = raw is Map && raw.containsKey('root') ? raw['root'] : raw;
      final initial = verify(base, signer!);
      if (initial.revision > prior.revision) {
        if (initial.owner != known.ownerId) {
          throw const FormatException(
            'A former owner cannot replace current permissions',
          );
        }
      } else {
        final count = prior.revision - initial.revision;
        if (count > 0 &&
            (raw['changes'] is! List || raw['changes'].length < count)) {
          throw const FormatException('Missing known permission history');
        }
        final anchor = count == 0
            ? initial
            : verify({
                'root': base,
                'changes': (raw['changes'] as List).sublist(0, count),
              }, signer);
        if (anchor.owner != prior.owner ||
            !_same(anchor.members, prior.members) ||
            !_same(anchor.admins, prior.admins)) {
          throw const FormatException('Group permission history diverged');
        }
      }
    }
    return result;
  }

  static GroupAuthority _transitions(Map raw, String rootOwner) {
    if (raw.length != 2 ||
        raw['changes'] is! List ||
        raw['changes'].isEmpty ||
        raw['changes'].length > 16) {
      throw const FormatException('Invalid permission chain');
    }
    var state = verify(raw['root'], rootOwner);
    for (final proof in raw['changes']) {
      if (proof is! Map || proof['certificate'] is! String) {
        throw const FormatException('Invalid group signer');
      }
      final actor = certificateId(proof['certificate']);
      final data = verifyDirectoryProof(proof, 'group-change', actor);
      if (data.keys.any(
            (k) => !['id', 'revision', 'action', 'member'].contains(k),
          ) ||
          data['id'] != state.id ||
          data['revision'] != state.revision + 1 ||
          !state.members.contains(actor)) {
        throw const FormatException('Invalid group transition');
      }
      final owner = state.owner == actor,
          admin = state.admins.contains(actor),
          target = data['member'];
      final members = state.members.toList(), admins = state.admins.toList();
      var nextOwner = state.owner;
      switch (data['action']) {
        case 'leave':
          if (owner || target != null && target != actor) {
            throw const FormatException('Unauthorized departure');
          }
          members.remove(actor);
          admins.remove(actor);
        case 'delete':
          if (!owner) {
            throw const FormatException('Unauthorized group deletion');
          }
          members.clear();
          admins.clear();
        case 'remove':
        case 'ban':
          if (target == state.owner ||
              !members.contains(target) ||
              !owner && (!admin || admins.contains(target))) {
            throw const FormatException('Unauthorized member removal');
          }
          members.remove(target);
          admins.remove(target);
        case 'unban':
        case 'promote':
        case 'demote':
        case 'transfer':
          if (!owner ||
              target is! String ||
              !RegExp(r'^[a-f0-9]{64}$').hasMatch(target) ||
              target == state.owner) {
            throw const FormatException('Unauthorized role change');
          }
          if (data['action'] != 'unban' && !members.contains(target)) {
            throw const FormatException('Unknown member');
          }
          if (data['action'] == 'promote' && !admins.contains(target)) {
            admins.add(target);
          }
          if (data['action'] == 'demote') admins.remove(target);
          if (data['action'] == 'transfer') {
            nextOwner = target;
            admins.remove(target);
          }
        default:
          throw const FormatException('Unknown group action');
      }
      state = GroupAuthority._(
        state.id,
        nextOwner,
        data['revision'],
        members,
        admins,
        Map<String, dynamic>.from(raw),
      );
    }
    return state;
  }

  static String checkedCertificate(String expected, dynamic certificate) {
    if (certificate is! String ||
        certificate.length > 8192 ||
        certificateId(certificate) != expected) {
      throw const FormatException('Group member identity changed');
    }
    return certificate;
  }
}
