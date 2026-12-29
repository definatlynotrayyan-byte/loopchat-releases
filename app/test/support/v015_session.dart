// V0.0.15 protocol fixture from the preserved source ZIP. Relative imports only are adapted for tests.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:loopchat/core/profile.dart';
import 'package:loopchat/core/social.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/secure_channel.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/core/transport.dart';
import 'package:loopchat/core/gifs.dart';

enum FriendStage {
  connecting,
  available,
  requested,
  incoming,
  verifying,
  trusted,
  declined,
  blocked,
  closed,
}

/// Application trust sits above TLS: an encrypted channel alone is not a friend.
class PeerSession {
  final ChatStore store;
  final DeviceIdentity identity;
  final SecureChannel channel;
  final String? expectedIdentity;
  final bool directoryApproved;
  final _changes = StreamController<void>.broadcast();
  Stream<void> get changes => _changes.stream;
  final _received = StreamController<ChatMessage>.broadcast();
  Stream<ChatMessage> get receivedMessages => _received.stream;
  FriendStage stage = FriendStage.connecting;
  String remoteName = 'Nearby LoopChat user';
  String remoteHandle = '';
  bool supportsMedia = false;
  bool supportsProfileBackground = false;
  bool supportsAppearance = false;
  bool supportsRichAppearance = false;
  bool supportsSocial = false;
  bool supportsGifs = false;
  bool supportsGroupIcons = false;
  bool supportsLiveness = false;
  bool supportsReadReceipts = false;
  bool supportsMailbox = false;
  final Map<String, int> _awaitingSeen = {};
  String? _probe;
  final _probeClock = Stopwatch();
  final Map<String, Future<void>> _sendingMessages = {};
  final Map<
    String,
    ({
      String name,
      String mime,
      int length,
      BytesBuilder bytes,
      DateTime started,
    })
  >
  _transfers = {};
  final Map<String, MediaAsset> _assets = {};
  Future<void> _mediaOutbound = Future.value();
  String? lastError;
  String get remoteId => channel.remoteId;
  String get code => channel.code;
  bool _localVerified = false;
  bool _remoteVerified = false;
  bool _remoteTrusted = false;
  bool _introduced = false;
  bool _finalizing = false;
  bool _closed = false;
  bool _requestAfterIntro = false;
  final Map<String, int> _awaitingReceipts = {};
  final _receiptClock = Stopwatch()..start();
  final Map<String, String> _announcedGroups = {};
  int? roundTripMs;
  Future<void> _inbound = Future.value();
  Future<void> _outbound = Future.value();
  final _sendClock = Stopwatch()..start();
  final _relayClock = Stopwatch()..start();
  int _sentRecords = 0, _relayBytes = 0;
  Timer? _retryTimer;
  Timer? _idleTimer;
  StreamSubscription<Map<String, dynamic>>? _subscription;
  int _incomingCount = 0;
  int _pendingRecords = 0, _pendingBytes = 0;
  int _windowStart = DateTime.now().millisecondsSinceEpoch;

  PeerSession(
    PacketLink link,
    this.identity,
    this.store, {
    this.expectedIdentity,
    this.directoryApproved = false,
  }) : channel = SecureChannel(link, identity) {
    if (directoryApproved && expectedIdentity == null) {
      throw ArgumentError(
        'Automatic online approval requires a pinned directory identity',
      );
    }
  }

  Future<void> start({bool requestFriend = false}) async {
    _requestAfterIntro = requestFriend;
    _subscription = channel.records.listen(
      (record) {
        if (_closed) return;
        final now = DateTime.now().millisecondsSinceEpoch;
        if (now - _windowStart > 10000) {
          _windowStart = now;
          _incomingCount = 0;
        }
        final length = utf8.encode(jsonEncode(record)).length;
        if (++_incomingCount > 350 ||
            _pendingRecords >= 512 ||
            _pendingBytes + length > 8 * 1024 * 1024) {
          _fail(const FormatException('Incoming queue/rate exceeded'));
          return;
        }
        _pendingRecords++;
        _pendingBytes += length;
        _inbound = _inbound
            .then((_) => _receive(record))
            .catchError((Object error) => _fail(error))
            .whenComplete(() {
              _pendingRecords--;
              _pendingBytes -= length;
            });
      },
      onError: _fail,
      onDone: () => _fail(StateError('Device disconnected')),
    );
    try {
      await channel.start();
      if (expectedIdentity != null && remoteId != expectedIdentity) {
        throw StateError('Identity changed; re-verification required');
      }
      if (store.blocked.contains(remoteId)) {
        stage = FriendStage.blocked;
        await close();
        return;
      }
      stage = FriendStage.available;
      await _send({
        'type': 'intro',
        'name': store.profileName,
        'trusted': store.friends.containsKey(remoteId),
        'handle': store.profile.handle,
        'readReceipts': true,
        'mailbox': true,
        'features': [
          'media-v1',
          'profiles-v1',
          'profile-background-v1',
          'liveness-v1',
          'appearance-v2',
          'gif-v1',
          'social-v1',
          'group-icon-v1',
        ],
      });
      _retryTimer = Timer.periodic(const Duration(seconds: 5), (_) {
        if (stage == FriendStage.trusted) {
          if (supportsLiveness) {
            if (_probe != null &&
                _probeClock.isRunning &&
                _probeClock.elapsedMilliseconds > 30000) {
              _fail(
                StateError(
                  'Connection interrupted; reconnecting. Messages remain queued.',
                ),
              );
              return;
            }
            if (_probe == null) {
              _probe = randomId();
              _probeClock.reset();
              final probe = _probe!;
              unawaited(
                _send({'type': 'ping', 'id': probe})
                    .then((_) {
                      // Queueing a probe is not sending it. A busy carrier or slow
                      // encrypted-vault write must not expire an unsent probe.
                      if (!_closed && _probe == probe) _probeClock.start();
                    })
                    .catchError(_fail),
              );
            }
          }
          unawaited(flushPending().catchError(_fail));
        }
      });
      _idleTimer = Timer(const Duration(minutes: 3), () {
        if (stage != FriendStage.trusted) {
          _fail(StateError('Friend verification timed out'));
        }
      });
      _changed();
    } catch (error) {
      _fail(error);
      rethrow;
    }
  }

  Future<void> _send(Map<String, dynamic> record) async {
    // File throttling must never hold the shared TLS record queue. While a
    // chunk waits, text and authenticated receipts can use the reserved budget.
    if (record['type'] == 'asset-chunk') {
      if (_sendClock.elapsedMilliseconds >= 10100) {
        _sendClock.reset();
        _sentRecords = 0;
      }
      if (_sentRecords >= 240) {
        await Future<void>.delayed(
          Duration(milliseconds: 10100 - _sendClock.elapsedMilliseconds),
        );
      }
      if (channel.link.id.startsWith('relay:')) {
        final length = utf8.encode(jsonEncode(record)).length;
        if (_relayClock.elapsedMilliseconds >= 4000) {
          _relayClock.reset();
          _relayBytes = 0;
        }
        if (_relayBytes + length > 224 * 1024) {
          await Future<void>.delayed(
            Duration(milliseconds: 4010 - _relayClock.elapsedMilliseconds),
          );
          _relayClock.reset();
          _relayBytes = 0;
        }
        _relayBytes += length;
      }
    }
    final result = _outbound.then((_) async {
      // Leave headroom under the receiver's record quota. Monotonic clocks
      // avoid a system-clock change delaying a queued message indefinitely.
      if (_sendClock.elapsedMilliseconds >= 10100) {
        _sendClock.reset();
        _sentRecords = 0;
      }
      if (_sentRecords >= 300) {
        await Future<void>.delayed(
          Duration(milliseconds: 10100 - _sendClock.elapsedMilliseconds),
        );
        _sendClock.reset();
        _sentRecords = 0;
      }
      _sentRecords++;
      await channel.send(record);
    });
    _outbound = result.catchError((Object error) {
      _fail(error);
    });
    return result;
  }

  Future<void> request() async {
    if (stage != FriendStage.available) {
      throw StateError('Request is not available');
    }
    stage = FriendStage.requested;
    _changed();
    await _send({'type': 'request'});
  }

  Future<void> accept() async {
    if (stage != FriendStage.incoming) throw StateError('No incoming request');
    stage = FriendStage.verifying;
    _changed();
    await _send({'type': 'decision', 'accept': true});
    if (directoryApproved) await confirmCode(true);
  }

  Future<void> decline({bool block = false}) async {
    if (stage == FriendStage.trusted || _closed) {
      throw StateError('No pending request');
    }
    stage = block ? FriendStage.blocked : FriendStage.declined;
    if (block) {
      store.blocked.add(remoteId);
      await store.save();
    }
    _changed();
    await _send({'type': 'decision', 'accept': false});
    await close();
  }

  Future<void> confirmCode(bool matches) async {
    if (stage != FriendStage.verifying) {
      throw StateError('Verification not available');
    }
    if (!matches) {
      await decline(block: true);
      return;
    }
    if (_localVerified) return;
    _localVerified = true;
    await _send({'type': 'verified'});
    try {
      await _finishVerification();
    } catch (error) {
      _fail(error);
      rethrow;
    }
    _changed();
  }

  bool get locallyVerified => _localVerified;

  Future<void> _finishVerification() async {
    if (!_localVerified ||
        !_remoteVerified ||
        _finalizing ||
        stage == FriendStage.trusted) {
      return;
    }
    _finalizing = true;
    final previous = store.friends[remoteId];
    final previousPermission = store.social.permissions[remoteId];
    try {
      store.friends[remoteId] = Friend(
        remoteId,
        remoteName,
        channel.remoteCertificate,
      )..supportsMailbox = supportsMailbox;
      if (directoryApproved) {
        store.social.permissions[remoteId] = DmPermission.accepted;
      }
      await store.save();
      stage = FriendStage.trusted;
      _idleTimer?.cancel();
      _changed();
      unawaited(flushPending().catchError(_fail));
      unawaited(sendProfile().catchError(_fail));
    } catch (_) {
      if (stage != FriendStage.trusted) {
        if (previousPermission == null) {
          store.social.permissions.remove(remoteId);
        } else {
          store.social.permissions[remoteId] = previousPermission;
        }
        if (previous == null) {
          store.friends.remove(remoteId);
        } else {
          store.friends[remoteId] = previous;
        }
      }
      rethrow;
    } finally {
      _finalizing = false;
    }
  }

  Future<void> _receive(Map<String, dynamic> record) async {
    if (_closed) return;
    final type = record['type'];
    if (type is! String || record.length > 12) {
      throw const FormatException('Invalid record schema');
    }
    switch (type) {
      case 'intro':
        if (_introduced || record['trusted'] is! bool) {
          throw const FormatException('Invalid introduction');
        }
        remoteName = _string(record, 'name', 48);
        remoteHandle = record['handle'] == null
            ? ''
            : _string(record, 'handle', 24, allowEmpty: true);
        if (remoteHandle.isNotEmpty &&
            !RegExp(r'^[a-z0-9_]{3,24}$').hasMatch(remoteHandle)) {
          throw const FormatException('Invalid handle');
        }
        final features = record['features'];
        if (features != null &&
            (features is! List ||
                features.length > 8 ||
                features.any((f) => f is! String || f.length > 32))) {
          throw const FormatException('Invalid features');
        }
        supportsMedia = features is List && features.contains('media-v1');
        supportsGifs = features is List && features.contains('gif-v1');
        supportsGroupIcons =
            features is List && features.contains('group-icon-v1');
        supportsLiveness = features is List && features.contains('liveness-v1');
        if (record['readReceipts'] != null && record['readReceipts'] is! bool) {
          throw const FormatException('Invalid read receipt capability');
        }
        supportsReadReceipts = record['readReceipts'] == true;
        if (record['mailbox'] != null && record['mailbox'] is! bool) {
          throw const FormatException('Invalid mailbox capability');
        }
        supportsMailbox = record['mailbox'] == true;
        supportsProfileBackground =
            features is List && features.contains('profile-background-v1');
        supportsSocial = features is List && features.contains('social-v1');
        supportsAppearance =
            features is List && features.contains('appearance-v1');
        supportsRichAppearance =
            features is List && features.contains('appearance-v2');
        supportsAppearance = supportsAppearance || supportsRichAppearance;
        _remoteTrusted = record['trusted'] as bool;
        _introduced = true;
        final saved = store.friends[remoteId];
        if (saved != null && certificateId(saved.certificate) != remoteId) {
          throw StateError('Stored identity is inconsistent');
        }
        if (saved != null && _remoteTrusted) {
          stage = FriendStage.trusted;
          saved.name = remoteName;
          saved.supportsMailbox = supportsMailbox;
          await store.save();
          _idleTimer?.cancel();
          unawaited(flushPending().catchError(_fail));
          unawaited(sendProfile().catchError(_fail));
        } else if (_requestAfterIntro && stage == FriendStage.available) {
          await request();
        }
        _changed();
      case 'request':
        if (!_introduced || stage != FriendStage.available) {
          throw const FormatException('Unexpected friend request');
        }
        stage = FriendStage.incoming;
        _changed();
        if (directoryApproved) await accept();
      case 'decision':
        if (record['accept'] is! bool || stage != FriendStage.requested) {
          throw const FormatException('Unexpected friend decision');
        }
        stage = record['accept'] == true
            ? FriendStage.verifying
            : FriendStage.declined;
        _changed();
        if (stage == FriendStage.declined) await close();
        if (directoryApproved && stage == FriendStage.verifying) {
          await confirmCode(true);
        }
      case 'verified':
        if (stage != FriendStage.verifying || _remoteVerified) {
          throw const FormatException('Unexpected verification');
        }
        _remoteVerified = true;
        await _finishVerification();
        _changed();
      case 'message':
        _requireTrusted();
        final id = _string(record, 'id', 32);
        if (!RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(id)) {
          throw const FormatException('Invalid message id');
        }
        final text = _string(record, 'text', 4096, allowEmpty: false);
        final assetId = record['media'];
        if (record['gif'] != null && (!supportsGifs || assetId != null)) {
          throw const FormatException('Unexpected GIF reference');
        }
        final gif = record['gif'] == null
            ? null
            : GifBookmark.fromJson(record['gif']);
        final media = assetId == null ? null : _assets[assetId];
        if (assetId != null && (assetId is! String || media == null)) {
          throw const FormatException('Missing media');
        }
        final time = record['time'];
        if (time is! int || time < 0 || time > 4102444800000) {
          throw const FormatException('Invalid timestamp');
        }
        final reply = record['reply'];
        if (reply != null && (reply is! String || reply.length > 32)) {
          throw const FormatException('Invalid reply');
        }
        final groupId = record['group'];
        if (groupId != null) {
          if (groupId is! String) throw const FormatException('Invalid group');
          final group = store.groups[groupId];
          if (group == null ||
              !group.members.contains(remoteId) ||
              !group.members.contains(identity.id)) {
            throw const FormatException('Unauthorized group message');
          }
        }
        final existing = store.messages
            .where((m) => m.id == id && m.senderId == remoteId)
            .firstOrNull;
        if (existing != null &&
            (existing.text != text ||
                existing.timestamp != time ||
                existing.replyTo != reply ||
                existing.media?.id != media?.id ||
                (existing.gif == null
                    ? gif != null
                    : !existing.gif!.sameAs(gif)) ||
                existing.groupId != groupId)) {
          throw const FormatException(
            'Message id reused with different content',
          );
        }
        if (existing == null) {
          if (groupId == null) {
            final permission = store.social.permissions[remoteId];
            final queued = store.messages
                .where((m) => m.peerId == remoteId && m.groupId == null)
                .length;
            if (permission == DmPermission.declined ||
                (permission != DmPermission.accepted &&
                    (!store.social.allowMessageRequests || queued >= 20))) {
              if (assetId != null) _assets.remove(assetId);
              if (supportsSocial) {
                await _send({'type': 'message-rejected', 'id': id});
              } else {
                await close();
              }
              return;
            }
          }
          if (store.messages.length >= 10000) {
            throw StateError('Local message quota reached');
          }
          final message = ChatMessage(
            id: id,
            peerId: remoteId,
            senderId: remoteId,
            text: text,
            timestamp: time,
            timelineOrder: normalizeTimeline(store.messages) + 1,
            replyTo: reply as String?,
            groupId: groupId as String?,
            delivery: Delivery.delivered,
            media: media,
            gif: gif,
          );
          store.messages.add(message);
          final priorPermission = store.social.permissions[remoteId];
          if (groupId == null && priorPermission == null) {
            store.social.permissions[remoteId] = DmPermission.pending;
          }
          try {
            await store.save();
          } catch (_) {
            store.messages.remove(message);
            if (priorPermission == null && groupId == null) {
              store.social.permissions.remove(remoteId);
            }
            rethrow;
          }
          _changed();
          _received.add(message);
        }
        // Receipt is authenticated by TLS and only emitted after durable storage.
        await _send({'type': 'receipt', 'id': id});
        if (assetId != null) _assets.remove(assetId);
      case 'asset-start':
        _requireTrusted();
        final id = _string(record, 'id', 64);
        final length = record['length'];
        if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(id) ||
            length is! int ||
            length < 1 ||
            length > MediaAsset.maxBytes ||
            _transfers.containsKey(id)) {
          throw const FormatException('Invalid transfer');
        }
        _transfers.removeWhere(
          (_, t) => DateTime.now().difference(t.started).inMinutes >= 10,
        );
        if (_transfers.length >= 2 || _assets.length >= 4) {
          throw const FormatException('Media quota exceeded');
        }
        _transfers[id] = (
          name: _string(record, 'name', 120),
          mime: _string(record, 'mime', 32),
          length: length,
          bytes: BytesBuilder(copy: true),
          started: DateTime.now(),
        );
      case 'asset-chunk':
        _requireTrusted();
        final id = _string(record, 'id', 64),
            encoded = _string(record, 'data', 22000);
        final transfer = _transfers[id];
        if (transfer == null ||
            record['offset'] != transfer.bytes.length ||
            DateTime.now().difference(transfer.started).inMinutes >= 10) {
          throw const FormatException('Out-of-order media');
        }
        final chunk = base64Decode(encoded);
        if (chunk.isEmpty ||
            chunk.length > 16384 ||
            transfer.bytes.length + chunk.length > transfer.length) {
          throw const FormatException('Oversized media chunk');
        }
        transfer.bytes.add(chunk);
      case 'asset-end':
        _requireTrusted();
        final id = _string(record, 'id', 64), transfer = _transfers.remove(id);
        if (transfer == null || transfer.bytes.length != transfer.length) {
          throw const FormatException('Incomplete media');
        }
        final asset = MediaAsset(transfer.name, transfer.bytes.takeBytes());
        if (asset.id != id || asset.mime != transfer.mime) {
          throw const FormatException('Media integrity mismatch');
        }
        _assets[id] = asset;
      case 'profile':
        _requireTrusted();
        final raw = record['profile'];
        if (raw is! Map<String, dynamic> ||
            raw.length >
                (supportsRichAppearance
                    ? 12
                    : supportsAppearance
                    ? 11
                    : 10) ||
            (!supportsAppearance && raw.containsKey('appearance')) ||
            (!supportsRichAppearance && raw.containsKey('ring'))) {
          throw const FormatException('Invalid profile record');
        }
        final profile = UserProfile.fromJson(raw, metadataOnly: true);
        MediaAsset? asset(String key) {
          if (raw[key] == null) return null;
          final value = _assets[raw[key]];
          if (value == null) {
            throw const FormatException('Missing profile media');
          }
          return value;
        }
        profile.avatar = asset('avatar');
        profile.banner = asset('banner');
        final friend = store.friends[remoteId]!;
        final previous = friend.profile, previousName = friend.name;
        friend.profile = profile;
        friend.name = _string(record, 'name', 48);
        try {
          await store.save();
        } catch (_) {
          friend.profile = previous;
          friend.name = previousName;
          rethrow;
        }
        remoteHandle = profile.handle;
        remoteName = friend.name;
        _assets.remove(raw['avatar']);
        _assets.remove(raw['banner']);
        _changed();
      case 'social':
        _requireTrusted();
        if (!supportsSocial || record.length != 4) {
          throw const FormatException('Unexpected social profile');
        }
        final joined = checkedDate(record['joined']);
        final logout = checkedDate(record['logout']);
        final friends = record['friends'];
        if (friends != null &&
            (friends is! List ||
                friends.length > 500 ||
                friends.any(
                  (id) =>
                      id is! String || !RegExp(r'^[a-f0-9]{64}$').hasMatch(id),
                ) ||
                friends.toSet().length != friends.length)) {
          throw const FormatException('Invalid shared friend list');
        }
        final friend = store.friends[remoteId]!;
        final previous = (
          friend.joinedAt,
          friend.lastLogoutAt,
          friend.sharedFriendIds,
        );
        friend.joinedAt = joined;
        friend.lastLogoutAt = logout;
        friend.sharedFriendIds = (friends as List?)?.cast<String>().toSet();
        try {
          await store.save();
        } catch (_) {
          friend.joinedAt = previous.$1;
          friend.lastLogoutAt = previous.$2;
          friend.sharedFriendIds = previous.$3;
          rethrow;
        }
        _changed();
      case 'message-rejected':
        _requireTrusted();
        if (!supportsSocial) {
          throw const FormatException('Unexpected rejection');
        }
        final id = _string(record, 'id', 32);
        final message = store.messages
            .where(
              (m) =>
                  m.id == id &&
                  m.peerId == remoteId &&
                  m.senderId == identity.id &&
                  m.groupId == null,
            )
            .firstOrNull;
        if (message == null || message.delivery == Delivery.delivered) {
          throw const FormatException('Invalid rejection');
        }
        final oldDelivery = message.delivery;
        message.delivery = Delivery.declined;
        try {
          await store.save();
        } catch (_) {
          message.delivery = oldDelivery;
          rethrow;
        }
        _awaitingReceipts.remove(id);
        _changed();
      case 'receipt':
        _requireTrusted();
        final id = _string(record, 'id', 32);
        final message = store.messages
            .where(
              (m) =>
                  m.id == id &&
                  m.peerId == remoteId &&
                  m.senderId == identity.id,
            )
            .firstOrNull;
        if (message == null || message.delivery == Delivery.declined) {
          throw const FormatException('Receipt for unknown message');
        }
        final sentAt = _awaitingReceipts.remove(id);
        if (sentAt != null) {
          roundTripMs = _receiptClock.elapsedMilliseconds - sentAt;
        }
        final previousDelivery = message.delivery;
        message.delivery = Delivery.delivered;
        try {
          await store.save();
        } catch (_) {
          message.delivery = previousDelivery;
          rethrow;
        }
        _changed();
      case 'seen':
        _requireTrusted();
        if (!supportsReadReceipts) {
          throw const FormatException('Unsupported read receipt');
        }
        final entries = record['messages'];
        if (entries is! List || entries.isEmpty || entries.length > 32) {
          throw const FormatException('Invalid read receipts');
        }
        final changes =
            <ChatMessage, ({int? seen, Delivery delivery, int time})>{};
        for (final raw in entries) {
          if (raw is! Map || raw.length != 2 || raw['id'] is! String) {
            throw const FormatException('Invalid read receipt');
          }
          final time = checkedDate(raw['time']);
          final message = store.messages
              .where(
                (m) =>
                    m.id == raw['id'] &&
                    m.peerId == remoteId &&
                    m.senderId == identity.id,
              )
              .firstOrNull;
          if (time == null ||
              message == null ||
              message.delivery == Delivery.declined ||
              changes.containsKey(message)) {
            throw const FormatException('Read receipt for unknown message');
          }
          changes[message] = (
            seen: message.seenAt,
            delivery: message.delivery,
            time: time,
          );
        }
        if (changes.keys.any(
          (m) => m.seenAt == null || m.delivery != Delivery.delivered,
        )) {
          for (final entry in changes.entries) {
            entry.key.seenAt ??= entry.value.time;
            entry.key.delivery = Delivery.delivered;
          }
          try {
            await store.save();
          } catch (_) {
            for (final entry in changes.entries) {
              entry.key.seenAt = entry.value.seen;
              entry.key.delivery = entry.value.delivery;
            }
            rethrow;
          }
          _changed();
        }
        await _send({
          'type': 'seen-ack',
          'ids': changes.keys.map((m) => m.id).toList(),
        });
      case 'seen-ack':
        _requireTrusted();
        if (!supportsReadReceipts) {
          throw const FormatException('Unsupported read acknowledgement');
        }
        final ids = record['ids'];
        if (ids is! List ||
            ids.isEmpty ||
            ids.length > 32 ||
            ids.toSet().length != ids.length) {
          throw const FormatException('Invalid read acknowledgement');
        }
        final changed = <ChatMessage>[];
        for (final id in ids) {
          final message = store.messages
              .where(
                (m) =>
                    m.id == id &&
                    m.peerId == remoteId &&
                    m.senderId == remoteId &&
                    m.seenAt != null,
              )
              .firstOrNull;
          if (message == null) {
            throw const FormatException('Unknown read acknowledgement');
          }
          if (message.readReceiptPending) changed.add(message);
        }
        for (final message in changed) {
          message.readReceiptPending = false;
        }
        try {
          if (changed.isNotEmpty) await store.save();
        } catch (_) {
          for (final message in changed) {
            message.readReceiptPending = true;
          }
          rethrow;
        }
        for (final id in ids) {
          _awaitingSeen.remove(id);
        }
      case 'ping':
        _requireTrusted();
        if (!supportsLiveness) {
          throw const FormatException('Unexpected liveness probe');
        }
        final id = _string(record, 'id', 24);
        if (!RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(id)) {
          throw const FormatException('Invalid liveness probe');
        }
        await _send({'type': 'pong', 'id': id});
      case 'pong':
        _requireTrusted();
        if (!supportsLiveness || record['id'] != _probe || _probe == null) {
          throw const FormatException('Unexpected liveness response');
        }
        _probe = null;
        _probeClock.stop();
      case 'group':
        _requireTrusted();
        final id = _string(record, 'id', 32),
            name = _string(record, 'name', 48);
        final members = record['members'];
        if (!RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(id) ||
            members is! List ||
            members.length < 2 ||
            members.length > 16 ||
            members.any(
              (m) => m is! String || !RegExp(r'^[a-f0-9]{64}$').hasMatch(m),
            )) {
          throw const FormatException('Invalid group membership');
        }
        if (!members.contains(remoteId) ||
            !members.contains(identity.id) ||
            members.toSet().length != members.length) {
          throw const FormatException('Invalid group invitation');
        }
        final existing = store.groups[id];
        if (existing != null && existing.ownerId != remoteId) {
          throw const FormatException('Unauthorized membership update');
        }
        if (store.groups.length >= 100 && existing == null) {
          throw StateError('Group quota reached');
        }
        final iconId = record['icon'];
        if (iconId != null &&
            (!supportsGroupIcons ||
                iconId is! String ||
                !_assets.containsKey(iconId))) {
          throw const FormatException('Missing group icon');
        }
        store.groups[id] = ChatGroup(
          id,
          remoteId,
          name,
          members.cast<String>(),
          icon: supportsGroupIcons && record.containsKey('icon')
              ? _assets[iconId]
              : existing?.icon,
        );
        try {
          await store.save();
        } catch (_) {
          if (existing == null) {
            store.groups.remove(id);
          } else {
            store.groups[id] = existing;
          }
          rethrow;
        }
        if (iconId != null) _assets.remove(iconId);
        _changed();
      default:
        throw const FormatException('Unknown record type');
    }
  }

  void _requireTrusted() {
    if (stage != FriendStage.trusted ||
        !store.friends.containsKey(remoteId) ||
        store.blocked.contains(remoteId)) {
      throw const FormatException('Messaging requires verified friendship');
    }
  }

  static String _string(
    Map<String, dynamic> r,
    String key,
    int max, {
    bool allowEmpty = false,
  }) {
    final value = r[key];
    if (value is! String ||
        value.length > max ||
        (!allowEmpty && value.trim().isEmpty) ||
        value.contains('\u0000')) {
      throw FormatException('Invalid $key');
    }
    return value;
  }

  Future<void> _exclusiveMedia(Future<void> Function() operation) {
    final job = _mediaOutbound.then((_) => operation());
    _mediaOutbound = job.catchError((Object _) {});
    return job;
  }

  Future<void> sendMessage(ChatMessage message) {
    return _sendingMessages.putIfAbsent(message.id, () {
      final job = message.media == null
          ? _sendMessage(message)
          : _exclusiveMedia(() => _sendMessage(message));
      return job.whenComplete(() {
        _sendingMessages.remove(message.id);
      });
    });
  }

  Future<void> _sendMessage(ChatMessage message) async {
    if (message.gif != null) {
      GifBookmark.fromJson(message.gif!.toJson());
      if (message.media != null) {
        throw const FormatException('Choose one GIF source');
      }
    }
    if ([Delivery.delivered, Delivery.declined].contains(message.delivery)) {
      return;
    }
    _requireTrusted();
    if (message.peerId != remoteId ||
        message.senderId != identity.id ||
        message.text.isEmpty ||
        message.text.length > 4096) {
      throw const FormatException('Invalid outgoing message');
    }
    if (message.media != null) {
      if (!supportsMedia) {
        throw StateError(
          'Your friend needs the media update to receive this file.',
        );
      }
      await _sendAsset(message.media!);
    }
    _awaitingReceipts[message.id] = _receiptClock.elapsedMilliseconds;
    await _send({
      'type': 'message',
      'id': message.id,
      'text': message.text,
      'time': message.timestamp,
      'reply': message.replyTo,
      'group': message.groupId,
      if (message.media != null) 'media': message.media!.id,
      if (message.gif != null && supportsGifs) 'gif': message.gif!.toJson(),
    });
    // A fast receipt can arrive while flush yields. Never downgrade Delivered.
    if (![Delivery.delivered, Delivery.declined].contains(message.delivery)) {
      message.delivery = Delivery.sent;
    }
    await store.save();
    _changed();
  }

  Future<void> flushPending() async {
    if (stage != FriendStage.trusted || _closed) return;
    await sendReadReceipts();
    // Announce saved invitations before queued group messages on every new link.
    for (final group in store.groups.values.where(
      (g) => g.ownerId == identity.id && g.members.contains(remoteId),
    )) {
      await _announceGroup(group);
      unawaited(sendGroup(group).catchError(_fail));
    }
    final now = _receiptClock.elapsedMilliseconds;
    for (final message
        in store.messages
            .where(
              (m) =>
                  m.peerId == remoteId &&
                  m.senderId == identity.id &&
                  ![Delivery.delivered, Delivery.declined].contains(m.delivery),
            )
            .toList()) {
      final sentAt = _awaitingReceipts[message.id];
      if (sentAt != null && now - sentAt < 5000) continue;
      // Start media in its own serial queue; subsequent text is independent.
      if (message.media != null) {
        unawaited(sendMessage(message).catchError(_fail));
      } else {
        await sendMessage(message);
      }
    }
  }

  Future<void> sendReadReceipts() async {
    if (!supportsReadReceipts || stage != FriendStage.trusted || _closed) {
      return;
    }
    final now = _receiptClock.elapsedMilliseconds;
    final pending = store.messages
        .where(
          (m) =>
              m.peerId == remoteId &&
              m.senderId == remoteId &&
              m.seenAt != null &&
              m.readReceiptPending &&
              (now - (_awaitingSeen[m.id] ?? -5000) >= 5000),
        )
        .take(32)
        .toList();
    if (pending.isEmpty) return;
    for (final message in pending) {
      _awaitingSeen[message.id] = now;
    }
    await _send({
      'type': 'seen',
      'messages': pending.map((m) => {'id': m.id, 'time': m.seenAt}).toList(),
    });
  }

  Future<void> sendGroup(ChatGroup group) async {
    group = ChatGroup(
      group.id,
      group.ownerId,
      group.name,
      List.of(group.members),
      icon: group.icon,
    );
    await _announceGroup(group);
    if (supportsGroupIcons && group.icon != null) {
      await _exclusiveMedia(() async {
        final fingerprint = jsonEncode([
          group.name,
          group.members,
          group.icon?.id,
        ]);
        if (_announcedGroups['${group.id}:icon'] == fingerprint) return;
        await _sendAsset(group.icon!);
        await _announceGroup(group, withIcon: true);
      });
    } else if (supportsGroupIcons) {
      await _exclusiveMedia(() => _announceGroup(group, withIcon: true));
    }
  }

  Future<void> _announceGroup(ChatGroup group, {bool withIcon = false}) async {
    _requireTrusted();
    if (group.ownerId != identity.id || !group.members.contains(remoteId)) {
      throw StateError('Invalid group owner or recipient');
    }
    final fingerprint = jsonEncode([
      group.name,
      group.members,
      withIcon ? group.icon?.id : null,
    ]);
    final key = withIcon ? '${group.id}:icon' : group.id;
    if (_announcedGroups[key] == fingerprint) return;
    await _send({
      'type': 'group',
      'id': group.id,
      'name': group.name,
      'members': group.members,
      if (supportsGroupIcons && (withIcon || group.icon == null))
        'icon': withIcon ? group.icon?.id : null,
    });
    _announcedGroups[key] = fingerprint;
  }

  Future<void> _sendAsset(MediaAsset asset) async {
    _requireTrusted();
    final assetId = asset.id;
    await _send({
      'type': 'asset-start',
      'id': assetId,
      'name': asset.name,
      'mime': asset.mime,
      'length': asset.bytes.length,
    });
    for (var offset = 0; offset < asset.bytes.length; offset += 16384) {
      await _send({
        'type': 'asset-chunk',
        'id': assetId,
        'offset': offset,
        'data': base64Encode(
          asset.bytes.sublist(
            offset,
            (offset + 16384).clamp(0, asset.bytes.length),
          ),
        ),
      });
    }
    await _send({'type': 'asset-end', 'id': assetId});
  }

  Future<void> sendProfile() => _exclusiveMedia(_sendProfile);
  Future<void> sendSocial() async {
    if (!supportsSocial || stage != FriendStage.trusted) return;
    await _send({
      'type': 'social',
      ...store.social.publicSummary(store.friends.keys),
    });
  }

  Future<void> _sendProfile() async {
    if (!supportsMedia || stage != FriendStage.trusted) return;
    final profile = UserProfile.fromJson(store.profile.toJson()),
        name = store.profileName;
    if (profile.avatar != null) await _sendAsset(profile.avatar!);
    if (profile.banner != null) await _sendAsset(profile.banner!);
    await _send({
      'type': 'profile',
      'name': name,
      'profile': profile.metadata(
        includeBackground: supportsProfileBackground,
        includeAppearance: supportsAppearance,
        includeRichAppearance: supportsRichAppearance,
      ),
    });
    await sendSocial();
  }

  void _changed() {
    if (!_changes.isClosed) _changes.add(null);
  }

  void _fail(Object error) {
    if (_closed) return;
    lastError = error.toString();
    stage = FriendStage.closed;
    _changed();
    unawaited(
      close().catchError((Object closeError) {
        lastError = closeError.toString();
      }),
    );
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _transfers.clear();
    _assets.clear();
    _retryTimer?.cancel();
    _idleTimer?.cancel();
    if (stage != FriendStage.declined && stage != FriendStage.blocked) {
      stage = FriendStage.closed;
    }
    // Sent without an authenticated receipt becomes Pending on disconnection.
    for (final message in store.messages.where(
      (m) => m.peerId == remoteId && m.delivery == Delivery.sent,
    )) {
      message.delivery = Delivery.pending;
    }
    _changed();
    // Release the network carrier before disk I/O. Even a failed or stalled
    // vault write must let the relay replace the disconnected socket.
    try {
      await _subscription?.cancel();
      await channel.close();
      await store.save();
    } finally {
      await _changes.close();
      await _received.close();
    }
  }
}
