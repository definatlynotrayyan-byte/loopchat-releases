import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/account.dart';
import 'package:loopchat/core/identity.dart';
import 'account_test.dart' show TestRecords;

class _FailOnceRecords extends TestRecords {
  String? failNextKey;
  @override
  Future<void> write(String key, String value) async {
    if (key == failNextKey) {
      failNextKey = null;
      throw StateError('SIMULATED interrupted protected write');
    }
    await super.write(key, value);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AccountCredentials session;
  setUpAll(
    () => session = AccountCredentials(
      DeviceIdentity.generate(),
      randomBytes(32),
    ),
  );

  test(
    'Password signup enables online sign-in by default without storing the password',
    () async {
      final records = TestRecords(), account = LocalAccount(TestRecords());
      final local = LocalAccount(records);
      const password = 'automatic account password';
      await local.create('alice', password, session);
      expect((await local.recoveryConfiguration())!['enabled'], true);
      expect(jsonEncode(records.values), isNot(contains(password)));
      expect(await account.inspect(), isNull);
    },
  );

  test(
    'Signed-in forgotten-password change preserves identity, keys, creation date and online alias',
    () async {
      final records = TestRecords(), local = LocalAccount(TestRecords());
      final account = LocalAccount(records);
      const original = 'old password the person forgot';
      const replacement = 'new password chosen privately';
      await account.create('alice', original, session, enableRecovery: false);
      final before = (await account.inspect())!;
      before['loginAlias'] = 'alice_online';
      await records.write(LocalAccount.recordKey, jsonEncode(before));
      await account.setPasswordFromSession(
        replacement,
        currentSession: session,
      );
      final after = (await account.inspect())!;
      expect(after['username'], before['username']);
      expect(after['createdAt'], before['createdAt']);
      expect(after['loginAlias'], 'alice_online');
      expect(after['salt'], isNot(before['salt']));
      expect((await account.remembered())!.storageKey, session.storageKey);
      final restored = await LocalAccount.unlockBackup(
        LocalAccount.backupRecord(after),
        replacement,
        session.identity.certificate,
      );
      expect(restored.identity.id, session.identity.id);
      expect(restored.storageKey, session.storageKey);
      await expectLater(
        LocalAccount.unlockBackup(
          LocalAccount.backupRecord(after),
          original,
          session.identity.certificate,
        ),
        throwsFormatException,
      );
      expect(jsonEncode(records.values), isNot(contains(replacement)));
      expect(jsonEncode(after), isNot(contains(session.identity.privateKey)));
      expect(records.values[LocalAccount.passwordChangeKey], isNull);
      await account.logout();
      expect(
        (await account.login('alice_online', replacement)).identity.id,
        session.identity.id,
      );
      expect(await local.inspect(), isNull);
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test(
    'A logged-out or mismatched session cannot set a password or change any account record',
    () async {
      final records = TestRecords(), account = LocalAccount(TestRecords());
      final local = LocalAccount(records);
      await local.create('alice', 'existing account password', session);
      final unrelated = AccountCredentials(session.identity, randomBytes(32));
      final before = Map.of(records.values);
      await expectLater(
        local.setPasswordFromSession(
          'new account password',
          currentSession: unrelated,
        ),
        throwsStateError,
      );
      expect(records.values, before);
      await local.logout();
      final loggedOut = Map.of(records.values);
      await expectLater(
        local.setPasswordFromSession(
          'new account password',
          currentSession: session,
        ),
        throwsStateError,
      );
      expect(records.values, loggedOut);
      await expectLater(
        account.setPasswordFromSession(
          'new account password',
          currentSession: session,
        ),
        throwsStateError,
      );
      expect(await account.inspect(), isNull);
    },
  );

  for (final interruptedKey in [
    LocalAccount.recordKey,
    LocalAccount.backupKey,
  ]) {
    test(
      'Password change survives interruption at $interruptedKey without losing the remembered keys',
      () async {
        final records = _FailOnceRecords();
        final account = LocalAccount(records);
        await account.create('alice', 'old account password', session);
        final before = (await account.inspect())!;
        records.failNextKey = interruptedKey;
        await expectLater(
          account.setPasswordFromSession(
            'replacement account password',
            currentSession: session,
          ),
          throwsStateError,
        );
        expect(records.values[LocalAccount.passwordChangeKey], isNotNull);
        final restarted = LocalAccount(records);
        final after = (await restarted.inspect())!;
        expect(after['createdAt'], before['createdAt']);
        expect(
          (await restarted.remembered())!.identity.id,
          session.identity.id,
        );
        expect((await restarted.recoveryConfiguration())!['enabled'], true);
        expect(records.values[LocalAccount.passwordChangeKey], isNull);
        expect(
          (await restarted.login(
            'alice',
            'replacement account password',
          )).storageKey,
          session.storageKey,
        );
        await expectLater(
          restarted.login('alice', 'old account password'),
          throwsFormatException,
        );
      },
      timeout: const Timeout(Duration(minutes: 3)),
    );
  }

  test(
    'Legacy interrupted password change normalizes only missing metadata and preserves the same account keys',
    () async {
      final records = _FailOnceRecords(), account = LocalAccount(TestRecords());
      final local = LocalAccount(records);
      await local.create('alice', 'original private password', session);
      final legacy = (await local.inspect())!..remove('createdAt');
      legacy['loginAlias'] = 'alice_online';
      await records.write(LocalAccount.recordKey, jsonEncode(legacy));
      records.failNextKey = LocalAccount.recordKey;
      await expectLater(
        local.setPasswordFromSession(
          'replacement private password',
          currentSession: session,
        ),
        throwsStateError,
      );
      expect(records.values[LocalAccount.passwordChangeKey], isNotNull);
      final restarted = LocalAccount(records);
      final restored = (await restarted.inspect())!;
      expect(restored['createdAt'], 0);
      expect(restored['loginAlias'], 'alice_online');
      expect((await restarted.remembered())!.toJson(), session.toJson());
      expect(records.values[LocalAccount.passwordChangeKey], isNull);
      expect(
        (await restarted.login(
          'alice_online',
          'replacement private password',
        )).toJson(),
        session.toJson(),
      );
      for (final invalid in [null, -1, 'unknown']) {
        expect(
          () => LocalAccount.backupRecord({...restored, 'createdAt': invalid}),
          throwsFormatException,
        );
      }
      expect(await account.inspect(), isNull);
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
