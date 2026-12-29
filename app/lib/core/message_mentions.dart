import 'message_markup.dart';

/// Labels are presentation only. Tokens retain immutable account/role IDs.
class MessageMentions {
  final Set<String> users, roles;
  final bool everyone, here;
  MessageMentions(
    this.users,
    this.roles, {
    this.everyone = false,
    this.here = false,
  });
  bool get isEmpty => users.isEmpty && roles.isEmpty && !everyone && !here;
  Map<String, dynamic> toJson() => {
    'users': users.toList()..sort(),
    'roles': roles.toList()..sort(),
    'everyone': everyone,
    'here': here,
  };
  factory MessageMentions.parse(String text) {
    if (text.startsWith('↪ Forwarded\n')) return MessageMentions({}, {});
    final plain = MessageMarkup.parse(text).blocks
        .where((b) => b.kind == MessageBlockKind.paragraph)
        .expand((b) => b.runs.where((r) => !r.code).map((r) => r.text))
        .join(' ');
    return MessageMentions(
      {for (final m in RegExp(r'<@([a-f0-9]{64})>').allMatches(plain)) m[1]!},
      {
        for (final m in RegExp(r'<@&([A-Za-z0-9_-]{24})>').allMatches(plain))
          m[1]!,
      },
      everyone: RegExp(r'(^|\s)@everyone\b').hasMatch(plain),
      here: RegExp(r'(^|\s)@here\b').hasMatch(plain),
    );
  }
}
