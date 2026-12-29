import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/retryable_cleanup.dart';

void main() {
  test(
    'failed native close still drains other resources; retry skips completed resources',
    () async {
      final cleanup = RetryableCleanup(), calls = <String>[];
      var fail = true;
      final tasks = <String, Future<void> Function()>{
        'first': () async {
          calls.add('first');
          if (fail) throw StateError('native failure');
        },
        'socket': () async {
          calls.add('socket');
        },
        'writer': () async {
          calls.add('writer');
        },
      };
      await expectLater(cleanup.run(tasks), throwsStateError);
      expect(calls, ['first', 'socket', 'writer']);
      fail = false;
      await cleanup.run(tasks);
      expect(calls, ['first', 'socket', 'writer', 'first']);
      await cleanup.run(tasks);
      expect(calls.length, 4);
    },
  );
  test(
    'held writer prevents advancing to key deletion and concurrent retries coalesce',
    () async {
      final cleanup = RetryableCleanup(), hold = Completer<void>();
      var stopped = 0, deleted = false;
      final tasks = {
        'writer': () async {
          stopped++;
          await hold.future;
        },
      };
      final a = cleanup.run(tasks), b = cleanup.run(tasks);
      final finish = a.then((_) => deleted = true);
      await Future<void>.delayed(Duration.zero);
      expect(deleted, false);
      expect(stopped, 1);
      hold.complete();
      await Future.wait([finish, b]);
      expect(deleted, true);
    },
  );
}
