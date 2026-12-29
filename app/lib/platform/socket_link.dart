import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import '../core/framing.dart';
import '../core/transport.dart';

/// TCP is a carrier only. PeerSession supplies mutual TLS and friend verification.
class SocketPacketLink implements PacketLink {
  final Socket socket;
  @override
  final String id;
  @override
  final bool initiator;
  final _packets = StreamController<Uint8List>();
  final _decoder = RecordDecoder();
  late final StreamSubscription<Uint8List> _input;
  bool _closed = false;
  bool get closed => _closed;
  int _earlyBytes = 0;
  Future<void> _writes = Future.value();
  SocketPacketLink(this.socket, this.id, this.initiator) {
    socket.setOption(SocketOption.tcpNoDelay, true);
    _input = socket.listen(
      (bytes) {
        if (_closed) return;
        try {
          for (final packet in _decoder.add(bytes)) {
            if (!_packets.hasListener) {
              _earlyBytes += packet.length;
              if (_earlyBytes > 128 * 1024) {
                throw const FormatException('Early packet quota exceeded');
              }
            }
            _packets.add(packet);
          }
        } catch (error) {
          _packets.addError(error);
          unawaited(close());
        }
      },
      onError: (Object error) {
        if (!_closed) _packets.addError(error);
        unawaited(close());
      },
      onDone: () => unawaited(close()),
    );
  }
  @override
  Stream<Uint8List> get packets => _packets.stream;
  @override
  Future<void> send(Uint8List packet) {
    final encoded = RecordDecoder.encode(packet);
    final job = _writes.then((_) async {
      if (_closed) throw StateError('Connection closed');
      socket.add(encoded);
      await socket.flush().timeout(const Duration(seconds: 10));
      if (_closed) throw StateError('Connection closed');
    });
    _writes = job.catchError((Object _) {});
    return job;
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    socket.destroy();
    await _input.cancel();
    // Do not await a single-subscription controller with no consumer.
    unawaited(_packets.close());
  }
}
