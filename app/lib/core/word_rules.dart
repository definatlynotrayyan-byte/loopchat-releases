/// Literal, case-insensitive whole-word/phrase matching. Rules are never regex.
/// Keep controls out of rules; ignored zero-width text cannot evade a match.
String normalizeModerationText(String value) => value
    .replaceAll(RegExp(r'[\u200B-\u200F\u2060\uFEFF]'), '')
    .toLowerCase()
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

class WordRule {
  final String id, word, action;
  final int? minutes;
  late final _pattern = RegExp(
    r'(^|[^\p{L}\p{N}\p{M}_])' +
        RegExp.escape(normalizeModerationText(word)) +
        r'($|[^\p{L}\p{N}\p{M}_])',
    unicode: true,
  );
  WordRule.fromJson(Map value)
    : id = value['id'] as String,
      word = value['word'] as String,
      action = value['action'] as String,
      minutes = value['minutes'] as int? {
    if (!RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(id) ||
        word.isEmpty ||
        word.length > 120 ||
        !['block', 'timeout', 'kick', 'ban'].contains(action) ||
        action == 'timeout' &&
            (minutes == null || minutes! < 1 || minutes! > 40320)) {
      throw const FormatException('Invalid banned-word rule');
    }
  }
  String get consequence => switch (action) {
    'timeout' => 'Timeout · $minutes minutes',
    'kick' => 'Kick from server',
    'ban' => 'Ban from server',
    _ => 'Block message',
  };
  bool matches(String normalized) {
    // Unicode letters/numbers/marks count as part of a word, avoiding matches
    // such as "class" for a rule "ass", including non-Latin alphabets.
    return _pattern.hasMatch(normalized);
  }
}

WordRule? matchWordRule(String text, Iterable<WordRule> rules) {
  final normalized = normalizeModerationText(text);
  WordRule? strongest;
  const severity = {'block': 0, 'timeout': 1, 'kick': 2, 'ban': 3};
  for (final rule in rules) {
    if (rule.matches(normalized) &&
        (strongest == null ||
            severity[rule.action]! > severity[strongest.action]! ||
            rule.action == 'timeout' &&
                strongest.action == 'timeout' &&
                rule.minutes! > strongest.minutes!)) {
      strongest = rule;
    }
  }
  return strongest;
}
