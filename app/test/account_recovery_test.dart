import 'dart:convert';
import 'package:crypto/crypto.dart' as hash;
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/account.dart';
import 'package:loopchat/core/identity.dart';
import 'account_test.dart' show TestRecords;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AccountCredentials credentials;
  setUpAll(
    () => credentials = AccountCredentials(
      DeviceIdentity.generate(),
      randomBytes(32),
    ),
  );
  test(
    'REAL Argon2/AES: account survives reinstall with same keys; wrong password and substituted identity fail without writes',
    () async {
      final originalRecords = TestRecords(), freshRecords = TestRecords();
      final original = LocalAccount(originalRecords),
          fresh = LocalAccount(freshRecords);
      const password = 'a correct private passphrase';
      await original.create(
        'local_alice',
        password,
        credentials,
        enableRecovery: true,
      );
      final record = LocalAccount.backupRecord((await original.inspect())!);
      expect(
        jsonEncode(record),
        isNot(contains(credentials.identity.privateKey)),
      );
      expect(jsonEncode(record), isNot(contains(password)));
      expect(
        jsonDecode(originalRecords.values[LocalAccount.backupKey]!)['authHash'],
        matches(RegExp(r'^[a-f0-9]{64}$')),
      );
      final loginToken = await LocalAccount.loginToken(
        password,
        record['salt'] as String,
      );
      expect(
        jsonDecode(originalRecords.values[LocalAccount.backupKey]!)['authHash'],
        hash.sha256.convert(utf8.encode(loginToken)).toString(),
      );
      await expectLater(
        LocalAccount.unlockBackup(
          record,
          'incorrect password',
          credentials.identity.certificate,
        ),
        throwsFormatException,
      );
      await expectLater(
        LocalAccount.unlockBackup(
          record,
          password,
          DeviceIdentity.generate().certificate,
        ),
        throwsFormatException,
      );
      expect(freshRecords.values, isEmpty);
      final restored = await LocalAccount.unlockBackup(
        record,
        password,
        credentials.identity.certificate,
      );
      expect(restored.identity.id, credentials.identity.id);
      expect(restored.storageKey, credentials.storageKey);
      await fresh.installBackup(record, restored, 'online_alice');
      await fresh.logout();
      expect(
        (await fresh.login('online_alice', password)).identity.id,
        credentials.identity.id,
      );
      await expectLater(
        fresh.installBackup(record, restored, 'online_alice'),
        throwsStateError,
      );
      await fresh.delete();
      expect(freshRecords.values, isEmpty);
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
  test(
    'Username-only secrets are never exportable; adding password enables encrypted recovery without changing identity',
    () async {
      final account = LocalAccount(TestRecords());
      await account.create('alice', '', credentials);
      expect(
        () => LocalAccount.backupRecord({'passwordProtected': false}),
        throwsFormatException,
      );
      final createdAt = (await account.inspect())!['createdAt'];
      await account.enableBackup('strong backup password');
      final record = LocalAccount.backupRecord((await account.inspect())!);
      expect(record['createdAt'], createdAt);
      expect(record.containsKey('deviceCredentials'), false);
      expect(
        (await account.remembered())!.identity.id,
        credentials.identity.id,
      );
      expect(
        (await LocalAccount.unlockBackup(
          record,
          'strong backup password',
          credentials.identity.certificate,
        )).identity.id,
        credentials.identity.id,
      );
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
  test(
    'Existing password login provisions recovery once without replacing identity or an acknowledged save',
    () async {
      final records = TestRecords();
      final account = LocalAccount(records);
      const password = 'my existing private account password';
      await account.create(
        'alice',
        password,
        credentials,
        enableRecovery: false,
      );
      final original = (await account.inspect())!;
      await account.logout();
      final loggedIn = await account.login('alice', password);
      expect(loggedIn.identity.id, credentials.identity.id);
      expect(loggedIn.storageKey, credentials.storageKey);
      expect(await account.inspect(), original);
      final recovery =
          jsonDecode(records.values[LocalAccount.backupKey]!)
              as Map<String, dynamic>;
      expect(recovery['enabled'], true);
      expect(recovery['authHash'], matches(RegExp(r'^[a-f0-9]{64}$')));
      expect(jsonEncode(recovery), isNot(contains(password)));
      recovery.addAll({
        'savedAt': 12345,
        'pendingId': 'keep-existing-progress',
      });
      await records.write(LocalAccount.backupKey, jsonEncode(recovery));
      await account.logout();
      await account.login('alice', password, provisionRecovery: true);
      expect(jsonDecode(records.values[LocalAccount.backupKey]!), recovery);
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
