import 'media_mail.dart';
import 'reaction_visual.dart';
import 'communities.dart';
import 'expressions.dart';
import 'call_history.dart';

enum DmPermission { pending, accepted, declined }

enum MutationKind { edit, delete, reaction, pin }

/// Durable, idempotent chat-control event. The peer field is local routing
/// metadata; the authenticated session still proves who authored the event.
class ChatMutation {
  final String id;
  final String peerId;
  final String messageId;
  final String messageSenderId;
  final String? groupId;
  final MutationKind kind;
  final int timestamp;
  final String? text;
  final String? emoji;
  final ReactionVisual? visual;
  final bool? active;
  final String? authorId;
  String? mailboxEnvelope;
  int? mailboxUploadedAt;

  ChatMutation({
    required this.id,
    required this.peerId,
    required this.messageId,
    required this.messageSenderId,
    required this.kind,
    required this.timestamp,
    this.groupId,
    this.text,
    this.emoji,
    this.visual,
    this.active,
    this.authorId,
    this.mailboxEnvelope,
    this.mailboxUploadedAt,
  }) {
    _validate();
  }

  void _validate() {
    final identity = RegExp(r'^[a-f0-9]{64}$');
    if (!RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(id) ||
        !RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(messageId) ||
        !identity.hasMatch(peerId) ||
        !identity.hasMatch(messageSenderId) ||
        (authorId != null && !identity.hasMatch(authorId!)) ||
        (groupId != null &&
            !RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(groupId!)) ||
        timestamp < 0 ||
        timestamp > 4102444800000) {
      throw const FormatException('Invalid chat control event');
    }
    if (visual != null &&
        (kind != MutationKind.reaction || visual!.key != emoji)) {
      throw const FormatException('Reaction asset mismatch');
    }
    if (emoji != null && ReactionVisual.customKey(emoji!) && visual == null) {
      throw const FormatException('Missing reaction asset');
    }
    switch (kind) {
      case MutationKind.edit:
        if (text == null ||
            text!.trim().isEmpty ||
            text!.length > 4096 ||
            text!.contains('\u0000') ||
            emoji != null ||
            active != null) {
          throw const FormatException('Invalid edit event');
        }
      case MutationKind.delete:
        if (text != null || emoji != null || active != null) {
          throw const FormatException('Invalid delete event');
        }
      case MutationKind.reaction:
        if (text != null ||
            active == null ||
            emoji == null ||
            emoji!.isEmpty ||
            emoji!.length > 32 ||
            (!ReactionVisual.customKey(emoji!) && emoji!.runes.length > 12) ||
            emoji!.contains(RegExp(r'[\u0000-\u001f\u007f]'))) {
          throw const FormatException('Invalid reaction event');
        }
      case MutationKind.pin:
        if (text != null || emoji != null || active == null) {
          throw const FormatException('Invalid pin event');
        }
    }
  }

  Map<String, dynamic> toJson({bool includePeer = true}) => {
    'id': id,
    if (includePeer) 'peer': peerId,
    if (includePeer && authorId != null) 'author': authorId,
    if (includePeer && mailboxEnvelope != null) 'envelope': mailboxEnvelope,
    if (includePeer && mailboxUploadedAt != null) 'uploaded': mailboxUploadedAt,
    'message': messageId,
    'sender': messageSenderId,
    if (groupId != null) 'group': groupId,
    'kind': kind.name,
    'time': timestamp,
    if (text != null) 'text': text,
    if (emoji != null) 'emoji': emoji,
    if (visual != null) 'visual': visual!.toJson(),
    if (active != null) 'active': active,
  };

  factory ChatMutation.fromJson(
    Map<String, dynamic> json, {
    String? routedPeer,
  }) {
    if (json.length > 14) throw const FormatException('Invalid chat control');
    if (routedPeer != null &&
        ['author', 'peer', 'envelope', 'uploaded'].any(json.containsKey)) {
      throw const FormatException(
        'Chat control author is session-authenticated',
      );
    }
    final kindName = json['kind'];
    final kind = kindName is String
        ? MutationKind.values
              .where((value) => value.name == kindName)
              .firstOrNull
        : null;
    if (kind == null) throw const FormatException('Invalid chat control kind');
    final mutation = ChatMutation(
      id: json['id'] as String,
      peerId: routedPeer ?? json['peer'] as String,
      messageId: json['message'] as String,
      messageSenderId: json['sender'] as String,
      groupId: json['group'] as String?,
      kind: kind,
      timestamp: json['time'] as int,
      text: json['text'] as String?,
      emoji: json['emoji'] as String?,
      visual: json['visual'] == null
          ? null
          : ReactionVisual.fromJson(json['visual']),
      active: json['active'] as bool?,
      authorId: routedPeer == null ? json['author'] as String? : null,
      mailboxEnvelope: routedPeer == null ? json['envelope'] as String? : null,
      mailboxUploadedAt: routedPeer == null
          ? checkedDate(json['uploaded'])
          : null,
    );
    final allowed = <String>{
      'id',
      'peer',
      'message',
      'sender',
      'group',
      'kind',
      'time',
      'text',
      'emoji',
      'visual',
      'active',
      'author',
      'envelope',
      'uploaded',
    };
    if (json.keys.any((key) => !allowed.contains(key))) {
      throw const FormatException('Unknown chat control field');
    }
    if ((mutation.mailboxEnvelope?.length ?? 0) > 49152) {
      throw const FormatException('Invalid chat control envelope');
    }
    return mutation;
  }

  ChatMutation withAuthor(String author) => ChatMutation(
    id: id,
    peerId: peerId,
    messageId: messageId,
    messageSenderId: messageSenderId,
    kind: kind,
    timestamp: timestamp,
    groupId: groupId,
    text: text,
    emoji: emoji,
    visual: visual,
    active: active,
    authorId: author,
  );
}

/// Local inbox state stays inside the encrypted vault. Only publicSummary is sent.
class SocialState {
  // Additive v0.26 cache and encrypted outgoing state. Older accounts default
  // to an empty map; existing friendship/group/message keys are untouched.
  final Map<String, dynamic> communities = {};
  final Map<String, bool> callPreferences = {};
  final Map<String, CallHistoryEntry> callHistory = {};
  String? callAudioInput;
  double soundboardVolume = .35;
  ExpressionCatalog expressions = ExpressionCatalog();
  bool allowMessageRequests = true;
  bool shareMutualFriends = false;
  bool shareActivity = false;
  int? joinedAt, lastLogoutAt;
  String onlineUsername = '';
  final Map<String, DmPermission> permissions = {};
  final Map<String, bool> memberContacts = {};
  int memberContactVersion = 0;
  final Map<String, String> pendingContacts = {};
  final Map<String, int> readAt = {};
  final Map<String, int> readOrder = {};
  bool notifications = false;
  bool animations = true;
  bool lowPower = false;
  bool ambientWorkspace = false;
  bool notificationPromptDismissed = false;
  bool notifyWhileViewing = true;
  final Map<String, Map<String, String>> mailboxReplies = {};
  final Map<String, Map<String, dynamic>> mediaInbox = {};
  bool notificationPreviews = false;
  bool notificationSounds = true;
  bool doNotDisturb = false;
  bool readReceipts = true;
  final Set<String> mutedConversations = {};
  final Map<String, String> drafts = {};
  final Map<String, double> scrollPositions = {};
  final Map<String, String> scrollAnchors = {};
  final Set<String> hiddenMessages = {};
  final Map<String, Set<String>> revokedGroupMembers = {};
  final Map<String, Set<String>> removedGroupMembers = {};
  final Set<String> revokedIncomingGroups = {};
  final List<String> recentEmojis = [];
  final Map<String, int> emojiUsage = {};
  final List<ChatMutation> pendingMutations = [];
  final List<ChatMutation> deferredMutations = [];
  final Set<String> appliedMutationIds = {};
  final Map<String, ChatFolder> folders = {};

  Map<String, dynamic> toJson() => {
    if (expressions.entries.isNotEmpty ||
        expressions.budget != ExpressionCatalog.defaultBudget)
      'expressions': expressions.toJson(),
    if (communities.isNotEmpty) 'communities': communities,
    if (callPreferences.isNotEmpty) 'callPreferences': callPreferences,
    if (callHistory.isNotEmpty)
      'callHistory': callHistory.values.map((entry) => entry.toJson()).toList(),
    if (callAudioInput != null) 'callAudioInput': callAudioInput,
    if (soundboardVolume != .35) 'soundboardVolume': soundboardVolume,
    'requests': allowMessageRequests,
    'mutual': shareMutualFriends,
    'activity': shareActivity,
    'joined': joinedAt,
    'logout': lastLogoutAt,
    'onlineUsername': onlineUsername,
    'pendingContacts': pendingContacts,
    if (memberContacts.isNotEmpty) 'memberContacts': memberContacts,
    if (memberContactVersion != 0) 'memberContactVersion': memberContactVersion,
    'permissions': permissions.map((id, value) => MapEntry(id, value.name)),
    'read': readAt,
    'readOrder': readOrder,
    'notifications': notifications,
    'animations': animations,
    'lowPower': lowPower,
    'ambientWorkspace': ambientWorkspace,
    'notificationPromptDismissed': notificationPromptDismissed,
    'notifyWhileViewing': notifyWhileViewing,
    'mailboxReplies': mailboxReplies,
    'mediaInbox': mediaInbox,
    'notificationPreviews': notificationPreviews,
    'notificationSounds': notificationSounds,
    'doNotDisturb': doNotDisturb,
    'readReceipts': readReceipts,
    'mutedConversations': mutedConversations.toList(),
    'drafts': drafts,
    'scrollPositions': scrollPositions,
    'scrollAnchors': scrollAnchors,
    'hiddenMessages': hiddenMessages.toList(),
    'revokedGroupMembers': revokedGroupMembers.map(
      (key, value) => MapEntry(key, value.toList()),
    ),
    'removedGroupMembers': removedGroupMembers.map(
      (key, value) => MapEntry(key, value.toList()),
    ),
    'revokedIncomingGroups': revokedIncomingGroups.toList(),
    'recentEmojis': recentEmojis,
    'emojiUsage': emojiUsage,
    'pendingMutations': pendingMutations
        .map((event) => event.toJson())
        .toList(),
    'deferredMutations': deferredMutations
        .map((event) => event.toJson())
        .toList(),
    'appliedMutationIds': appliedMutationIds.toList(),
    'folders': folders.values.map((f) => f.toJson()).toList(),
  };
  factory SocialState.fromJson(Map<String, dynamic> json) {
    final state = SocialState()
      ..allowMessageRequests = json['requests'] as bool? ?? true
      ..shareMutualFriends = json['mutual'] as bool? ?? false
      ..shareActivity = json['activity'] as bool? ?? false
      ..joinedAt = checkedDate(json['joined'])
      ..lastLogoutAt = checkedDate(json['logout']);
    final memberVersion = json['memberContactVersion'] ?? 0;
    if (memberVersion is! int || memberVersion < 0) {
      throw const FormatException('Invalid member contact version');
    }
    state.memberContactVersion = memberVersion;
    final memberContactData = json['memberContacts'];
    if (memberContactData != null) {
      if (memberContactData is! Map ||
          memberContactData.length > 128 ||
          memberContactData.entries.any(
            (e) =>
                e.key is! String ||
                !RegExp(r'^[a-f0-9]{64}$').hasMatch(e.key) ||
                e.value is! bool,
          )) {
        throw const FormatException('Invalid member memberContactData');
      }
      state.memberContacts.addAll(Map<String, bool>.from(memberContactData));
    }
    final communityData = json['communities'];
    final calls = json['callPreferences'];
    final history = json['callHistory'];
    if (history != null) {
      if (history is! List || history.length > 512) {
        throw const FormatException('Invalid call history cache');
      }
      for (final raw in history) {
        final entry = CallHistoryEntry.fromJson(raw);
        state.callHistory[entry.id] = entry;
      }
    }
    final input = json['callAudioInput'];
    if (input != null) {
      if (input is! String || input.isEmpty || input.length > 1024) {
        throw const FormatException('Invalid call input device');
      }
      state.callAudioInput = input;
    }
    state.expressions = ExpressionCatalog.fromJson(json['expressions']);
    final soundVolume = json['soundboardVolume'];
    if (soundVolume != null) {
      if (soundVolume is! num ||
          !soundVolume.isFinite ||
          soundVolume < 0 ||
          soundVolume > 1) {
        throw const FormatException('Invalid soundboard volume');
      }
      state.soundboardVolume = soundVolume.toDouble();
    }
    if (calls != null) {
      if (calls is! Map ||
          calls.length > 4 ||
          calls.entries.any(
            (entry) =>
                ![
                  'incoming',
                  'privacyReviewed',
                  'sounds',
                  'callReactions',
                ].contains(entry.key) ||
                entry.value is! bool,
          )) {
        throw const FormatException('Invalid call preferences');
      }
      state.callPreferences.addAll(Map<String, bool>.from(calls));
    }
    if (communityData != null) {
      if (communityData is! Map) {
        throw const FormatException('Invalid community cache');
      }
      final cache = Map<String, dynamic>.from(communityData);
      validateCommunityCache(cache);
      state.communities.addAll(cache);
    }
    final contacts = Map<String, String>.from(
      json['pendingContacts'] as Map? ?? {},
    );
    if (contacts.length > 256 ||
        contacts.entries.any(
          (e) =>
              !RegExp(r'^[a-f0-9]{64}$').hasMatch(e.key) ||
              !['remove', 'block', 'unblock'].contains(e.value),
        )) {
      throw const FormatException('Invalid contact actions');
    }
    state.pendingContacts.addAll(contacts);
    state.notifications = json['notifications'] as bool? ?? false;
    state.animations = json['animations'] as bool? ?? true;
    state.lowPower = json['lowPower'] as bool? ?? false;
    state.ambientWorkspace = json['ambientWorkspace'] as bool? ?? false;
    state.notificationPromptDismissed =
        json['notificationPromptDismissed'] as bool? ?? false;
    state.notifyWhileViewing = json['notifyWhileViewing'] as bool? ?? true;
    state.mediaInbox.addAll(MediaMail.restore(json['mediaInbox']));
    for (final entry in (json['mailboxReplies'] as Map? ?? {}).entries) {
      state.mailboxReplies[entry.key as String] = Map<String, String>.from(
        entry.value as Map,
      );
    }
    state.notificationPreviews = json['notificationPreviews'] as bool? ?? false;
    state.notificationSounds = json['notificationSounds'] as bool? ?? true;
    state.doNotDisturb = json['doNotDisturb'] as bool? ?? false;
    state.readReceipts = json['readReceipts'] as bool? ?? true;
    final muted = json['mutedConversations'] as List? ?? const [];
    if (muted.length > 500 ||
        muted.any((id) => id is! String || id.length > 64)) {
      throw const FormatException('Invalid muted conversations');
    }
    state.mutedConversations.addAll(muted.cast<String>());
    final drafts = json['drafts'] as Map? ?? const {};
    if (drafts.length > 100 ||
        drafts.entries.any(
          (entry) =>
              entry.key is! String ||
              (entry.key as String).length > 64 ||
              entry.value is! String ||
              (entry.value as String).length > 4096,
        )) {
      throw const FormatException('Invalid drafts');
    }
    state.drafts.addAll(drafts.cast<String, String>());
    final scrollPositions = json['scrollPositions'] as Map? ?? const {};
    if (scrollPositions.length > 100 ||
        scrollPositions.entries.any(
          (entry) =>
              entry.key is! String ||
              (entry.key as String).length > 64 ||
              entry.value is! num ||
              !(entry.value as num).isFinite ||
              entry.value < 0 ||
              entry.value > 1000000000,
        )) {
      throw const FormatException('Invalid scroll positions');
    }
    state.scrollPositions.addAll(
      scrollPositions.map(
        (key, value) => MapEntry(key as String, (value as num).toDouble()),
      ),
    );
    final anchors = json['scrollAnchors'] as Map? ?? const {};
    if (anchors.length > 100 ||
        anchors.entries.any(
          (entry) =>
              entry.key is! String ||
              entry.key.length > 64 ||
              entry.value is! String ||
              !RegExp(
                r'^[a-f0-9]{64}:[A-Za-z0-9_-]{24}$',
              ).hasMatch(entry.value),
        )) {
      throw const FormatException('Invalid reading anchors');
    }
    state.scrollAnchors.addAll(anchors.cast<String, String>());
    final hidden = json['hiddenMessages'] as List? ?? const [];
    if (hidden.length > 10000 ||
        hidden.any(
          (id) =>
              id is! String ||
              !RegExp(r'^[a-f0-9]{64}:[A-Za-z0-9_-]{24}$').hasMatch(id),
        )) {
      throw const FormatException('Invalid local message tombstones');
    }
    state.hiddenMessages.addAll(hidden.cast<String>());
    final revoked = json['revokedGroupMembers'] as Map? ?? const {};
    if (revoked.length > 100) {
      throw const FormatException('Group revocation limit');
    }
    for (final entry in revoked.entries) {
      if (entry.key is! String ||
          !RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(entry.key) ||
          entry.value is! List ||
          entry.value.length > 16 ||
          entry.value.any(
            (id) => id is! String || !RegExp(r'^[a-f0-9]{64}$').hasMatch(id),
          )) {
        throw const FormatException('Invalid group revocation');
      }
      state.revokedGroupMembers[entry.key] = (entry.value as List)
          .cast<String>()
          .toSet();
    }
    final revokedIncoming = json['revokedIncomingGroups'] as List? ?? const [];
    final removals = json['removedGroupMembers'] as Map? ?? const {};
    if (removals.length > 100) {
      throw const FormatException('Group removal history limit');
    }
    for (final entry in removals.entries) {
      if (entry.key is! String ||
          !RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(entry.key) ||
          entry.value is! List ||
          entry.value.length > 16 ||
          entry.value.any(
            (id) => id is! String || !RegExp(r'^[a-f0-9]{64}$').hasMatch(id),
          )) {
        throw const FormatException('Invalid group removal history');
      }
      state.removedGroupMembers[entry.key] = (entry.value as List)
          .cast<String>()
          .toSet();
    }
    if (revokedIncoming.length > 100 ||
        revokedIncoming.any(
          (id) => id is! String || !RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(id),
        )) {
      throw const FormatException('Invalid revoked group identities');
    }
    state.revokedIncomingGroups.addAll(revokedIncoming.cast<String>());
    final recent = json['recentEmojis'] as List? ?? const [];
    if (recent.length > 32 ||
        recent.any(
          (emoji) =>
              emoji is! String ||
              emoji.isEmpty ||
              emoji.length > 32 ||
              emoji.runes.length > 12,
        )) {
      throw const FormatException('Invalid recent emoji list');
    }
    state.recentEmojis.addAll(recent.cast<String>());
    final usage = json['emojiUsage'] as Map? ?? const {};
    if (usage.length > 128 ||
        usage.entries.any(
          (entry) =>
              entry.key is! String ||
              entry.key.isEmpty ||
              entry.key.length > 32 ||
              entry.value is! int ||
              entry.value < 1 ||
              entry.value > 1000000,
        )) {
      throw const FormatException('Invalid emoji usage');
    }
    state.emojiUsage.addAll(usage.cast<String, int>());
    final pending = json['pendingMutations'] as List? ?? const [];
    final deferred = json['deferredMutations'] as List? ?? const [];
    final applied = json['appliedMutationIds'] as List? ?? const [];
    if (pending.length > 500 ||
        deferred.length > 200 ||
        applied.length > 4096) {
      throw const FormatException('Chat control queue exceeds limit');
    }
    state.pendingMutations.addAll(
      pending.map(
        (raw) => ChatMutation.fromJson(Map<String, dynamic>.from(raw as Map)),
      ),
    );
    state.deferredMutations.addAll(
      deferred.map(
        (raw) => ChatMutation.fromJson(Map<String, dynamic>.from(raw as Map)),
      ),
    );
    for (final id in applied) {
      if (id is! String ||
          !RegExp(r'^(?:[a-f0-9]{64}:)?[A-Za-z0-9_-]{24}$').hasMatch(id)) {
        throw const FormatException('Invalid applied chat control ID');
      }
      state.appliedMutationIds.add(id);
    }
    state.onlineUsername = json['onlineUsername'] as String? ?? '';
    if (state.onlineUsername.isNotEmpty &&
        !RegExp(r'^[a-z0-9_]{3,24}$').hasMatch(state.onlineUsername)) {
      throw const FormatException('Invalid online username');
    }
    for (final entry in (json['permissions'] as Map? ?? {}).entries) {
      state.permissions[entry.key as String] = DmPermission.values.byName(
        entry.value as String,
      );
    }
    for (final entry in (json['read'] as Map? ?? {}).entries) {
      state.readAt[entry.key as String] = checkedDate(entry.value)!;
    }
    for (final raw in json['folders'] as List? ?? []) {
      final folder = ChatFolder.fromJson(Map<String, dynamic>.from(raw));
      state.folders[folder.id] = folder;
    }
    for (final entry in (json['readOrder'] as Map? ?? {}).entries) {
      final value = entry.value;
      if (value is! int || value < 0 || value > 9007199254740991) {
        throw const FormatException('Invalid read order');
      }
      state.readOrder[entry.key as String] = value;
    }
    return state;
  }
  SocialState();

  Map<String, dynamic> publicSummary(Iterable<String> friends) => {
    'joined': joinedAt,
    'logout': shareActivity ? lastLogoutAt : null,
    'friends': shareMutualFriends ? friends.take(500).toList() : null,
  };
}

int? checkedDate(dynamic value) {
  if (value == null) return null;
  if (value is! int || value < 0 || value > 4102444800000) {
    throw const FormatException('Invalid activity date');
  }
  return value;
}

class ChatFolder {
  final String id;
  String name;
  final Set<String> groups;
  ChatFolder(this.id, this.name, Iterable<String> groups)
    : groups = groups.toSet();
  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'groups': groups.toList(),
  };
  factory ChatFolder.fromJson(Map<String, dynamic> json) {
    final name = json['name'] as String;
    final groups = (json['groups'] as List).cast<String>();
    if (name.trim().isEmpty || name.length > 32 || groups.length > 100) {
      throw const FormatException('Invalid folder');
    }
    return ChatFolder(json['id'] as String, name, groups);
  }
}
