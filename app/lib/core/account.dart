import 'dart:convert';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:crypto/crypto.dart' as hashes;
import 'identity.dart';

abstract interface class AccountRecords {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

enum AccountSyncState {
  checking,
  needsPassword,
  saving,
  saved,
  retrying,
  consent,
}

class AccountCredentials {
  final DeviceIdentity identity;
  final List<int> storageKey;
  AccountCredentials(this.identity, this.storageKey);
  Map<String, dynamic> toJson() => {
    'identity': identity.toJson(),
    'key': base64Encode(storageKey),
  };
  factory AccountCredentials.fromJson(Map<String, dynamic> data) =>
      AccountCredentials(
        DeviceIdentity.fromJson(Map<String, dynamic>.from(data['identity'])),
        base64Decode(data['key'] as String),
      );
}

String normalizeUsername(String name) {
  final value = name.trim().replaceFirst(RegExp(r'^@'), '').toLowerCase();
  if (!RegExp(r'^[a-z0-9_]{3,24}$').hasMatch(value)) {
    throw const FormatException(
      'Use 3–24 letters, numbers or underscores for your username.',
    );
  }
  return value;
}

Future<List<int>> _passwordKey(Map<String, String> input) async {
  final key =
      await Argon2id(
        parallelism: 1,
        memory: 19456,
        iterations: 2,
        hashLength: 32,
      ).deriveKeyFromPassword(
        password: input['password']!,
        nonce: base64Decode(input['salt']!),
      );
  final bytes = List<int>.from(await key.extractBytes());
  key.destroy();
  return bytes;
}

/// One offline account per OS app profile. No passwords are saved or sent.
/// A salted Argon2id key wraps the account secrets; AEAD authenticates login.
/// The remembered session is protected by the OS until explicit logout.
class LocalAccount {
  static const recordKey = 'loopchat.account.v4';
  static const sessionKey = 'loopchat.session.v4';
  static const attemptsKey = 'loopchat.login-attempts.v4';
  static const backupKey = 'loopchat.backup.v1';
  static const passwordChangeKey = 'loopchat.password-change.v1';
  final AccountRecords records;
  final DateTime Function() now;
  bool _busy = false;
  Future<void>? _recoveringPassword;
  LocalAccount(this.records, {DateTime Function()? clock})
    : now = clock ?? DateTime.now;

  Future<Map<String, dynamic>?> inspect() async {
    await _recoverPasswordChange();
    final value = await records.read(recordKey);
    return value == null ? null : jsonDecode(value) as Map<String, dynamic>;
  }

  Future<AccountCredentials?> remembered() async {
    if (await inspect() == null) return null;
    final value = await records.read(sessionKey);
    return value == null
        ? null
        : AccountCredentials.fromJson(jsonDecode(value));
  }

  Future<void> create(
    String username,
    String password,
    AccountCredentials credentials, {
    bool? enableRecovery,
  }) async {
    if (_busy) throw StateError('Account operation already running');
    _busy = true;
    try {
      if (await inspect() != null) {
        throw StateError('An account already exists on this device.');
      }
      username = normalizeUsername(username);
      final recovery = enableRecovery ?? password.isNotEmpty;
      if (recovery && password.isEmpty) {
        throw const FormatException(
          'Add a password to enable account recovery.',
        );
      }
      if (password.isNotEmpty &&
          (password.length < 10 || password.length > 256)) {
        throw const FormatException('Use a password of 10–256 characters.');
      }
      final data = <String, dynamic>{
        'v': 4,
        'username': username,
        'createdAt': now().millisecondsSinceEpoch,
        'passwordProtected': password.isNotEmpty,
      };
      String? recoveryAuthHash;
      if (password.isNotEmpty) {
        final salt = base64Encode(randomBytes(16));
        final key = await compute(_passwordKey, {
          'password': password,
          'salt': salt,
        });
        final box = await AesGcm.with256bits().encrypt(
          utf8.encode(jsonEncode(credentials.toJson())),
          secretKey: SecretKey(key),
          aad: utf8.encode('LoopChat account v4:$username'),
        );
        data.addAll({
          'kdf': 'argon2id-19MiB-t2-p1',
          'salt': salt,
          'wrapped': base64Encode(box.concatenation()),
        });
        if (recovery) recoveryAuthHash = _recoveryAuthHash(key);
        key.fillRange(0, key.length, 0);
      } else {
        // This record is stored only through platform-protected storage.
        data['deviceCredentials'] = credentials.toJson();
      }
      try {
        await records.write(recordKey, jsonEncode(data));
        if (recoveryAuthHash != null) {
          await records.write(
            backupKey,
            jsonEncode({'enabled': true, 'authHash': recoveryAuthHash}),
          );
        }
        await records.write(sessionKey, jsonEncode(credentials.toJson()));
      } catch (_) {
        await records.delete(recordKey);
        await records.delete(sessionKey);
        if (recovery) await records.delete(backupKey);
        rethrow;
      }
    } finally {
      _busy = false;
    }
  }

  Future<AccountCredentials> login(
    String username,
    String password, {
    bool provisionRecovery = true,
  }) async {
    if (_busy) throw StateError('Account operation already running');
    _busy = true;
    try {
      final attemptText = await records.read(attemptsKey);
      final attempts = attemptText == null
          ? <String, dynamic>{}
          : jsonDecode(attemptText) as Map<String, dynamic>;
      if ((attempts['until'] as int? ?? 0) > now().millisecondsSinceEpoch) {
        throw StateError('Too many attempts. Wait a minute and try again.');
      }
      final data = await inspect();
      AccountCredentials credentials;
      String? recoveryAuthHash;
      try {
        if (data == null ||
            (normalizeUsername(username) != data['username'] &&
                normalizeUsername(username) != data['loginAlias']) ||
            password.length > 256) {
          throw const FormatException('Login failed');
        }
        if (data['passwordProtected'] == true) {
          if (data['kdf'] != 'argon2id-19MiB-t2-p1') {
            throw StateError('Unsupported password format');
          }
          final key = await compute(_passwordKey, {
            'password': password,
            'salt': data['salt'] as String,
          });
          try {
            final plain = await AesGcm.with256bits().decrypt(
              SecretBox.fromConcatenation(
                base64Decode(data['wrapped'] as String),
                nonceLength: 12,
                macLength: 16,
              ),
              secretKey: SecretKey(key),
              aad: utf8.encode('LoopChat account v4:${data['username']}'),
            );
            credentials = AccountCredentials.fromJson(
              jsonDecode(utf8.decode(plain)),
            );
            if (provisionRecovery) recoveryAuthHash = _recoveryAuthHash(key);
          } finally {
            key.fillRange(0, key.length, 0);
          }
        } else {
          credentials = AccountCredentials.fromJson(
            Map<String, dynamic>.from(data['deviceCredentials']),
          );
        }
      } catch (_) {
        final count = (attempts['count'] as int? ?? 0) + 1;
        await records.write(
          attemptsKey,
          jsonEncode({
            'count': count,
            'until': count >= 5 ? now().millisecondsSinceEpoch + 60000 : 0,
          }),
        );
        throw const FormatException('Username or password is incorrect.');
      }
      await records.delete(attemptsKey);
      if (recoveryAuthHash != null) {
        final existing = await records.read(backupKey);
        if (existing == null ||
            (jsonDecode(existing) as Map)['enabled'] != true) {
          await records.write(
            backupKey,
            jsonEncode({'enabled': true, 'authHash': recoveryAuthHash}),
          );
        }
      }
      await records.write(sessionKey, jsonEncode(credentials.toJson()));
      return credentials;
    } finally {
      _busy = false;
    }
  }

  Future<void> logout() async {
    if (_busy) throw StateError('Finish saving your account first.');
    await _recoverPasswordChange();
    await records.delete(sessionKey);
  }

  Future<Map<String, dynamic>?> recoveryConfiguration() async {
    await _recoverPasswordChange();
    final value = await records.read(backupKey);
    return value == null ? null : jsonDecode(value) as Map<String, dynamic>;
  }

  /// Re-wrap the same keys using an already authenticated, OS-protected session.
  /// No username-only remote reset, new identity, or plaintext export is used.
  Future<void> setPasswordFromSession(
    String password, {
    required AccountCredentials currentSession,
  }) async {
    if (_busy) throw StateError('Account operation already running');
    _busy = true;
    try {
      if (password.length < 10 || password.length > 256) {
        throw const FormatException('Use a password of 10–256 characters.');
      }
      final data = await inspect();
      final session = await remembered();
      if (data == null ||
          session == null ||
          session.identity.id != currentSession.identity.id ||
          session.identity.privateKey != currentSession.identity.privateKey ||
          session.storageKey.length != 32 ||
          !listEquals(session.storageKey, currentSession.storageKey)) {
        throw StateError(
          'Use the device where this account is still signed in.',
        );
      }
      final salt = base64Encode(randomBytes(16));
      final key = await compute(_passwordKey, {
        'password': password,
        'salt': salt,
      });
      try {
        final box = await AesGcm.with256bits().encrypt(
          utf8.encode(jsonEncode(session.toJson())),
          secretKey: SecretKey(key),
          aad: utf8.encode('LoopChat account v4:${data['username']}'),
        );
        final updated = Map<String, dynamic>.from(data)
          ..remove('deviceCredentials')
          ..addAll({
            'passwordProtected': true,
            'kdf': 'argon2id-19MiB-t2-p1',
            'salt': salt,
            'wrapped': base64Encode(box.concatenation()),
          });
        // Journal the pair in protected storage before replacing either field.
        // A failed write/restart rolls forward; the remembered keys stay intact.
        await records.write(
          passwordChangeKey,
          jsonEncode({
            'v': 1,
            'record': updated,
            'backup': {'enabled': true, 'authHash': _recoveryAuthHash(key)},
          }),
        );
        await _recoverPasswordChange();
      } finally {
        key.fillRange(0, key.length, 0);
      }
    } finally {
      _busy = false;
    }
  }

  Future<void> _recoverPasswordChange() {
    if (_recoveringPassword case final active?) return active;
    return _recoveringPassword = () async {
      final text = await records.read(passwordChangeKey);
      if (text == null) return;
      final change = jsonDecode(text) as Map<String, dynamic>;
      final record = Map<String, dynamic>.from(change['record'] as Map);
      final config = Map<String, dynamic>.from(change['backup'] as Map);
      final safe = backupRecord(record);
      // Early v4 installations did not record a creation timestamp. Zero means
      // unknown; never invent an account age or reject otherwise valid keys.
      record.putIfAbsent('createdAt', () => safe['createdAt']);
      if (change['v'] != 1 ||
          config['enabled'] != true ||
          config['authHash'] is! String ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(config['authHash'])) {
        throw const FormatException(
          'Account password change could not be read.',
        );
      }
      await records.write(recordKey, jsonEncode(record));
      await records.write(backupKey, jsonEncode(config));
      await records.delete(attemptsKey);
      await records.delete(passwordChangeKey);
    }().whenComplete(() => _recoveringPassword = null);
  }

  static String _recoveryAuthHash(List<int> passwordKey) {
    final token = hashes.Hmac(
      hashes.sha256,
      passwordKey,
    ).convert(utf8.encode('LoopChat online login v1')).toString();
    return hashes.sha256.convert(utf8.encode(token)).toString();
  }

  /// Only the strictly password-wrapped fields may leave protected storage.
  static Map<String, dynamic> backupRecord(Map<String, dynamic> input) {
    final result = {
      for (final key in [
        'v',
        'username',
        'createdAt',
        'passwordProtected',
        'kdf',
        'salt',
        'wrapped',
      ])
        key: input[key],
    };
    if (!input.containsKey('createdAt')) result['createdAt'] = 0;
    if (result['v'] != 4 ||
        result['passwordProtected'] != true ||
        result['kdf'] != 'argon2id-19MiB-t2-p1' ||
        result['createdAt'] is! int ||
        (result['createdAt'] as int) < 0 ||
        result['username'] is! String ||
        normalizeUsername(result['username']) != result['username'] ||
        result['salt'] is! String ||
        !RegExp(r'^[A-Za-z0-9+/]{22}==$').hasMatch(result['salt']) ||
        result['wrapped'] is! String ||
        result['wrapped'].length < 100 ||
        result['wrapped'].length > 12000 ||
        !RegExp(r'^[A-Za-z0-9+/]+={0,2}$').hasMatch(result['wrapped'])) {
      throw const FormatException('Invalid password-protected account backup');
    }
    return result;
  }

  static Future<String> loginToken(String password, String salt) async {
    if (password.length < 10 ||
        password.length > 256 ||
        !RegExp(r'^[A-Za-z0-9+/]{22}==$').hasMatch(salt)) {
      throw const FormatException('Username or password is incorrect.');
    }
    final key = await compute(_passwordKey, {
      'password': password,
      'salt': salt,
    });
    try {
      // Domain-separated bearer credential over HTTPS, never the AES key.
      return hashes.Hmac(
        hashes.sha256,
        key,
      ).convert(utf8.encode('LoopChat online login v1')).toString();
    } finally {
      key.fillRange(0, key.length, 0);
    }
  }

  Future<void> enableBackup(String password) async {
    final data = await inspect();
    if (data == null) throw StateError('Log in first');
    if (password.length < 10 || password.length > 256) {
      throw const FormatException('Use a password of 10–256 characters.');
    }
    if (data['passwordProtected'] != true) {
      final credentials = await remembered();
      if (credentials == null) throw StateError('Log in first');
      await setPasswordFromSession(password, currentSession: credentials);
    } else {
      await login(data['username'], password, provisionRecovery: true);
    }
  }

  static Future<AccountCredentials> unlockBackup(
    Map<String, dynamic> record,
    String password,
    String certificate,
  ) async {
    final safe = backupRecord(record);
    final records = _TransientRecords();
    await records.write(recordKey, jsonEncode(safe));
    final credentials = await LocalAccount(
      records,
    ).login(safe['username'], password, provisionRecovery: false);
    if (credentials.storageKey.length != 32 ||
        credentials.identity.certificate != certificate) {
      throw const FormatException('Account identity mismatch');
    }
    // Native TLS validates that the recovered private key belongs to the certificate.
    credentials.identity.contextFor(certificate);
    return credentials;
  }

  Future<void> installBackup(
    Map<String, dynamic> record,
    AccountCredentials credentials,
    String onlineUsername,
  ) async {
    if (_busy) throw StateError('Account operation already running');
    _busy = true;
    try {
      if (await inspect() != null) {
        throw StateError('An account already exists on this device.');
      }
      final safe = backupRecord(record)
        ..['loginAlias'] = normalizeUsername(onlineUsername);
      try {
        await records.write(recordKey, jsonEncode(safe));
        await records.write(sessionKey, jsonEncode(credentials.toJson()));
      } catch (_) {
        await records.delete(recordKey);
        await records.delete(sessionKey);
        rethrow;
      }
    } finally {
      _busy = false;
    }
  }

  Future<void> delete() async {
    if (_busy) throw StateError('Finish saving your account first.');
    await _recoverPasswordChange();
    await records.delete(sessionKey);
    await records.delete(recordKey);
    await records.delete(attemptsKey);
    await records.delete(backupKey);
    await records.delete(passwordChangeKey);
  }
}

class _TransientRecords implements AccountRecords {
  final _values = <String, String>{};
  @override
  Future<String?> read(String key) async => _values[key];
  @override
  Future<void> write(String key, String value) async {
    _values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _values.remove(key);
  }
}
