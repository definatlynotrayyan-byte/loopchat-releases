import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'profile.dart';
import 'social.dart';
import 'identity.dart';
import 'models.dart';
import 'secure_channel.dart';
import 'store.dart';
import 'transport.dart';
import 'gifs.dart';
import 'chat_controls.dart';
import 'group_membership.dart';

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
  bool supportsTyping = false;
  bool isTyping = false;
  String? typingGroupId;
  Timer? _typingExpiry;
  bool supportsReadReceipts = false;
  bool supportsMailbox = false;
  bool supportsChatControls = false;
  bool supportsProfileStatus = false;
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
  final Set<String> _announcedRevocations = {};
  final Map<String, double> transferProgress = {};
  final Map<String, Completer<void>> _groupLeaveWaiters = {};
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
        'trusted': store.friends[remoteId]?.groupContact == false,
        'handle': store.profile.handle,
        'readReceipts': true,
        'mailbox': true,
        'chatControls': true,
        'profileStatus': true,
        'typing': true,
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
      store.friends[remoteId] =
          Friend(remoteId, remoteName, channel.remoteCertificate)
            ..supportsMailbox = supportsMailbox
            ..supportsChatControls = supportsChatControls;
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
                features.length > 12 ||
                features.any((f) => f is! String || f.length > 32))) {
          throw const FormatException('Invalid features');
        }
        supportsMedia = features is List && features.contains('media-v1');
        supportsGifs = features is List && features.contains('gif-v1');
        supportsGroupIcons =
            features is List && features.contains('group-icon-v1');
        supportsChatControls =
            record['chatControls'] == true ||
            (features is List && features.contains('chat-controls-v1'));
        supportsProfileStatus =
            record['profileStatus'] == true ||
            (features is List && features.contains('profile-status-v1'));
        if ([
          'chatControls',
          'profileStatus',
        ].any((key) => record[key] != null && record[key] is! bool)) {
          throw const FormatException('Invalid experience capability');
        }
        supportsLiveness = features is List && features.contains('liveness-v1');
        if (record['typing'] != null && record['typing'] is! bool) {
          throw const FormatException('Invalid typing capability');
        }
        supportsTyping = record['typing'] == true;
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
        if (saved != null && !saved.groupContact && _remoteTrusted) {
          stage = FriendStage.trusted;
          saved.name = remoteName;
          saved.supportsMailbox = supportsMailbox;
          saved.supportsChatControls = supportsChatControls;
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
        final editedAt = checkedDate(record['editedAt']);
        if (editedAt != null && editedAt < time) {
          throw const FormatException('Invalid edit timestamp');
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
            existing.payloadFingerprint !=
                messageFingerprint(
                  text: text,
                  timestamp: time,
                  replyTo: reply as String?,
                  groupId: groupId as String?,
                  mediaId: media?.id,
                  gif: gif,
                )) {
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
            receivedAt: DateTime.now().millisecondsSinceEpoch,
            timelineOrder: normalizeTimeline(store.messages) + 1,
            replyTo: reply as String?,
            groupId: groupId as String?,
            delivery: Delivery.delivered,
            media: media,
            gif: gif,
            editedAt: editedAt,
          );
          store.messages.add(message);
          final priorDeferred = List<ChatMutation>.of(
            store.social.deferredMutations,
          );
          final priorApplied = Set<String>.of(store.social.appliedMutationIds);
          final priorPermission = store.social.permissions[remoteId];
          if (groupId == null && priorPermission == null) {
            store.social.permissions[remoteId] = DmPermission.pending;
          }
          try {
            _applyDeferredMutations(message);
            await store.save();
          } catch (_) {
            store.messages.remove(message);
            store.social.deferredMutations
              ..clear()
              ..addAll(priorDeferred);
            store.social.appliedMutationIds
              ..clear()
              ..addAll(priorApplied);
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
                    ? (supportsProfileStatus ? 14 : 12)
                    : supportsAppearance
                    ? (supportsProfileStatus ? 13 : 11)
                    : (supportsProfileStatus ? 12 : 10)) ||
            (!supportsAppearance && raw.containsKey('appearance')) ||
            (!supportsRichAppearance && raw.containsKey('ring')) ||
            (!supportsProfileStatus &&
                (raw.containsKey('status') ||
                    raw.containsKey('statusMessage')))) {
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
        final sharedName = _string(record, 'name', 48);
        friend.name = sharedName == 'LoopChat user' && profile.handle.isNotEmpty
            ? profile.handle
            : sharedName;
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
                  m.file == null &&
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
      case 'mutation':
        _requireTrusted();
        if (!supportsChatControls ||
            record.length != 2 ||
            record['event'] is! Map) {
          throw const FormatException('Unexpected chat control event');
        }
        final event = ChatMutation.fromJson(
          Map<String, dynamic>.from(record['event'] as Map),
          routedPeer: identity.id,
        );
        await _receiveMutation(event);
        await _send({'type': 'mutation-ack', 'id': event.id});
      case 'mutation-ack':
        _requireTrusted();
        if (!supportsChatControls || record.length != 2) {
          throw const FormatException(
            'Unexpected chat control acknowledgement',
          );
        }
        final id = _string(record, 'id', 32);
        final event = store.social.pendingMutations
            .where(
              (candidate) => candidate.id == id && candidate.peerId == remoteId,
            )
            .firstOrNull;
        if (event == null) {
          if (!store.social.appliedMutationIds.contains('${identity.id}:$id')) {
            throw const FormatException('Unknown chat control acknowledgement');
          }
        } else {
          store.social.pendingMutations.remove(event);
          _rememberMutation(id);
          try {
            await store.save();
          } catch (_) {
            store.social.pendingMutations.add(event);
            store.social.appliedMutationIds.remove('${identity.id}:$id');
            rethrow;
          }
          _changed();
        }
      case 'typing':
        _requireTrusted();
        if (!supportsTyping ||
            record['active'] is! bool ||
            record.keys.any(
              (key) => !['type', 'active', 'group'].contains(key),
            )) {
          throw const FormatException('Invalid typing hint');
        }
        final groupId = record['group'];
        if (groupId != null) {
          if (groupId is! String || groupId.length > 64) {
            throw const FormatException('Invalid typing scope');
          }
          final group = store.groups[groupId];
          if (group == null ||
              !group.members.contains(remoteId) ||
              !group.members.contains(identity.id) ||
              store.social.revokedIncomingGroups.contains(groupId)) {
            return;
          }
        }
        _typingExpiry?.cancel();
        isTyping = record['active'] == true;
        typingGroupId = groupId as String?;
        if (isTyping) {
          _typingExpiry = Timer(const Duration(seconds: 5), () {
            isTyping = false;
            typingGroupId = null;
            _changed();
          });
        }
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
        if (store.social.revokedIncomingGroups.contains(id)) return;
        if (existing?.authorityProof != null) return;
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
        final oldRemovals = store.social.removedGroupMembers[id] == null
            ? null
            : Set<String>.of(store.social.removedGroupMembers[id]!);
        store.groups[id] = GroupMembership.resolve(
          store,
          ChatGroup(
            id,
            remoteId,
            name,
            members.cast<String>(),
            icon: supportsGroupIcons && record.containsKey('icon')
                ? _assets[iconId]
                : existing?.icon,
          ),
        );
        try {
          GroupMembership.record(store, existing, store.groups[id]!);
          await store.save();
        } catch (_) {
          if (oldRemovals == null) {
            store.social.removedGroupMembers.remove(id);
          } else {
            store.social.removedGroupMembers[id] = oldRemovals;
          }
          if (existing == null) {
            store.groups.remove(id);
          } else {
            store.groups[id] = existing;
          }
          rethrow;
        }
        if (iconId != null) _assets.remove(iconId);
        _changed();
      case 'group-revoke':
        _requireTrusted();
        if (!supportsChatControls) {
          throw const FormatException('Unsupported group revocation');
        }
        final id = _string(record, 'id', 32);
        if (!RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(id)) {
          throw const FormatException('Invalid group revocation');
        }
        final existing = store.groups[id];
        if (existing == null) return;
        if (existing.ownerId != remoteId) {
          throw const FormatException('Unauthorized group revocation');
        }
        store.groups.remove(id);
        store.social.revokedIncomingGroups.add(id);
        try {
          await store.save();
        } catch (_) {
          store.groups[id] = existing;
          store.social.revokedIncomingGroups.remove(id);
          rethrow;
        }
        _changed();
      case 'group-leave':
        _requireTrusted();
        if (!supportsChatControls) {
          throw const FormatException('Unsupported group leave');
        }
        final id = _string(record, 'id', 32);
        final existing = store.groups[id];
        if (store.social.revokedGroupMembers[id]?.contains(remoteId) == true &&
            (existing == null ||
                (existing.ownerId == identity.id &&
                    !existing.members.contains(remoteId)))) {
          await _send({'type': 'group-leave-ack', 'id': id});
          return;
        }
        if (existing == null ||
            existing.ownerId != identity.id ||
            remoteId == identity.id ||
            !existing.members.contains(remoteId)) {
          throw const FormatException('Unauthorized group leave');
        }
        final oldMembers = List<String>.of(existing.members);
        store.social.revokedGroupMembers
            .putIfAbsent(id, () => {})
            .add(remoteId);
        existing.members.remove(remoteId);
        if (existing.members.length < 2) store.groups.remove(id);
        try {
          await store.save();
        } catch (_) {
          store.groups[id] = ChatGroup(
            existing.id,
            existing.ownerId,
            existing.name,
            oldMembers,
            icon: existing.icon,
          );
          store.social.revokedGroupMembers[id]?.remove(remoteId);
          rethrow;
        }
        await _send({'type': 'group-leave-ack', 'id': id});
        _changed();
      case 'group-leave-ack':
        _requireTrusted();
        final id = _string(record, 'id', 32);
        final waiter = _groupLeaveWaiters[id];
        if (waiter == null) {
          throw const FormatException('Unexpected group leave acknowledgement');
        }
        if (!waiter.isCompleted) waiter.complete();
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

  /// Ephemeral, authenticated TLS hints. Never persisted or queued offline.
  Future<void> sendTyping(bool active, {String? groupId}) async {
    if (_closed || stage != FriendStage.trusted || !supportsTyping) return;
    if (groupId != null) {
      final group = store.groups[groupId];
      if (group == null ||
          !group.members.contains(remoteId) ||
          !group.members.contains(identity.id)) {
        return;
      }
    }
    await _send({'type': 'typing', 'active': active, 'group': ?groupId});
  }

  Future<void> sendMessage(ChatMessage message) {
    if (message.file != null) {
      return Future.error(
        StateError('File envelopes use the durable online inbox.'),
      );
    }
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
    if ([Delivery.delivered, Delivery.declined].contains(message.delivery) ||
        message.deletedAt != null) {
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
    final previousDelivery = message.delivery;
    message.delivery = message.mailboxUploaded
        ? Delivery.sent
        : Delivery.retrying;
    message.sendAttempts++;
    message.lastAttemptAt = DateTime.now().millisecondsSinceEpoch;
    _changed();
    try {
      _awaitingReceipts[message.id] = _receiptClock.elapsedMilliseconds;
      await _send({
        'type': 'message',
        'id': message.id,
        'text': message.originalText ?? message.text,
        'time': message.timestamp,
        'reply': message.replyTo,
        'group': message.groupId,
        if (message.media != null) 'media': message.media!.id,
        if (message.gif != null && supportsGifs) 'gif': message.gif!.toJson(),
      });
    } catch (_) {
      if (![Delivery.delivered, Delivery.declined].contains(message.delivery)) {
        message.delivery = message.mailboxUploaded
            ? Delivery.sent
            : message.sendAttempts >= 5 || previousDelivery == Delivery.failed
            ? Delivery.failed
            : Delivery.retrying;
      }
      await store.save();
      rethrow;
    }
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
    if (supportsChatControls) {
      for (final entry in store.social.revokedGroupMembers.entries) {
        if (entry.value.contains(remoteId) &&
            !_announcedRevocations.contains(entry.key)) {
          await sendGroupRevocation(entry.key);
          _announcedRevocations.add(entry.key);
        }
      }
    }
    // Announce saved invitations before queued group messages on every new link.
    for (final group in store.groups.values.where(
      (g) => g.ownerId == identity.id && g.members.contains(remoteId),
    )) {
      await _announceGroup(group);
      unawaited(sendGroup(group).catchError(_fail));
    }
    await flushMutations();
    final now = _receiptClock.elapsedMilliseconds;
    for (final message
        in store.messages
            .where(
              (m) =>
                  m.peerId == remoteId &&
                  m.senderId == identity.id &&
                  m.deletedAt == null &&
                  m.delivery != Delivery.failed &&
                  ![Delivery.delivered, Delivery.declined].contains(m.delivery),
            )
            .toList()) {
      final sentAt = _awaitingReceipts[message.id];
      if (sentAt != null && now - sentAt < 5000) continue;
      if (message.sendAttempts >= 5) {
        if (message.mailboxUploaded) continue;
        message.delivery = Delivery.failed;
        await store.save();
        _changed();
        continue;
      }
      // Start media in its own serial queue; subsequent text is independent.
      if (message.media != null) {
        unawaited(sendMessage(message).catchError(_fail));
      } else {
        await sendMessage(message);
      }
    }
  }

  Future<void> sendReadReceipts() async {
    if (!store.social.readReceipts ||
        !supportsReadReceipts ||
        stage != FriendStage.trusted ||
        _closed) {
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

  void _rememberMutation(String id) =>
      ChatControls(store, identity.id).remember(id);

  void _applyDeferredMutations(ChatMessage message) =>
      ChatControls(store, identity.id).applyDeferred(message);

  Future<void> _receiveMutation(ChatMutation event) async {
    await ChatControls(store, identity.id).receive(event, remoteId);
    _changed();
  }

  Future<void> sendMutation(ChatMutation event) async {
    _requireTrusted();
    if (!supportsChatControls) {
      throw StateError('Your friend needs LoopChat V0.2.0 for this control.');
    }
    if (event.peerId != remoteId) {
      throw const FormatException('Chat control routed to the wrong peer');
    }
    await _send({
      'type': 'mutation',
      'event': event.toJson(includePeer: false),
    });
  }

  Future<void> flushMutations() async {
    if (!supportsChatControls || stage != FriendStage.trusted || _closed) {
      return;
    }
    for (final event
        in store.social.pendingMutations
            .where((event) => event.peerId == remoteId)
            .take(64)
            .toList()) {
      await sendMutation(event);
    }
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

  Future<void> sendGroupRevocation(String id) async {
    _requireTrusted();
    if (!supportsChatControls || !RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(id)) {
      throw StateError('Your friend needs LoopChat V0.2.0 for group removal.');
    }
    await _send({'type': 'group-revoke', 'id': id});
  }

  Future<void> sendGroupLeave(String id) async {
    _requireTrusted();
    if (!supportsChatControls || !RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(id)) {
      throw StateError('The group owner needs LoopChat V0.2.0.');
    }
    final waiter = _groupLeaveWaiters.putIfAbsent(id, Completer<void>.new);
    try {
      await _send({'type': 'group-leave', 'id': id});
      await waiter.future.timeout(const Duration(seconds: 15));
    } finally {
      _groupLeaveWaiters.remove(id);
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
    transferProgress[assetId] = 0;
    _changed();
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
      transferProgress[assetId] =
          (offset + 16384).clamp(0, asset.bytes.length) / asset.bytes.length;
      _changed();
    }
    await _send({'type': 'asset-end', 'id': assetId});
    transferProgress[assetId] = 1;
    _changed();
  }

  Future<void> sendProfile() => _exclusiveMedia(_sendProfile);
  Future<void> sendSocial() async {
    if (!supportsSocial || stage != FriendStage.trusted) return;
    await _send({
      'type': 'social',
      ...store.social.publicSummary(
        store.friends.values.where((f) => !f.groupContact).map((f) => f.id),
      ),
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
        includeStatus: supportsProfileStatus,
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
    _typingExpiry?.cancel();
    isTyping = false;
    typingGroupId = null;
    _transfers.clear();
    _assets.clear();
    _retryTimer?.cancel();
    _idleTimer?.cancel();
    if (stage != FriendStage.declined && stage != FriendStage.blocked) {
      stage = FriendStage.closed;
    }
    // Backend-accepted mail remains Sent when a separate live carrier closes.
    for (final message in store.messages.where(
      (m) =>
          m.peerId == remoteId &&
          !m.mailboxUploaded &&
          [Delivery.sent, Delivery.retrying].contains(m.delivery),
    )) {
      message.delivery = Delivery.retrying;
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
