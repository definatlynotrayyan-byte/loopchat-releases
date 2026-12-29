import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import '../core/identity.dart';
import '../core/transport.dart';
import 'socket_link.dart';

bool isLocalAddress(InternetAddress address) {
  final b = address.rawAddress;
  return address.type == InternetAddressType.IPv4 &&
      (b[0] == 10 ||
          (b[0] == 172 && b[1] >= 16 && b[1] <= 31) ||
          (b[0] == 192 && b[1] == 168) ||
          (b[0] == 169 && b[1] == 254));
}

class LanTransport {
  static const discoveryPort = 47703;
  final int discoverySocketPort;
  LanTransport({this.discoverySocketPort = discoveryPort});
  static final group = InternetAddress('239.255.76.3');
  static const _native = MethodChannel('dev.loopchat/capabilities');
  final String _node = randomId();
  final _peers = StreamController<NearbyPeer>.broadcast();
  final _incoming = StreamController<PacketLink>.broadcast();
  final _status = StreamController<String>.broadcast();
  final _targets =
      <String, ({InternetAddress address, int port, DateTime seen})>{};
  final _links = <SocketPacketLink>{};
  final _interfaces = <NetworkInterface>[];
  bool _disposed = false;
  ServerSocket? _server;
  RawDatagramSocket? _udp;
  Timer? _announce;
  StreamSubscription<Socket>? _accept;
  StreamSubscription<RawSocketEvent>? _datagrams;
  Future<void>? _starting;
  bool _enabled = false;
  int _window = 0, _count = 0;
  Stream<NearbyPeer> get peers => _peers.stream;
  Stream<PacketLink> get incoming => _incoming.stream;
  Stream<String> get status => _status.stream;
  bool get enabled => _enabled;

  Future<void> start() =>
      _starting ??= _start().whenComplete(() => _starting = null);
  Future<void> _start() async {
    if (_disposed) throw StateError('Local discovery closed');
    if (_enabled) return;
    try {
      _server = await ServerSocket.bind(InternetAddress.anyIPv4, 0);
      _accept = _server!.listen((socket) {
        _links.removeWhere((l) => l.closed);
        if (!_enabled ||
            !isLocalAddress(socket.remoteAddress) ||
            _links.length >= 4) {
          socket.destroy();
          return;
        }
        final link = SocketPacketLink(
          socket,
          'lan:incoming:${randomId()}',
          false,
        );
        _links.add(link);
        _incoming.add(link);
      });
      if (Platform.isAndroid) {
        await _native.invokeMethod<void>('multicastStart');
      }
      _udp = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        discoverySocketPort,
        reuseAddress: true,
      );
      _udp!.multicastHops = 1;
      _udp!.multicastLoopback = true;
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
      );
      var joined = false;
      for (final interface in interfaces) {
        if (!interface.addresses.any(isLocalAddress)) continue;
        try {
          _udp!.joinMulticast(group, interface);
          _interfaces.add(interface);
          joined = true;
        } on SocketException {
          /* Try another interface. */
        }
      }
      if (!joined) {
        throw StateError(
          'Connect both devices to the same local Wi-Fi network',
        );
      }
      _enabled = true;
      _datagrams = _udp!.listen((event) {
        if (event != RawSocketEvent.read) return;
        Datagram? datagram;
        while ((datagram = _udp!.receive()) != null) {
          _receive(datagram!);
        }
      });
      _announce = Timer.periodic(const Duration(seconds: 2), (_) => discover());
      discover();
      _status.add('Local Wi-Fi discovery active · internet not required');
    } catch (_) {
      await _stop();
      rethrow;
    }
  }

  void discover() {
    if (!_enabled) return;
    _targets.removeWhere(
      (_, target) => DateTime.now().difference(target.seen).inSeconds > 30,
    );
    final bytes = utf8.encode(
      jsonEncode({
        'v': 3,
        'app': 'loopchat',
        'node': _node,
        'port': _server!.port,
      }),
    );
    for (final interface in _interfaces) {
      try {
        _udp!.setRawOption(
          RawSocketOption(
            RawSocketOption.levelIPv4,
            RawSocketOption.IPv4MulticastInterface,
            interface.addresses.firstWhere(isLocalAddress).rawAddress,
          ),
        );
        _udp!.send(bytes, group, discoverySocketPort);
      } on SocketException {
        // Interfaces can disappear during a Wi-Fi change; a later scan retries.
      }
    }
  }

  void _receive(Datagram datagram) {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _window > 1000) {
      _window = now;
      _count = 0;
    }
    if (++_count > 100 ||
        datagram.data.length > 512 ||
        !isLocalAddress(datagram.address)) {
      return;
    }
    try {
      final data = jsonDecode(utf8.decode(datagram.data));
      if (data is! Map || data['v'] != 3 || data['app'] != 'loopchat') return;
      final node = data['node'], port = data['port'];
      if (node is! String ||
          !RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(node) ||
          node == _node ||
          port is! int ||
          port < 1024 ||
          port > 65535) {
        return;
      }
      final id = 'lan:$node';
      if (_targets.length >= 100 && !_targets.containsKey(id)) return;
      // Use the datagram source, never an address supplied in untrusted JSON.
      _targets[id] = (
        address: datagram.address,
        port: port,
        seen: DateTime.now(),
      );
      _peers.add(NearbyPeer(id, 'Local Wi-Fi · ${node.substring(20)}', 0));
    } catch (_) {
      /* Ignore unrelated or malformed discovery packets. */
    }
  }

  Future<PacketLink> connect(String id) async {
    final target = _targets[id];
    if (!_enabled ||
        target == null ||
        DateTime.now().difference(target.seen).inSeconds > 30) {
      throw StateError('Device is no longer discoverable; scan again');
    }
    _links.removeWhere((l) => l.closed);
    if (_links.length >= 4) throw StateError('Local connection limit reached');
    final socket = await Socket.connect(
      target.address,
      target.port,
      timeout: const Duration(seconds: 5),
    );
    if (!_enabled || _links.length >= 4) {
      socket.destroy();
      throw StateError('Discovery stopped or connection limit reached');
    }
    final link = SocketPacketLink(socket, id, true);
    _links.add(link);
    return link;
  }

  Future<void> stop() async {
    try {
      await _starting;
    } catch (_) {
      /* A failed start already cleans up. */
    }
    await _stop();
  }

  Future<void> _stop() async {
    _enabled = false;
    _announce?.cancel();
    await _accept?.cancel();
    await _datagrams?.cancel();
    _udp?.close();
    _udp = null;
    await _server?.close();
    _server = null;
    for (final link in _links.toList()) {
      await link.close();
    }
    _links.clear();
    _targets.clear();
    _interfaces.clear();
    if (Platform.isAndroid) await _native.invokeMethod<void>('multicastStop');
  }

  Future<void> dispose() async {
    _disposed = true;
    await stop();
    await _peers.close();
    await _incoming.close();
    await _status.close();
  }
}
