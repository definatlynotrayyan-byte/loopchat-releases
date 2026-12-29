import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:basic_utils/basic_utils.dart';
import '../core/account.dart';
import '../core/identity.dart';
import '../core/mailbox_crypto.dart';
import '../core/relay_invite.dart';

class OnlineFriendRequest {
  final String? certificate;
  final String id, username, identity, status;
  final bool incoming;
  final RelayInvite? invite;
  final Set<String> capabilities;
  OnlineFriendRequest(
    this.id,
    this.username,
    this.identity,
    this.status,
    this.incoming,
    this.invite, {
    this.certificate,
    this.capabilities = const {},
  });
  factory OnlineFriendRequest.parse(
    Map<String, dynamic> data,
    Uri server,
    String localId,
    String localUsername,
  ) {
    final id = data['id'], identity = data['identity'], status = data['status'];
    if (id is! String ||
        !RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(id) ||
        identity is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(identity) ||
        !['pending', 'accepted'].contains(status) ||
        data['incoming'] is! bool) {
      throw const FormatException('Invalid friend request');
    }
    final username = normalizeUsername(data['username'] as String);
    final incoming = data['incoming'] as bool;
    final capabilities = <String>{};
    if (data['capabilityProof'] != null) {
      final proof = verifyDirectoryProof(
        data['capabilityProof'],
        'register',
        identity,
      );
      if (proof['username'] != username ||
          proof['capabilities'] is! List ||
          proof['capabilities'].length > 12 ||
          proof['capabilities'].any(
            (c) => c is! String || !RegExp(r'^[a-z0-9-]{1,32}$').hasMatch(c),
          )) {
        throw const FormatException('Invalid signed device capabilities');
      }
      capabilities.addAll(List<String>.from(proof['capabilities']));
    }
    final requester = incoming ? identity : localId,
        recipient = incoming ? localId : identity;
    final requestProof = verifyDirectoryProof(
      data['requestProof'],
      'request',
      requester,
    );
    if (requestProof['id'] != id ||
        requestProof['identity'] != recipient ||
        requestProof['username'] != (incoming ? localUsername : username) ||
        requestProof['fromUsername'] != (incoming ? username : localUsername)) {
      throw const FormatException(
        'Friend request signature does not match this account',
      );
    }
    if (status == 'accepted') {
      final approval = verifyDirectoryProof(
        data['acceptProof'],
        'decide',
        recipient,
      );
      if (approval['id'] != id ||
          approval['decision'] != 'accept' ||
          approval['from'] != requester ||
          approval['to'] != recipient ||
          data['host'] != !incoming) {
        throw const FormatException(
          'Friend acceptance signature does not match',
        );
      }
    }
    return OnlineFriendRequest(
      id,
      username,
      identity,
      status as String,
      data['incoming'] as bool,
      status == 'accepted'
          ? RelayInvite(
              server,
              data['room'] as String,
              data['key'] as String,
              data['host'] as bool,
              expectedIdentity: identity,
              directoryApproved: true,
            )
          : null,
      certificate: status == 'accepted'
          ? (data[incoming ? 'requestProof' : 'acceptProof']
                    as Map)['certificate']
                as String
          : null,
      capabilities: capabilities,
    );
  }
}

Map<String, dynamic> verifyDirectoryProof(
  dynamic input,
  String action,
  String expectedIdentity,
) {
  if (input is! Map || input.length != 4) {
    throw const FormatException('Missing signed friend approval');
  }
  final certificate = input['certificate'],
      nonce = input['nonce'],
      payload = input['payload'],
      signature = input['signature'];
  if (certificate is! String ||
      certificate.length > 8192 ||
      certificateId(certificate) != expectedIdentity ||
      nonce is! String ||
      !RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(nonce) ||
      payload is! String ||
      payload.length > 4096 ||
      signature is! String ||
      !RegExp(r'^[A-Za-z0-9+/]{342}==$').hasMatch(signature)) {
    throw const FormatException('Invalid signed friend approval');
  }
  final keyData = X509Utils.x509CertificateFromPem(
    certificate,
  ).tbsCertificate?.subjectPublicKeyInfo;
  if (keyData == null || keyData.length != 2048 || keyData.bytes == null) {
    throw const FormatException('Invalid friend public key');
  }
  final hex = keyData.bytes!;
  final key = CryptoUtils.rsaPublicKeyFromDERBytes(
    Uint8List.fromList([
      for (var i = 0; i < hex.length; i += 2)
        int.parse(hex.substring(i, i + 2), radix: 16),
    ]),
  );
  if (!CryptoUtils.rsaVerify(
    key,
    Uint8List.fromList(
      utf8.encode(
        'LoopChat directory v1\n$nonce\n/v2/directory/$action\n$payload',
      ),
    ),
    base64Decode(signature),
  )) {
    throw const FormatException('Friend approval signature failed');
  }
  return Map<String, dynamic>.from(jsonDecode(payload) as Map);
}

/// HTTPS directory authentication uses the existing device RSA identity.
/// No password, private key, media or chat text is sent to the directory.
class OnlineServiceException extends StateError {
  final int status;
  OnlineServiceException(this.status, String message) : super(message);
}

/// A response to the ordinary RSA-signed proof over a live foreground socket.
class DirectoryStreamReply {
  final int status;
  final Map<String, dynamic> body;
  final String? nextNonce;
  const DirectoryStreamReply(this.status, this.body, this.nextNonce);
}

class DirectoryStreamUnavailable implements Exception {}

class OnlineDirectory {
  static Map<String, dynamic> deletionTask(
    DeviceIdentity identity,
    String address,
  ) {
    final server = RelayInvite.create(address).server;
    final payload = jsonEncode({
      'identity': identity.id,
      'decision': 'delete',
      'audience': server.replace(scheme: 'https').origin,
    });
    return {
      'id': identity.id,
      'server': address,
      'proof': {
        'certificate': identity.certificate,
        'payload': payload,
        'signature': base64Encode(
          CryptoUtils.rsaSign(
            CryptoUtils.rsaPrivateKeyFromPem(identity.privateKey),
            Uint8List.fromList(
              utf8.encode(
                'LoopChat directory deletion v1\n/v2/directory/delete\n$payload',
              ),
            ),
          ),
        ),
      },
    };
  }

  static Future<void> submitDeletion(Map<String, dynamic> task) async {
    final server = RelayInvite.create(task['server'] as String).server;
    final proof = Map<String, dynamic>.from(task['proof'] as Map);
    if (proof.length != 3 ||
        certificateId(proof['certificate'] as String) != task['id']) {
      throw const FormatException('Invalid deletion proof');
    }
    final payload = jsonDecode(proof['payload'] as String) as Map;
    if (payload.length != 3 ||
        payload['identity'] != task['id'] ||
        payload['decision'] != 'delete' ||
        payload['audience'] != server.replace(scheme: 'https').origin) {
      throw const FormatException('Invalid deletion destination');
    }
    // No identity private key is needed after deletion.
    final client = OnlineDirectory(
      DeviceIdentity(proof['certificate'] as String, ''),
      task['server'] as String,
    );
    try {
      final result = await client._post('delete', proof);
      if (result['ok'] != true || result['identity'] != task['id']) {
        throw const FormatException('Deletion was not acknowledged');
      }
    } finally {
      client.close();
    }
  }

  static Map<String, dynamic> logoutTask(
    DeviceIdentity identity,
    String address,
  ) {
    final server = RelayInvite.create(address).server;
    final payload = jsonEncode({
      'identity': identity.id,
      'decision': 'logout',
      'nonce': randomId(),
      'audience': server.replace(scheme: 'https').origin,
    });
    return {
      'id': identity.id,
      'server': address,
      'proof': {
        'certificate': identity.certificate,
        'payload': payload,
        'signature': base64Encode(
          CryptoUtils.rsaSign(
            CryptoUtils.rsaPrivateKeyFromPem(identity.privateKey),
            Uint8List.fromList(
              utf8.encode(
                'LoopChat directory logout v1\n/v2/directory/session-logout\n$payload',
              ),
            ),
          ),
        ),
      },
    };
  }

  static Future<void> submitLogout(Map<String, dynamic> task) async {
    final server = RelayInvite.create(task['server'] as String).server;
    final proof = Map<String, dynamic>.from(task['proof'] as Map);
    if (proof.length != 3 ||
        certificateId(proof['certificate'] as String) != task['id']) {
      throw const FormatException('Invalid deletion proof');
    }
    final payload = jsonDecode(proof['payload'] as String) as Map;
    if (payload.length != 4 ||
        payload['identity'] != task['id'] ||
        payload['decision'] != 'logout' ||
        payload['audience'] != server.replace(scheme: 'https').origin) {
      throw const FormatException('Invalid deletion destination');
    }
    // No identity private key is needed after deletion.
    final client = OnlineDirectory(
      DeviceIdentity(proof['certificate'] as String, ''),
      task['server'] as String,
    );
    try {
      final result = await client._post('session-logout', proof);
      if (result['ok'] != true || result['identity'] != task['id']) {
        throw const FormatException('Deletion was not acknowledged');
      }
    } finally {
      client.close();
    }
  }

  Set<String>? serverBlocked;
  final DeviceIdentity identity;
  final Uri server;
  String? _username;
  final HttpClient _client;
  final DateTime Function() _clock;
  final _nonces = <(String, DateTime)>[];
  Future<DirectoryStreamReply?> Function(String, Map<String, dynamic>)?
  mailTransport;
  bool _closed = false;
  OnlineDirectory(
    this.identity,
    String address, {
    HttpClient? client,
    DateTime Function()? clock,
  }) : server = RelayInvite.create(address).server,
       _clock = clock ?? DateTime.now,
       _client =
           client ??
           (HttpClient()..connectionTimeout = const Duration(seconds: 12));
  Future<Map<String, dynamic>> _post(
    String action,
    Map<String, dynamic> data, {
    bool allowStream = true,
  }) async {
    if (_closed) throw StateError('Online service is closed');
    if (allowStream &&
        const {
          'mail-send',
          'mail-fetch',
          'mail-ack',
          'mail-status',
        }.contains(action)) {
      final streamed = await mailTransport?.call(action, data);
      if (streamed != null) {
        if (streamed.status == 413) throw DirectoryStreamUnavailable();
        if (streamed.status != 200) {
          throw OnlineServiceException(
            streamed.status,
            streamed.body['error'] is String
                ? streamed.body['error'] as String
                : 'Online service unavailable',
          );
        }
        prefetchMailNonce(streamed.nextNonce);
        return streamed.body;
      }
    }
    final uri = server.replace(scheme: 'https', path: '/v2/directory/$action');
    final request = await _client
        .postUrl(uri)
        .timeout(const Duration(seconds: 12));
    request.followRedirects = false;
    request.headers.contentType = ContentType.json;
    request.add(utf8.encode(jsonEncode(data)));
    final response = await request.close().timeout(const Duration(seconds: 12));
    final next = response.headers.value('x-loopchat-nonce');
    if (!_closed &&
        response.statusCode == 200 &&
        action != 'challenge' &&
        next != null &&
        RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(next)) {
      prefetchMailNonce(next);
    }
    final bytes = BytesBuilder();
    await for (final part in response.timeout(const Duration(seconds: 12))) {
      if (bytes.length + part.length >
          ([
                'sync',
                'group-get',
                'group-change',
                'mail-fetch',
                'community',
                'file-get',
              ].contains(action)
              ? 1024 * 1024
              : 128 * 1024)) {
        throw const FormatException('Directory response too large');
      }
      bytes.add(part);
    }
    Map<String, dynamic> body;
    try {
      body = jsonDecode(utf8.decode(bytes.takeBytes())) as Map<String, dynamic>;
    } catch (_) {
      throw StateError('Online service unavailable. LoopChat will retry.');
    }
    if (response.statusCode != 200) {
      throw OnlineServiceException(
        response.statusCode,
        body['error'] is String
            ? body['error'] as String
            : 'Online service unavailable',
      );
    }
    return body;
  }

  void prefetchMailNonce(String? nonce) {
    if (_closed ||
        nonce == null ||
        !RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(nonce)) {
      return;
    }
    _nonces.removeWhere((row) => row.$1 == nonce);
    _nonces.add((nonce, _clock()));
    if (_nonces.length > 4) _nonces.removeAt(0);
  }

  Future<Map<String, dynamic>> call(
    String action,
    Map<String, dynamic> data,
  ) async {
    _nonces.removeWhere((row) {
      final age = _clock().difference(row.$2);
      return age.isNegative || age >= const Duration(seconds: 60);
    });
    // Consume synchronously before any await so concurrent calls cannot share
    // a challenge. Cached challenges remain bound to this identity and origin.
    final cached = _nonces.isEmpty ? null : _nonces.removeLast().$1;
    return _authenticatedCall(
      action,
      data,
      cached,
      retryExpired: cached != null,
    );
  }

  Future<Map<String, dynamic>> _authenticatedCall(
    String action,
    Map<String, dynamic> data,
    String? cached, {
    required bool retryExpired,
    bool allowStream = true,
  }) async {
    final nonce =
        cached ??
        (await _post('challenge', {
          'certificate': identity.certificate,
        }))['nonce'];
    if (nonce is! String || !RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(nonce)) {
      throw const FormatException('Invalid authentication challenge');
    }
    final payload = jsonEncode(data), path = '/v2/directory/$action';
    final signature = await MailboxCrypto.signDirectoryRequest(
      identity,
      nonce,
      path,
      payload,
    );
    try {
      return await _post(action, {
        'certificate': identity.certificate,
        'nonce': nonce,
        'payload': payload,
        'signature': signature,
      }, allowStream: allowStream);
    } on DirectoryStreamUnavailable {
      // The frame may have committed before the connection failed. Only the
      // idempotent mail routes use this path: retry the same immutable payload
      // with a new proof over HTTPS, never re-encrypt or assert delivery.
      return _authenticatedCall(
        action,
        data,
        null,
        retryExpired: false,
        allowStream: false,
      );
    } on OnlineServiceException catch (error) {
      // A deploy/restart can discard the server's in-memory challenge cache.
      // 401 fails before the operation; retry once with a fresh challenge.
      if (!retryExpired || error.status != 401) rethrow;
      _nonces.clear();
      return _authenticatedCall(
        action,
        data,
        null,
        retryExpired: false,
        allowStream: allowStream,
      );
    }
  }

  Future<Map<String, dynamic>> accountLoginCall(
    String action,
    Map<String, dynamic> data,
  ) {
    if (!['account-info', 'account-login'].contains(action)) {
      throw ArgumentError('Invalid login action');
    }
    return _post(action, data);
  }

  String? displayNameForRegistration;
  String? registeredDisplayName;
  bool displayNameNeedsReview = false;
  Future<String> register(String username) async {
    username = normalizeUsername(username);
    final result = await call('register', {
      'username': username,
      if (displayNameForRegistration != null)
        'displayName': displayNameForRegistration,
      'capabilities': [
        'files-v1',
        'polls-v1',
        'stickers-v1',
        'groups-v1',
        'groups-v2',
        'communities-v1',
        'community-media-v1',
        'member-dms-v1',
        'moderation-v1',
      ],
    });
    if (result['username'] != username || result['id'] != identity.id) {
      throw const FormatException('Online username identity mismatch');
    }
    registeredDisplayName = result['displayName'] as String?;
    displayNameNeedsReview = result['displayNameReview'] == true;
    return _username = username;
  }

  Future<List<OnlineFriendRequest>> sync() async {
    final data = await call('sync', {});
    if (_username == null || data['username'] != _username) {
      throw const FormatException('Online username changed');
    }
    if (data['blocked'] != null) {
      final blocked = List<String>.from(data['blocked']);
      if (blocked.length > 256 ||
          blocked.any((id) => !RegExp(r'^[a-f0-9]{64}$').hasMatch(id))) {
        throw const FormatException('Invalid block list');
      }
      serverBlocked = blocked.toSet();
    }
    final rows = data['requests'];
    if (rows is! List || rows.length > 32) {
      throw const FormatException('Invalid request list');
    }
    return rows
        .map(
          (r) => OnlineFriendRequest.parse(
            Map<String, dynamic>.from(r as Map),
            server,
            identity.id,
            _username!,
          ),
        )
        .toList();
  }

  Future<String> request(String username, {String? expectedIdentity}) async {
    username = normalizeUsername(username);
    final target = await call('resolve', {'username': username});
    if (target['username'] != username ||
        target['identity'] is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(target['identity'] as String)) {
      throw const FormatException('Invalid friend identity');
    }
    if (expectedIdentity != null && target['identity'] != expectedIdentity) {
      throw StateError(
        'This username now belongs to another account. Refresh the profile first.',
      );
    }
    return (await call('request', {
          'username': username,
          'identity': target['identity'],
          'fromUsername': _username,
          'id': randomId(),
        }))['status']
        as String;
  }

  Future<void> decide(OnlineFriendRequest request, String decision) async {
    await call('decide', {
      'id': request.id,
      'decision': decision,
      if (decision == 'accept') 'from': request.identity,
      if (decision == 'accept') 'to': identity.id,
    });
  }

  void close() {
    _closed = true;
    mailTransport = null;
    _nonces.clear();
    _client.close(force: true);
  }

  Future<void> registerPushToken(
    String? token, {
    String? platform,
    Map<String, dynamic>? preferences,
  }) async {
    await call('push-token', {
      'token': token,
      'platform': ?platform,
      'preferences': ?preferences,
    });
  }

  Future<void> notifyWaiting(String peer) async {
    await call('notify', {'peer': peer});
  }

  Future<void> unregister() async {
    await call('unregister', {});
  }
}
