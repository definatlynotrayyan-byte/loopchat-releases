import 'dart:async';
import 'dart:typed_data';
import 'framing.dart';
import 'transport.dart';

/// BLE record framing and bounded acknowledgement retries. ACKs are flow control,
/// not proof of delivery; only a receipt inside TLS marks a chat as Delivered.
class ReliablePacketLink implements PacketLink {
  @override
  final String id;
  @override
  final bool initiator;
  final int limit;
  final Duration ackTimeout;
  final Future<void> Function(Uint8List) _write;
  final Future<void> Function() _disconnect;
  final _input = StreamController<Uint8List>();
  final _assembler = FragmentAssembler();
  final Map<int, Completer<void>> _acknowledgments = {};
  int _nextSequence = 0;
  int? _lastReceived;
  bool _closed = false;
  Future<void> _sends = Future.value();
  Future<void> _writes = Future.value();
  @override
  Stream<Uint8List> get packets => _input.stream;
  ReliablePacketLink(
    this.id,
    this.initiator,
    this.limit,
    this._write,
    this._disconnect, {
    this.ackTimeout = const Duration(seconds: 4),
  });

  Future<void> _writeRaw(Uint8List bytes) {
    final result = _writes.then((_) {
      if (_closed) {
        throw StateError('BLE link closed');
      }
      return _write(bytes);
    });
    _writes = result.catchError((Object _) {});
    return result;
  }

  void receive(Uint8List frame) {
    if (_closed) return;
    try {
      if (frame.length == 5 && frame[0] == 4) {
        final sequence = ByteData.sublistView(frame).getUint32(1);
        final ack = _acknowledgments[sequence];
        if (ack != null && !ack.isCompleted) ack.complete();
        return;
      }
      if (frame.length <= FragmentAssembler.headerLength || frame[0] != 3) {
        throw const FormatException('Invalid transport frame');
      }
      final sequence = ByteData.sublistView(frame).getUint32(1);
      if (sequence == _lastReceived) {
        if (ByteData.sublistView(frame).getUint16(5) == 0) {
          _ack(sequence);
        }
        return;
      }
      final packet = _assembler.add(frame);
      if (packet != null) {
        _lastReceived = sequence;
        _ack(sequence);
        _input.add(packet);
      }
    } on FormatException {
      // Notifications may be lost. Reset, withhold ACK, and let bounded retry
      // retransmit the whole record. Invalid input never reaches TLS.
      _assembler.reset();
    } catch (error) {
      _input.addError(error);
      unawaited(close());
    }
  }

  void _ack(int sequence) {
    final ack = Uint8List(5);
    ack[0] = 4;
    ByteData.sublistView(ack).setUint32(1, sequence);
    unawaited(
      _writeRaw(ack).catchError((Object error) {
        if (!_closed) _input.addError(error);
      }),
    );
  }

  @override
  Future<void> send(Uint8List packet) {
    final result = _sends.then((_) async {
      if (_closed) throw StateError('BLE link closed');
      final sequence = _nextSequence++;
      if (sequence > 0xffffffff) {
        throw StateError('Reconnect before transport counter exhaustion');
      }
      final ack = Completer<void>();
      _acknowledgments[sequence] = ack;
      try {
        for (var attempt = 0; attempt < 3; attempt++) {
          for (final frame in FragmentAssembler.split(
            packet,
            limit,
            sequence,
          )) {
            await _writeRaw(frame);
          }
          try {
            await ack.future.timeout(ackTimeout);
            if (_closed) {
              throw StateError('BLE link closed');
            }
            return;
          } on TimeoutException {
            if (attempt == 2) rethrow;
          }
        }
      } finally {
        _acknowledgments.remove(sequence);
      }
    });
    _sends = result.catchError((Object _) {});
    return result;
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    for (final ack in _acknowledgments.values) {
      if (!ack.isCompleted) ack.complete();
    }
    await _input.close();
    try {
      await _disconnect();
    } catch (_) {
      /* Adapter may already be gone. */
    }
  }
}
