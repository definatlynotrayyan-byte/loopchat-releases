import '../core/outbox_lanes.dart';
import '../core/message_mentions.dart';
import 'dart:async';
import 'dart:convert';
import 'package:crypto/crypto.dart' show sha256;
import '../core/gifs.dart';
import '../core/identity.dart';
import '../core/mailbox_crypto.dart';
import '../core/models.dart';
import '../core/social.dart';
import '../core/store.dart';
import '../core/chat_controls.dart';
import '../core/group_membership.dart';
import '../core/media_mail.dart';
import '../core/profile.dart';
import '../core/file_attachment.dart';
import '../core/group_authority.dart';
import 'online_directory.dart';

/// Durable, bounded store-and-forward for text, GIF bookmarks and media.
/// Server acknowledgements mean Sent;
/// only a recipient-signed receipt means Delivered or Seen.
class MailboxEngine {
  final ChatStore store;
  final DeviceIdentity identity;
  final OnlineDirectory directory;
  final void Function(ChatMessage) received;
  final void Function() changed;
  final bool Function(String) live;
  final bool Function(String) eligible;
  final Future<void> Function(String, {bool force})? authorizeGroup;
  final Future<void> Function()? resolveContact;
  Future<void>? _syncing;
  Future<void>? _sending;
  bool _sendAgain = false;
  final _unavailablePeers = <String>{};
  late final _textLanes = OutboxLanes<ChatMessage>(
    destination: (m) => m.peerId,
    key: (m) => '${m.peerId}:${m.id}',
    send: (m) => _sendTextMessage(m, _unavailablePeers),
  );
  Future<void>? _flushingReplies;
  bool _replyAgain = false;
  Future<void> _incoming = Future.value();
  int _incomingPending = 0;
  bool _closed = false;
  bool _again = false, _mediaQueueReady = false;
  MailboxEngine(
    this.store,
    this.identity,
    this.directory, {
    required this.received,
    required this.changed,
    required this.live,
    bool Function(String)? eligible,
    this.authorizeGroup,
    this.resolveContact,
  }) : eligible = eligible ?? ((_) => true);

  Future<T> _incomingJob<T>(Future<T> Function() action) {
    _incomingPending++;
    final job = _incoming.then((_) async {
      try {
        return await action();
      } finally {
        _incomingPending--;
      }
    });
    _incoming = job.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return job;
  }

  Future<void> _incomingSaved() async {
    while (_incomingPending > 0) {
      await _incoming;
    }
  }

  /// A foreground stream is only a faster route to the same JWS/JWE parser.
  /// It never acknowledges the mailbox packet or invents a delivery receipt.
  Future<bool> receivePushed(Map<String, dynamic> row) async {
    if (_closed ||
        row['kind'] != null ||
        row['receivedAt'] is! int ||
        row['sequence'] is! int) {
      return false;
    }
    // A new roster must be fetched and verified through normal reconciliation.
    // Do not hold other incoming chats behind that network request.
    if (row['group'] != null) {
      final group = store.groups[row['group']];
      if (group == null ||
          group.deleted ||
          !group.members.contains(identity.id) ||
          row['groupRevision'] != group.authorityRevision) {
        return false;
      }
    }
    return _incomingJob(() => _acceptRow(row));
  }

  Future<bool> _acceptRow(Map row) async {
    if (_closed) return false;
    if (row['id'] is! String ||
        !RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(row['id']) ||
        row['from'] is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(row['from']) ||
        row['envelope'] is! String ||
        row['envelope'].length > 49152) {
      return false;
    }
    final peer = row['from'] as String;
    if (row['group'] == null &&
        !store.blocked.contains(peer) &&
        (store.friends[peer] == null ||
            store.friends[peer]!.groupContact &&
                store.social.memberContacts[peer] != true)) {
      await resolveContact?.call();
    }
    final friend = store.friends[peer];
    if (friend == null || store.blocked.contains(peer)) return false;
    Map<String, dynamic> content;
    Map<String, int> metadata;
    try {
      metadata = _serverMetadata(Map<String, dynamic>.from(row));
      content = await MailboxCrypto.open(
        identity,
        friend.certificate,
        row['envelope'],
      );
      if (_closed) return false;
      if (content['id'] != row['id']) {
        throw const FormatException('Mailbox identifier mismatch');
      }
      _validate(content, peer);
      _validateRouting(content, row);
    } catch (_) {
      return false;
    }
    await _receive(content, peer, server: metadata);
    return !_closed;
  }

  bool _activeGroup(String? id, String peer) {
    if (id == null) return true;
    final group = store.groups[id];
    return group != null &&
        !group.deleted &&
        group.members.contains(identity.id) &&
        group.members.contains(peer);
  }

  Future<void> sync() {
    if (_closed) return Future.value();
    _again = true;
    return _syncing ??= _drain().whenComplete(() => _syncing = null);
  }

  Future<void> _drain() async {
    while (_again && !_closed) {
      _again = false;
      await _sync();
    }
  }

  Future<void> _reply(
    String peer,
    String message,
    String status,
    int? seen, {
    int? deliveredAt,
  }) async {
    if (store.social.mailboxReplies.values.any(
      (r) =>
          r['peer'] == peer && r['message'] == message && r['status'] == status,
    )) {
      return;
    }
    if (store.social.mailboxReplies.length >= 256) {
      throw StateError('Receipt queue full');
    }
    final packet = randomId();
    final envelope =
        await MailboxCrypto.seal(identity, store.friends[peer]!.certificate, {
          'id': packet,
          'type': 'receipt',
          'message': message,
          'status': status,
          'seen': ?seen,
          'deliveredAt': ?deliveredAt,
        });
    if (_closed) throw StateError('Encrypted inbox closed');
    store.social.mailboxReplies[packet] = {
      'peer': peer,
      'message': message,
      'status': status,
      'envelope': envelope,
      'route':
          store.messages
                  .where((m) => m.id == message && m.senderId == peer)
                  .firstOrNull
                  ?.media ==
              null
          ? message
          : MediaMail.packetId(
              peer,
              message,
              store.messages
                  .where((m) => m.id == message && m.senderId == peer)
                  .first
                  .media!
                  .id,
              0,
            ),
    };
    _again = true;
  }

  Future<void> _sync() async {
    final unavailablePeers = <String>{};
    await _incomingJob(() async {
      // Persist read receipts before sending them; they survive either app closing.
      for (final message
          in store.messages
              .where(
                (m) =>
                    m.senderId != identity.id &&
                    store.social.readReceipts &&
                    m.readReceiptPending &&
                    m.seenAt != null &&
                    store.friends.containsKey(m.peerId) &&
                    !store.blocked.contains(m.peerId),
              )
              .take(8)
              .toList()) {
        if (_closed) return;
        final previous = Map<String, Map<String, String>>.from(
          store.social.mailboxReplies,
        );
        await _reply(
          message.peerId,
          message.id,
          'seen',
          message.seenAt,
          deliveredAt: message.receivedAt,
        );
        message.readReceiptPending = false;
        try {
          await store.save();
        } catch (_) {
          message.readReceiptPending = true;
          store.social.mailboxReplies
            ..clear()
            ..addAll(previous);
          rethrow;
        }
      }
    });
    await flushReceipts();
    await sendPending();
    for (final event in store.social.pendingMutations.take(8).toList()) {
      if (_closed) return;
      final peer = event.peerId;
      if (!eligible(peer) ||
          !_activeGroup(event.groupId, peer) ||
          store.blocked.contains(peer) ||
          unavailablePeers.contains(peer) ||
          store.friends[peer]?.supportsChatControls != true ||
          (event.mailboxUploadedAt != null &&
              DateTime.now().millisecondsSinceEpoch - event.mailboxUploadedAt! <
                  const Duration(days: 6).inMilliseconds)) {
        continue;
      }
      event.mailboxEnvelope ??=
          await MailboxCrypto.seal(identity, store.friends[peer]!.certificate, {
            'id': event.id,
            'type': 'mutation',
            'event': event.toJson(includePeer: false),
          });
      await store.save();
      try {
        final group = store.groups[event.groupId];
        if (group != null && authorizeGroup != null) {
          await authorizeGroup!(group.id);
        }
        if (!_activeGroup(event.groupId, peer)) continue;
        await directory.call('mail-send', {
          'id': event.id,
          'peer': peer,
          'envelope': event.mailboxEnvelope,
          'retain': true,
          'alert': false,
          if (group?.authorityProof != null) 'group': group!.id,
          if (group?.authorityProof != null)
            'groupRevision': group!.authorityRevision,
        });
      } on OnlineServiceException catch (error) {
        if (error.status == 410 && event.groupId != null) continue;
        if (![403, 404, 429].contains(error.status)) rethrow;
        unavailablePeers.add(peer);
        continue;
      }
      event.mailboxUploadedAt = DateTime.now().millisecondsSinceEpoch;
      await store.save();
    }
    // Limit work per pass. A bad authenticated sender cannot grow memory or
    // hold all other packets indefinitely. Subsequent passes drain the inbox.
    for (var batch = 0; batch < 4 && !_closed; batch++) {
      final result = await directory.call('mail-fetch', {'batch': 8});
      _mediaQueueReady = result['mediaQueue'] == 1;
      final rows = result['messages'];
      if (rows is! List || rows.length > 8) {
        throw const FormatException('Invalid encrypted inbox');
      }
      if (rows.isEmpty) break;
      final acknowledgements = <String>[];
      for (final row in rows) {
        if (_closed) return;
        if (row is! Map ||
            row['id'] is! String ||
            !RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(row['id']) ||
            row['from'] is! String ||
            row['envelope'] is! String) {
          throw const FormatException('Invalid inbox packet');
        }
        if (row['group'] is String && authorizeGroup != null) {
          try {
            await authorizeGroup!(
              row['group'],
              force:
                  (row['groupRevision'] as int? ?? 0) >
                  (store.groups[row['group']]?.authorityRevision ?? 0),
            );
          } on OnlineServiceException catch (error) {
            if ([403, 410].contains(error.status)) {
              acknowledgements.add(row['id'] as String);
              continue;
            }
            if (![400, 403, 404].contains(error.status)) rethrow;
          }
        }
        await _incomingJob(() => _acceptRow(row));
        if (_closed) return;
        acknowledgements.add(row['id'] as String);
      }
      if (acknowledgements.isNotEmpty) {
        await directory.call('mail-ack', {'ids': acknowledgements});
      }
      // Continue full inbox batches immediately, including receipt-only mail.
      if (batch == 3 && rows.length >= 2) _again = true;
    }
    if (_mediaQueueReady && !_closed) await _syncMedia();
  }

  /// Text sends do not wait behind an in-progress inbox or media refresh.
  /// A single outbox worker still owns sealing, persistence and upload per ID.
  Future<void> sendPending() {
    if (_closed) return Future.value();
    _sendAgain = true;
    if (_sending != null) _enqueueText();
    return _sending ??= _drainOutgoing().whenComplete(() => _sending = null);
  }

  Future<void> _drainOutgoing() async {
    _unavailablePeers.clear();
    while (_sendAgain && !_closed) {
      _sendAgain = false;
      _enqueueText();
      await _textLanes.idle;
    }
  }

  void _enqueueText() {
    final pending = store.messages
        .where(
          (m) =>
              m.senderId == identity.id &&
              m.deletedAt == null &&
              _activeGroup(m.groupId, m.peerId) &&
              // Exhausting a live-link retry budget does not exhaust the
              // independent durable online route. Reuse the same ID.
              ![Delivery.delivered, Delivery.declined].contains(m.delivery) &&
              (!m.mailboxUploaded ||
                  m.mailboxUploadedAt == null ||
                  DateTime.now().millisecondsSinceEpoch -
                          m.mailboxUploadedAt! >=
                      const Duration(days: 6).inMilliseconds) &&
              m.media == null &&
              (m.file == null || m.fileUploaded) &&
              !_unavailablePeers.contains(m.peerId) &&
              eligible(m.peerId) &&
              store.friends.containsKey(m.peerId) &&
              !store.blocked.contains(m.peerId),
        )
        .take(64)
        .toList();
    _textLanes.add(pending);
  }

  Future<void> _sendTextMessage(
    ChatMessage message,
    Set<String> unavailablePeers,
  ) async {
    message.mailboxSubmitting = true;
    changed();
    try {
      if (_closed) return;
      if (unavailablePeers.contains(message.peerId)) return;
      final currentGroup = store.groups[message.groupId];
      if (currentGroup != null && authorizeGroup != null) {
        try {
          await authorizeGroup!(currentGroup.id);
        } on OnlineServiceException catch (error) {
          if ([403, 410].contains(error.status)) return;
          if (![400, 403, 404].contains(error.status)) rethrow;
        }
      }
      if (!_activeGroup(message.groupId, message.peerId)) return;
      if (message.mailboxEnvelope == null) {
        final group = store.groups[message.groupId];
        message.groupAuthority = group?.authorityProof;
        message.mailboxEnvelope = await MailboxCrypto.seal(
          identity,
          store.friends[message.peerId]!.certificate,
          {
            'id': message.id,
            'type': 'message',
            'text': message.originalText ?? message.text,
            'time': message.timestamp,
            'reply': message.replyTo,
            'group': message.groupId,
            if (message.groupAuthority != null)
              'groupAuthority': message.groupAuthority,
            if (group != null && group.ownerId == identity.id)
              'groupInfo': {
                'id': group.id,
                'owner': group.ownerId,
                'name': group.name,
                'members': group.members,
              },
            if (message.gif != null) 'gif': message.gif!.toJson(),
            if (message.file != null) 'file': message.file!.toJson(),
          },
        );
        if (_closed) return;
        await store.save();
      }
      Map<String, dynamic> acknowledgement;
      try {
        acknowledgement = await directory.call('mail-send', {
          'id': message.id,
          'peer': message.peerId,
          'envelope': message.mailboxEnvelope,
          'alert': true,
          'retain': true,
          if (message.groupAuthority != null &&
              MessageMentions.parse(message.originalText ?? message.text).here)
            'here': true,
          if (message.groupId != null) 'chat': message.groupId,
          if (message.groupAuthority != null) 'group': message.groupId,
          if (message.groupAuthority != null)
            'groupRevision': GroupAuthority.verify(
              message.groupAuthority,
              currentGroup!,
            ).revision,
        });
      } on OnlineServiceException catch (error) {
        if (error.status == 409 &&
            message.groupId != null &&
            authorizeGroup != null) {
          // Never reseal an accepted packet under the same ID. A lost HTTP
          // response can coincide with a newer group membership revision.
          try {
            final accepted = await directory.call('mail-status', {
              'id': message.id,
              'peer': message.peerId,
            });
            if (accepted['hash'] !=
                sha256
                    .convert(utf8.encode(message.mailboxEnvelope!))
                    .toString()) {
              throw const FormatException('Accepted message content changed');
            }
            acknowledgement = accepted;
          } on OnlineServiceException catch (status) {
            if (status.status != 404) rethrow;
            await authorizeGroup!(message.groupId!, force: true);
            final refreshed = store.groups[message.groupId];
            final priorRevision = message.groupAuthority == null
                ? 0
                : GroupAuthority.verify(
                    message.groupAuthority,
                    currentGroup!,
                  ).revision;
            if (refreshed == null ||
                !refreshed.members.contains(identity.id) ||
                !refreshed.members.contains(message.peerId)) {
              message.delivery = Delivery.declined;
              await store.save();
              return;
            }
            message.mailboxEnvelope = null;
            message.groupAuthority = null;
            await store.save();
            if (refreshed.authorityRevision != priorRevision) {
              _again = true;
              _sendAgain = true;
            } else {
              unavailablePeers.add(message.peerId);
            }
            return;
          }
        } else {
          if (![403, 404, 429].contains(error.status)) rethrow;
          unavailablePeers.add(message.peerId);
          return;
        }
      }
      if (_closed) return;
      await _incomingJob(() async {
        // Share the receipt commit queue: a failed save must not roll back a
        // newer recipient receipt, and server acceptance is never stronger.
        if (_closed) return;
        final previous = message.delivery;
        final previousUploaded = message.mailboxUploaded;
        final previousUploadedAt = message.mailboxUploadedAt;
        final priorServerTime = message.serverReceivedAt,
            priorSequence = message.serverSequence;
        final metadata = _serverMetadata(acknowledgement);
        message.serverReceivedAt ??= metadata['receivedAt'];
        message.serverSequence ??= metadata['sequence'];
        message.mailboxUploaded = true;
        message.mailboxUploadedAt = DateTime.now().millisecondsSinceEpoch;
        if (![
          Delivery.delivered,
          Delivery.declined,
        ].contains(message.delivery)) {
          message.delivery = Delivery.sent;
        }
        try {
          await store.save();
        } catch (_) {
          message.delivery = previous;
          message.mailboxUploaded = previousUploaded;
          message.mailboxUploadedAt = previousUploadedAt;
          message.serverReceivedAt = priorServerTime;
          message.serverSequence = priorSequence;
          rethrow;
        }
      });
      changed();
      _again = true;
      _sendAgain = true;
    } finally {
      message.mailboxSubmitting = false;
      changed();
    }
  }

  /// Upload already-persisted receipts independently of slow outgoing media or
  /// inbox reconciliation. One worker owns the queue; retries keep packet IDs.
  Future<void> flushReceipts() {
    if (_closed) return Future.value();
    _replyAgain = true;
    return _flushingReplies ??= _drainReplies().whenComplete(
      () => _flushingReplies = null,
    );
  }

  Future<void> _drainReplies() async {
    final unavailablePeers = <String>{};
    while (_replyAgain && !_closed) {
      _replyAgain = false;
      await _incomingSaved();
      for (final entry
          in store.social.mailboxReplies.entries.take(8).toList()) {
        if (_closed) return;
        final peer = entry.value['peer']!;
        if (store.blocked.contains(peer) ||
            (!eligible(peer) && store.friends[peer]?.groupContact != true) ||
            unavailablePeers.contains(peer)) {
          continue;
        }
        try {
          await directory.call('mail-send', {
            'id': entry.key,
            'peer': peer,
            'envelope': entry.value['envelope'],
            'alert': false,
            'receiptFor': entry.value['route'] ?? entry.value['message'],
          });
        } on OnlineServiceException catch (error) {
          if (![403, 404, 429].contains(error.status)) rethrow;
          unavailablePeers.add(peer);
          continue;
        }
        if (_closed) return;
        store.social.mailboxReplies.remove(entry.key);
        try {
          await store.save();
        } catch (_) {
          store.social.mailboxReplies[entry.key] = entry.value;
          rethrow;
        }
      }
    }
  }

  Future<void> _syncMedia() async {
    final priorInbox = Map<String, Map<String, dynamic>>.from(
      store.social.mediaInbox,
    );
    final now = DateTime.now().millisecondsSinceEpoch;
    store.social.mediaInbox.removeWhere((key, row) {
      final peer = key.split(':').first;
      return !store.friends.containsKey(peer) ||
          store.blocked.contains(peer) ||
          now - (row['started'] as int? ?? 0) >
              const Duration(days: 7).inMilliseconds;
    });
    if (priorInbox.length != store.social.mediaInbox.length) {
      try {
        await store.save();
      } catch (_) {
        store.social.mediaInbox
          ..clear()
          ..addAll(priorInbox);
        rethrow;
      }
    }
    for (final message
        in store.messages
            .where(
              (m) =>
                  m.senderId == identity.id &&
                  m.media != null &&
                  m.deletedAt == null &&
                  _activeGroup(m.groupId, m.peerId) &&
                  ![
                    Delivery.delivered,
                    Delivery.declined,
                  ].contains(m.delivery) &&
                  eligible(m.peerId) &&
                  store.friends.containsKey(m.peerId) &&
                  !store.blocked.contains(m.peerId) &&
                  (!m.mailboxUploaded ||
                      m.mailboxUploadedAt == null ||
                      DateTime.now().millisecondsSinceEpoch -
                              m.mailboxUploadedAt! >=
                          const Duration(days: 6).inMilliseconds),
            )
            .take(4)
            .toList()) {
      final asset = message.media!, count = MediaMail.parts(message.media!) + 1;
      final routingGroup = store.groups[message.groupId];
      if (routingGroup != null && authorizeGroup != null) {
        try {
          await authorizeGroup!(routingGroup.id);
        } on OnlineServiceException catch (error) {
          if ([403, 410].contains(error.status)) continue;
          if (![400, 403, 404].contains(error.status)) rethrow;
        }
      }
      if (!_activeGroup(message.groupId, message.peerId)) continue;
      if (message.mediaMailboxPart == 0 && message.mailboxEnvelope == null) {
        message.groupAuthority = routingGroup?.authorityProof;
      }
      if (message.mailboxUploaded) {
        message.mediaMailboxPart = 0;
        message.mailboxUploaded = false;
        message.mailboxEnvelope = null;
        await store.save();
      }
      for (
        var work = 0;
        work < 8 && message.mediaMailboxPart < count && !_closed;
        work++
      ) {
        if (message.delivery == Delivery.delivered ||
            message.deletedAt != null) {
          break;
        }
        final index = message.mediaMailboxPart;
        if (message.mailboxEnvelope == null) {
          final group = store.groups[message.groupId];
          final record = {
            'id': message.id,
            'type': 'message',
            'text': message.originalText ?? message.text,
            'time': message.timestamp,
            'reply': message.replyTo,
            'group': message.groupId,
            if (message.groupAuthority != null)
              'groupAuthority': message.groupAuthority,
            if (group != null && group.ownerId == identity.id)
              'groupInfo': {
                'id': group.id,
                'owner': group.ownerId,
                'name': group.name,
                'members': group.members,
              },
          };
          message.mailboxEnvelope = await MailboxCrypto.seal(
            identity,
            store.friends[message.peerId]!.certificate,
            MediaMail.packet(identity.id, message, index, record),
          );
          await store.save();
        }
        Map<String, dynamic> acknowledgement;
        try {
          acknowledgement = await directory.call('mail-send', {
            'id': MediaMail.packetId(identity.id, message.id, asset.id, index),
            'peer': message.peerId,
            'envelope': message.mailboxEnvelope,
            'alert': index == 0,
            'kind': 'media',
            if (message.groupId != null) 'chat': message.groupId,
            if (message.groupAuthority != null) 'group': message.groupId,
            if (message.groupAuthority != null)
              'groupRevision': GroupAuthority.verify(
                message.groupAuthority,
                routingGroup!,
              ).revision,
            if (message.groupAuthority != null)
              'mediaRoot': MediaMail.packetId(
                identity.id,
                message.id,
                asset.id,
                0,
              ),
          });
        } on OnlineServiceException catch (error) {
          if (![403, 404, 409, 429].contains(error.status)) rethrow;
          break;
        }
        if (_closed) return;
        final priorEnvelope = message.mailboxEnvelope;
        message.mediaMailboxPart++;
        message.mailboxEnvelope = null;
        final priorDelivery = message.delivery;
        final priorServerTime = message.serverReceivedAt,
            priorSequence = message.serverSequence;
        if (message.mediaMailboxPart == count) {
          final metadata = _serverMetadata(acknowledgement);
          message.serverReceivedAt ??= metadata['receivedAt'];
          message.serverSequence ??= metadata['sequence'];
          message.mailboxUploaded = true;
          message.mailboxUploadedAt = DateTime.now().millisecondsSinceEpoch;
          if (message.delivery != Delivery.delivered) {
            message.delivery = Delivery.sent;
          }
        }
        try {
          await store.save();
        } catch (_) {
          message.mediaMailboxPart = index;
          message.mailboxEnvelope = priorEnvelope;
          message.mailboxUploaded = false;
          message.delivery = priorDelivery;
          message.serverReceivedAt = priorServerTime;
          message.serverSequence = priorSequence;
          rethrow;
        }
        changed();
        if (work == 7 && message.mediaMailboxPart < count) _again = true;
      }
    }
    for (var batch = 0; batch < 4 && !_closed; batch++) {
      final result = await directory.call('mail-fetch', {
        'media': true,
        'batch': 8,
      });
      final rows = result['messages'];
      if (rows is! List || rows.length > 8) {
        throw const FormatException('Invalid attachment inbox');
      }
      if (rows.isEmpty) break;
      final acknowledgements = <String>[];
      for (final row in rows) {
        if (_closed) return;
        if (row is! Map ||
            row['id'] is! String ||
            row['from'] is! String ||
            row['envelope'] is! String) {
          throw const FormatException('Invalid attachment inbox');
        }
        if (row['group'] is String && authorizeGroup != null) {
          try {
            await authorizeGroup!(
              row['group'],
              force:
                  (row['groupRevision'] as int? ?? 0) >
                  (store.groups[row['group']]?.authorityRevision ?? 0),
            );
          } on OnlineServiceException catch (error) {
            if ([403, 410].contains(error.status)) {
              acknowledgements.add(row['id'] as String);
              continue;
            }
            if (![400, 403, 404].contains(error.status)) rethrow;
          }
        }
        if (row['group'] == null &&
            !store.blocked.contains(row['from']) &&
            store.social.memberContacts[row['from']] != true) {
          await resolveContact?.call();
        }
        final peer = row['from'] as String, friend = store.friends[row['from']];
        if (friend == null || store.blocked.contains(peer)) {
          acknowledgements.add(row['id'] as String);
          continue;
        }
        final prior = Map<String, Map<String, dynamic>>.from(
          store.social.mediaInbox,
        );
        Map<String, dynamic>? complete;
        try {
          final packet = await MailboxCrypto.open(
            identity,
            friend.certificate,
            row['envelope'],
          );
          if (packet['id'] != row['id']) {
            throw const FormatException('Attachment identifier mismatch');
          }
          complete = MediaMail.receive(store.social.mediaInbox, peer, packet, (
            record,
            hash,
          ) {
            _validate(record, peer, mediaId: hash);
            _validateRouting(record, row);
          });
          if (complete != null) _validate(complete, peer);
        } catch (_) {
          store.social.mediaInbox
            ..clear()
            ..addAll(prior);
          acknowledgements.add(row['id'] as String);
          continue;
        }
        try {
          if (complete == null) {
            await store.save();
          } else {
            final message = complete;
            await _incomingJob(
              () => _receive(
                message,
                peer,
                server: _serverMetadata(Map<String, dynamic>.from(row)),
              ),
            );
          }
        } catch (_) {
          store.social.mediaInbox
            ..clear()
            ..addAll(prior);
          rethrow;
        }
        acknowledgements.add(row['id'] as String);
      }
      if (acknowledgements.isNotEmpty) {
        await directory.call('mail-ack', {'ids': acknowledgements});
      }
      if (batch == 3 && rows.length >= 2) _again = true;
    }
  }

  void _validateRouting(Map<String, dynamic> content, Map row) {
    if (content['groupAuthority'] == null) return;
    final group = store.groups[content['group']];
    if (group == null ||
        GroupAuthority.verify(content['groupAuthority'], group).revision !=
            row['groupRevision'] ||
        row['group'] != content['group']) {
      throw const FormatException(
        'Group routing does not match its signed authority',
      );
    }
  }

  void _validate(Map<String, dynamic> data, String peer, {String? mediaId}) {
    if (data['type'] == 'mutation') {
      if (data.length != 6 || data['event'] is! Map) {
        throw const FormatException('Invalid queued control');
      }
      final event = ChatMutation.fromJson(
        Map<String, dynamic>.from(data['event'] as Map),
        routedPeer: identity.id,
      );
      if (event.id != data['id']) {
        throw const FormatException('Control ID mismatch');
      }
      ChatControls(store, identity.id).validate(event, peer);
      return;
    }
    if (data['type'] == 'receipt') {
      if (![
            'delivered',
            'seen',
            'rejected',
            'control',
          ].contains(data['status']) ||
          data['message'] is! String ||
          !RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(data['message']) ||
          (data['status'] == 'seen' && checkedDate(data['seen']) == null)) {
        throw const FormatException('Invalid message receipt');
      }
      if (data.containsKey('deliveredAt') &&
          checkedDate(data['deliveredAt']) == null) {
        throw const FormatException('Invalid delivery time');
      }
      return;
    }
    if (data['type'] != 'message' ||
        data['text'] is! String ||
        (data['text'] as String).isEmpty ||
        (data['text'] as String).length > 4096 ||
        checkedDate(data['time']) == null ||
        (data['reply'] != null &&
            (data['reply'] is! String ||
                !RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(data['reply'])))) {
      throw const FormatException('Invalid queued message');
    }
    if (store.friends[peer]?.groupContact == true &&
        data['group'] == null &&
        store.social.memberContacts[peer] != true) {
      throw const FormatException('Group contacts are not approved DM friends');
    }
    if (data['gif'] != null) GifBookmark.fromJson(data['gif']);
    if (data['file'] != null) {
      if (data['gif'] != null || data['media'] != null) {
        throw const FormatException('Choose one attachment');
      }
      mediaId = FileAttachment.fromJson(data['file']).fingerprint;
    }
    if (data['media'] != null) {
      if (data['gif'] != null) {
        throw const FormatException('Choose one attachment');
      }
      mediaId = MediaAsset.fromJson(
        Map<String, dynamic>.from(data['media'] as Map),
      ).id;
    }
    if (data['group'] != null) {
      if (store.social.revokedIncomingGroups.contains(data['group'])) {
        throw const FormatException('This group membership was revoked');
      }
      if (data['group'] is! String ||
          !RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(data['group'])) {
        throw const FormatException('Invalid group');
      }
      final knownGroup = store.groups[data['group']];
      ChatGroup? group = knownGroup;
      if (data['groupInfo'] != null) {
        final info = Map<String, dynamic>.from(data['groupInfo'] as Map);
        group = ChatGroup.fromJson(info);
        if (info.length != 4 ||
            group.id != data['group'] ||
            group.ownerId != peer ||
            group.name.isEmpty ||
            group.name.length > 48 ||
            group.members.length < 2 ||
            group.members.length > 16 ||
            group.members.toSet().length != group.members.length ||
            group.members.any(
              (id) => !RegExp(r'^[a-f0-9]{64}$').hasMatch(id),
            ) ||
            (knownGroup != null &&
                knownGroup.ownerId != peer &&
                data['groupAuthority'] == null)) {
          throw const FormatException('Invalid group invitation');
        }
        group = knownGroup ?? GroupMembership.resolve(store, group);
      }
      if (group == null) throw const FormatException('Unknown group');
      final authority = data['groupAuthority'] == null
          ? null
          : GroupAuthority.verify(data['groupAuthority'], group);
      final members = authority?.members ?? group.members;
      if (!members.contains(peer) ||
          !group.members.contains(peer) ||
          !group.members.contains(identity.id) ||
          !members.contains(identity.id) ||
          authority != null &&
              (authority.id != group.id ||
                  authority.revision >
                      (store.groups[group.id]?.authorityRevision ??
                          authority.revision))) {
        throw const FormatException('Unapproved group message');
      }
    }
    final existing = store.messages
        .where((m) => m.id == data['id'] && m.senderId == peer)
        .firstOrNull;
    if (existing != null &&
        existing.payloadFingerprint !=
            messageFingerprint(
              text: data['text'],
              timestamp: data['time'],
              replyTo: data['reply'],
              groupId: data['group'],
              mediaId: mediaId,
              gif: data['gif'] == null
                  ? null
                  : GifBookmark.fromJson(data['gif']),
            )) {
      throw const FormatException('Reused message identifier');
    }
  }

  static Map<String, int> _serverMetadata(Map<String, dynamic> row) {
    final result = <String, int>{};
    if (row['here'] == true) result['here'] = 1;
    if (row['receivedAt'] != null) {
      final time = checkedDate(row['receivedAt']);
      if (time == null) throw const FormatException('Invalid server time');
      result['receivedAt'] = time;
    }
    if (row['sequence'] != null) {
      final sequence = row['sequence'];
      if (sequence is! int || sequence < 1 || sequence > 9007199254740991) {
        throw const FormatException('Invalid server sequence');
      }
      result['sequence'] = sequence;
    }
    return result;
  }

  Future<void> _receive(
    Map<String, dynamic> data,
    String peer, {
    Map<String, int>? server,
  }) async {
    if (data['type'] == 'mutation') {
      final event = ChatMutation.fromJson(
        Map<String, dynamic>.from(data['event'] as Map),
        routedPeer: identity.id,
      );
      await ChatControls(store, identity.id).receive(event, peer);
      await _reply(peer, event.id, 'control', null);
      await store.save();
      changed();
      return;
    }
    if (data['type'] == 'receipt') {
      if (data['status'] == 'control') {
        final event = store.social.pendingMutations
            .where(
              (event) => event.id == data['message'] && event.peerId == peer,
            )
            .firstOrNull;
        if (event == null) return;
        store.social.pendingMutations.remove(event);
        try {
          await store.save();
        } catch (_) {
          store.social.pendingMutations.add(event);
          rethrow;
        }
        changed();
        return;
      }
      final message = store.messages
          .where(
            (m) =>
                m.id == data['message'] &&
                m.peerId == peer &&
                m.senderId == identity.id &&
                m.delivery != Delivery.declined,
          )
          .firstOrNull;
      if (message == null) return;
      final previous = message.delivery, seen = message.seenAt;
      final priorDeliveredAt = message.recipientDeliveredAt;
      message.delivery = data['status'] == 'rejected'
          ? Delivery.declined
          : Delivery.delivered;
      if (data['status'] == 'seen') {
        message.seenAt ??= checkedDate(data['seen']);
      }
      if (data['status'] == 'seen' || data['status'] == 'delivered') {
        message.recipientDeliveredAt ??= checkedDate(data['deliveredAt']);
      }
      try {
        await store.save();
      } catch (_) {
        message.delivery = previous;
        message.seenAt = seen;
        message.recipientDeliveredAt = priorDeliveredAt;
        rethrow;
      }
      changed();
      return;
    }
    final existing = store.messages
        .where((m) => m.id == data['id'] && m.senderId == peer)
        .firstOrNull;
    if (existing == null && store.messages.length >= 10000) {
      throw StateError('Local message limit reached');
    }
    if (existing == null && data['group'] == null) {
      final permission = store.social.permissions[peer];
      final queued = store.messages
          .where((m) => m.peerId == peer && m.groupId == null)
          .length;
      if (permission == DmPermission.declined ||
          (permission != DmPermission.accepted &&
              (!store.social.allowMessageRequests || queued >= 20))) {
        final replies = Map<String, Map<String, String>>.from(
          store.social.mailboxReplies,
        );
        await _reply(peer, data['id'], 'rejected', null);
        try {
          await store.save();
        } catch (_) {
          store.social.mailboxReplies
            ..clear()
            ..addAll(replies);
          rethrow;
        }
        return;
      }
    }
    final message =
        existing ??
        ChatMessage(
          id: data['id'],
          peerId: peer,
          senderId: peer,
          text: data['text'],
          timestamp: data['time'],
          receivedAt: DateTime.now().millisecondsSinceEpoch,
          serverReceivedAt: server?['receivedAt'],
          serverSequence: server?['sequence'],
          replyTo: data['reply'],
          groupId: data['group'],
          groupAuthority: data['groupAuthority'] == null
              ? null
              : Map<String, dynamic>.from(data['groupAuthority']),
          media: data['media'] == null
              ? null
              : MediaAsset.fromJson(
                  Map<String, dynamic>.from(data['media'] as Map),
                ),
          gif: data['gif'] == null ? null : GifBookmark.fromJson(data['gif']),
          file: data['file'] == null
              ? null
              : FileAttachment.fromJson(data['file']),
          timelineOrder: normalizeTimeline(store.messages) + 1,
          delivery: Delivery.delivered,
        );
    final oldReplies = Map<String, Map<String, String>>.from(
      store.social.mailboxReplies,
    );
    final oldMentions = Set<String>.of(message.mentions);
    if (data['group'] != null &&
        server?['here'] == 1 &&
        MessageMentions.parse(data['text']).here) {
      message.mentions.add(identity.id);
    }
    final oldGroup = store.groups[message.groupId];
    final oldRemovals =
        store.social.removedGroupMembers[message.groupId] == null
        ? null
        : Set<String>.of(store.social.removedGroupMembers[message.groupId]!);
    final priorPermission = store.social.permissions[peer];
    final oldDeferred = List<ChatMutation>.of(store.social.deferredMutations);
    final oldApplied = Set<String>.of(store.social.appliedMutationIds);
    // Prepare the receipt before changing the in-memory conversation. If
    // encryption or queue admission fails, the server packet remains retryable.
    await _reply(
      peer,
      message.id,
      message.seenAt == null || !store.social.readReceipts
          ? 'delivered'
          : 'seen',
      store.social.readReceipts ? message.seenAt : null,
      deliveredAt: message.receivedAt,
    );
    if (data['groupInfo'] != null) {
      final incoming = ChatGroup.fromJson(
        Map<String, dynamic>.from(data['groupInfo'] as Map),
      )..icon = oldGroup?.icon;
      if (oldGroup?.authorityProof != null) {
        final authority = data['groupAuthority'] == null
            ? null
            : GroupAuthority.verify(data['groupAuthority'], oldGroup!);
        if (authority != null &&
            authority.revision >= oldGroup!.authorityRevision &&
            incoming.ownerId == oldGroup.ownerId) {
          oldGroup.name = incoming.name;
        }
        store.groups[message.groupId!] = oldGroup!;
      } else {
        store.groups[message.groupId!] = GroupMembership.resolve(
          store,
          incoming,
        );
      }
    }
    if (existing == null) store.messages.add(message);
    if (existing == null &&
        message.groupId == null &&
        priorPermission == null) {
      store.social.permissions[peer] = DmPermission.pending;
    }
    try {
      if (message.groupId != null && data['groupInfo'] != null) {
        GroupMembership.record(store, oldGroup, store.groups[message.groupId]!);
      }
      if (existing == null) {
        ChatControls(store, identity.id).applyDeferred(message);
      }
      await store.save();
    } catch (_) {
      message.mentions
        ..clear()
        ..addAll(oldMentions);
      if (existing == null) store.messages.remove(message);
      if (priorPermission == null && message.groupId == null) {
        store.social.permissions.remove(peer);
      }
      if (message.groupId != null) {
        oldGroup == null
            ? store.groups.remove(message.groupId)
            : store.groups[message.groupId!] = oldGroup;
        if (oldRemovals == null) {
          store.social.removedGroupMembers.remove(message.groupId);
        } else {
          store.social.removedGroupMembers[message.groupId!] = oldRemovals;
        }
      }
      store.social.mailboxReplies
        ..clear()
        ..addAll(oldReplies);
      store.social.deferredMutations
        ..clear()
        ..addAll(oldDeferred);
      store.social.appliedMutationIds
        ..clear()
        ..addAll(oldApplied);
      rethrow;
    }
    if (_closed) return;
    if (existing == null) received(message);
    changed();
  }

  Future<void> close() async {
    _closed = true;
    try {
      await _syncing;
    } catch (_) {
      /* Shutdown drains work before logout can remove its vault. */
    }
    await _incoming;
    try {
      await _sending;
    } catch (_) {
      /* Durable outbox retries on reopen. */
    }
    try {
      await _flushingReplies;
    } catch (_) {
      /* Persisted receipts retry on reopen. */
    }
  }
}
