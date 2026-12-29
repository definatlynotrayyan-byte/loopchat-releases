import 'package:characters/characters.dart';

// Unicode emoji sequences are counted as extended grapheme clusters. Text
// presentation symbols require VS16; digits are emoji only in a keycap sequence.
final _emojiCluster = RegExp(
  r'^(?:[0-9#*]\uFE0F?\u20E3|[\u{1F1E6}-\u{1F1FF}]{2}|'
  r'(?:(?:[\u{1F300}-\u{1FAFF}\u{1F004}\u{1F0CF}\u{1F18E}\u{1F191}-\u{1F19A}\u{1F201}\u{1F21A}\u{1F22F}\u{1F232}-\u{1F23A}\u{1F250}-\u{1F251}\u231A\u231B\u23E9-\u23EC\u23F0\u23F3\u25FD\u25FE\u2614\u2615\u2648-\u2653\u267F\u2693\u26A1\u26AA\u26AB\u26BD\u26BE\u26C4\u26C5\u26CE\u26D4\u26EA\u26F2\u26F3\u26F5\u26FA\u26FD\u2705\u270A\u270B\u2728\u274C\u274E\u2753-\u2755\u2757\u2795-\u2797\u27B0\u27BF\u2B1B\u2B1C\u2B50\u2B55]|'
  r'[\u00A9\u00AE\u203C\u2049\u2122\u2139\u2194-\u21FF\u2300-\u23FF\u25A0-\u27BF\u2934\u2935\u2B05-\u2B07\u3030\u303D\u3297\u3299]\uFE0F)'
  r'\uFE0F?[\u{1F3FB}-\u{1F3FF}]?)(?:\u200D(?:[\u{1F300}-\u{1FAFF}\u2600-\u27BF]\uFE0F?[\u{1F3FB}-\u{1F3FF}]?))*'
  r'[\u{E0020}-\u{E007F}]*'
  r')$',
  unicode: true,
);

int enlargedEmojiCount(String text) {
  var count = 0;
  for (final cluster in text.characters) {
    if (cluster.trim().isEmpty) continue;
    if (!_emojiCluster.hasMatch(cluster) || ++count > 21) return 0;
  }
  return count;
}
