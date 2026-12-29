import 'dart:convert';
import 'dart:io';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';
import '../core/identity.dart';
import '../core/models.dart';
import '../core/relay_invite.dart';
import '../core/store.dart';
import '../core/account.dart';
import '../core/snapshot_writer.dart';
import '../core/profile.dart';
import '../core/social.dart';
import '../core/color_effect.dart';
import '../core/gifs.dart';
import 'account_records.dart';
import '../core/stickers.dart';
import 'vault_journal.dart';
import 'secure_storage.dart';

class EncryptedVault extends MemoryChatStore {
  final FlutterSecureStorage _keys;
  final File _file;
  final SecretKey _storageKey;
  final DeviceIdentity identity;
  late final _journal = VaultJournal(_file, _storageKey, identity.id);
  late final _snapshots =
      SnapshotWriter<({Map<String, dynamic> data, bool checkpoint})>(
        _writeSnapshot,
      );
  bool _erased = false, _checkpointRequested = false;
  void Function()? onSaved;
  EncryptedVault._(this._keys, this._file, this._storageKey, this.identity);

  static Future<bool> hasExistingDatabase() async {
    final directory = await getApplicationSupportDirectory();
    return File(
      '${directory.path}${Platform.pathSeparator}loopchat-v3.enc',
    ).exists();
  }

  static Future<EncryptedVault> open() async {
    const keys = loopSecureStorage;
    final account = LocalAccount(const ProtectedAccountRecords());
    if (await account.inspect() != null) {
      final credentials = await account.remembered();
      if (credentials == null) throw StateError('Log in to open your account.');
      return openAccount(credentials);
    }
    var savedIdentity = await keys.read(key: 'loopchat.identity.v3');
    if (savedIdentity == null) {
      final generated = await compute(
        (_) => DeviceIdentity.generate().toJson(),
        null,
      );
      savedIdentity = jsonEncode(generated);
      await keys.write(key: 'loopchat.identity.v3', value: savedIdentity);
    }
    var key = await keys.read(key: 'loopchat.storage-key.v3');
    if (key == null) {
      key = base64Encode(randomBytes(32));
      await keys.write(key: 'loopchat.storage-key.v3', value: key);
    }
    return openAccount(
      AccountCredentials(
        DeviceIdentity.fromJson(jsonDecode(savedIdentity)),
        base64Decode(key),
      ),
    );
  }

  static Future<EncryptedVault> openAccount(
    AccountCredentials credentials, {
    Directory? supportDirectory,
    bool requireExisting = false,
  }) async {
    const keys = loopSecureStorage;
    final directory =
        supportDirectory ?? await getApplicationSupportDirectory();
    await directory.create(recursive: true);
    final vault = EncryptedVault._(
      keys,
      File('${directory.path}${Platform.pathSeparator}loopchat-v3.enc'),
      SecretKey(credentials.storageKey),
      credentials.identity,
    );
    if (requireExisting && !await vault._file.exists()) {
      throw StateError(
        'Your encrypted account database is missing. No new database or identity has been created. Restore a backup or recover the original file.',
      );
    }
    if (await vault._file.exists()) {
      final data = await vault._journal.read();
      if (data['v'] != 3) throw StateError('Unsupported storage version');
      if (data['experienceVersion'] != '0.25.0') {
        final backup = File('${vault._file.path}.pre-v025-backup');
        if (!await backup.exists()) await vault._file.copy(backup.path);
      }
      if (data['experienceVersion'] == null) {
        // Preserve the exact previous encrypted bytes before an additive update.
        // This backup uses the same protected key; no plaintext export is made.
        final backup = File('${vault._file.path}.pre-v020-backup');
        if (!await backup.exists()) await vault._file.copy(backup.path);
      }
      for (final j in data['friends'] as List) {
        final f = Friend.fromJson(Map<String, dynamic>.from(j));
        vault.friends[f.id] = f;
      }
      vault.blocked.addAll((data['blocked'] as List).cast<String>());
      vault.messages.addAll(
        (data['messages'] as List).map(
          (j) => ChatMessage.fromJson(Map<String, dynamic>.from(j)),
        ),
      );
      for (final j in data['groups'] as List) {
        final g = ChatGroup.fromJson(Map<String, dynamic>.from(j));
        vault.groups[g.id] = g;
      }
      vault.profileName = data['name'] as String;
      if (data['social'] != null) {
        vault.social = SocialState.fromJson(
          Map<String, dynamic>.from(data['social']),
        );
      } else {
        // Existing conversations retain approval when upgrading from V0.0.5.
        for (final id in vault.friends.keys) {
          vault.social.permissions[id] = DmPermission.accepted;
        }
      }
      vault.profile = data['profile'] == null
          ? UserProfile()
          : UserProfile.fromJson(Map<String, dynamic>.from(data['profile']));
      vault.privateNote = data['privateNote'] as String? ?? '';
      vault.gifs = GifLibrary.fromJson(data['gifs']);
      vault.stickers = StickerLibrary.fromJson(data['stickers']);
      vault.themeColor = data['themeColor'] as int? ?? 0xff69dbbd;
      vault.themeEffect = ColorEffect.fromJson(data['themeEffect']);
      vault.lightMode = data['lightMode'] as bool? ?? false;
      vault.autoReconnect = data['autoReconnect'] as bool? ?? true;
      vault.agreementVersion = data['agreementVersion'] as String?;
      vault.agreementAcceptedAt = data['agreementAcceptedAt'] as int?;
      for (final j in (data['relayInvites'] as List? ?? [])) {
        vault.relayInvites.add(
          RelayInvite.fromJson(Map<String, dynamic>.from(j)),
        );
      }
      for (final m in vault.messages.where(
        (m) =>
            m.senderId == vault.identity.id &&
            !m.mailboxUploaded &&
            [Delivery.sent, Delivery.retrying].contains(m.delivery),
      )) {
        m.delivery = Delivery.retrying;
      }
    }
    normalizeTimeline(vault.messages);
    return vault;
  }

  String get storagePath => _file.path;
  @override
  Future<void> save() => _save(checkpoint: false);

  Future<void> _save({required bool checkpoint}) {
    if (_erased) return Future.error(StateError('Account was deleted'));
    _checkpointRequested |= checkpoint;
    // Capture mutable fields now, but leave immutable media bytes binary.
    // Base64, JSON encoding and encryption happen away from the render isolate.
    final snapshot = MediaAsset.captureBinarySnapshot(
      () => {
        'v': 3,
        'experienceVersion': '0.25.0',
        'name': profileName,
        'social': social.toJson(),
        'profile': profile.toJson(),
        'privateNote': privateNote,
        'gifs': gifs.toJson(),
        'stickers': stickers.toJson(),
        'themeColor': themeColor,
        'themeEffect': themeEffect.toJson(),
        'lightMode': lightMode,
        'autoReconnect': autoReconnect,
        'agreementVersion': agreementVersion,
        'agreementAcceptedAt': agreementAcceptedAt,
        'relayInvites': relayInvites.map((invite) => invite.toJson()).toList(),
        'friends': friends.values.map((f) => f.toJson()).toList(),
        'blocked': blocked.toList(),
        'messages': messages.map((m) => m.toJson()).toList(),
        'groups': groups.values.map((g) => g.toJson()).toList(),
      },
    );
    return _snapshots.save((
      data: Map<String, dynamic>.from(freezeVaultValue(snapshot) as Map),
      checkpoint: checkpoint,
    ));
  }

  Future<void> _writeSnapshot(
    ({Map<String, dynamic> data, bool checkpoint}) request,
  ) async {
    final checkpoint = request.checkpoint || _checkpointRequested;
    _checkpointRequested = false;
    await _journal.write(request.data, checkpoint: checkpoint);
    if (!checkpoint) onSaved?.call();
  }

  Future<void> flush() => _snapshots.flush();
  Future<Uint8List> encryptedBackup() async {
    // Export is self-contained; no journal files or new keys are required.
    // The sticky flag survives snapshot coalescing with a concurrent normal save.
    await _save(checkpoint: true);
    if (await _file.length() > 16 * 1024 * 1024) {
      throw StateError(
        'Your account exceeds the 16 MB online backup limit. Local data is safe.',
      );
    }
    return _file.readAsBytes();
  }

  Future<AccountCredentials> migrationCredentials() async =>
      AccountCredentials(identity, await _storageKey.extractBytes());
  static Future<void> removeLegacyKeys() async {
    const keys = loopSecureStorage;
    await keys.delete(key: 'loopchat.identity.v3');
    await keys.delete(key: 'loopchat.storage-key.v3');
  }

  Future<void> eraseLocalData({bool eraseLegacyKeys = true}) async {
    _erased = true;
    await _snapshots.flush();
    await _journal.erase();
    for (final file in [
      _file,
      File('${_file.path}.tmp'),
      File('${_file.path}.pre-v020-backup'),
      File('${_file.path}.pre-v025-backup'),
    ]) {
      if (await file.exists()) await file.delete();
    }
    if (eraseLegacyKeys) await removeLegacyKeys();
    friends.clear();
    messages.clear();
    groups.clear();
    blocked.clear();
    relayInvites.clear();
    profile = UserProfile();
    privateNote = '';
    gifs = GifLibrary();
    stickers = StickerLibrary.empty();
  }

  // Private keys remain in platform-protected storage; there is no plaintext
  // export or reset action in this milestone.
  FlutterSecureStorage get keyStore => _keys;
}
