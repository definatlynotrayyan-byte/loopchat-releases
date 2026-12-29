import 'dart:async';
import 'dart:convert';
import 'dart:io';
import '../core/identity.dart';
import 'online_directory.dart';

/// Foreground sockets may carry durable encrypted envelopes. Consumers must
/// authenticate/decrypt and persist them; the socket never proves delivery.
/// Its credential is separate from Android's closed-app notification credential.
class MailboxHints {
  final OnlineDirectory directory;
  final Future<void> Function() synchronize;
  final Future<void> Function()? callHint;
  final Future<bool> Function(Map<String, dynamic>)? receiveMail;
  final Future<WebSocket> Function(Uri, String) connect;
  final Duration retryFloor;
  final Duration rpcTimeout;
  MailboxHints(
    this.directory, {
    required this.synchronize,
    this.callHint,
    this.receiveMail,
    Future<WebSocket> Function(Uri, String)? connect,
    this.retryFloor = const Duration(seconds: 1),
    this.rpcTimeout = const Duration(seconds: 2),
  }) : connect = connect ?? _connect;

  static Future<WebSocket> _connect(Uri uri, String credential) {
    var expired = false;
    final pending = WebSocket.connect(
      uri.toString(),
      headers: {'Authorization': 'Bearer $credential'},
      compression: CompressionOptions.compressionOff,
      maxPayloadLength: 64 * 1024,
    );
    unawaited(
      pending.then((socket) {
        if (expired) unawaited(socket.close());
      }, onError: (Object _) {}),
    );
    return pending.timeout(
      const Duration(seconds: 10),
      onTimeout: () {
        expired = true;
        throw TimeoutException('Inbox hint connection timed out');
      },
    );
  }

  final String _credential = base64Url
      .encode(randomBytes(32))
      .replaceAll('=', '');
  WebSocket? _socket;
  StreamSubscription<dynamic>? _subscription;
  Future<void>? _opening;
  Timer? _retry, _wake;
  bool _closed = false;
  bool _synchronizing = false, _pendingSync = false;
  final _packets = <Map<String, dynamic>>[];
  Future<void>? _receiving;
  bool _rpcReady = false;
  final _requests = <String, Completer<DirectoryStreamReply>>{};
  late final _transport = _sendRpc;
  int _failures = 0;

  void start() {
    if (_closed || _opening != null || _socket != null) return;
    _retry?.cancel();
    _opening = _open().whenComplete(() => _opening = null);
  }

  Future<void> _open() async {
    try {
      await directory.call('background-token', {
        'token': _credential,
        'channel': 'foreground',
        if (receiveMail != null) 'delivery': 'sealed-v1',
      });
      if (_closed) return;
      final socket = await connect(
        directory.server.replace(
          path: '/v2/directory/events/${directory.identity.id}',
        ),
        _credential,
      );
      if (_closed) {
        await socket.close();
        return;
      }
      _socket = socket;
      directory.mailTransport = _transport;
      socket.pingInterval = const Duration(seconds: 25);
      _failures = 0;
      _subscription = socket.listen(
        (event) {
          if (_closed || event is! String || event.length > 64 * 1024) return;
          try {
            final hint = jsonDecode(event);
            if (hint is Map && hint['account'] == directory.identity.id) {
              if (hint['kind'] == 'rpc-result') {
                final id = hint['id'];
                final response = _requests[id];
                if (response != null &&
                    hint['status'] is int &&
                    hint['body'] is Map) {
                  _requests.remove(id);
                  response.complete(
                    DirectoryStreamReply(
                      hint['status'],
                      Map<String, dynamic>.from(hint['body']),
                      hint['nextNonce'] is String ? hint['nextNonce'] : null,
                    ),
                  );
                }
              } else if (hint['kind'] == 'mail' &&
                  receiveMail != null &&
                  hint['mail'] is Map) {
                if (_packets.length < 32) {
                  _packets.add(Map<String, dynamic>.from(hint['mail']));
                  _startPackets();
                } else {
                  _scheduleSync();
                }
              } else if (hint['kind'] == 'call' && callHint != null) {
                unawaited(callHint!().catchError((Object _) {}));
              } else {
                if (hint['rpc'] == 'signed-v1' && receiveMail != null) {
                  _rpcReady = true;
                  directory.prefetchMailNonce(
                    hint['nextNonce'] is String ? hint['nextNonce'] : null,
                  );
                }
                _scheduleSync();
              }
            }
          } on FormatException {
            // Invalid hints cannot enter the message or receipt pipeline.
          }
        },
        onError: (Object _) => _lost(socket),
        onDone: () => _lost(socket),
        cancelOnError: true,
      );
      // Always fetch after a new connection: no reliance on receiving every
      // transient hint, including across Wi-Fi loss or a suspended process.
      _scheduleSync();
      if (callHint != null) unawaited(callHint!().catchError((Object _) {}));
    } catch (_) {
      _scheduleRetry();
    }
  }

  Future<DirectoryStreamReply?> _sendRpc(
    String action,
    Map<String, dynamic> proof,
  ) async {
    final socket = _socket;
    if (_closed ||
        !_rpcReady ||
        socket?.readyState != WebSocket.open ||
        _requests.length >= 8) {
      return null;
    }
    final id = randomId();
    final frame = jsonEncode({
      'kind': 'rpc',
      'id': id,
      'action': action,
      'body': proof,
    });
    if (utf8.encode(frame).length > 64 * 1024) return null;
    final pending = Completer<DirectoryStreamReply>();
    _requests[id] = pending;
    try {
      socket!.add(frame);
      return await pending.future.timeout(rpcTimeout);
    } catch (_) {
      // Switch to HTTPS until reconnection. Late or lost replies cannot make
      // the caller reuse an authentication challenge or lose a durable send.
      _rpcReady = false;
      throw DirectoryStreamUnavailable();
    } finally {
      _requests.remove(id);
    }
  }

  void _stopRpc() {
    _rpcReady = false;
    if (directory.mailTransport == _transport) directory.mailTransport = null;
    for (final pending in _requests.values) {
      if (!pending.isCompleted) {
        pending.completeError(DirectoryStreamUnavailable());
      }
    }
    _requests.clear();
  }

  void _startPackets() {
    if (_closed || _receiving != null || _packets.isEmpty) return;
    _receiving = _drainPackets().whenComplete(() {
      _receiving = null;
      if (!_closed && _packets.isNotEmpty) _startPackets();
    });
  }

  Future<void> _drainPackets() async {
    while (!_closed && _packets.isNotEmpty) {
      final row = _packets.removeAt(0);
      try {
        await receiveMail!(row);
      } catch (_) {
        // A failed decrypt/save cannot acknowledge or discard durable mail.
      }
      // Receipt upload and gap reconciliation run independently of incoming
      // decrypt/save work, so a slow outbox cannot delay the next arrival.
      _scheduleSync();
    }
  }

  void _scheduleSync() {
    if (_closed) return;
    _pendingSync = true;
    if (_wake != null || _synchronizing) return;
    // Coalesce hints from this event-loop turn without adding a fixed network
    // wake-up delay. MailboxEngine itself coalesces work during an active sync.
    _wake = Timer(Duration.zero, () async {
      _wake = null;
      if (_closed) return;
      _pendingSync = false;
      _synchronizing = true;
      try {
        await synchronize();
      } catch (_) {
        // A hint cannot discard durable mail. Reconciliation/reconnect retries.
      } finally {
        _synchronizing = false;
        if (_pendingSync && !_closed) _scheduleSync();
      }
    });
  }

  void _lost(WebSocket socket) {
    if (!identical(_socket, socket)) return;
    _stopRpc();
    _socket = null;
    unawaited(socket.close().catchError((Object _) {}));
    _scheduleRetry();
  }

  void _scheduleRetry() {
    if (_closed) return;
    _retry?.cancel();
    final delay = (retryFloor.inMilliseconds * (1 << _failures.clamp(0, 5)))
        .clamp(1, 30000);
    _failures++;
    _retry = Timer(Duration(milliseconds: delay), start);
  }

  Future<void> close() async {
    _closed = true;
    _stopRpc();
    _retry?.cancel();
    _wake?.cancel();
    _packets.clear();
    await _subscription?.cancel();
    await _socket?.close();
    _socket = null;
    await _opening;
    await _receiving;
  }
}
