import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/account.dart';
import 'package:loopchat/core/account_startup.dart';
import 'package:loopchat/core/identity.dart';

class StartupRecords implements AccountRecords {
  final values = <String, String>{};
  int missingReads = 0;
  @override
  Future<String?> read(String key) async {
    if (key == LocalAccount.recordKey && missingReads-- > 0) return null;
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async =>
      throw StateError('Startup must never write credentials');
  @override
  Future<void> delete(String key) async =>
      throw StateError('Startup must never delete credentials');
}

void main() {
  final credentials = AccountCredentials(
    DeviceIdentity('test-certificate', 'PRIVATE TEST KEY'),
    List.generate(32, (index) => index),
  );
  Future<StartupAccount> start(
    StartupRecords records, {
    bool existing = true,
  }) => loadStartupAccount(
    LocalAccount(records),
    hasExistingDatabase: () async => existing,
    retryDelay: () async {},
  );
  StartupRecords signedIn() => StartupRecords()
    ..values[LocalAccount.recordKey] = jsonEncode({'username': 'alice'})
    ..values[LocalAccount.sessionKey] = jsonEncode(credentials.toJson());

  test(
    'transient missing record recovers original remembered identity',
    () async {
      final records = signedIn()..missingReads = 2;
      final result = await start(records);
      expect(result.info?['username'], 'alice');
      expect(
        result.credentials?.identity.privateKey,
        credentials.identity.privateKey,
      );
      expect(result.credentials?.storageKey, credentials.storageKey);
    },
  );
  test(
    'existing database with unavailable keys cannot offer new signup',
    () async {
      await expectLater(start(StartupRecords()), throwsStateError);
    },
  );
  test(
    'explicit logout still requires login and never restores a session',
    () async {
      final records = signedIn()..values.remove(LocalAccount.sessionKey);
      final result = await start(records);
      expect(result.info?['username'], 'alice');
      expect(result.credentials, isNull);
    },
  );
  test('genuinely new installation can create an account', () async {
    final result = await start(StartupRecords(), existing: false);
    expect(result.info, isNull);
    expect(result.credentials, isNull);
  });
  test(
    'legacy protected identity keeps its original migration route',
    () async {
      final records = StartupRecords()
        ..values['loopchat.identity.v3'] = 'legacy identity'
        ..values['loopchat.storage-key.v3'] = 'legacy storage key';
      expect((await start(records)).info, isNull);
    },
  );
  test(
    'malformed remembered credentials fail without creating an identity',
    () async {
      final records = signedIn()..values[LocalAccount.sessionKey] = '{broken';
      await expectLater(start(records), throwsFormatException);
    },
  );
}
