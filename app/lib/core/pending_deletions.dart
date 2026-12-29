import 'dart:async';
import 'dart:convert';
import 'account.dart';
import 'identity.dart';

typedef DeleteSender = Future<void> Function(Map<String, dynamic> task);
typedef DeleteSigner =
    Map<String, dynamic> Function(DeviceIdentity identity, String address);

/// Survives local account deletion. Stores a delete-only signature, never keys.
class PendingDeletions {
  static const recordKey = 'loopchat.pending-deletions.v1';
  final AccountRecords records;
  final String queueKey;
  final DeleteSender send;
  final DeleteSigner sign;
  Future<void> _serial = Future.value();
  Future<void>? _processing;
  Timer? _timer;
  bool _disposed = false;
  PendingDeletions(
    this.records, {
    required this.send,
    required this.sign,
    this.queueKey = recordKey,
  });

  Future<T> _locked<T>(Future<T> Function() action) {
    final job = _serial.then((_) => action());
    _serial = job.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return job;
  }

  Future<List<Map<String, dynamic>>> _read() async {
    final raw = await records.read(queueKey);
    if (raw == null) return [];
    if (raw.length > 1024 * 1024) {
      throw const FormatException('Invalid deletion queue');
    }
    final rows = jsonDecode(raw);
    if (rows is! List || rows.length > 64) {
      throw const FormatException('Invalid deletion queue');
    }
    return rows.map((r) => Map<String, dynamic>.from(r as Map)).toList();
  }

  /// Must finish before erasing the local account; storage errors abort deletion.
  Future<void> enqueue(DeviceIdentity identity, String address) =>
      _locked(() async {
        final rows = await _read();
        if (rows.any((r) => r['id'] == identity.id && r['server'] == address)) {
          return;
        }
        if (rows.length >= 64) {
          throw StateError(
            'Connect online to finish pending account deletions first.',
          );
        }
        final task = sign(identity, address);
        if (task['id'] != identity.id || task['server'] != address) {
          throw StateError('Invalid deletion task');
        }
        rows.add(task);
        await records.write(queueKey, jsonEncode(rows));
      });

  Future<void> process() {
    if (_disposed) return Future.value();
    return _processing ??= _process().whenComplete(() => _processing = null);
  }

  Future<void> _process() async {
    final snapshot = await _locked(_read);
    for (final task in snapshot) {
      if (_disposed) break;
      try {
        await send(task);
      } catch (_) {
        continue;
      }
      // Only remove after an authenticated server response. A lost response is
      // retried safely; server deletion is idempotent and bound to the old key.
      await _locked(() async {
        final rows = await _read();
        rows.removeWhere(
          (r) => r['id'] == task['id'] && r['server'] == task['server'],
        );
        await records.write(queueKey, jsonEncode(rows));
      });
    }
  }

  void retry() {
    unawaited(process().catchError((Object _) {}));
  }

  void start() {
    retry();
    _timer ??= Timer.periodic(const Duration(minutes: 1), (_) => retry());
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
  }
}
