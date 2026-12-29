import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/account.dart';
import 'package:loopchat/core/identity.dart';

class TestRecords implements AccountRecords {
  final values = <String, String>{};
  bool failSession = false;
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async {
    if (failSession && key == LocalAccount.sessionKey) {
      throw StateError('Simulated storage failure');
    }
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    values.remove(key);
  }
}

void main() {
  final credentials = AccountCredentials(
    DeviceIdentity('test-certificate', 'PRIVATE TEST KEY'),
    List.generate(32, (i) => i),
  );
  test(
    'Actual Argon2id: password wrapping rejects wrong password and tampering; no readable password stored',
    () async {
      final records = TestRecords(), account = LocalAccount(TestRecords());
      final local = LocalAccount(records);
      const password = 'a long private passphrase';
      await local.create('Alice_road', password, credentials);
      final record = records.values[LocalAccount.recordKey]!;
      expect(record, isNot(contains(password)));
      expect(record, isNot(contains('PRIVATE TEST KEY')));
      expect(jsonDecode(record)['kdf'], 'argon2id-19MiB-t2-p1');
      await local.logout();
      expect(await local.remembered(), isNull);
      await expectLater(
        local.login('alice_road', 'incorrect passphrase'),
        throwsFormatException,
      );
      expect(await local.remembered(), isNull);
      final unlocked = await local.login('@ALICE_ROAD', password);
      expect(unlocked.identity.privateKey, credentials.identity.privateKey);
      expect(unlocked.storageKey, credentials.storageKey);
      await local.logout();
      final data = jsonDecode(record) as Map<String, dynamic>;
      final bytes = base64Decode(data['wrapped']);
      bytes[15] ^= 1;
      data['wrapped'] = base64Encode(bytes);
      records.values[LocalAccount.recordKey] = jsonEncode(data);
      await expectLater(
        local.login('alice_road', password),
        throwsFormatException,
      );
      expect(await local.remembered(), isNull);
      expect(await account.inspect(), isNull);
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'SIMULATED protected storage: username-only login, persistent sign-in beyond 30 minutes, logout and deletion',
    () async {
      final records = TestRecords();
      final account = LocalAccount(records);
      await account.create('car_trip', '', credentials);
      expect((await account.inspect())!['createdAt'], isA<int>());
      final later = LocalAccount(
        records,
        clock: () => DateTime.now().add(const Duration(days: 90)),
      );
      expect((await later.remembered())!.storageKey, credentials.storageKey);
      await later.logout();
      expect(await account.remembered(), isNull);
      await expectLater(account.login('wrong_user', ''), throwsFormatException);
      await account.login('car_trip', '');
      expect(await account.remembered(), isNotNull);
      await account.delete();
      expect(records.values, isEmpty);
      await expectLater(account.login('car_trip', ''), throwsFormatException);
      await account.delete();
    },
  );
  test(
    'SIMULATED protected storage: failed sign-up rolls back; duplicate accounts and weak passwords are rejected',
    () async {
      final records = TestRecords()..failSession = true;
      final account = LocalAccount(records);
      await expectLater(
        account.create('alice', '', credentials),
        throwsStateError,
      );
      expect(records.values, isEmpty);
      records.failSession = false;
      await expectLater(
        account.create('alice', 'short', credentials),
        throwsFormatException,
      );
      await account.create('alice', '', credentials);
      await expectLater(
        account.create('bob', '', credentials),
        throwsStateError,
      );
      expect((await account.inspect())!['username'], 'alice');
    },
  );
  test(
    'SIMULATED protected storage: login throttles after five attempts and successful login resets failures',
    () async {
      final records = TestRecords();
      var clock = DateTime.utc(2026, 10, 10);
      final account = LocalAccount(records, clock: () => clock);
      await account.create('alice', '', credentials);
      await account.logout();
      for (var i = 0; i < 5; i++) {
        await expectLater(account.login('wrong', ''), throwsFormatException);
      }
      await expectLater(account.login('alice', ''), throwsStateError);
      clock = clock.add(const Duration(seconds: 61));
      await account.login('alice', '');
      expect(records.values.containsKey(LocalAccount.attemptsKey), false);
    },
  );
  test('Username normalization prevents invalid handles', () {
    expect(normalizeUsername(' @Alice_12 '), 'alice_12');
    for (final name in ['a', 'a b', 'alice@gmail.com', '<script>', 'a' * 25]) {
      expect(() => normalizeUsername(name), throwsFormatException);
    }
  });
}
