import 'dart:async';

/// Serial durable snapshots with one active write and one pending latest state.
/// Callers of coalesced saves finish only when that newer snapshot is committed.
class SnapshotWriter<T> {
  final Future<void> Function(T) write;
  SnapshotWriter(this.write);
  (T, List<Completer<void>>)? _pending;
  bool _running = false;
  Future<void> _tail = Future.value();

  Future<void> save(T snapshot) {
    final done = Completer<void>();
    final waiters = _pending?.$2 ?? <Completer<void>>[];
    waiters.add(done);
    _pending = (snapshot, waiters);
    _tail = done.future.catchError((Object _) {});
    if (!_running) {
      _running = true;
      unawaited(_drain());
    }
    return done.future;
  }

  Future<void> _drain() async {
    while (_pending != null) {
      final (snapshot, waiters) = _pending!;
      _pending = null;
      try {
        await write(snapshot);
        for (final waiter in waiters) {
          waiter.complete();
        }
      } catch (error, stack) {
        for (final waiter in waiters) {
          waiter.completeError(error, stack);
        }
      }
    }
    _running = false;
  }

  /// Waits for all save requests made before this call, including failed writes.
  Future<void> flush() => _tail;
}
