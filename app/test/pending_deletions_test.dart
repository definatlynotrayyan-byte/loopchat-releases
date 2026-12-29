import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/account.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/pending_deletions.dart';
import 'package:loopchat/platform/online_directory.dart';
import 'account_test.dart' show TestRecords;

void main() {
  late DeviceIdentity identity;
  setUpAll(() => identity = DeviceIdentity.generate());
  const address = 'wss://relay.example';
  PendingDeletions queue(TestRecords records, DeleteSender send) =>
      PendingDeletions(records, sign: OnlineDirectory.deletionTask, send: send);

  test(
    'Offline deletion persists only delete proof; survives logout, deletion and restart',
    () async {
      final records = TestRecords(), account = LocalAccount(TestRecords());
      final local = LocalAccount(records);
      await local.create(
        'alice',
        '',
        AccountCredentials(identity, List.filled(32, 1)),
      );
      final offline = queue(records, (_) async => throw StateError('Offline'));
      await offline.enqueue(identity, address);
      await local.delete();
      await offline.process();
      final raw = records.values[PendingDeletions.recordKey]!;
      expect(raw, isNot(contains(identity.privateKey)));
      expect(await local.inspect(), isNull);
      expect(jsonDecode(raw), hasLength(1));
      expect(await account.inspect(), isNull);
      var sent = 0;
      final reopened = queue(records, (task) async {
        sent++;
        expect(task['id'], identity.id);
        expect(jsonDecode(task['proof']['payload'])['decision'], 'delete');
      });
      await reopened.process();
      expect(sent, 1);
      expect(jsonDecode(records.values[PendingDeletions.recordKey]!), isEmpty);
      offline.dispose();
      reopened.dispose();
    },
  );

  test('Storage failure blocks enqueue so local keys are not erased', () async {
    final records = FailingDeletionRecords();
    final pending = PendingDeletions(
      records,
      sign: OnlineDirectory.deletionTask,
      send: (_) async {},
    );
    await expectLater(pending.enqueue(identity, address), throwsStateError);
    expect(await records.read(PendingDeletions.recordKey), isNull);
    pending.dispose();
  });

  test(
    'Duplicate requests coalesce; concurrent enqueue survives in-flight retry',
    () async {
      final records = TestRecords(),
          started = Completer<void>(),
          finish = Completer<void>();
      final other = DeviceIdentity.generate();
      final pending = queue(records, (_) async {
        started.complete();
        await finish.future;
      });
      await pending.enqueue(identity, address);
      await pending.enqueue(identity, address);
      final first = pending.process();
      await started.future;
      final second = pending.process();
      await pending.enqueue(other, address);
      finish.complete();
      await Future.wait([first, second]);
      final rows = jsonDecode(records.values[PendingDeletions.recordKey]!);
      expect(rows, hasLength(1));
      expect(rows.single['id'], other.id);
      pending.dispose();
    },
  );

  test(
    'Malformed task destination or wrong identity is rejected before HTTPS',
    () async {
      final task = OnlineDirectory.deletionTask(identity, address);
      await expectLater(
        OnlineDirectory.submitDeletion({...task, 'id': '0' * 64}),
        throwsFormatException,
      );
      await expectLater(
        OnlineDirectory.submitDeletion({
          ...task,
          'server': 'wss://wrong.example',
        }),
        throwsFormatException,
      );
    },
  );

  testWidgets(
    'Cleanup scanner retries while signed out and stops when disposed',
    (tester) async {
      final records = TestRecords();
      var attempts = 0, online = false;
      final pending = queue(records, (_) async {
        attempts++;
        if (!online) throw StateError('Offline');
      });
      await pending.enqueue(identity, address);
      pending.start();
      await tester.pump();
      expect(attempts, 1);
      online = true;
      await tester.pump(const Duration(minutes: 1));
      await tester.pump();
      expect(attempts, 2);
      expect(jsonDecode(records.values[PendingDeletions.recordKey]!), isEmpty);
      pending.dispose();
      await tester.pump(const Duration(minutes: 2));
      expect(attempts, 2);
    },
  );
}

class FailingDeletionRecords extends TestRecords {
  @override
  Future<void> write(String key, String value) async {
    if (key == PendingDeletions.recordKey) {
      throw StateError('Protected storage failed');
    }
    await super.write(key, value);
  }
}
