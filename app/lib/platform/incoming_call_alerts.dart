import 'dart:async';
import '../core/live_calls.dart';

/// Serializes native ringing and cancellation. DND/answer/logout can arrive
/// while an OS show request is pending; stale completion is cancelled at once.
class IncomingCallAlerts {
  final Future<void> Function(CallSnapshot, bool) ring;
  final Future<void> Function(CallSnapshot) cancel;
  final void Function(Object) report;
  final DateTime Function() clock;
  Future<void> _tail = Future.value();
  CallSnapshot? _desired, _shown;
  bool _sound = true, _closed = false, _background = false;
  int _epoch = 0;
  Timer? _expiry;
  IncomingCallAlerts({
    required this.ring,
    required this.cancel,
    required this.report,
    DateTime Function()? clock,
  }) : clock = clock ?? DateTime.now;

  Future<void> update(
    CallSnapshot? call, {
    required bool sound,
    bool background = false,
  }) {
    if (_closed) call = null;
    if (call != null &&
        clock().millisecondsSinceEpoch >= call.createdAt + 60000) {
      call = null;
    }
    if (_desired?.id == call?.id &&
        _sound == sound &&
        _background == background) {
      return _tail;
    }
    _desired = call;
    _sound = sound;
    _background = background;
    final epoch = ++_epoch;
    _expiry?.cancel();
    if (call != null) {
      _expiry = Timer(
        Duration(
          milliseconds:
              (call.createdAt + 60000 - clock().millisecondsSinceEpoch).clamp(
                1,
                60000,
              ),
        ),
        () {
          unawaited(update(null, sound: sound));
        },
      );
    }
    return _tail = _tail
        .catchError((Object e) {
          report(e);
        })
        .then((_) async {
          if (epoch != _epoch) return;
          final previous = _shown;
          _shown = null;
          if (previous != null) {
            try {
              await cancel(previous);
            } catch (error) {
              // A failed toast cancellation must not swallow the next native
              // popup or the transition of a ringing call into the tray.
              report(error);
            }
          }
          if (epoch != _epoch || _desired == null) return;
          final next = _desired!;
          await ring(next, sound);
          if (epoch != _epoch || _closed) {
            await cancel(next);
          } else {
            _shown = next;
          }
        })
        .catchError((Object e) {
          report(e);
        });
  }

  Future<void> close() {
    _closed = true;
    _expiry?.cancel();
    return update(null, sound: false);
  }
}
