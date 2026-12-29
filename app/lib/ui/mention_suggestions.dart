import 'package:flutter/material.dart';
import 'mention_composer.dart';

class MentionCandidate {
  final String token, label, detail;
  const MentionCandidate(this.token, this.label, {this.detail = ''});
}

class MentionSuggestions extends StatelessWidget {
  final TextEditingController controller;
  final List<MentionCandidate> candidates;
  final FocusNode focus;
  const MentionSuggestions({
    super.key,
    required this.controller,
    required this.candidates,
    required this.focus,
  });
  @override
  Widget build(
    BuildContext context,
  ) => ValueListenableBuilder<TextEditingValue>(
    valueListenable: controller,
    builder: (context, value, _) {
      final end = value.selection.isValid
          ? value.selection.extentOffset
          : value.text.length;
      if (end < 0 || end > value.text.length || !value.composing.isCollapsed) {
        return const SizedBox.shrink();
      }
      final match = RegExp(
        r'(?:^|\s)@([^\s<>@]{0,32})$',
      ).firstMatch(value.text.substring(0, end));
      if (match == null) return const SizedBox.shrink();
      final query = match[1]!.toLowerCase(), start = end - match[1]!.length - 1;
      final rows = candidates
          .where((c) => '${c.label} ${c.detail}'.toLowerCase().contains(query))
          .take(6)
          .toList();
      if (rows.isEmpty) return const SizedBox.shrink();
      return ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 240),
        child: Material(
          color: Theme.of(context).colorScheme.surfaceContainerHigh,
          child: ListView(
            shrinkWrap: true,
            children: [
              for (final row in rows)
                ListTile(
                  dense: true,
                  title: Text('@${row.label}'),
                  subtitle: row.detail.isEmpty ? null : Text(row.detail),
                  onTap: () {
                    if (controller
                        case final MentionEditingController mentions) {
                      mentions.insertMention(row.token, row.label, start, end);
                      focus.requestFocus();
                      return;
                    }
                    final text = value.text.replaceRange(
                      start,
                      end,
                      '${row.token} ',
                    );
                    if (text.length > 4096) return;
                    controller.value = TextEditingValue(
                      text: text,
                      selection: TextSelection.collapsed(
                        offset: start + row.token.length + 1,
                      ),
                    );
                    focus.requestFocus();
                  },
                ),
            ],
          ),
        ),
      );
    },
  );
}
