import 'dart:typed_data';

/// Each link is one ordered, reliable stream of bounded binary records.
/// No identity or trust is inferred from its hardware address.
abstract interface class PacketLink {
  String get id;
  bool get initiator;
  Stream<Uint8List> get packets;
  Future<void> send(Uint8List packet);
  Future<void> close();
}

class NearbyPeer {
  final String id;
  final String label;
  final int rssi;
  NearbyPeer(this.id, this.label, this.rssi);
}

class RadioCapabilities {
  final bool central;
  final bool peripheral;
  final String detail;
  const RadioCapabilities(this.central, this.peripheral, this.detail);
}
