enum CallPhase { idle, joining, connected, reconnecting, ended, failed }

const voiceChannelFullMessage =
    'Oh no! The voice channel is full... I mean you could ask your friends.';

class VoiceChannelFullException implements Exception {
  const VoiceChannelFullException();
  @override
  String toString() => voiceChannelFullMessage;
}

List<String> voiceChannelMembers(
  Iterable<CallSnapshot> calls,
  String server,
  String channel,
  int now,
) {
  final newest = <String, CallSnapshot>{};
  for (final call in calls) {
    final old = newest[call.id];
    if (old == null ||
        call.data['revision'] > old.data['revision'] ||
        call.data['revision'] == old.data['revision'] &&
            call.data['expires'] > old.data['expires']) {
      newest[call.id] = call;
    }
  }
  return {
    for (final call in newest.values)
      if (call.context.kind == 'channel' &&
          call.context.server == server &&
          call.context.channel == channel &&
          call.data['ended'] != true &&
          call.data['expires'] > now)
        ...call.joined.where(call.invited.contains),
  }.toList()..sort();
}

/// Prioritize shared screens within the device's decode budget. Muted video
/// must not consume slots and hide an active share on a low-memory tablet.
Set<String> callVideoSubscriptions(
  Iterable<({String id, bool screen, bool active})> tracks, {
  required bool lowPower,
}) {
  final limit = lowPower ? 2 : 6;
  final selected = <String>{};
  for (final screen in [true, false]) {
    for (final track in tracks) {
      if (selected.length == limit) return selected;
      if (track.active && track.screen == screen) selected.add(track.id);
    }
  }
  return selected;
}

class CallContext {
  final String kind;
  final String? peer, group, server, channel;
  const CallContext.direct(this.peer)
    : kind = 'direct',
      group = null,
      server = null,
      channel = null;
  const CallContext.group(this.group)
    : kind = 'group',
      peer = null,
      server = null,
      channel = null;
  const CallContext.channel(this.server, this.channel)
    : kind = 'channel',
      peer = null,
      group = null;
  Map<String, dynamic> toJson() => {
    'kind': kind,
    'peer': ?peer,
    'group': ?group,
    'server': ?server,
    'channel': ?channel,
  };
  factory CallContext.fromJson(dynamic j) {
    if (j is! Map) throw const FormatException('Invalid call destination');
    final identity = RegExp(r'^[a-f0-9]{64}$'),
        short = RegExp(r'^[A-Za-z0-9_-]{24}$');
    if (j['kind'] == 'direct' &&
        j.length == 2 &&
        j['peer'] is String &&
        identity.hasMatch(j['peer'])) {
      return CallContext.direct(j['peer']);
    }
    if (j['kind'] == 'group' &&
        j.length == 2 &&
        j['group'] is String &&
        short.hasMatch(j['group'])) {
      return CallContext.group(j['group']);
    }
    if (j['kind'] == 'channel' &&
        j.length == 3 &&
        j['server'] is String &&
        short.hasMatch(j['server']) &&
        j['channel'] is String &&
        short.hasMatch(j['channel'])) {
      return CallContext.channel(j['server'], j['channel']);
    }
    throw const FormatException('Invalid call destination');
  }
}

class CallSnapshot {
  final Map<String, dynamic> data;
  final CallContext context;
  CallSnapshot._(this.data, this.context);
  factory CallSnapshot.fromJson(dynamic input) {
    final short = RegExp(r'^[A-Za-z0-9_-]{24}$'),
        identity = RegExp(r'^[a-f0-9]{64}$');
    bool members(dynamic value) =>
        value is List &&
        value.length <= 64 &&
        value.toSet().length == value.length &&
        value.every((v) => v is String && identity.hasMatch(v));
    if (input is! Map ||
        input['id'] is! String ||
        !short.hasMatch(input['id']) ||
        input['owner'] is! String ||
        !identity.hasMatch(input['owner']) ||
        !members(input['invited']) ||
        !members(input['joined']) ||
        !members(input['declined']) ||
        !members(input['speakers']) ||
        !members(input['raised']) ||
        input['revision'] is! int ||
        input['revision'] < 1 ||
        input['createdAt'] is! int ||
        input['expires'] is! int ||
        input['ended'] is! bool ||
        input['incoming'] is! bool ||
        input['security'] != 'transport-encrypted' ||
        input['stage'] != null && input['stage'] is! bool ||
        input['needsRejoin'] != null && input['needsRejoin'] is! bool ||
        input['moderation'] is! Map ||
        input['moderation'].length > 64) {
      throw const FormatException('Invalid call state');
    }
    for (final entry in (input['moderation'] as Map).entries) {
      if (entry.key is! String ||
          !identity.hasMatch(entry.key) ||
          entry.value is! Map ||
          (entry.value as Map).entries.any(
            (e) =>
                !['muted', 'deafened', 'disconnected'].contains(e.key) ||
                e.value is! bool,
          )) {
        throw const FormatException('Invalid call moderation');
      }
    }
    return CallSnapshot._(
      Map<String, dynamic>.from(input),
      CallContext.fromJson(input['context']),
    );
  }
  String get id => data['id'];
  String get owner => data['owner'];
  int get createdAt => data['createdAt'];
  bool get incoming => data['incoming'];
  List<String> get joined => List<String>.from(data['joined']);
  List<String> get invited => List<String>.from(data['invited']);
  bool get stage => data['stage'] == true;
  bool get needsRejoin => data['needsRejoin'] == true;
  List<String> get speakers => List<String>.from(data['speakers']);
  List<String> get raised => List<String>.from(data['raised']);
  bool moderated(String actor, String flag) =>
      (data['moderation'][actor] as Map?)?[flag] == true;
}
