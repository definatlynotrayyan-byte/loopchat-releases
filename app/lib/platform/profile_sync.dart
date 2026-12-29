import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import '../core/identity.dart';
import '../core/mailbox_crypto.dart';
import '../core/models.dart';
import '../core/profile.dart';
import '../core/store.dart';
import 'online_directory.dart';

const _profileLimit = 16 * 1024 * 1024, _profileChunk = 32768;
Object? _encodeMedia(Object? value) {
  if (value is Uint8List) return base64Encode(value);
  if (value is Map) {
    return value.map((key, item) => MapEntry(key, _encodeMedia(item)));
  }
  if (value is List) return value.map(_encodeMedia).toList();
  return value;
}

Future<String> _sealProfile(Map<String, dynamic> input) => MailboxCrypto.seal(
  input['identity'] as DeviceIdentity,
  input['certificate'] as String,
  Map<String, dynamic>.from(_encodeMedia(input['payload']) as Map),
  maximumBytes: _profileLimit,
  background: false,
);
Future<Map<String, dynamic>> _openProfile(Map<String, dynamic> input) async {
  final payload = await MailboxCrypto.open(
    input['identity'] as DeviceIdentity,
    input['certificate'] as String,
    input['envelope'] as String,
    maximumBytes: _profileLimit,
    background: false,
  );
  if (payload['type'] != 'profile' ||
      payload['id'] != input['id'] ||
      payload['version'] != input['version'] ||
      payload['from'] != input['peer'] ||
      payload['name'] is! String ||
      payload['name'].isEmpty ||
      payload['name'].length > 48) {
    throw const FormatException('Invalid signed profile');
  }
  return {
    'name': payload['name'],
    'profile': UserProfile.fromJson(
      Map<String, dynamic>.from(payload['profile']),
    ),
  };
}

/// Latest signed, recipient-encrypted profile is retained separately from chat
/// mail. Reading it neither fabricates a message nor changes unread receipts.
class ProfileSync {
  final ChatStore store;
  final DeviceIdentity identity;
  final OnlineDirectory directory;
  final void Function() changed;
  final Future<Directory> Function() root;
  final Map<String, DateTime> _checked = {};
  Future<void>? _running;
  final Set<String> _pendingPeers = {};
  bool _generalRequested = false;
  bool _closed = false;
  ProfileSync(
    this.store,
    this.identity,
    this.directory, {
    required this.changed,
    Future<Directory> Function()? root,
  }) : root = root ?? (() => getApplicationSupportDirectory());
  Future<void> close() async {
    _closed = true;
    try {
      await _running;
    } catch (_) {
      // Sync callers already receive/report failures. Closing a failed network
      // operation must not prevent saving the vault and shutting down safely.
    }
  }

  Future<void> sync({String? peer}) {
    if (_closed) return Future.value();
    if (peer == null) {
      _generalRequested = true;
    } else {
      _pendingPeers.add(peer);
    }
    return _running ??= _drain().whenComplete(() => _running = null);
  }

  Future<void> _drain() async {
    while (!_closed && (_generalRequested || _pendingPeers.isNotEmpty)) {
      if (_pendingPeers.isNotEmpty) {
        final peer = _pendingPeers.first;
        _pendingPeers.remove(peer);
        await _sync(peer);
      } else {
        _generalRequested = false;
        await _sync(null);
      }
    }
  }

  Future<File> _file(String peer, String id) async {
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(peer) ||
        !RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(id)) {
      throw const FormatException('Invalid profile cache identity');
    }
    final base = await root(),
        folder = await Directory(
          '${base.path}${Platform.pathSeparator}profile-ciphertext',
        ).create(recursive: true);
    return File(
      '${folder.path}${Platform.pathSeparator}${identity.id}-$peer-$id.jwe',
    );
  }

  Future<void> _delete(File file) async {
    if (await FileSystemEntity.type(file.path, followLinks: false) ==
            FileSystemEntityType.file &&
        file.absolute.parent.path.endsWith(
          '${Platform.pathSeparator}profile-ciphertext',
        )) {
      await file.delete();
    }
  }

  Future<void> _sync(String? requested) async {
    final friends =
        store.friends.values
            .where(
              (f) =>
                  (!f.groupContact ||
                      store.social.memberContacts.containsKey(f.id)) &&
                  !store.blocked.contains(f.id) &&
                  (requested == null || requested == f.id),
            )
            .toList()
          ..sort(
            (a, b) => (_checked[a.id]?.millisecondsSinceEpoch ?? 0).compareTo(
              _checked[b.id]?.millisecondsSinceEpoch ?? 0,
            ),
          );
    final metadata = store.profile.metadata(
      includeBackground: true,
      includeAppearance: true,
      includeRichAppearance: true,
      includeStatus: true,
    );
    final name =
        store.profileName == 'LoopChat user' || store.profileName.trim().isEmpty
        ? store.profile.handle
        : store.profileName;
    final sourceHash = sha256
        .convert(utf8.encode(jsonEncode({'name': name, 'profile': metadata})))
        .toString();
    var uploads = 0;
    for (final friend in friends) {
      if (_closed) return;
      if (name.isNotEmpty &&
          friend.profileSync['published'] != sourceHash &&
          uploads++ < 1) {
        try {
          await _publish(friend, name, sourceHash);
        } on OnlineServiceException catch (error) {
          if (![400, 403, 404, 409, 429, 507].contains(error.status)) rethrow;
          if (error.status == 409) {
            friend.profileSync.remove('outId');
            await store.save();
          }
        }
      }
    }
    var downloads = 0;
    for (final friend in friends) {
      if (_closed) return;
      if (requested == null &&
          _checked[friend.id] != null &&
          DateTime.now().difference(_checked[friend.id]!).inSeconds < 30) {
        continue;
      }
      if (downloads++ >= 2) break;
      try {
        await _receive(friend);
        _checked[friend.id] = DateTime.now();
      } on OnlineServiceException catch (error) {
        if (![400, 403, 404, 409, 429].contains(error.status)) rethrow;
        _checked[friend.id] = DateTime.now();
      }
    }
  }

  Future<void> _publish(Friend friend, String name, String sourceHash) async {
    final state = friend.profileSync;
    var id = state['outId'] as String?;
    File? file = id == null ? null : await _file(friend.id, id);
    if (id == null || state['outHash'] != sourceHash || !await file!.exists()) {
      final previous = file;
      id = randomId();
      file = await _file(friend.id, id);
      final version = math.max(
        DateTime.now().millisecondsSinceEpoch,
        (state['outVersion'] as int? ?? 0) + 1,
      );
      final profile = MediaAsset.captureBinarySnapshot(
        () => store.profile.toJson(),
      );
      final envelope = await compute(_sealProfile, {
        'identity': identity,
        'certificate': friend.certificate,
        'payload': {
          'id': id,
          'type': 'profile',
          'version': version,
          'name': name,
          'profile': profile,
        },
      });
      if (_closed) return;
      await file.writeAsString(envelope, flush: true);
      state.addAll({'outId': id, 'outVersion': version, 'outHash': sourceHash});
      await store.save();
      if (previous != null) await _delete(previous);
    }
    final envelope = await file.readAsString();
    final opened = await directory.call('profile-open', {
      'peer': friend.id,
      'id': id,
      'version': state['outVersion'],
      'bytes': envelope.length,
      'hash': sha256.convert(utf8.encode(envelope)).toString(),
    });
    final total = (envelope.length + _profileChunk - 1) ~/ _profileChunk,
        start = opened['next'];
    if (start is! int ||
        start < 0 ||
        start > total ||
        opened['complete'] is! bool) {
      throw const FormatException('Invalid profile resume state');
    }
    if (opened['complete'] != true) {
      for (var index = start; index < total; index++) {
        if (_closed) return;
        final part = envelope.substring(
          index * _profileChunk,
          math.min(envelope.length, (index + 1) * _profileChunk),
        );
        final accepted = await directory.call('profile-put', {
          'peer': friend.id,
          'id': id,
          'index': index,
          'data': part,
        });
        if (accepted['next'] != index + 1) {
          throw const FormatException('Invalid profile acknowledgement');
        }
        await Future<void>.delayed(Duration.zero);
      }
      if ((await directory.call('profile-commit', {
            'peer': friend.id,
            'id': id,
          }))['ok'] !=
          true) {
        throw const FormatException('Profile commit failed');
      }
    }
    final old = state['published'];
    state['published'] = sourceHash;
    try {
      await store.save();
    } catch (_) {
      old == null ? state.remove('published') : state['published'] = old;
      rethrow;
    }
    await _delete(file);
  }

  Future<void> _receive(Friend friend) async {
    final head = await directory.call('profile-get', {'peer': friend.id});
    if (head['id'] is! String ||
        !RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(head['id']) ||
        head['version'] is! int ||
        head['bytes'] is! int ||
        head['bytes'] < 1 ||
        head['bytes'] > _profileLimit ||
        head['next'] != (head['bytes'] + _profileChunk - 1) ~/ _profileChunk ||
        head['hash'] is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(head['hash'])) {
      throw const FormatException('Invalid encrypted profile head');
    }
    if (head['version'] <= (friend.profileSync['received'] as int? ?? 0)) {
      return;
    }
    final parts = <String>[];
    for (var index = 0; index < head['next']; index++) {
      if (_closed) return;
      final part = (await directory.call('profile-get', {
        'peer': friend.id,
        'id': head['id'],
        'index': index,
      }))['data'];
      if (part is! String ||
          part.length !=
              math.min(_profileChunk, head['bytes'] - index * _profileChunk)) {
        throw const FormatException('Invalid encrypted profile chunk');
      }
      parts.add(part);
    }
    final envelope = parts.join();
    if (sha256.convert(utf8.encode(envelope)).toString() != head['hash']) {
      throw const FormatException('Profile ciphertext changed');
    }
    final decoded = await compute(_openProfile, {
      'identity': identity,
      'certificate': friend.certificate,
      'peer': friend.id,
      'id': head['id'],
      'version': head['version'],
      'envelope': envelope,
    });
    if (_closed || store.blocked.contains(friend.id)) return;
    final oldProfile = friend.profile,
        oldName = friend.name,
        oldVersion = friend.profileSync['received'];
    if ((decoded['profile'] as UserProfile).remoteBanner case final banner?) {
      if (banner.owner != friend.id) {
        throw const FormatException('Banner identity mismatch');
      }
    }
    friend.profile = decoded['profile'] as UserProfile;
    friend.name = decoded['name'];
    friend.profileSync['received'] = head['version'];
    try {
      await store.save();
    } catch (_) {
      friend.profile = oldProfile;
      friend.name = oldName;
      oldVersion == null
          ? friend.profileSync.remove('received')
          : friend.profileSync['received'] = oldVersion;
      rethrow;
    }
    changed();
  }
}
