import 'server_layout.dart';
import 'server_branding.dart';
import 'dart:convert';

// Parser budget also accepts pre-existing rosters with large role assignments.
// New membership is admitted by the backend's smaller storage budget.
const communityMembershipBytes = 1024 * 1024;

/// Resharing is allowed only from an unrestricted public channel. Threads
/// inherit their parent's privacy even when their own overrides are empty.
/// The sender uses this on a fresh, authenticated server projection as well as
/// for its UI affordance; a cached preview alone never authorizes forwarding.
bool communityForwardAllowed(Map server, String? channelId) {
  final channels = server['channels'], roles = server['roles'];
  if (server['public'] != true || channels is! Map || roles is! Map) {
    return false;
  }
  final everyone = roles['everyone'];
  if (everyone is! Map ||
      !['view', 'history'].every(
        (p) =>
            (everyone['allow'] as List? ?? const []).contains(p) &&
            !(everyone['deny'] as List? ?? const []).contains(p),
      )) {
    return false;
  }
  final original = channels[channelId];
  if (original is! Map ||
      !['view', 'history'].every(
        (p) => (original['permissions'] as List? ?? const []).contains(p),
      )) {
    return false;
  }
  final visited = <String>{};
  String? current = channelId;
  while (current != null) {
    if (!visited.add(current) || visited.length > 64) {
      return false;
    }
    final channel = channels[current];
    if (channel is! Map || channel['threadPrivate'] == true) {
      return false;
    }
    final overrides = channel['overrides'];
    if (overrides != null && overrides is! Map) {
      return false;
    }
    for (final rule in (overrides as Map? ?? const {}).values) {
      if (rule is! Map ||
          [
            ...(rule['allow'] as List? ?? const []),
            ...(rule['deny'] as List? ?? const []),
          ].any((p) => p == 'view' || p == 'history')) {
        return false;
      }
    }
    final parent = channel['parent'];
    if (parent != null && parent is! String) {
      return false;
    }
    current = parent as String?;
  }
  return true;
}

/// Validate saved shapes before UI getters cast them. Additive cache fields are
/// retained; no migration discards history, pending ciphertext or account keys.
void validateCommunityCache(Map<String, dynamic> data) {
  if (data.length > 32) throw const FormatException('Invalid community cache');
  for (final field in [
    'servers',
    'pending',
    'failures',
    'controls',
    'failedControls',
    'cursors',
    'acks',
    'names',
    'receipts',
    'settings',
    'cancellations',
    'eventReminders',
  ]) {
    if (data[field] != null && data[field] is! Map) {
      throw const FormatException('Invalid community cache collection');
    }
  }
  final servers = data['servers'] as Map? ?? const {};
  if (servers.length > 100) {
    throw const FormatException('Invalid community cache');
  }
  for (final entry in servers.entries) {
    if (entry.value is! Map || entry.key != entry.value['id']) {
      throw const FormatException('Invalid cached community');
    }
    CommunityServer.fromJson(Map<String, dynamic>.from(entry.value));
  }
  for (final field in [
    'version',
    'receiptVersion',
    'receiptCursor',
    'messageScopes',
  ]) {
    if (data[field] != null && (data[field] is! int || data[field] < 0)) {
      throw const FormatException('Invalid community cursor');
    }
  }
  final features = data['features'];
  if (features != null &&
      (features is! List ||
          features.length > 16 ||
          features.any((v) => v is! String || v.length > 32))) {
    throw const FormatException('Invalid community features');
  }
  for (final field in ['pending', 'controls', 'failedControls']) {
    final rows = data[field] as Map? ?? const {};
    if (rows.length > 200) {
      throw const FormatException('Invalid community queue');
    }
    for (final row in rows.entries) {
      if (row.key is! String ||
          !RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(row.key) ||
          row.value is! Map ||
          row.value['server'] is! String ||
          !RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(row.value['server']) ||
          row.value['channel'] is! String ||
          !RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(row.value['channel'])) {
        throw const FormatException('Invalid cached community queue item');
      }
    }
  }
  final muted = (data['settings'] as Map?)?['muted'];
  ServerLayout.fromJson((data['settings'] as Map?)?['layout']);
  final eventReminders = data['eventReminders'] as Map? ?? const {};
  if (eventReminders.length > 12800 ||
      eventReminders.entries.any(
        (e) =>
            e.key is! String ||
            e.key.length > 100 ||
            e.value is! int ||
            e.value < 0,
      )) {
    throw const FormatException('Invalid community event reminders');
  }
  if (muted != null &&
      (muted is! List ||
          muted.length > 100 ||
          muted.any(
            (id) =>
                id is! String || !RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(id),
          ))) {
    throw const FormatException('Invalid muted communities');
  }
}

/// Authoritative community metadata. Message bodies still use ChatMessage and
/// the existing recipient-encrypted MailboxCrypto format, not a new identity.
class CommunityServer {
  final Map<String, dynamic> data;
  CommunityServer._(this.data);
  factory CommunityServer.fromJson(Map<String, dynamic> json) {
    final branding = json['branding'];
    if (branding != null) {
      if (branding is! Map ||
          branding.keys.any((key) => !['icon', 'banner'].contains(key))) {
        throw const FormatException('Invalid server branding');
      }
      for (final kind in ['icon', 'banner']) {
        if (branding[kind] != null) {
          ServerBrandImage.fromJson(branding[kind], kind);
        }
      }
    }
    final animations = json['brandingAnimations'];
    if (animations != null) {
      if (animations is! Map ||
          animations.keys.any((k) => !['icon', 'banner'].contains(k))) {
        throw const FormatException('Invalid server animations');
      }
      for (final kind in animations.keys) {
        ServerBrandAnimation.fromJson(animations[kind], kind);
      }
    }
    final idPattern = RegExp(r'^[A-Za-z0-9_-]{24}$');
    final ids = RegExp(r'^[a-f0-9]{64}$');
    final members = json['members'], channels = json['channels'];
    final roles = json['roles'], categories = json['categories'];
    bool boundedText(dynamic v, int n) =>
        v is String && v.length <= n && !v.contains('\u0000');
    bool permissions(dynamic v) =>
        v is List &&
        v.length <= 27 &&
        v.toSet().length == v.length &&
        v.every((p) => p is String && RegExp(r'^[a-zA-Z]{1,24}$').hasMatch(p));
    if (json['id'] is! String ||
        !idPattern.hasMatch(json['id']) ||
        json['owner'] is! String ||
        !ids.hasMatch(json['owner']) ||
        json['name'] is! String ||
        json['name'].isEmpty ||
        json['name'].length > 80 ||
        json['revision'] is! int ||
        json['revision'] < 1 ||
        !boundedText(json['description'], 500) ||
        !boundedText(json['rules'], 4096) ||
        json['public'] is! bool ||
        !permissions(json['permissions']) ||
        json['wordRuleCount'] != null &&
            (json['wordRuleCount'] is! int || json['wordRuleCount'] < 0) ||
        json['wordRuleVersion'] != null &&
            (json['wordRuleVersion'] is! int || json['wordRuleVersion'] < 0) ||
        roles is! Map ||
        roles.length > 64 ||
        !roles.containsKey('everyone') ||
        categories is! Map ||
        categories.length > 32 ||
        members is! Map ||
        utf8.encode(jsonEncode(members)).length > communityMembershipBytes ||
        !members.containsKey(json['owner']) ||
        members.keys.any((key) => key is! String || !ids.hasMatch(key)) ||
        channels is! Map ||
        channels.length > 256) {
      throw const FormatException('Invalid community metadata');
    }
    for (final entry in roles.entries) {
      final role = entry.value;
      if (entry.key is! String ||
          entry.key != 'everyone' && !idPattern.hasMatch(entry.key) ||
          role is! Map ||
          role['id'] != entry.key ||
          !boundedText(role['name'], 80) ||
          role['name'].isEmpty ||
          role['position'] is! int ||
          role['position'] < 0 ||
          role['selfAssignable'] != null && role['selfAssignable'] is! bool ||
          role['position'] > 9999 ||
          role['description'] != null &&
              !boundedText(role['description'], 240) ||
          role['icon'] != null && !boundedText(role['icon'], 32) ||
          role['mentionable'] != null && role['mentionable'] is! bool ||
          role['hoist'] != null && role['hoist'] is! bool ||
          role['color'] != null &&
              (role['color'] is! int ||
                  role['color'] < 0 ||
                  role['color'] > 0xffffffff) ||
          !permissions(role['allow']) ||
          !permissions(role['deny'])) {
        throw const FormatException('Invalid community role');
      }
    }
    for (final entry in categories.entries) {
      final category = entry.value;
      if (entry.key is! String ||
          !idPattern.hasMatch(entry.key) ||
          category is! Map ||
          category['id'] != entry.key ||
          !boundedText(category['name'], 80) ||
          category['name'].isEmpty ||
          category['position'] is! int ||
          category['position'] < 0 ||
          category['position'] > 9999) {
        throw const FormatException('Invalid community category');
      }
    }
    for (final member in members.values) {
      if (member is! Map ||
          !boundedText(member['name'], 48) ||
          !boundedText(member['username'], 24) ||
          member['nickname'] != null && !boundedText(member['nickname'], 48) ||
          member['timeoutUntil'] != null &&
              (member['timeoutUntil'] is! int || member['timeoutUntil'] < 0) ||
          member['roles'] is! List ||
          member['roles'].length > 32 ||
          member['roles'].toSet().length != member['roles'].length ||
          member['roles'].any(
            (id) => id == 'everyone' || !roles.containsKey(id),
          )) {
        throw const FormatException('Invalid community member');
      }
    }
    for (final entry in channels.entries) {
      final channel = entry.value;
      if (entry.key is! String ||
          !idPattern.hasMatch(entry.key) ||
          channel is! Map ||
          channel['id'] != entry.key ||
          channel['name'] is! String ||
          channel['name'].isEmpty ||
          channel['name'].length > 80 ||
          !boundedText(channel['topic'], 500) ||
          channel['slowMode'] is! int ||
          channel['slowMode'] < 0 ||
          channel['slowMode'] > 21600 ||
          channel['userLimit'] != null &&
              (channel['userLimit'] is! int ||
                  channel['userLimit'] < 0 ||
                  channel['userLimit'] > 64 ||
                  !['voice', 'stage'].contains(channel['type'])) ||
          channel['position'] != null &&
              (channel['position'] is! int ||
                  channel['position'] < 0 ||
                  channel['position'] > 9999) ||
          channel['overrides'] is! Map ||
          channel['overrides'].length > 128 ||
          channel['category'] != null &&
              !categories.containsKey(channel['category']) ||
          ![
            'text',
            'announcement',
            'voice',
            'forum',
            'stage',
          ].contains(channel['type']) ||
          !permissions(channel['permissions'])) {
        throw const FormatException('Invalid channel metadata');
      }
      for (final entry in (channel['overrides'] as Map).entries) {
        final value = entry.value;
        if (entry.key != 'everyone' &&
                !roles.containsKey(entry.key) &&
                !members.containsKey(entry.key) ||
            value is! Map ||
            !permissions(value['allow'] ?? []) ||
            !permissions(value['deny'] ?? [])) {
          throw const FormatException('Invalid community permission override');
        }
      }
    }
    for (final channel in channels.values) {
      if (channel['parent'] != null) {
        final parent = channels[channel['parent']];
        final members = channel['members'], tags = channel['tags'];
        if (parent is! Map ||
            parent['parent'] != null ||
            !['text', 'announcement', 'forum'].contains(parent['type']) ||
            channel['type'] != 'text' ||
            channel['creator'] is! String ||
            !ids.hasMatch(channel['creator']) ||
            channel['threadPrivate'] is! bool ||
            channel['closed'] is! bool ||
            members is! List ||
            members.length > 64 ||
            members.toSet().length != members.length ||
            members.any((id) => id is! String || !ids.hasMatch(id)) ||
            tags is! List ||
            tags.length > 8 ||
            tags.any((tag) => !boundedText(tag, 24)) ||
            channel['source'] != null &&
                (channel['source'] is! String ||
                    !idPattern.hasMatch(channel['source']))) {
          throw const FormatException('Invalid community thread');
        }
      }
    }
    final events = json['events'] ?? const {};
    if (events is! Map || events.length > 128) {
      throw const FormatException('Invalid community events');
    }
    for (final entry in events.entries) {
      final e = entry.value;
      if (entry.key is! String ||
          !idPattern.hasMatch(entry.key) ||
          e is! Map ||
          e['id'] != entry.key ||
          !boundedText(e['name'], 80) ||
          e['name'].isEmpty ||
          !boundedText(e['description'], 2000) ||
          e['startsAt'] is! int ||
          e['startsAt'] < 0 ||
          e['cancelled'] is! bool ||
          e['host'] is! String ||
          !ids.hasMatch(e['host']) ||
          e['creator'] is! String ||
          !ids.hasMatch(e['creator']) ||
          !channels.containsKey(e['channel']) ||
          e['interested'] is! List ||
          e['interested'].length > 64 ||
          e['interested'].toSet().length != e['interested'].length ||
          e['interested'].any((id) => id is! String || !ids.hasMatch(id))) {
        throw const FormatException('Invalid community event');
      }
    }
    final onboarding = json['onboarding'];
    if (onboarding != null) {
      if (onboarding is! Map ||
          onboarding.length > 2 ||
          onboarding['recommended'] is! List ||
          onboarding['recommended'].length > 64 ||
          onboarding['recommended'].toSet().length !=
              onboarding['recommended'].length ||
          onboarding['recommended'].any((id) => !channels.containsKey(id)) ||
          onboarding['roles'] is! List ||
          onboarding['roles'].length > 32 ||
          onboarding['roles'].toSet().length != onboarding['roles'].length ||
          onboarding['roles'].any(
            (id) =>
                id == 'everyone' ||
                !roles.containsKey(id) ||
                roles[id]['selfAssignable'] != true,
          )) {
        throw const FormatException('Invalid community onboarding');
      }
    }
    final parsed = CommunityServer._(json);
    if (roles.keys.any(
      (id) =>
          roles[id]['selfAssignable'] == true && !parsed.optionalRoleSafe(id),
    )) {
      throw const FormatException(
        'Optional roles cannot grant administrative powers',
      );
    }
    return parsed;
  }
  String get id => data['id'];
  String get owner => data['owner'];
  String get name => data['name'];
  String get description => data['description'] ?? '';
  late final Map<String, ServerBrandAnimation> _animations = {
    for (final kind in ['icon', 'banner'])
      if (data['brandingAnimations']?[kind] != null)
        kind: ServerBrandAnimation.fromJson(
          data['brandingAnimations'][kind],
          kind,
        ),
  };
  ServerBrandAnimation? animation(String kind) => _animations[kind];
  late final ServerBrandImage? icon = data['branding']?['icon'] == null
      ? null
      : ServerBrandImage.fromJson(data['branding']['icon'], 'icon');
  late final ServerBrandImage? banner = data['branding']?['banner'] == null
      ? null
      : ServerBrandImage.fromJson(data['branding']['banner'], 'banner');
  int get revision => data['revision'];
  Map<String, dynamic> get channels =>
      Map<String, dynamic>.from(data['channels']);
  Map<String, dynamic> get members =>
      Map<String, dynamic>.from(data['members']);
  Map<String, dynamic> get roles => Map<String, dynamic>.from(data['roles']);
  Map<String, dynamic> get categories =>
      Map<String, dynamic>.from(data['categories']);
  Map<String, dynamic> get events =>
      Map<String, dynamic>.from(data['events'] ?? const {});
  Map<String, dynamic> get onboarding => Map<String, dynamic>.from(
    data['onboarding'] ?? {'recommended': <String>[], 'roles': <String>[]},
  );
  bool optionalRoleSafe(String id) {
    const allowed = {
      'view',
      'history',
      'send',
      'react',
      'upload',
      'voiceMessage',
      'createThread',
      'invite',
      'connect',
      'speak',
      'video',
      'screen',
      'soundboard',
    };
    return id != 'everyone' &&
        roles.containsKey(id) &&
        (roles[id]['allow'] as List).every(allowed.contains) &&
        channels.values.every(
          (c) => ((c['overrides'][id]?['allow'] as List?) ?? const []).every(
            allowed.contains,
          ),
        );
  }

  bool can(String permission, [String? channel]) =>
      ((channel == null
                      ? data['permissions']
                      : channels[channel]?['permissions'])
                  as List? ??
              const [])
          .contains(permission);

  int memberRank(String member) => member == owner
      ? 10000
      : ((members[member]?['roles'] as List?) ?? const []).fold<int>(0, (
          highest,
          id,
        ) {
          if (roles[id]?['selfAssignable'] == true) return highest;
          final value = roles[id]?['position'] as int? ?? 0;
          return value > highest ? value : highest;
        });

  bool canManageRole(String actor, String role) =>
      members.containsKey(actor) &&
      can('manageRole') &&
      (actor == owner ||
          role != 'everyone' &&
              (roles[role]?['position'] as int? ?? 0) < memberRank(actor));

  Map<String, dynamic>? hoistedRole(String member) {
    final shown =
        [
          for (final id in (members[member]?['roles'] as List? ?? const []))
            if (roles[id]?['hoist'] == true)
              Map<String, dynamic>.from(roles[id]),
        ]..sort((a, b) {
          final order = (b['position'] as int).compareTo(a['position'] as int);
          return order == 0
              ? (a['id'] as String).compareTo(b['id'] as String)
              : order;
        });
    return shown.firstOrNull;
  }

  /// UI affordances follow the current server roles. Starting a voice call
  /// does not grant moderation authority; the backend rechecks every action.
  bool mayModerate(
    String actor,
    String target,
    String permission, [
    String? channel,
  ]) {
    if (actor == target ||
        target == owner ||
        !members.containsKey(actor) ||
        !members.containsKey(target) ||
        !can(permission, channel)) {
      return false;
    }
    if (actor == owner) return true;
    int rank(String member) =>
        (members[member]['roles'] as List).fold<int>(0, (highest, role) {
          if (roles[role]?['selfAssignable'] == true) return highest;
          final position = roles[role]?['position'] as int? ?? 0;
          return position > highest ? position : highest;
        });
    return rank(actor) > rank(target);
  }
}
