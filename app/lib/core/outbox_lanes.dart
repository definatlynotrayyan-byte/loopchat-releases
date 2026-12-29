import 'dart:async';
import 'dart:collection';

/// Live destination lanes. Newly queued work can use an idle worker while an
/// unrelated request is outstanding. Each destination stays FIFO, bounded to
/// four concurrent requests; failures retain the durable queue for retry.
class OutboxLanes<T> {
  final String Function(T) destination, key;
  final Future<void> Function(T) send;
  final int concurrency;
  final _lanes = <String, Queue<T>>{};
  final _ready = Queue<String>();
  final _scheduled = <String>{}, _active = <String>{}, _keys = <String>{};
  Completer<void>? _idle;
  Object? _error;
  StackTrace? _stack;
  OutboxLanes({
    required this.destination,
    required this.key,
    required this.send,
    int concurrency = 4,
  }) : concurrency = concurrency.clamp(1, 4);
  Future<void> get idle => _idle?.future ?? Future.value();
  void add(Iterable<T> items) {
    for (final item in items) {
      if (!_keys.add(key(item))) continue;
      _idle ??= Completer<void>();
      final peer = destination(item);
      (_lanes[peer] ??= Queue<T>()).add(item);
      if (!_active.contains(peer) && _scheduled.add(peer)) _ready.add(peer);
    }
    _pump();
  }

  void _pump() {
    while (_active.length < concurrency && _ready.isNotEmpty) {
      final peer = _ready.removeFirst();
      _scheduled.remove(peer);
      _active.add(peer);
      unawaited(Future<void>.microtask(() => _run(peer)));
    }
    if (_active.isEmpty && _ready.isEmpty && _idle != null) {
      final done = _idle!;
      _idle = null;
      final error = _error, stack = _stack;
      _error = null;
      _stack = null;
      if (error == null) {
        done.complete();
      } else {
        done.completeError(error, stack);
      }
    }
  }

  Future<void> _run(String peer) async {
    final lane = _lanes[peer]!;
    try {
      while (lane.isNotEmpty) {
        final item = lane.removeFirst();
        try {
          await send(item);
        } finally {
          _keys.remove(key(item));
        }
      }
    } catch (error, stack) {
      _error ??= error;
      _stack ??= stack;
      for (final item in lane) {
        _keys.remove(key(item));
      }
      lane.clear();
    } finally {
      _lanes.remove(peer);
      _active.remove(peer);
      _pump();
    }
  }
}

Future<void> runOutboxLanes<T>(
  Iterable<T> items, {
  required String Function(T) destination,
  required Future<void> Function(T) send,
  int concurrency = 4,
}) async {
  var next = 0;
  final indexed = items.map((item) => (next++, item)).toList();
  final queue = OutboxLanes<(int, T)>(
    destination: (v) => destination(v.$2),
    key: (v) => '${v.$1}',
    send: (v) => send(v.$2),
    concurrency: concurrency,
  );
  queue.add(indexed);
  await queue.idle;
}
