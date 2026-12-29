import 'profile.dart';
import 'reaction_visual.dart';
import 'social.dart';
import 'gifs.dart';
import 'file_attachment.dart';
import 'dart:convert';
import 'package:crypto/crypto.dart';

enum Delivery { pending, retrying, sent, delivered, failed, declined }

class Friend {
  final String id;
  String name;
  final String certificate;
  UserProfile profile;
  int? joinedAt, lastLogoutAt;
  Set<String>? sharedFriendIds;
  bool supportsMailbox = false;
  bool supportsChatControls = false;
  bool supportsFiles = false;
  bool groupContact = false;
  final Map<String, dynamic> profileSync = {};
  Friend(this.id, this.name, this.certificate, {UserProfile? profile})
    : profile = profile ?? UserProfile();
  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'certificate': certificate,
    'profile': profile.toJson(),
    'joined': joinedAt,
    'logout': lastLogoutAt,
    'sharedFriends': sharedFriendIds?.toList(),
    'supportsMailbox': supportsMailbox,
    'supportsChatControls': supportsChatControls,
    'supportsFiles': supportsFiles,
    if (groupContact) 'groupContact': true,
    if (profileSync.isNotEmpty) 'profileSync': {...profileSync},
  };
  factory Friend.fromJson(Map<String, dynamic> j) =>
      Friend(
          j['id'] as String,
          j['name'] as String,
          j['certificate'] as String,
          profile: j['profile'] == null
              ? null
              : UserProfile.fromJson(Map<String, dynamic>.from(j['profile'])),
        )
        ..joinedAt = checkedDate(j['joined'])
        ..lastLogoutAt = checkedDate(j['logout'])
        ..supportsMailbox = j['supportsMailbox'] as bool? ?? false
        ..supportsChatControls = j['supportsChatControls'] as bool? ?? false
        ..supportsFiles = j['supportsFiles'] as bool? ?? false
        ..groupContact = j['groupContact'] as bool? ?? false
        ..profileSync.addAll(Map<String, dynamic>.from(j['profileSync'] ?? {}))
        ..sharedFriendIds = (j['sharedFriends'] as List?)
            ?.cast<String>()
            .toSet();
}

class ChatMessage {
  final String id;
  final String peerId;
  final String senderId;
  String text;
  final int timestamp;
  final int receivedAt;
  int timelineOrder;
  final String? replyTo;
  Delivery delivery;
  int? seenAt;
  bool readReceiptPending;
  String? mailboxEnvelope;
  bool mailboxUploaded;
  bool mailboxSubmitting = false;
  int? mailboxUploadedAt;
  int? serverReceivedAt;
  int? serverSequence;
  int? recipientDeliveredAt;
  int mediaMailboxPart;
  final String? groupId;
  String? communityServerId;
  MediaAsset? media;
  GifBookmark? gif;
  FileAttachment? file;
  Map<String, dynamic>? groupAuthority;
  bool fileUploaded;
  bool filePaused;
  int? editedAt;
  int? deletedAt;
  int? pinnedAt;
  String? pinnedBy;
  final Set<String> mentions;
  final Map<String, Set<String>> reactions;
  final Map<String, ReactionVisual> reactionVisuals;
  int sendAttempts;
  int? lastAttemptAt;
  String? originalText;
  final String payloadFingerprint;
  final Map<String, String> mutationVersions;
  ChatMessage({
    required this.id,
    required this.peerId,
    required this.senderId,
    required this.text,
    required this.timestamp,
    int? receivedAt,
    this.timelineOrder = 0,
    this.replyTo,
    this.groupId,
    this.communityServerId,
    this.media,
    this.gif,
    this.file,
    this.groupAuthority,
    this.fileUploaded = false,
    this.filePaused = false,
    this.delivery = Delivery.pending,
    this.seenAt,
    this.readReceiptPending = false,
    this.mailboxEnvelope,
    this.mailboxUploaded = false,
    this.mailboxUploadedAt,
    this.serverReceivedAt,
    this.serverSequence,
    this.recipientDeliveredAt,
    this.mediaMailboxPart = 0,
    this.editedAt,
    this.deletedAt,
    this.pinnedAt,
    this.pinnedBy,
    Set<String>? mentions,
    Map<String, Set<String>>? reactions,
    Map<String, ReactionVisual>? reactionVisuals,
    this.sendAttempts = 0,
    this.lastAttemptAt,
    this.originalText,
    String? payloadFingerprint,
    Map<String, String>? mutationVersions,
  }) : receivedAt = receivedAt ?? timestamp,
       mentions = mentions ?? {},
       reactions = reactions ?? {},
       reactionVisuals = reactionVisuals ?? {},
       mutationVersions = mutationVersions ?? {},
       payloadFingerprint =
           payloadFingerprint ??
           messageFingerprint(
             text: originalText ?? text,
             timestamp: timestamp,
             replyTo: replyTo,
             groupId: groupId,
             mediaId: file?.fingerprint ?? media?.id,
             gif: gif,
           );
  Map<String, dynamic> toJson() => {
    'id': id,
    'peer': peerId,
    'sender': senderId,
    'text': text,
    'time': timestamp,
    if (mentions.isNotEmpty) 'mentions': mentions.toList()..sort(),
    if (receivedAt != timestamp) 'receivedAt': receivedAt,
    'timelineOrder': timelineOrder,
    'reply': replyTo,
    'delivery': delivery.name,
    if (seenAt != null) 'seenAt': seenAt,
    if (readReceiptPending) 'readReceiptPending': true,
    if (mailboxEnvelope != null) 'mailboxEnvelope': mailboxEnvelope,
    if (mailboxUploaded) 'mailboxUploaded': true,
    if (mailboxUploadedAt != null) 'mailboxUploadedAt': mailboxUploadedAt,
    if (serverReceivedAt != null) 'serverReceivedAt': serverReceivedAt,
    if (serverSequence != null) 'serverSequence': serverSequence,
    if (recipientDeliveredAt != null)
      'recipientDeliveredAt': recipientDeliveredAt,
    if (mediaMailboxPart > 0) 'mediaMailboxPart': mediaMailboxPart,
    if (editedAt != null) 'editedAt': editedAt,
    if (deletedAt != null) 'deletedAt': deletedAt,
    if (pinnedAt != null) 'pinnedAt': pinnedAt,
    if (pinnedBy != null) 'pinnedBy': pinnedBy,
    if (reactions.isNotEmpty)
      'reactions': reactions.map(
        (emoji, actors) => MapEntry(emoji, actors.toList()..sort()),
      ),
    if (reactionVisuals.isNotEmpty)
      'reactionVisuals': reactionVisuals.map((k, v) => MapEntry(k, v.toJson())),
    if (sendAttempts > 0) 'sendAttempts': sendAttempts,
    if (lastAttemptAt != null) 'lastAttemptAt': lastAttemptAt,
    if (originalText != null) 'originalText': originalText,
    'payloadFingerprint': payloadFingerprint,
    if (mutationVersions.isNotEmpty) 'mutationVersions': mutationVersions,
    'group': groupId,
    if (communityServerId != null) 'communityServer': communityServerId,
    'media': media?.toJson(),
    if (gif != null) 'gif': gif!.toJson(),
    if (file != null) 'file': file!.toJson(),
    if (groupAuthority != null) 'groupAuthority': groupAuthority,
    if (fileUploaded) 'fileUploaded': true,
    if (filePaused) 'filePaused': true,
  };
  factory ChatMessage.fromJson(Map<String, dynamic> j) {
    final mentioned = j['mentions'] ?? <String>[];
    if (mentioned is! List ||
        mentioned.length > 4096 ||
        mentioned.any(
          (id) => id is! String || !RegExp(r'^[a-f0-9]{64}$').hasMatch(id),
        )) {
      throw const FormatException('Invalid mention recipients');
    }
    final rawReactions = j['reactions'] as Map? ?? const {};
    if (rawReactions.length > 16) {
      throw const FormatException('Too many reactions');
    }
    final reactions = <String, Set<String>>{};
    for (final entry in rawReactions.entries) {
      final emoji = entry.key;
      final actors = entry.value;
      if (emoji is! String ||
          !_validReaction(emoji) ||
          actors is! List ||
          actors.length > 100 ||
          actors.any(
            (actor) =>
                actor is! String || !RegExp(r'^[a-f0-9]{64}$').hasMatch(actor),
          )) {
        throw const FormatException('Invalid reaction');
      }
      reactions[emoji] = actors.cast<String>().toSet();
    }
    final visuals = <String, ReactionVisual>{};
    final rawVisuals = j['reactionVisuals'] ?? const {};
    if (rawVisuals is! Map || rawVisuals.length > 16) {
      throw const FormatException('Invalid reaction assets');
    }
    for (final e in rawVisuals.entries) {
      final visual = ReactionVisual.fromJson(e.value);
      if (e.key != visual.key || !reactions.containsKey(e.key)) {
        throw const FormatException('Reaction asset mismatch');
      }
      visuals[visual.key] = visual;
    }
    final deliveryName = j['delivery'] as String;
    final delivery = Delivery.values
        .where((d) => d.name == deliveryName)
        .firstOrNull;
    if (delivery == null) throw const FormatException('Invalid delivery state');
    final message = ChatMessage(
      id: j['id'] as String,
      peerId: j['peer'] as String,
      senderId: j['sender'] as String,
      text: j['text'] as String,
      timestamp: j['time'] as int,
      receivedAt: checkedDate(j['receivedAt']) ?? j['time'] as int,
      timelineOrder: j['timelineOrder'] as int? ?? 0,
      replyTo: j['reply'] as String?,
      groupId: j['group'] as String?,
      communityServerId: j['communityServer'] as String?,
      media: j['media'] == null
          ? null
          : MediaAsset.fromJson(Map<String, dynamic>.from(j['media'])),
      gif: j['gif'] == null ? null : GifBookmark.fromJson(j['gif']),
      file: j['file'] == null ? null : FileAttachment.fromJson(j['file']),
      groupAuthority: j['groupAuthority'] == null
          ? null
          : Map<String, dynamic>.from(j['groupAuthority']),
      fileUploaded: j['fileUploaded'] as bool? ?? false,
      filePaused: j['filePaused'] as bool? ?? false,
      delivery: delivery,
      seenAt: checkedDate(j['seenAt']),
      readReceiptPending: j['readReceiptPending'] as bool? ?? false,
      mailboxEnvelope: j['mailboxEnvelope'] as String?,
      mailboxUploaded: j['mailboxUploaded'] as bool? ?? false,
      mailboxUploadedAt: checkedDate(j['mailboxUploadedAt']),
      serverReceivedAt: checkedDate(j['serverReceivedAt']),
      serverSequence: j['serverSequence'] as int?,
      recipientDeliveredAt: checkedDate(j['recipientDeliveredAt']),
      mediaMailboxPart: j['mediaMailboxPart'] as int? ?? 0,
      editedAt: checkedDate(j['editedAt']),
      deletedAt: checkedDate(j['deletedAt']),
      pinnedAt: checkedDate(j['pinnedAt']),
      pinnedBy: j['pinnedBy'] as String?,
      mentions: Set<String>.from(mentioned),
      reactions: reactions,
      reactionVisuals: visuals,
      sendAttempts: j['sendAttempts'] as int? ?? 0,
      lastAttemptAt: checkedDate(j['lastAttemptAt']),
      originalText: j['originalText'] as String?,
      payloadFingerprint: j['payloadFingerprint'] as String?,
      mutationVersions: Map<String, String>.from(
        j['mutationVersions'] as Map? ?? {},
      ),
    );
    if ((message.serverSequence != null &&
            (message.serverSequence! < 1 ||
                message.serverSequence! > 9007199254740991)) ||
        (message.file != null &&
            (message.media != null || message.gif != null)) ||
        (message.file == null &&
            (message.fileUploaded || message.filePaused)) ||
        message.mediaMailboxPart < 0 ||
        message.mediaMailboxPart > 129 ||
        (message.communityServerId != null &&
            (message.groupId == null ||
                !RegExp(
                  r'^[A-Za-z0-9_-]{24}$',
                ).hasMatch(message.communityServerId!))) ||
        message.text.length > 4096 ||
        (message.originalText?.length ?? 0) > 4096 ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(message.payloadFingerprint) ||
        message.mutationVersions.length > 300 ||
        message.mutationVersions.entries.any(
          (entry) =>
              entry.key.length > 120 ||
              !RegExp(r'^[0-9]{13}:[A-Za-z0-9_-]{24}$').hasMatch(entry.value),
        ) ||
        (message.deletedAt != null && message.text.isNotEmpty) ||
        (message.pinnedBy != null &&
            !RegExp(r'^[a-f0-9]{64}$').hasMatch(message.pinnedBy!)) ||
        ((message.pinnedAt == null) != (message.pinnedBy == null))) {
      throw const FormatException('Invalid message state');
    }
    if (message.sendAttempts < 0 || message.sendAttempts > 100000) {
      throw const FormatException('Invalid send attempt count');
    }
    return message;
  }
}

String messageFingerprint({
  required String text,
  required int timestamp,
  String? replyTo,
  String? groupId,
  String? mediaId,
  GifBookmark? gif,
}) => sha256
    .convert(
      utf8.encode(
        jsonEncode([text, timestamp, replyTo, groupId, mediaId, gif?.toJson()]),
      ),
    )
    .toString();

bool _validReaction(String value) =>
    value.isNotEmpty &&
    (ReactionVisual.customKey(value) || value.runes.length <= 12) &&
    value.length <= 32 &&
    !value.contains(RegExp(r'[\u0000-\u001f\u007f]'));

/// Display follows durable local send/receive order, never a peer's wall clock.
/// Older vaults already retain insertion order. Duplicate group recipient rows
/// share one position, while original timestamps remain available for display.
int normalizeTimeline(List<ChatMessage> messages) {
  var order = 0;
  final positions = <String, int>{};
  for (final message in messages) {
    final key = '${message.senderId}:${message.id}';
    if (positions.containsKey(key)) {
      message.timelineOrder = positions[key]!;
    } else {
      order = message.timelineOrder > order ? message.timelineOrder : order + 1;
      message.timelineOrder = order;
      positions[key] = order;
    }
  }
  return order;
}

class ChatGroup {
  final String id;
  String ownerId;
  String? authorityRootOwner;
  final Set<String> authorityOwners = {};
  final Set<String> banned = {};
  String name;
  final List<String> members;
  MediaAsset? icon;
  int authorityRevision = 0;
  Map<String, dynamic>? authorityProof;
  bool deleted = false;
  final Set<String> admins = {};
  ChatGroup(this.id, this.ownerId, this.name, this.members, {this.icon});
  Map<String, dynamic> toJson() => {
    'id': id,
    'owner': ownerId,
    'name': name,
    'members': members,
    if (icon != null) 'icon': icon!.toJson(),
    if (authorityRootOwner != null) 'authorityRootOwner': authorityRootOwner,
    if (authorityOwners.isNotEmpty) 'authorityOwners': authorityOwners.toList(),
    if (banned.isNotEmpty) 'banned': banned.toList(),
    if (authorityRevision > 0) 'authorityRevision': authorityRevision,
    if (authorityProof != null) 'authorityProof': authorityProof,
    if (deleted) 'deleted': true,
    if (admins.isNotEmpty) 'admins': admins.toList(),
  };
  factory ChatGroup.fromJson(Map<String, dynamic> j) =>
      ChatGroup(
          j['id'] as String,
          j['owner'] as String,
          j['name'] as String,
          (j['members'] as List).cast<String>(),
          icon: j['icon'] == null
              ? null
              : MediaAsset.fromJson(Map<String, dynamic>.from(j['icon'])),
        )
        ..authorityRootOwner = j['authorityRootOwner'] as String?
        ..authorityOwners.addAll(List<String>.from(j['authorityOwners'] ?? []))
        ..banned.addAll(List<String>.from(j['banned'] ?? []))
        ..authorityRevision = j['authorityRevision'] as int? ?? 0
        ..deleted = j['deleted'] == true
        ..authorityProof = j['authorityProof'] == null
            ? null
            : Map<String, dynamic>.from(j['authorityProof'])
        ..admins.addAll(List<String>.from(j['admins'] ?? []));
}
