import 'models.dart';

enum ReceiptState { queued, sending, failed, sent, delivered, seen }

/// A scope is the exact visible sender block, with the recipient set captured
/// for each message at send time. Membership changes never rewrite history.
class ReceiptEntry {
  final String message, recipient;
  final ReceiptState state;
  final int? deliveredAt, seenAt;
  const ReceiptEntry(
    this.message,
    this.recipient,
    this.state, {
    this.deliveredAt,
    this.seenAt,
  });
  factory ReceiptEntry.direct(ChatMessage m) => ReceiptEntry(
    m.id,
    m.peerId,
    m.seenAt != null
        ? ReceiptState.seen
        : m.delivery == Delivery.delivered
        ? ReceiptState.delivered
        : m.mailboxUploaded
        ? ReceiptState.sent
        : m.delivery == Delivery.failed || m.delivery == Delivery.declined
        ? ReceiptState.failed
        : m.mailboxSubmitting
        ? ReceiptState.sending
        : ReceiptState.queued,
    deliveredAt: m.recipientDeliveredAt,
    seenAt: m.seenAt,
  );
}

class MessageReceiptScope {
  final List<ReceiptEntry> entries;
  final List<String> messages;
  final List<ReceiptState> unresolved;
  MessageReceiptScope(
    Iterable<ReceiptEntry> rows,
    Iterable<String> messages, {
    Iterable<ReceiptState> unresolved = const [],
  }) : entries = List.unmodifiable(rows),
       messages = List.unmodifiable(messages),
       unresolved = List.unmodifiable(unresolved);
  ReceiptState get state {
    final states = [...entries.map((e) => e.state), ...unresolved];
    if (states.isEmpty) return ReceiptState.sent;
    if (states.any((e) => e == ReceiptState.failed)) {
      return ReceiptState.failed;
    }
    if (states.any((e) => e == ReceiptState.queued)) {
      return ReceiptState.queued;
    }
    if (states.any((e) => e == ReceiptState.sending)) {
      return ReceiptState.sending;
    }
    if (states.every((e) => e == ReceiptState.seen)) {
      return ReceiptState.seen;
    }
    if (states.every((e) => e.index >= ReceiptState.delivered.index)) {
      return ReceiptState.delivered;
    }
    return ReceiptState.sent;
  }
}
