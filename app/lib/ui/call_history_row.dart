import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import '../core/call_history.dart';
import '../core/models.dart';

class ConversationTimelineEntry {
  final ChatMessage? message;
  final CallHistoryEntry? call;
  const ConversationTimelineEntry.message(this.message) : call = null;
  const ConversationTimelineEntry.call(this.call) : message = null;
  int get timestamp => message?.timestamp ?? call!.createdAt;
  String get key => message == null
      ? 'call:${call!.id}'
      : 'history:${message!.senderId}:${message!.id}';
}

/// Keep message ordering authoritative. Insert call records around messages
/// by original timestamp without reordering skew-corrected message history.
List<ConversationTimelineEntry> callTimeline(
  List<ChatMessage> messages,
  Iterable<CallHistoryEntry> calls,
) {
  final history = calls.toList()
    ..sort((a, b) {
      final time = a.createdAt.compareTo(b.createdAt);
      return time == 0 ? a.id.compareTo(b.id) : time;
    });
  final rows = <ConversationTimelineEntry>[];
  var next = 0;
  for (final message in messages) {
    while (next < history.length &&
        history[next].createdAt <= message.timestamp) {
      rows.add(ConversationTimelineEntry.call(history[next++]));
    }
    rows.add(ConversationTimelineEntry.message(message));
  }
  rows.addAll(history.skip(next).map(ConversationTimelineEntry.call));
  return rows;
}

class CallTimelineIndex {
  List<ChatMessage>? _messages;
  int? _count;
  List<CallHistoryEntry> _calls = [];
  List<ConversationTimelineEntry> _rows = [];
  List<ConversationTimelineEntry> rows(
    List<ChatMessage> messages,
    int count,
    Iterable<CallHistoryEntry> calls,
  ) {
    final history = calls.toList();
    if (identical(messages, _messages) &&
        count == _count &&
        listEquals(history, _calls)) {
      return _rows;
    }
    _messages = messages;
    _count = count;
    _calls = history;
    return _rows = callTimeline(messages.take(count).toList(), history);
  }
}

class CallHistoryRow extends StatelessWidget {
  final CallHistoryEntry entry;
  final String identity;
  final String time;
  const CallHistoryRow({
    super.key,
    required this.entry,
    required this.identity,
    required this.time,
  });
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final color = entry.missed ? colors.error : colors.onSurfaceVariant;
    return Semantics(
      label: '${entry.label(identity)}, $time',
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 10, 20, 10),
        child: Row(
          children: [
            Icon(
              entry.missed ? Icons.phone_missed_rounded : Icons.call_rounded,
              size: 20,
              color: color,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                entry.label(identity),
                style: TextStyle(
                  color: color,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              time,
              style: TextStyle(color: colors.onSurfaceVariant, fontSize: 11),
            ),
          ],
        ),
      ),
    );
  }
}
