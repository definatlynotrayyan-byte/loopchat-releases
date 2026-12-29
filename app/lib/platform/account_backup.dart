import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';
import '../core/account.dart';
import '../core/identity.dart';
import 'online_directory.dart';
import 'vault.dart';

class AccountBackup {
  final LocalAccount account;
  final EncryptedVault vault;
  final OnlineDirectory directory;
  final String Function() username;
  final bool Function() allowed;
  final void Function(String) status;
  final void Function(AccountSyncState)? stateChanged;
  Timer? _timer;
  Future<void>? _running;
  bool _saveAgain = false;
  String? _lastRevision;
  Future<void>? _passwordChange;
  bool _closed = false;
  AccountBackup(
    this.account,
    this.vault,
    this.directory, {
    required this.username,
    required this.allowed,
    required this.status,
    this.stateChanged,
  }) {
    vault.onSaved = schedule;
  }
  Future<void> start() async {
    if (_closed) return;
    await save();
  }

  void _report(AccountSyncState state, String message) {
    stateChanged?.call(state);
    status(message);
  }

  void schedule() {
    if (_closed || _timer != null) return;
    // Coalesce messages and profile edits; never upload on every keystroke.
    _timer = Timer(const Duration(seconds: 30), () {
      _timer = null;
      unawaited(save().catchError((Object _) {}));
    });
  }

  Future<void> save() {
    if (_passwordChange case final change?) return change.then((_) => save());
    return _saveNow();
  }

  Future<void> _saveNow() {
    if (_running case final active?) {
      _saveAgain = true;
      return active;
    }
    return _running = () async {
      do {
        _saveAgain = false;
        await _save();
      } while (_saveAgain && !_closed);
    }().whenComplete(() => _running = null);
  }

  Future<void> _save() async {
    if (_closed) return;
    if (!allowed()) {
      _report(
        AccountSyncState.consent,
        'Accept the usage agreement to save your account online',
      );
      return;
    }
    try {
      final config = await account.recoveryConfiguration();
      if (config?['enabled'] != true) {
        _report(
          AccountSyncState.needsPassword,
          'Finish setting up sign-in · your account is saved on this device',
        );
        return;
      }
      final record = LocalAccount.backupRecord((await account.inspect())!);
      final bytes = await vault.encryptedBackup();
      final digest = sha256.convert(bytes).toString();
      // Password changes must upload even if the encrypted chats did not change.
      final revision = sha256
          .convert(
            utf8.encode(
              jsonEncode({
                'hash': digest,
                'record': record,
                'authHash': config!['authHash'],
              }),
            ),
          )
          .toString();
      if (revision == _lastRevision) return;
      _report(AccountSyncState.saving, 'Saving your encrypted account…');
      await directory.register(username());
      // Keep the same upload ID across temporary failures and app restarts.
      final id = config['pendingHash'] == digest
          ? config['pendingId'] as String
          : randomId();
      config.addAll({'pendingHash': digest, 'pendingId': id});
      await account.records.write(LocalAccount.backupKey, jsonEncode(config));
      final result = await directory.call('account-open', {
        'id': id,
        'bytes': bytes.length,
        'hash': digest,
        'record': record,
        'authHash': config['authHash'],
      });
      final next = result['next'];
      if (next is! int || next < 0 || next > (bytes.length + 65535) ~/ 65536) {
        throw const FormatException('Invalid backup offset');
      }
      if (result['complete'] != true) {
        for (var index = next; index * 65536 < bytes.length; index++) {
          if (_closed) return;
          final start = index * 65536,
              end = (start + 65536).clamp(0, bytes.length);
          await directory.call('account-put', {
            'id': id,
            'index': index,
            'data': base64Encode(Uint8List.sublistView(bytes, start, end)),
          });
        }
      }
      final committed = await directory.call('account-commit', {'id': id});
      if (committed['ok'] != true || committed['savedAt'] is! int) {
        throw const FormatException('Backup was not acknowledged');
      }
      config['savedAt'] = committed['savedAt'];
      config.remove('pendingHash');
      config.remove('pendingId');
      await account.records.write(LocalAccount.backupKey, jsonEncode(config));
      _lastRevision = revision;
      _report(
        AccountSyncState.saved,
        'Account saved online · @${username()} · ${DateTime.fromMillisecondsSinceEpoch(committed['savedAt']).toLocal()}',
      );
    } catch (_) {
      _report(
        AccountSyncState.retrying,
        'Account sync waiting to retry · saved data on this device is safe',
      );
      schedule();
      rethrow;
    }
  }

  Future<void> enable(String password) async {
    if (!allowed()) throw StateError('Accept the usage agreement first');
    await account.enableBackup(password);
    await vault.save();
    await save();
  }

  Future<void> setPassword(String password) {
    if (_closed) throw StateError('Open your signed-in account first.');
    if (!allowed()) throw StateError('Accept the usage agreement first');
    if (_passwordChange != null) {
      throw StateError('Your password is already being saved.');
    }
    return _passwordChange = () async {
      // Drain the previous upload before changing its credential metadata.
      try {
        await _running;
      } catch (_) {}
      if (_closed) throw StateError('Open your signed-in account first.');
      await account.setPasswordFromSession(
        password,
        currentSession: await vault.migrationCredentials(),
      );
      await vault.save();
      await _saveNow();
    }().whenComplete(() => _passwordChange = null);
  }

  Future<void> close() async {
    _closed = true;
    _timer?.cancel();
    vault.onSaved = null;
    try {
      await _passwordChange;
      await _running;
    } catch (_) {}
    directory.close();
  }

  static Future<AccountCredentials> restore(
    LocalAccount account,
    String address,
    String username,
    String password, {
    Directory? supportDirectory,
  }) async {
    if (await account.inspect() != null) {
      throw StateError('An account is already saved here.');
    }
    username = normalizeUsername(username);
    final lookup = OnlineDirectory(DeviceIdentity('', ''), address);
    late Map<String, dynamic> response;
    late String token;
    try {
      final info = await lookup.accountLoginCall('account-info', {
        'username': username,
      });
      if (info['kdf'] != 'argon2id-19MiB-t2-p1' || info['salt'] is! String) {
        throw const FormatException('Unsupported login format');
      }
      token = await LocalAccount.loginToken(password, info['salt']);
      response = await lookup.accountLoginCall('account-login', {
        'username': username,
        'token': token,
      });
    } finally {
      lookup.close();
    }
    final record = LocalAccount.backupRecord(
      Map<String, dynamic>.from(response['record'] as Map),
    );
    final credentials = await LocalAccount.unlockBackup(
      record,
      password,
      response['certificate'] as String,
    );
    if (credentials.identity.id != response['identity']) {
      throw const FormatException('Account identity mismatch');
    }
    final remote = OnlineDirectory(credentials.identity, address);
    final root = supportDirectory ?? await getApplicationSupportDirectory();
    final staging = Directory(
      '${root.path}${Platform.pathSeparator}restore-${randomId()}',
    );
    await staging.create(recursive: true);
    final stagedFile = File(
      '${staging.path}${Platform.pathSeparator}loopchat-v3.enc',
    );
    try {
      await remote.register(username);
      final head = await remote.call('account-get', {}), size = 0;
      final count = head['bytes'];
      if (count is! int ||
          count < 28 ||
          count > 16 * 1024 * 1024 ||
          head['hash'] is! String ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(head['hash'])) {
        throw const FormatException('Invalid backup size');
      }
      var received = size;
      final sink = stagedFile.openWrite();
      try {
        for (var index = 0; received < count; index++) {
          final part = await remote.call('account-get', {
            'id': head['id'],
            'index': index,
          });
          final bytes = base64Decode(part['data'] as String);
          if (bytes.length != (count - received).clamp(0, 65536)) {
            throw const FormatException('Invalid backup part');
          }
          sink.add(bytes);
          received += bytes.length;
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      if ((await sha256.bind(stagedFile.openRead()).first).toString() !=
          head['hash']) {
        throw const FormatException('Backup checksum mismatch');
      }
      // Parse and authenticate the entire vault before modifying local data.
      await EncryptedVault.openAccount(credentials, supportDirectory: staging);
      final destination = File(
        '${root.path}${Platform.pathSeparator}loopchat-v3.enc',
      );
      if (await destination.exists()) {
        // Allows retry after a crash between the atomic file move and key save.
        if ((await sha256.bind(destination.openRead()).first).toString() !=
            head['hash']) {
          throw StateError(
            'Existing local data found. Recovery will not overwrite it.',
          );
        }
      } else {
        await stagedFile.rename(destination.path);
      }
      await account.installBackup(record, credentials, username);
      await account.records.write(
        LocalAccount.backupKey,
        jsonEncode({
          'enabled': true,
          'authHash': sha256.convert(utf8.encode(token)).toString(),
          'savedAt': head['savedAt'],
        }),
      );
      return credentials;
    } finally {
      remote.close();
      // Only this method's random child of the app support folder is removed.
      if (await staging.exists()) await staging.delete(recursive: true);
    }
  }
}
