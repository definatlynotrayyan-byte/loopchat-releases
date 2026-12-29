/// Only web links are actionable. Plain text, including dangerous schemes,
/// remains text. Parsing does not fetch the destination or expose chat content.
class MessageLink {
  final int start, end;
  final Uri destination;
  MessageLink(this.start, this.end, this.destination);
  String get domain => destination.host;
  static List<MessageLink> parse(String text) {
    final output = <MessageLink>[];
    for (final match in RegExp(
      r'https?://[^\s<>\u0000-\u001f]+',
      caseSensitive: false,
    ).allMatches(text)) {
      var candidate = match.group(0)!;
      while (candidate.isNotEmpty &&
          '.,;:!?'.contains(candidate[candidate.length - 1])) {
        candidate = candidate.substring(0, candidate.length - 1);
      }
      for (final pair in [('(', ')'), ('[', ']')]) {
        while (candidate.endsWith(pair.$2) &&
            pair.$2.allMatches(candidate).length >
                pair.$1.allMatches(candidate).length) {
          candidate = candidate.substring(0, candidate.length - 1);
        }
      }
      final uri = safeWebUri(candidate);
      if (uri != null) {
        output.add(
          MessageLink(match.start, match.start + candidate.length, uri),
        );
      }
    }
    return output;
  }
}

Uri? safeWebUri(String input) {
  if (input.length > 4096 ||
      input.contains(
        RegExp(r'[\u0000-\u0020\u007f\u202a-\u202e\u2066-\u2069]'),
      )) {
    return null;
  }
  final uri = Uri.tryParse(input);
  if (uri == null ||
      !{'http', 'https'}.contains(uri.scheme.toLowerCase()) ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      !uri.hasAuthority) {
    return null;
  }
  return uri;
}

class MessageSegment {
  final String text;
  final bool spoiler;
  MessageSegment(this.text, {this.spoiler = false});
}

List<MessageSegment> messageSegments(String text) {
  final segments = <MessageSegment>[];
  var cursor = 0;
  for (final match in RegExp(r'\|\|([\s\S]+?)\|\|').allMatches(text)) {
    if (match.start > cursor) {
      segments.add(MessageSegment(text.substring(cursor, match.start)));
    }
    segments.add(MessageSegment(match.group(1)!, spoiler: true));
    cursor = match.end;
  }
  if (cursor < text.length) {
    segments.add(MessageSegment(text.substring(cursor)));
  }
  return segments;
}
