import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'framing.dart';
import 'identity.dart';
import 'transport.dart';

/// The loopback socket is solely an adapter into Dart's standard TLS engine.
/// It binds only 127.0.0.1, never LAN/Internet, and is closed after one accept.
/// Actual inter-device TLS ciphertext travels exclusively through PacketLink.
class SecureChannel {
  final PacketLink link;
  final DeviceIdentity identity;
  final _records = StreamController<Map<String, dynamic>>.broadcast();
  final _hello = Completer<Map<String, dynamic>>();
  final _decoder = RecordDecoder();
  final String _nonce = randomId();
  final _earlyCiphertext = <Uint8List>[];
  int _earlyBytes = 0;
  StreamSubscription<Uint8List>? _wireSubscription;
  StreamSubscription<List<int>>? _bridgeSubscription;
  StreamSubscription<Uint8List>? _secureSubscription;
  Socket? _bridge;
  Socket? _raw;
  SecureSocket? _socket;
  ServerSocket? _listener;
  Future<void> _sending = Future.value();
  bool _closed = false;
  bool _gotHello = false;
  String remoteId = '';
  String remoteCertificate = '';
  String code = '';
  Stream<Map<String, dynamic>> get records => _records.stream;
  SecureChannel(this.link, this.identity);

  Future<void> start() async {
    _wireSubscription = link.packets.listen(
      _onWire,
      onError: _fail,
      onDone: () => _fail(StateError('Connection closed')),
    );
    try {
      final helloBytes = utf8.encode(
        jsonEncode({
          'v': 3,
          'certificate': identity.certificate,
          'nonce': _nonce,
        }),
      );
      await link.send(Uint8List.fromList([1, ...helloBytes]));
      final hello = await _hello.future.timeout(const Duration(seconds: 30));
      remoteCertificate = hello['certificate'] as String;
      remoteId = certificateId(remoteCertificate);
      if (remoteId == identity.id) {
        throw const FormatException('Self connection');
      }
      code = verificationCode(
        identity.id,
        _nonce,
        remoteId,
        hello['nonce'] as String,
      );
      final context = identity.contextFor(remoteCertificate);
      context.setAlpnProtocols(['loopchat/0.0.3'], !link.initiator);
      _listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = _listener!.first;
      _raw = await Socket.connect(
        InternetAddress.loopbackIPv4,
        _listener!.port,
      );
      _raw!.setOption(SocketOption.tcpNoDelay, true);
      _bridge = await accepted;
      _bridge!.setOption(SocketOption.tcpNoDelay, true);
      await _listener!.close();
      _listener = null;
      _bridgeSubscription = _bridge!.listen(
        (bytes) {
          for (var offset = 0; offset < bytes.length; offset += 16384) {
            final end = (offset + 16384).clamp(0, bytes.length);
            final packet = Uint8List.fromList([
              2,
              ...bytes.sublist(offset, end),
            ]);
            _sending = _sending
                .then((_) => link.send(packet))
                .catchError(_fail);
          }
        },
        onError: _fail,
        onDone: () => _fail(StateError('TLS bridge closed')),
      );
      for (final bytes in _earlyCiphertext) {
        _bridge!.add(bytes);
      }
      _earlyCiphertext.clear();
      _earlyBytes = 0;
      _socket =
          await (link.initiator
                  ? SecureSocket.secure(
                      _raw!,
                      context: context,
                      onBadCertificate: (cert) =>
                          sha256.convert(cert.der).toString() == remoteId,
                      supportedProtocols: ['loopchat/0.0.3'],
                    )
                  : SecureSocket.secureServer(
                      _raw!,
                      context,
                      requestClientCertificate: true,
                      requireClientCertificate: true,
                      supportedProtocols: ['loopchat/0.0.3'],
                    ))
              .timeout(const Duration(seconds: 30));
      final cert = _socket!.peerCertificate;
      if (cert == null ||
          sha256.convert(cert.der).toString() != remoteId ||
          _socket!.selectedProtocol != 'loopchat/0.0.3') {
        throw FormatException(
          'TLS peer identity mismatch (certificate: ${cert != null && sha256.convert(cert.der).toString() == remoteId}, protocol: ${_socket!.selectedProtocol})',
        );
      }
      _secureSubscription = _socket!.listen(
        (bytes) {
          try {
            for (final record in _decoder.add(bytes)) {
              final decoded = jsonDecode(utf8.decode(record));
              if (decoded is! Map<String, dynamic>) {
                throw const FormatException('Expected object');
              }
              _records.add(decoded);
            }
          } catch (error) {
            _fail(error);
          }
        },
        onError: _fail,
        onDone: () => _fail(StateError('Encrypted session closed')),
      );
    } catch (error) {
      await close();
      rethrow;
    }
  }

  void _onWire(Uint8List packet) {
    if (_closed) return;
    try {
      if (packet.length < 2 || packet.length > 32769) {
        throw const FormatException('Invalid channel packet');
      }
      if (packet[0] == 1) {
        if (_gotHello || packet.length > 9000) {
          throw const FormatException('Repeated or oversized hello');
        }
        final hello = jsonDecode(utf8.decode(packet.sublist(1)));
        if (hello is! Map<String, dynamic> ||
            hello['v'] != 3 ||
            hello['certificate'] is! String ||
            hello['nonce'] is! String ||
            !RegExp(
              r'^[A-Za-z0-9_-]{24}$',
            ).hasMatch(hello['nonce'] as String)) {
          throw const FormatException('Malformed channel hello');
        }
        certificateDer(hello['certificate'] as String);
        _gotHello = true;
        _hello.complete(hello);
      } else if (packet[0] == 2) {
        if (!_gotHello) throw const FormatException('Ciphertext before hello');
        final bytes = Uint8List.sublistView(packet, 1);
        if (_bridge != null) {
          _bridge!.add(bytes);
        } else {
          _earlyBytes += bytes.length;
          if (_earlyBytes > 128 * 1024) {
            throw const FormatException('Handshake quota exceeded');
          }
          _earlyCiphertext.add(Uint8List.fromList(bytes));
        }
      } else {
        throw const FormatException('Unknown channel packet');
      }
    } catch (error) {
      _fail(error);
    }
  }

  Future<void> send(Map<String, dynamic> record) async {
    if (_closed || _socket == null) {
      throw StateError('Encrypted connection unavailable');
    }
    _socket!.add(RecordDecoder.encode(utf8.encode(jsonEncode(record))));
    await _socket!.flush();
  }

  void _fail(Object error) {
    if (_closed) return;
    if (!_hello.isCompleted) _hello.completeError(error);
    if (!_records.isClosed) _records.addError(error);
    unawaited(close());
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _socket?.destroy();
    _raw?.destroy();
    _bridge?.destroy();
    await _listener?.close();
    await _wireSubscription?.cancel();
    await _bridgeSubscription?.cancel();
    await _secureSubscription?.cancel();
    await link.close();
    await _records.close();
  }
}
