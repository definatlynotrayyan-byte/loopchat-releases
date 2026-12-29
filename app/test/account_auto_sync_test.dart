import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/account.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/platform/account_backup.dart';
import 'package:loopchat/platform/online_directory.dart';
import 'package:loopchat/platform/vault.dart';
import 'account_test.dart' show TestRecords;

class _Directory extends OnlineDirectory {
  final parts = <List<int>>[];
  Map<String, dynamic>? header;
  bool offline = false;
  int registrations = 0, commits = 0;
  Completer<void>? commitGate, commitStarted;
  _Directory(DeviceIdentity identity)
    : super(identity, 'wss://recovery.example');
  @override
  Future<String> register(String username) async {
    if (offline) throw const SocketException('SIMULATED offline');
    registrations++;
    return username;
  }

  @override
  Future<Map<String, dynamic>> call(
    String action,
    Map<String, dynamic> data,
  ) async {
    switch (action) {
      case 'account-open':
        header = Map.of(data);
        parts.clear();
        return {'next': 0};
      case 'account-put':
        parts.add(base64Decode(data['data'] as String));
        return {'ok': true};
      case 'account-commit':
        commits++;
        if (commitStarted != null && !commitStarted!.isCompleted) {
          commitStarted!.complete();
        }
        await commitGate?.future;
        return {'ok': true, 'savedAt': 123456};
      default:
        throw StateError('Unexpected service operation: $action');
    }
  }
}

class _FailingRecords extends TestRecords {
  bool failRead = false;
  @override
  Future<String?> read(String key) async {
    if (failRead && key == LocalAccount.backupKey) {
      throw StateError('SIMULATED protected-storage read failure');
    }
    return super.read(key);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'Startup reports a protected-storage failure as retryable and disabled recovery never claims an online save',
    () async {
      final temporary = await Directory.systemTemp.createTemp(
        'loopchat-sync-status-',
      );
      final credentials = AccountCredentials(
        DeviceIdentity.generate(),
        randomBytes(32),
      );
      final records = _FailingRecords(), statuses = <String>[];
      final account = LocalAccount(records);
      await account.create(
        'alice',
        'private test password',
        credentials,
        enableRecovery: false,
      );
      final vault = await EncryptedVault.openAccount(
        credentials,
        supportDirectory: temporary,
      );
      final directory = _Directory(credentials.identity);
      final recovery = AccountBackup(
        account,
        vault,
        directory,
        username: () => 'alice',
        allowed: () => true,
        status: statuses.add,
      );
      try {
        records.failRead = true;
        await expectLater(recovery.start(), throwsStateError);
        expect(statuses.last, contains('waiting to retry'));
        expect(directory.registrations, 0);
        records.failRead = false;
        await recovery.start();
        expect(statuses.last, contains('Finish setting up sign-in'));
        expect(statuses, isNot(anyElement(contains('Account saved online'))));
        expect(directory.commits, 0);
        expect((await account.remembered())!.toJson(), credentials.toJson());
      } finally {
        await recovery.close();
        await vault.flush();
        await temporary.delete(recursive: true);
      }
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
  test(
    'REAL AES/Argon2, simulated service: legacy account save is immediate, consent-bound, retryable and restorable',
    () async {
      final temporary = await Directory.systemTemp.createTemp(
        'loopchat-auto-recovery-',
      );
      final credentials = AccountCredentials(
        DeviceIdentity.generate(),
        randomBytes(32),
      );
      final records = TestRecords(), statuses = <String>[];
      final account = LocalAccount(records);
      const password = 'my private recovery passphrase';
      await account.create(
        'alice',
        password,
        credentials,
        enableRecovery: true,
      );
      final legacy = (await account.inspect())!..remove('createdAt');
      await records.write(LocalAccount.recordKey, jsonEncode(legacy));
      final vault = await EncryptedVault.openAccount(
        credentials,
        supportDirectory: Directory('${temporary.path}/original'),
      );
      vault.privateNote = 'private content must stay encrypted online';
      await vault.save();
      final directory = _Directory(credentials.identity);
      var allowed = false;
      final recovery = AccountBackup(
        account,
        vault,
        directory,
        username: () => 'alice',
        allowed: () => allowed,
        status: statuses.add,
      );
      try {
        await recovery.start();
        expect(directory.registrations, 0);
        expect(directory.commits, 0);
        allowed = true;
        directory.offline = true;
        await expectLater(recovery.save(), throwsA(isA<SocketException>()));
        expect(statuses.last, contains('waiting to retry'));
        expect(
          (await account.remembered())!.identity.id,
          credentials.identity.id,
        );
        directory.offline = false;
        // Calling start uploads now, rather than waiting for the edit timer.
        await recovery.start();
        expect(directory.commits, 1);
        expect(directory.header!['record']['createdAt'], 0);
        expect((await account.inspect())!.containsKey('createdAt'), false);
        expect(statuses.last, contains('Account saved online'));
        expect(
          jsonDecode(records.values[LocalAccount.backupKey]!)['savedAt'],
          123456,
        );
        final uploaded = directory.parts.expand((chunk) => chunk).toList();
        expect(
          utf8.decode(uploaded, allowMalformed: true),
          isNot(contains(vault.privateNote)),
        );
        expect(jsonEncode(directory.header), isNot(contains(password)));
        expect(
          jsonEncode(directory.header),
          isNot(contains(credentials.identity.privateKey)),
        );
        final restoredKeys = await LocalAccount.unlockBackup(
          Map<String, dynamic>.from(directory.header!['record'] as Map),
          password,
          credentials.identity.certificate,
        );
        final destination = await Directory(
          '${temporary.path}/restored',
        ).create();
        await File(
          '${destination.path}/loopchat-v3.enc',
        ).writeAsBytes(uploaded);
        final restored = await EncryptedVault.openAccount(
          restoredKeys,
          supportDirectory: destination,
          requireExisting: true,
        );
        expect(restored.identity.id, credentials.identity.id);
        expect(restored.privateNote, vault.privateNote);
        vault.privateNote = 'revision waiting on a slow network';
        await vault.save();
        directory.commitGate = Completer<void>();
        directory.commitStarted = Completer<void>();
        final saving = recovery.save();
        await directory.commitStarted!.future;
        vault.privateNote = 'newest private revision while upload is in flight';
        await vault.save();
        final queued = recovery.save();
        directory.commitGate!.complete();
        await Future.wait([saving, queued]);
        expect(directory.commits, 3);
        await File(
          '${destination.path}/loopchat-v3.enc',
        ).writeAsBytes(directory.parts.expand((part) => part).toList());
        final latest = await EncryptedVault.openAccount(
          restoredKeys,
          supportDirectory: destination,
          requireExisting: true,
        );
        expect(latest.privateNote, vault.privateNote);
      } finally {
        if (directory.commitGate != null &&
            !directory.commitGate!.isCompleted) {
          directory.commitGate!.complete();
        }
        await recovery.close();
        await vault.flush();
        await temporary.delete(recursive: true);
      }
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
