import 'package:flutter/material.dart';

class PollDraft {
  final String question;
  final List<String> options;
  final bool multiple;
  final int? closesAt;
  PollDraft(this.question, this.options, this.multiple, this.closesAt);
}

class PollEditor extends StatefulWidget {
  const PollEditor({super.key});
  @override
  State<PollEditor> createState() => _PollEditorState();
}

class _PollEditorState extends State<PollEditor> {
  final question = TextEditingController(),
      options = [TextEditingController(), TextEditingController()];
  bool multiple = false;
  int hours = 0;
  String? _questionError;
  final _optionErrors = <int, String>{};
  @override
  void dispose() {
    question.dispose();
    for (final option in options) {
      option.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Create poll'),
    content: SizedBox(
      width: 390,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: question,
              maxLength: 180,
              onChanged: (_) => setState(() => _questionError = null),
              decoration: InputDecoration(
                labelText: 'Question',
                errorText: _questionError,
              ),
            ),
            for (var n = 0; n < options.length; n++)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: TextField(
                  controller: options[n],
                  maxLength: 80,
                  onChanged: (_) => setState(() => _optionErrors.clear()),
                  decoration: InputDecoration(
                    labelText: 'Option ${n + 1}',
                    errorText: _optionErrors[n],
                  ),
                ),
              ),
            if (options.length < 10)
              TextButton.icon(
                onPressed: () =>
                    setState(() => options.add(TextEditingController())),
                icon: const Icon(Icons.add),
                label: const Text('Add option'),
              ),
            SwitchListTile(
              title: const Text('Multiple choices'),
              value: multiple,
              onChanged: (value) => setState(() => multiple = value),
            ),
            DropdownButton<int>(
              value: hours,
              isExpanded: true,
              onChanged: (value) => setState(() => hours = value!),
              items: [
                for (final value in [0, 1, 6, 24, 72])
                  DropdownMenuItem(
                    value: value,
                    child: Text(
                      value == 0 ? 'No closing time' : 'Close in $value hours',
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () {
          final values = options.map((v) => v.text.trim()).toList();
          setState(() {
            _questionError = question.text.trim().isEmpty
                ? 'Oops, what would you like to ask?'
                : null;
            _optionErrors.clear();
            final seen = <String>{};
            for (var n = 0; n < values.length; n++) {
              if (values[n].isEmpty) {
                _optionErrors[n] = 'Add an answer here.';
              } else if (!seen.add(values[n].toLowerCase())) {
                _optionErrors[n] = 'Give this answer a different name.';
              }
            }
          });
          if (_questionError != null || _optionErrors.isNotEmpty) return;
          Navigator.pop(
            context,
            PollDraft(
              question.text.trim(),
              values,
              multiple,
              hours == 0
                  ? null
                  : DateTime.now()
                        .add(Duration(hours: hours))
                        .millisecondsSinceEpoch,
            ),
          );
        },
        child: const Text('Create poll'),
      ),
    ],
  );
}
