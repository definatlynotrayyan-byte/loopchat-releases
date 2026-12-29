import 'package:flutter/material.dart';

final _mentionToken = RegExp(r'<@(?:[a-f0-9]{64}|&[A-Za-z0-9_-]{24})>');

class _ComposerMention {
  final int start, end;
  final String token;
  const _ComposerMention(this.start, this.end, this.token);
  _ComposerMention shift(int delta) =>
      _ComposerMention(start + delta, end + delta, token);
}

/// Editable labels stay readable; only the durable message uses immutable IDs.
/// Editing a label removes its binding rather than guessing an account by name.
class MentionEditingController extends TextEditingController {
  final String Function(String token) label;
  List<_ComposerMention> _mentions = [];
  bool _inserting = false;
  MentionEditingController({required this.label});

  String get messageText {
    var result = text;
    for (final mention in _mentions.reversed) {
      result = result.replaceRange(mention.start, mention.end, mention.token);
    }
    return result;
  }

  @override
  set value(TextEditingValue next) {
    if (_inserting) {
      super.value = next;
      return;
    }
    final old = super.value.text, updated = next.text;
    if (old != updated) {
      var prefix = 0, suffix = 0;
      while (prefix < old.length &&
          prefix < updated.length &&
          old.codeUnitAt(prefix) == updated.codeUnitAt(prefix)) {
        prefix++;
      }
      while (suffix < old.length - prefix &&
          suffix < updated.length - prefix &&
          old.codeUnitAt(old.length - 1 - suffix) ==
              updated.codeUnitAt(updated.length - 1 - suffix)) {
        suffix++;
      }
      final removedEnd = old.length - suffix;
      final delta = updated.length - old.length;
      _mentions = [
        for (final mention in _mentions)
          if (mention.end <= prefix)
            mention
          else if (mention.start >= removedEnd)
            mention.shift(delta),
      ];
    }
    // Leave an active IME composition alone. Hydrate canonical drafts/pastes
    // when composition ends, keeping selection offsets in the visible string.
    if (next.composing.isCollapsed) {
      final raw = _mentionToken.allMatches(next.text).toList();
      for (final match in raw.reversed) {
        final token = match[0]!, visible = '@${label(token)}';
        final delta = visible.length - token.length;
        int offset(int position) => position < 0 || position <= match.start
            ? position
            : position >= match.end
            ? position + delta
            : match.start + visible.length;
        _mentions = [
          for (final mention in _mentions)
            if (mention.end <= match.start)
              mention
            else if (mention.start >= match.end)
              mention.shift(delta),
          _ComposerMention(match.start, match.start + visible.length, token),
        ]..sort((a, b) => a.start.compareTo(b.start));
        next = next.copyWith(
          text: next.text.replaceRange(match.start, match.end, visible),
          selection: TextSelection(
            baseOffset: offset(next.selection.baseOffset),
            extentOffset: offset(next.selection.extentOffset),
            affinity: next.selection.affinity,
            isDirectional: next.selection.isDirectional,
          ),
          composing: TextRange.empty,
        );
      }
    }
    super.value = next;
  }

  void insertMention(String token, String name, int start, int end) {
    final visible = '@$name';
    final old = value;
    final updated = old.text.replaceRange(start, end, '$visible ');
    final delta = updated.length - old.text.length;
    final mentions = [
      for (final mention in _mentions)
        if (mention.end <= start)
          mention
        else if (mention.start >= end)
          mention.shift(delta),
      _ComposerMention(start, start + visible.length, token),
    ]..sort((a, b) => a.start.compareTo(b.start));
    var canonical = updated;
    for (final mention in mentions.reversed) {
      canonical = canonical.replaceRange(
        mention.start,
        mention.end,
        mention.token,
      );
    }
    if (canonical.length > 4096) return;
    _mentions = mentions;
    _inserting = true;
    try {
      value = TextEditingValue(
        text: updated,
        selection: TextSelection.collapsed(offset: start + visible.length + 1),
      );
    } finally {
      _inserting = false;
    }
  }

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    if (withComposing && !value.composing.isCollapsed) {
      return super.buildTextSpan(
        context: context,
        style: style,
        withComposing: true,
      );
    }
    final spans = <InlineSpan>[];
    var cursor = 0;
    for (final mention in _mentions) {
      if (mention.start > cursor) {
        spans.add(TextSpan(text: text.substring(cursor, mention.start)));
      }
      spans.add(
        TextSpan(
          text: text.substring(mention.start, mention.end),
          style: mentionTextStyle(context),
        ),
      );
      cursor = mention.end;
    }
    spans.add(TextSpan(text: text.substring(cursor)));
    return TextSpan(style: style, children: spans);
  }
}

TextStyle mentionTextStyle(BuildContext context) => TextStyle(
  color: Theme.of(context).brightness == Brightness.dark
      ? const Color(0xffc9cdfb)
      : const Color(0xff3545b5),
  backgroundColor: const Color(0xff5865f2).withValues(alpha: .24),
  fontWeight: FontWeight.w600,
);

class MentionChip extends StatelessWidget {
  final String name;
  final VoidCallback? onTap;
  final TextStyle? style;
  const MentionChip(this.name, {super.key, this.onTap, this.style});
  @override
  Widget build(BuildContext context) => Semantics(
    label: 'Mention @$name',
    button: onTap != null,
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(3),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 3),
        decoration: BoxDecoration(
          color: const Color(0xff5865f2).withValues(alpha: .24),
          borderRadius: BorderRadius.circular(3),
        ),
        child: Text(
          '@$name',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: (style ?? const TextStyle()).merge(
            mentionTextStyle(
              context,
            ).copyWith(backgroundColor: Colors.transparent),
          ),
        ),
      ),
    ),
  );
}
