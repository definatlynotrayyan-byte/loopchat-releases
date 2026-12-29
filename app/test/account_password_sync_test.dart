import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/account.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/platform/account_backup.dart';
import 'package:loopchat/platform/online_directory.dart';
import 'package:loopchat/platform/vault.dart';
import 'account_test.dart' show TestRecords;

class _Service extends OnlineDirectory {
  Completer<void>? holdCommit;
  final commitStarted = Completer<void>();
  bool offline = false;
  int commits = 0;
  Map<String, dynamic>? uploaded;
  _Service(DeviceIdentity identity)
    : super(identity, 'wss://synthetic.example');
  @override
  Future<String> register(String username) async {
    if (offline) throw const SocketException('SIMULATED offline');
    return username;
  }

  @override
  Future<Map<String, dynamic>> call(
    String action,
    Map<String, dynamic> data,
  ) async {
    if (action == 'account-open') {
      uploaded = Map.of(data);
      return {'next': 0};
    }
    if (action == 'account-put') return {'ok': true};
    if (action == 'account-commit') {
      if (!commitStarted.isCompleted) commitStarted.complete();
      await holdCommit?.future;
      commits++;
      return {'ok': true, 'savedAt': commits};
    }
    throw StateError('Unexpected synthetic action');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'Password change drains an older upload, preserves keys, and retries an offline credential replacement',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'loopchat-password-sync-',
      );
      final session = AccountCredentials(
        DeviceIdentity.generate(),
        randomBytes(32),
      );
      final account = LocalAccount(TestRecords());
      final service = _Service(session.identity);
      final states = <AccountSyncState>[];
      await account.create('alice', 'old synthetic password', session);
      final vault = await EncryptedVault.openAccount(
        session,
        supportDirectory: root,
      );
      vault.privateNote = 'Same private account after password replacement';
      await vault.save();
      final backup = AccountBackup(
        account,
        vault,
        service,
        username: () => 'alice',
        allowed: () => true,
        status: (_) {},
        stateChanged: states.add,
      );
      try {
        service.holdCommit = Completer<void>();
        final saving = backup.start();
        await service.commitStarted.future;
        final original = (await account.inspect())!;
        final changing = backup.setPassword('new synthetic password');
        await Future<void>.delayed(Duration.zero);
        expect((await account.inspect())!['wrapped'], original['wrapped']);
        service.holdCommit!.complete();
        await Future.wait([saving, changing]);
        expect(service.commits, 2);
        expect(
          service.uploaded!['authHash'],
          (await account.recoveryConfiguration())!['authHash'],
        );
        expect(states.last, AccountSyncState.saved);
        final newRecord = Map<String, dynamic>.from(
          service.uploaded!['record'] as Map,
        );
        final restored = await LocalAccount.unlockBackup(
          newRecord,
          'new synthetic password',
          session.identity.certificate,
        );
        expect(restored.identity.id, session.identity.id);
        expect(restored.storageKey, session.storageKey);
        await expectLater(
          LocalAccount.unlockBackup(
            newRecord,
            'old synthetic password',
            session.identity.certificate,
          ),
          throwsFormatException,
        );
        service.offline = true;
        await expectLater(
          backup.setPassword('offline replacement password'),
          throwsA(isA<SocketException>()),
        );
        expect(states.last, AccountSyncState.retrying);
        expect((await account.recoveryConfiguration())!['savedAt'], isNull);
        expect((await account.remembered())!.identity.id, session.identity.id);
        service.offline = false;
        await backup.save();
        expect(states.last, AccountSyncState.saved);
        expect(service.commits, 3);
        expect(
          service.uploaded!['authHash'],
          (await account.recoveryConfiguration())!['authHash'],
        );
        expect(
          jsonEncode(service.uploaded),
          isNot(contains('offline replacement password')),
        );
        expect(
          vault.privateNote,
          'Same private account after password replacement',
        );
      } finally {
        if (service.holdCommit != null && !service.holdCommit!.isCompleted) {
          service.holdCommit!.complete();
        }
        await backup.close();
        await vault.flush();
        await root.delete(recursive: true);
      }
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
