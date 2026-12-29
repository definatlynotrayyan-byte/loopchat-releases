import '../core/models.dart';
import '../core/store.dart';
import '../core/polls.dart';
import '../core/alert_policy.dart';
import 'package:flutter/foundation.dart';

/// Reuse history projections across receipt, typing and presence updates.
/// Snapshot mutable order/content and read markers, not just history length:
/// rollback, edits, hides and server-scope changes must invalidate the cache.
class MessageIndex {
  final conversations = <String, List<ChatMessage>>{};
  final latest = <String, ChatMessage>{};
  final unread = <String, Set<String>>{};
  final mentions = <String, Set<String>>{};
  final _copies = <(String, String, String), List<ChatMessage>>{};
  final _replies = <(String, String), ChatMessage>{};
  final _visible = <String, List<ChatMessage>>{};
  List<(ChatMessage, int, String?, String, int?, bool)> _snapshot = [];
  Set<String> _hidden = {};
  Map<String, int> _readOrder = {}, _readAt = {};
  ChatStore? _store;
  String? _identity;

  MessageIndex(ChatStore store, String identity) {
    refresh(store, identity);
  }

  void refresh(ChatStore store, String identity) {
    final history = store.messages;
    var changed =
        !identical(_store, store) ||
        _identity != identity ||
        history.length != _snapshot.length;
    if (!changed) {
      for (var i = 0; i < history.length; i++) {
        final m = history[i], prior = _snapshot[i];
        if (!identical(m, prior.$1) ||
            m.timelineOrder != prior.$2 ||
            m.communityServerId != prior.$3 ||
            (m.originalText ?? m.text) != prior.$4 ||
            m.deletedAt != prior.$5 ||
            m.mentions.contains(identity) != prior.$6) {
          changed = true;
          break;
        }
      }
    }
    changed |=
        !setEquals(_hidden, store.social.hiddenMessages) ||
        !mapEquals(_readOrder, store.social.readOrder) ||
        !mapEquals(_readAt, store.social.readAt);
    if (!changed) return;
    _store = store;
    _identity = identity;
    _snapshot = [
      for (final m in history)
        (
          m,
          m.timelineOrder,
          m.communityServerId,
          m.originalText ?? m.text,
          m.deletedAt,
          m.mentions.contains(identity),
        ),
    ];
    _hidden = Set.of(store.social.hiddenMessages);
    _readOrder = Map.of(store.social.readOrder);
    _readAt = Map.of(store.social.readAt);
    conversations.clear();
    latest.clear();
    unread.clear();
    mentions.clear();
    _copies.clear();
    _replies.clear();
    _visible.clear();
    for (final m in store.messages) {
      if (m.communityServerId == null &&
          !store.social.hiddenMessages.contains('${m.senderId}:${m.id}')) {
        _replies.putIfAbsent((m.groupId ?? m.peerId, m.id), () => m);
      }
    }
    for (final m in store.messages) {
      if (m.communityServerId != null) continue;
      final conversation = m.groupId ?? m.peerId;
      (_copies[(conversation, m.senderId, m.id)] ??= []).add(m);
      if (store.social.hiddenMessages.contains('${m.senderId}:${m.id}')) {
        continue;
      }
      (conversations[conversation] ??= []).add(m);
      final last = latest[conversation];
      if (last == null ||
          m.timelineOrder > last.timelineOrder ||
          m.timelineOrder == last.timelineOrder &&
              m.id.compareTo(last.id) > 0) {
        latest[conversation] = m;
      }
      if (m.senderId != identity &&
          m.deletedAt == null &&
          (store.social.readOrder.containsKey(conversation)
              ? m.timelineOrder > store.social.readOrder[conversation]!
              : m.timestamp > (store.social.readAt[conversation] ?? 0))) {
        (unread[conversation] ??= {}).add('${m.senderId}:${m.id}');
        if (messageNeedsAttention(m, identity, original: reply(m))) {
          (mentions[conversation] ??= {}).add('${m.senderId}:${m.id}');
        }
      }
    }
  }

  /// Sorted and deduplicated once per history change, not once per frame.
  List<ChatMessage> visible(String conversation) => _visible.putIfAbsent(
    conversation,
    () {
      final all = List<ChatMessage>.of(conversations[conversation] ?? const [])
        ..sort((a, b) {
          final order = a.timelineOrder.compareTo(b.timelineOrder);
          return order == 0 ? a.id.compareTo(b.id) : order;
        });
      final seen = <(String, String)>{};
      return List.unmodifiable(
        all.where((m) {
          final event = PollEvent.parse(m.originalText ?? m.text);
          if (event != null && event.kind != 'poll') return false;
          return seen.add((m.senderId, m.id));
        }),
      );
    },
  );

  List<ChatMessage> copies(ChatMessage m) =>
      _copies[(m.groupId ?? m.peerId, m.senderId, m.id)] ?? const [];
  ChatMessage? reply(ChatMessage m) =>
      m.replyTo == null ? null : _replies[(m.groupId ?? m.peerId, m.replyTo!)];
}
