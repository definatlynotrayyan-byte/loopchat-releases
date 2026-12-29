import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import '../core/relay_invite.dart';
import '../core/transport.dart';

/// The relay carries the same inner mutual TLS records as BLE and LAN.
/// It cannot establish friend trust or provide a Delivered receipt.
class WebSocketPacketLink implements PacketLink {
  final WebSocket socket;
  @override
  final String id;
  @override
  final bool initiator;
  final _packets = StreamController<Uint8List>();
  final paired = Completer<void>();
  final ended = Completer<void>();
  late final StreamSubscription<dynamic> _input;
  bool _closed = false;
  int _earlyBytes = 0;
  WebSocketPacketLink(this.socket, this.id, this.initiator) {
    // Cancellation may precede the transport's wait for pairing. Observe the
    // error without changing the original future seen by normal callers.
    unawaited(paired.future.catchError((Object _) {}));
    // Native WebSocket ping/pong doesn't enter the app protocol.
    socket.pingInterval = const Duration(seconds: 10);
    _input = socket.listen(
      (dynamic message) {
        if (_closed) return;
        if (message == 'paired' && !paired.isCompleted) {
          paired.complete();
          return;
        }
        if (!paired.isCompleted ||
            message is! List<int> ||
            message.isEmpty ||
            message.length > 65536) {
          unawaited(close());
          return;
        }
        if (!_packets.hasListener) {
          _earlyBytes += message.length;
          if (_earlyBytes > 128 * 1024) {
            unawaited(close());
            return;
          }
        }
        _packets.add(Uint8List.fromList(message));
      },
      onError: (Object error) => unawaited(close()),
      onDone: () => unawaited(close()),
    );
  }
  @override
  Stream<Uint8List> get packets => _packets.stream;
  @override
  Future<void> send(Uint8List packet) async {
    if (_closed || !paired.isCompleted) {
      throw StateError('Relay peer is disconnected');
    }
    if (packet.isEmpty || packet.length > 65536) {
      throw const FormatException('Invalid relay packet length');
    }
    socket.add(packet);
    // This is only queueing onto the carrier, not proof of recipient delivery.
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    if (!paired.isCompleted) {
      paired.completeError(StateError('Relay connection ended before pairing'));
    }
    ended.complete();
    await _input.cancel();
    unawaited(socket.close().catchError((Object _) => null));
    unawaited(_packets.close());
  }
}

class RelayTransport {
  final Future<WebSocket> Function(RelayInvite) _dial;
  // Tests supply a pinned local TLS endpoint. The app uses system-verified WSS.
  RelayTransport({Future<WebSocket> Function(RelayInvite)? dial})
    : _dial = dial ?? _defaultDial;
  static Future<WebSocket> _defaultDial(RelayInvite invite) =>
      WebSocket.connect(
        invite.socketUri.toString(),
        headers: {HttpHeaders.authorizationHeader: 'Bearer ${invite.key}'},
      );
  final _incoming = StreamController<PacketLink>.broadcast();
  final _status = StreamController<String>.broadcast();
  final _active = <String, RelayInvite>{};
  final _links = <String, WebSocketPacketLink>{};
  final _timers = <String, Timer>{};
  final _attempts = <String, int>{};
  final _connecting = <String>{};
  final _immediateRetry = <String>{};
  bool _disposed = false;
  Stream<PacketLink> get incoming => _incoming.stream;
  Stream<String> get status => _status.stream;
  void start(RelayInvite invite) {
    if (_disposed || _active.containsKey(invite.id)) return;
    if (_active.length >= 8) {
      throw StateError('Maximum eight online invitations');
    }
    _active[invite.id] = invite;
    unawaited(_connect(invite));
  }

  void retryNow() {
    if (_disposed) return;
    for (final invite in _active.values) {
      if (_connecting.contains(invite.id)) continue;
      _timers.remove(invite.id)?.cancel();
      _attempts[invite.id] = 0;
      unawaited(_connect(invite));
    }
  }

  Future<void> networkRecovered() async {
    if (_disposed) return;
    // Android's validated-network callback can recover a socket that still
    // looks open after the old Wi-Fi disappeared. Keep invitations and keys.
    for (final id in _links.keys.toList()) {
      await reconnect(id);
    }
    retryNow();
  }

  Future<void> reconnect(String id) async {
    if (_disposed || !_active.containsKey(id)) return;
    _attempts[id] = 0;
    _timers.remove(id)?.cancel();
    if (_connecting.contains(id)) {
      _immediateRetry.add(id);
      await _links[id]?.close();
    } else {
      unawaited(_connect(_active[id]!));
    }
  }

  Future<void> _connect(RelayInvite invite) async {
    if (_disposed ||
        _active[invite.id] != invite ||
        !_connecting.add(invite.id)) {
      return;
    }
    try {
      _status.add('Online: connecting to ${invite.server.host}');
      var expired = false;
      final connection = _dial(invite);
      unawaited(
        connection
            .then((socket) {
              if (expired) unawaited(socket.close());
            })
            .catchError((Object _) {}),
      );
      final socket = await connection.timeout(
        const Duration(seconds: 15),
        onTimeout: () {
          expired = true;
          throw TimeoutException('Relay connection timeout');
        },
      );
      final link = WebSocketPacketLink(
        socket,
        'relay:${invite.id}',
        invite.host,
      );
      _links[invite.id] = link;
      if (_disposed || _active[invite.id] != invite) {
        await link.close();
        return;
      }
      _status.add(
        'Online: waiting for your friend · ${invite.room.substring(20)}',
      );
      await link.paired.future.timeout(const Duration(minutes: 5));
      if (_disposed || _active[invite.id] != invite) {
        await link.close();
        return;
      }
      _attempts[invite.id] = 0;
      _status.add('Online relay paired · identity verification still required');
      _incoming.add(link);
      await link.ended.future;
    } catch (_) {
      // Do not expose invitations, authorization headers or query strings in errors.
      if (!_disposed && _active[invite.id] == invite) {
        _status.add('Online route unavailable; messages remain Pending');
      }
    } finally {
      await _links.remove(invite.id)?.close();
      _connecting.remove(invite.id);
      if (!_disposed && _active[invite.id] == invite) {
        final attempt = (_attempts[invite.id] ?? 0) + 1;
        _attempts[invite.id] = attempt;
        final seconds = (1 << (attempt - 1).clamp(0, 5)).clamp(1, 30);
        _timers[invite.id] = Timer(
          _immediateRetry.remove(invite.id)
              ? Duration.zero
              : Duration(seconds: seconds),
          () => unawaited(_connect(invite)),
        );
      } else if (!_disposed && _active.containsKey(invite.id)) {
        unawaited(_connect(_active[invite.id]!));
      }
    }
  }

  Future<void> stop(String id) async {
    _active.remove(id);
    _immediateRetry.remove(id);
    _timers.remove(id)?.cancel();
    await _links.remove(id)?.close();
  }

  Future<void> dispose() async {
    _disposed = true;
    for (final id in _active.keys.toList()) {
      await stop(id);
    }
    await _incoming.close();
    await _status.close();
  }
}
