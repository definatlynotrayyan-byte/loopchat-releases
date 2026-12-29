import 'live_calls.dart';

/// Call-directory records live in the encrypted local vault, separate from
/// chat messages: they never enter the message outbox or generate receipts.
class CallHistoryEntry {
  final String id, owner;
  final CallContext context;
  final int createdAt, endedAt;
  final bool missed;
  const CallHistoryEntry({
    required this.id,
    required this.owner,
    required this.context,
    required this.createdAt,
    required this.endedAt,
    required this.missed,
  });
  factory CallHistoryEntry.fromJson(dynamic value) {
    if (value is! Map ||
        value['id'] is! String ||
        !RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(value['id']) ||
        value['owner'] is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(value['owner']) ||
        value['createdAt'] is! int ||
        value['endedAt'] is! int ||
        value['createdAt'] < 0 ||
        value['endedAt'] < value['createdAt'] ||
        value['endedAt'] > 4102444800000 ||
        value['missed'] is! bool) {
      throw const FormatException('Invalid call history');
    }
    return CallHistoryEntry(
      id: value['id'],
      owner: value['owner'],
      context: CallContext.fromJson(value['context']),
      createdAt: value['createdAt'],
      endedAt: value['endedAt'],
      missed: value['missed'],
    );
  }
  String? conversation(String self) => switch (context.kind) {
    'direct' => owner == self ? context.peer : owner,
    'group' => context.group,
    _ => null,
  };
  String label(String self) => missed
      ? 'Missed call'
      : owner == self
      ? 'Outgoing call'
      : 'Incoming call';
  @override
  bool operator ==(Object other) =>
      other is CallHistoryEntry &&
      id == other.id &&
      owner == other.owner &&
      createdAt == other.createdAt &&
      endedAt == other.endedAt &&
      missed == other.missed &&
      context.toJson().toString() == other.context.toJson().toString();
  @override
  int get hashCode => Object.hash(
    id,
    owner,
    createdAt,
    endedAt,
    missed,
    context.kind,
    context.peer,
    context.group,
    context.server,
    context.channel,
  );
  Map<String, dynamic> toJson() => {
    'id': id,
    'owner': owner,
    'context': context.toJson(),
    'createdAt': createdAt,
    'endedAt': endedAt,
    'missed': missed,
  };
}
