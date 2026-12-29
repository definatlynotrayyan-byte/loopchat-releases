import 'message_links.dart';

enum MessageBlockKind { paragraph, quote, code }

/// A small text-only grammar. No HTML, executable content, hidden link labels,
/// network access or media decoding is part of parsing a message.
class MessageRun {
  static const bold = 1, italic = 2, underline = 4, strike = 8;
  final String text;
  final int format;
  final bool code, spoiler;
  const MessageRun(
    this.text, {
    this.format = 0,
    this.code = false,
    this.spoiler = false,
  });
}

class MessageBlock {
  final MessageBlockKind kind;
  final List<MessageRun> runs;
  final String language;
  MessageBlock(this.kind, Iterable<MessageRun> runs, {this.language = ''})
    : runs = List.unmodifiable(runs);
}

class MessageMarkup {
  final List<MessageBlock> blocks;
  MessageMarkup._(Iterable<MessageBlock> blocks)
    : blocks = List.unmodifiable(blocks);

  /// Code and concealed spoilers never contribute website previews.
  late final List<MessageLink> previewLinks = List.unmodifiable(
    _previewLinks(),
  );
  Iterable<MessageLink> _previewLinks() sync* {
    for (final block in blocks) {
      if (block.kind == MessageBlockKind.code) continue;
      for (final run in block.runs) {
        if (!run.code && !run.spoiler) yield* MessageLink.parse(run.text);
      }
    }
  }

  factory MessageMarkup.parse(String text) {
    // Messages are currently shorter than this. Unexpected oversized legacy
    // content remains visible without spending time interpreting its markup.
    if (text.length > 16384) {
      return MessageMarkup._([
        MessageBlock(MessageBlockKind.paragraph, [MessageRun(text)]),
      ]);
    }
    final parser = _InlineParser();
    final lines = text.replaceAll('\r\n', '\n').split('\n');
    final blocks = <MessageBlock>[];
    final paragraph = <String>[];
    void flush() {
      if (paragraph.isEmpty) return;
      blocks.add(
        MessageBlock(
          MessageBlockKind.paragraph,
          parser.parse(paragraph.join('\n')),
        ),
      );
      paragraph.clear();
    }

    final fence = RegExp(r'^ {0,3}```([a-zA-Z0-9_+#.\-]{0,24})[ \t]*$');
    final closingFence = RegExp(r'^ {0,3}```[ \t]*$');
    final quote = RegExp(r'^ {0,3}> ?(.*)$');
    for (var line = 0; line < lines.length; line++) {
      final opening = fence.firstMatch(lines[line]);
      if (opening != null) {
        flush();
        final body = <String>[];
        final language = opening.group(1)!;
        while (++line < lines.length && !closingFence.hasMatch(lines[line])) {
          body.add(lines[line]);
        }
        blocks.add(
          MessageBlock(MessageBlockKind.code, [
            MessageRun(body.join('\n'), code: true),
          ], language: language),
        );
      } else if (quote.hasMatch(lines[line])) {
        flush();
        final body = <String>[quote.firstMatch(lines[line])!.group(1)!];
        while (line + 1 < lines.length && quote.hasMatch(lines[line + 1])) {
          body.add(quote.firstMatch(lines[++line])!.group(1)!);
        }
        blocks.add(
          MessageBlock(MessageBlockKind.quote, parser.parse(body.join('\n'))),
        );
      } else {
        paragraph.add(lines[line]);
      }
    }
    flush();
    return MessageMarkup._(blocks);
  }
}

class _InlineParser {
  var _work = 0;
  static const _markers = {
    '***': MessageRun.bold | MessageRun.italic,
    '___': MessageRun.underline | MessageRun.italic,
    '**': MessageRun.bold,
    '__': MessageRun.underline,
    '~~': MessageRun.strike,
    '*': MessageRun.italic,
    '_': MessageRun.italic,
  };
  bool _escaped(String text, int index) {
    var slashes = 0;
    while (index > 0 && text[--index] == '\\') {
      slashes++;
    }
    return slashes.isOdd;
  }

  int _end(String text, String marker, int start) {
    var found = text.indexOf(marker, start);
    while (found >= 0 && _escaped(text, found)) {
      found = text.indexOf(marker, found + marker.length);
    }
    return found;
  }

  List<MessageRun> parse(String text, [int format = 0, int depth = 0]) {
    final output = <MessageRun>[];
    final links = {
      for (final link in MessageLink.parse(text)) link.start: link.end,
    };
    final literal = StringBuffer();
    void flush() {
      if (literal.isEmpty) return;
      output.add(MessageRun(literal.toString(), format: format));
      literal.clear();
    }

    for (var index = 0; index < text.length;) {
      if (text.startsWith('<@', index)) {
        final mention = RegExp(
          r'<@(?:[a-f0-9]{64}|&[A-Za-z0-9_-]{24})>',
        ).matchAsPrefix(text, index);
        if (mention != null) {
          literal.write(mention[0]);
          index = mention.end;
          continue;
        }
      }
      final linkEnd = links[index];
      if (linkEnd != null) {
        literal.write(text.substring(index, linkEnd));
        index = linkEnd;
        continue;
      }
      if (text[index] == '\\' &&
          index + 1 < text.length &&
          r'\*_~`|>'.contains(text[index + 1])) {
        literal.write(text[index + 1]);
        index += 2;
        continue;
      }
      final code = text[index] == '`';
      final spoiler = text.startsWith('||', index);
      String? marker;
      if (code) {
        marker = text.startsWith('``', index) ? '``' : '`';
      } else if (spoiler) {
        marker = '||';
      } else if (depth < 6 && _work < 512) {
        for (final candidate in _markers.keys) {
          if (text.startsWith(candidate, index)) {
            marker = candidate;
            break;
          }
        }
      }
      if (marker != null) {
        final start = index + marker.length;
        final end = _end(text, marker, start);
        // Underscores inside ordinary identifiers remain literal.
        final identifier =
            marker.contains('_') &&
            index > 0 &&
            RegExp(r'[a-zA-Z0-9]').hasMatch(text[index - 1]);
        if (end > start &&
            !identifier &&
            (code ||
                spoiler ||
                text[start].trim().isNotEmpty &&
                    text[end - 1].trim().isNotEmpty)) {
          flush();
          _work++;
          final body = text.substring(start, end);
          if (code || spoiler) {
            output.add(
              MessageRun(body, format: format, code: code, spoiler: spoiler),
            );
          } else {
            output.addAll(parse(body, format | _markers[marker]!, depth + 1));
          }
          index = end + marker.length;
          continue;
        }
      }
      literal.write(text[index++]);
    }
    flush();
    return output;
  }
}
