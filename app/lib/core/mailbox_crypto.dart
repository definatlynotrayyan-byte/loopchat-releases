import 'dart:convert';
import 'dart:isolate';
import 'dart:async';
import 'dart:typed_data';
import 'package:basic_utils/basic_utils.dart';
import 'package:jose/jose.dart';
import 'identity.dart';

/// Standard nested JWS/JWE: RS256 signatures, RSA-OAEP-256 key wrapping,
/// A256GCM content encryption. Only pinned certificates are used; never accept
/// keys, algorithms or URLs supplied by an envelope or directory response.
class MailboxCrypto {
  /// Use the same worker for authenticated HTTPS requests. RSA signing must
  /// not stall scrolling while profiles/files synchronize in the background.
  static Future<String> signDirectoryRequest(
    DeviceIdentity identity,
    String nonce,
    String path,
    String payload,
  ) async =>
      await _CryptoWorker.call(
            'directory-sign',
            identity,
            '',
            'LoopChat directory v1\n$nonce\n$path\n$payload',
            0,
          )
          as String;

  static Future<String> seal(
    DeviceIdentity sender,
    String recipientCertificate,
    Map<String, dynamic> content, {
    int maximumBytes = 49152,
    bool background = true,
  }) async {
    if (background) {
      final frozen = jsonEncode(content);
      return await _CryptoWorker.call(
            'seal',
            sender,
            recipientCertificate,
            frozen,
            maximumBytes,
          )
          as String;
    }
    final recipient = certificateId(recipientCertificate);
    final signed = JsonWebSignatureBuilder()
      ..jsonContent = {...content, 'v': 1, 'from': sender.id, 'to': recipient}
      ..setProtectedHeader('typ', 'loopchat-mail-v1')
      ..setProtectedHeader('kid', sender.id)
      ..addRecipient(JsonWebKey.fromPem(sender.privateKey), algorithm: 'RS256');
    final encrypted = JsonWebEncryptionBuilder()
      ..stringContent = signed.build().toCompactSerialization()
      ..encryptionAlgorithm = 'A256GCM'
      ..setProtectedHeader('cty', 'JWS')
      ..setProtectedHeader('kid', recipient)
      ..addRecipient(
        JsonWebKey.fromPem(recipientCertificate),
        algorithm: 'RSA-OAEP-256',
      );
    final result = encrypted.build().toCompactSerialization();
    if (result.length > maximumBytes) {
      throw const FormatException('Encrypted message too large');
    }
    return result;
  }

  static Map<String, dynamic> _header(String encoded, int parts) {
    final split = encoded.split('.');
    if (split.length != parts ||
        split[0].length > 1024 ||
        split.any((s) => !RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(s))) {
      throw const FormatException('Invalid encrypted envelope');
    }
    final header = jsonDecode(
      utf8.decode(base64Url.decode(base64Url.normalize(split[0]))),
    );
    if (header is! Map<String, dynamic>) {
      throw const FormatException('Invalid envelope header');
    }
    return header;
  }

  static Future<Map<String, dynamic>> open(
    DeviceIdentity recipient,
    String senderCertificate,
    String encoded, {
    int maximumBytes = 49152,
    bool background = true,
  }) async {
    if (background) {
      return Map<String, dynamic>.from(
        await _CryptoWorker.call(
              'open',
              recipient,
              senderCertificate,
              encoded,
              maximumBytes,
            )
            as Map,
      );
    }
    if (encoded.length > maximumBytes) {
      throw const FormatException('Encrypted message too large');
    }
    final header = _header(encoded, 5);
    if (header.length != 4 ||
        header['alg'] != 'RSA-OAEP-256' ||
        header['enc'] != 'A256GCM' ||
        header['cty'] != 'JWS' ||
        header['kid'] != recipient.id) {
      throw const FormatException('Unsupported encrypted envelope');
    }
    final keys = JsonWebKeyStore()
      ..addKey(JsonWebKey.fromPem(recipient.privateKey, keyId: recipient.id));
    final signed = (await JsonWebEncryption.fromCompactSerialization(
      encoded,
    ).getPayload(keys, allowedAlgorithms: ['RSA-OAEP-256'])).stringContent;
    final signatureHeader = _header(signed, 3);
    final sender = certificateId(senderCertificate);
    if (signatureHeader.length != 3 ||
        signatureHeader['alg'] != 'RS256' ||
        signatureHeader['typ'] != 'loopchat-mail-v1' ||
        signatureHeader['kid'] != sender) {
      throw const FormatException('Unsupported message signature');
    }
    final trusted = JsonWebKeyStore()
      ..addKey(JsonWebKey.fromPem(senderCertificate, keyId: sender));
    final payload = await JsonWebSignature.fromCompactSerialization(
      signed,
    ).getPayload(trusted, allowedAlgorithms: ['RS256']);
    final content = payload.jsonContent;
    if (content is! Map<String, dynamic> ||
        content['v'] != 1 ||
        content['from'] != sender ||
        content['to'] != recipient.id ||
        content['id'] is! String ||
        !RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(content['id'])) {
      throw const FormatException('Message identity mismatch');
    }
    return content;
  }
}

// A burst of photo fragments reuses one worker instead of starting a new
// isolate and warming its crypto code for every packet. Idle workers release
// their memory; all wire-format and pinned-key checks remain in MailboxCrypto.
class _CryptoWorker {
  static Isolate? _isolate;
  static SendPort? _port;
  static ReceivePort? _responses;
  static ReceivePort? _errors;
  static Future<void>? _starting;
  static Timer? _idle;
  static int _next = 0;
  static final _jobs = <int, Completer<Object?>>{};
  static Future<void> _start() async {
    final ready = Completer<void>(), responses = ReceivePort();
    _responses = responses;
    final errors = ReceivePort();
    _errors = errors;
    errors.listen((message) {
      final error = StateError('Encrypted packet worker stopped; retry.');
      if (!ready.isCompleted) ready.completeError(error);
      for (final job in _jobs.values) {
        job.completeError(error);
      }
      _jobs.clear();
      _stop();
    });
    responses.listen((message) {
      if (message is SendPort) {
        _port = message;
        ready.complete();
        return;
      }
      final row = message as List, job = _jobs.remove(row[0]);
      if (job == null) return;
      if (row[1] == true) {
        job.complete(row[2]);
      } else {
        job.completeError(
          row[3] == 'format'
              ? FormatException(row[2] as String)
              : StateError(row[2] as String),
        );
      }
      if (_jobs.isEmpty) _idle = Timer(const Duration(seconds: 20), _stop);
    });
    try {
      _isolate = await Isolate.spawn(
        _work,
        responses.sendPort,
        debugName: 'LoopChat encrypted packets',
        onError: errors.sendPort,
        onExit: errors.sendPort,
      );
      await ready.future;
    } catch (_) {
      responses.close();
      errors.close();
      _responses = null;
      _errors = null;
      rethrow;
    }
  }

  static void _stop() {
    if (_jobs.isNotEmpty) return;
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
    _port = null;
    _responses?.close();
    _responses = null;
    _starting = null;
    _errors?.close();
    _errors = null;
  }

  static Future<Object?> call(
    String operation,
    DeviceIdentity identity,
    String certificate,
    String data,
    int maximum,
  ) async {
    _idle?.cancel();
    await (_starting ??= _start().catchError((Object error) {
      _starting = null;
      throw error;
    }));
    _idle?.cancel();
    if (_jobs.length >= 64) {
      throw StateError('Encrypted packet queue is busy; retry.');
    }
    final id = ++_next, job = Completer<Object?>();
    _jobs[id] = job;
    _port!.send([id, operation, identity, certificate, data, maximum]);
    return job.future;
  }

  static void _work(SendPort response) {
    final requests = ReceivePort();
    response.send(requests.sendPort);
    Future<void> queue = Future.value();
    requests.listen((message) {
      final row = message as List;
      queue = queue.then((_) async {
        try {
          final Object? result;
          if (row[1] == 'directory-sign') {
            result = base64Encode(
              CryptoUtils.rsaSign(
                CryptoUtils.rsaPrivateKeyFromPem(
                  (row[2] as DeviceIdentity).privateKey,
                ),
                Uint8List.fromList(utf8.encode(row[4] as String)),
              ),
            );
          } else if (row[1] == 'seal') {
            result = await MailboxCrypto.seal(
              row[2] as DeviceIdentity,
              row[3] as String,
              Map<String, dynamic>.from(jsonDecode(row[4] as String)),
              maximumBytes: row[5] as int,
              background: false,
            );
          } else {
            result = await MailboxCrypto.open(
              row[2] as DeviceIdentity,
              row[3] as String,
              row[4] as String,
              maximumBytes: row[5] as int,
              background: false,
            );
          }
          response.send([row[0], true, result]);
        } catch (error) {
          response.send([
            row[0],
            false,
            error.toString(),
            error is FormatException ? 'format' : 'state',
          ]);
        }
      });
    });
  }
}
