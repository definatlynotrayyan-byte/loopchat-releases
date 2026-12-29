import 'live_calls.dart';
import 'models.dart';
import 'message_mentions.dart';
import 'store.dart';

String callConversation(CallSnapshot call) => switch (call.context.kind) {
  'direct' => call.owner,
  'group' => call.context.group!,
  _ => call.context.channel!,
};

bool conversationAlertsAllowed(ChatStore store, String chat, String actor) =>
    store.social.notifications &&
    !store.social.doNotDisturb &&
    !store.blocked.contains(actor) &&
    !store.social.mutedConversations.contains(chat);

bool callInvitationAllowed(ChatStore store, CallSnapshot call, int now) =>
    call.incoming &&
    call.data['ended'] != true &&
    call.createdAt <= now + 5000 &&
    now < call.createdAt + 60000 &&
    store.social.callPreferences['incoming'] != false &&
    !store.social.doNotDisturb &&
    !store.blocked.contains(call.owner) &&
    !store.social.mutedConversations.contains(callConversation(call));

bool incomingCallAllowed(ChatStore store, CallSnapshot call, int now) =>
    store.social.notifications && callInvitationAllowed(store, call, now);

String mentionPreview(
  String text, {
  required String Function(String) user,
  required String Function(String) role,
}) => text
    .replaceAllMapped(RegExp(r'<@([a-f0-9]{64})>'), (m) => '@${user(m[1]!)}')
    .replaceAllMapped(
      RegExp(r'<@&([A-Za-z0-9_-]{24})>'),
      (m) => '@${role(m[1]!)}',
    );

/// Derive badge/alert targets from authenticated message text, never display
/// names. Server channels retain their backend-validated mention recipients.
bool messageMentionsAccount(ChatMessage message, String account) {
  if (message.communityServerId != null) {
    return message.mentions.contains(account);
  }
  final tokens = MessageMentions.parse(message.originalText ?? message.text);
  return tokens.users.contains(account) ||
      message.groupId != null &&
          (tokens.everyone ||
              tokens.here && message.mentions.contains(account));
}

/// Reply IDs only refer to originals in the same authenticated conversation.
bool messageRepliesToAccount(
  ChatMessage message,
  String account,
  ChatMessage? original,
) =>
    message.deletedAt == null &&
    message.senderId != account &&
    original != null &&
    original.senderId == account &&
    message.replyTo == original.id &&
    message.id != original.id &&
    message.communityServerId == original.communityServerId &&
    (message.groupId ?? message.peerId) ==
        (original.groupId ?? original.peerId);

ChatMessage? replyOriginal(
  ChatMessage message,
  Iterable<ChatMessage> history,
) => message.replyTo == null
    ? null
    : history
          .where(
            (original) =>
                original.id == message.replyTo &&
                original.communityServerId == message.communityServerId &&
                (original.groupId ?? original.peerId) ==
                    (message.groupId ?? message.peerId),
          )
          .firstOrNull;

bool messageNeedsAttention(
  ChatMessage message,
  String account, {
  ChatMessage? original,
}) =>
    message.deletedAt == null &&
    message.senderId != account &&
    (messageMentionsAccount(message, account) ||
        messageRepliesToAccount(message, account, original));
