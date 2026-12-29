import 'dart:async';
import 'dart:typed_data';
import 'package:loopchat/core/transport.dart';

/// SIMULATION ONLY. Exercises the actual TLS/protocol code with an in-memory
/// radio stream; this is not a Bluetooth hardware benchmark.
class MemoryLink implements PacketLink {
  @override
  final String id;
  @override
  final bool initiator;
  final input = StreamController<Uint8List>();
  late MemoryLink peer;
  final List<Uint8List> captured = [];
  Uint8List Function(Uint8List)? transform;
  bool closed = false;
  MemoryLink(this.id, this.initiator);
  @override
  Stream<Uint8List> get packets => input.stream;
  @override
  Future<void> send(Uint8List packet) async {
    if (closed || peer.closed) throw StateError('Simulated link disconnected');
    captured.add(Uint8List.fromList(packet));
    peer.input.add(
      transform?.call(Uint8List.fromList(packet)) ?? Uint8List.fromList(packet),
    );
  }

  @override
  Future<void> close() async {
    if (closed) return;
    closed = true;
    await input.close();
    if (!peer.closed) {
      peer.closed = true;
      await peer.input.close();
    }
  }

  static (MemoryLink, MemoryLink) pair() {
    final a = MemoryLink('simulated-a', true),
        b = MemoryLink('simulated-b', false);
    a.peer = b;
    b.peer = a;
    return (a, b);
  }
}
