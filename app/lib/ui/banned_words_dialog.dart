import 'package:flutter/material.dart';
import '../core/identity.dart';
import '../core/word_rules.dart';
import 'problem_feedback.dart';

typedef WordRuleRemote =
    Future<Map<String, dynamic>> Function(String, Map<String, dynamic>);

class BannedWordsDialog extends StatefulWidget {
  final WordRuleRemote remote;
  const BannedWordsDialog({super.key, required this.remote});
  @override
  State<BannedWordsDialog> createState() => _BannedWordsState();
}

class _BannedWordsState extends State<BannedWordsDialog> {
  List<WordRule> rows = [];
  String? after, next, error;
  bool busy = true, more = false;
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load([String? cursor]) async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final page = await widget.remote('word-list', {'after': ?cursor});
      if (!mounted) return;
      setState(() {
        rows = (page['rules'] as List)
            .map((r) => WordRule.fromJson(r as Map))
            .toList();
        after = cursor;
        next = page['after'] as String?;
        more = page['more'] == true;
      });
    } catch (e) {
      if (mounted) setState(() => error = friendlyProblem(e.toString()));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _edit([WordRule? rule]) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _WordRuleEditor(rule: rule, remote: widget.remote),
    );
    if (saved == true && mounted) await _load();
  }

  Future<void> _delete(WordRule rule) async {
    final approved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove this banned word?'),
        content: Text(
          '“${rule.word}” will no longer trigger ${rule.consequence.toLowerCase()}.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Remove rule'),
          ),
        ],
      ),
    );
    if (approved != true || !mounted) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await widget.remote('word-delete', {'rule': rule.id});
      if (mounted) await _load();
    } catch (e) {
      if (mounted) setState(() => error = friendlyProblem(e.toString()));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Banned words'),
    content: SizedBox(
      width: 500,
      height: (MediaQuery.sizeOf(context).height * .65)
          .clamp(180, 460)
          .toDouble(),
      child: Column(
        children: [
          if (busy) const LinearProgressIndicator(),
          Expanded(
            child: ListView.builder(
              itemCount: rows.length + 1,
              itemBuilder: (_, i) {
                if (i == 0) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text(
                        'Add literal words or phrases and choose a consequence for each. Matching ignores case and uses whole words. No fixed rule-count limit; available server storage still applies.',
                      ),
                      const SizedBox(height: 8),
                      const Text(
                        'Text stays encrypted. Official sending apps check these rules; modified clients can bypass matching. The server enforces punishments. The owner’s messages are blocked without removing the owner.',
                        style: TextStyle(fontSize: 12),
                      ),
                      const SizedBox(height: 12),
                      FilledButton.tonalIcon(
                        onPressed: busy ? null : () => _edit(),
                        icon: const Icon(Icons.add),
                        label: const Text('Add banned word'),
                      ),
                      if (error != null)
                        Text(
                          error!,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      if (rows.isEmpty && !busy)
                        const Padding(
                          padding: EdgeInsets.all(16),
                          child: Text('No banned words on this page.'),
                        ),
                    ],
                  );
                }
                final rule = rows[i - 1];
                return ListTile(
                  title: Text(rule.word),
                  subtitle: Text(rule.consequence),
                  onTap: busy ? null : () => _edit(rule),
                  trailing: IconButton(
                    tooltip: 'Remove rule',
                    onPressed: busy ? null : () => _delete(rule),
                    icon: const Icon(Icons.delete_outline),
                  ),
                );
              },
            ),
          ),
          Wrap(
            spacing: 8,
            children: [
              if (after != null)
                TextButton(
                  onPressed: busy ? null : () => _load(),
                  child: const Text('First page'),
                ),
              if (more)
                TextButton(
                  onPressed: busy ? null : () => _load(next),
                  child: const Text('Next page'),
                ),
            ],
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Done'),
      ),
    ],
  );
}

class _WordRuleEditor extends StatefulWidget {
  final WordRule? rule;
  final WordRuleRemote remote;
  const _WordRuleEditor({required this.rule, required this.remote});
  @override
  State<_WordRuleEditor> createState() => _WordRuleEditorState();
}

class _WordRuleEditorState extends State<_WordRuleEditor> {
  final form = GlobalKey<FormState>();
  late final word = TextEditingController(text: widget.rule?.word ?? '');
  late final minutes = TextEditingController(
    text: '${widget.rule?.minutes ?? 5}',
  );
  late String action = widget.rule?.action ?? 'timeout';
  late final id = widget.rule?.id ?? randomId();
  String? error;
  bool busy = false;
  @override
  void dispose() {
    word.dispose();
    minutes.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!form.currentState!.validate()) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await widget.remote('word-set', {
        'rule': id,
        'word': word.text.trim(),
        'action': action,
        if (action == 'timeout') 'minutes': int.parse(minutes.text),
      });
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          error = friendlyProblem(e.toString());
          busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.rule == null ? 'Add banned word' : 'Edit banned word'),
    content: SizedBox(
      width: 400,
      child: Form(
        key: form,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: word,
                enabled: !busy,
                maxLength: 120,
                decoration: InputDecoration(
                  labelText: 'Word or phrase',
                  errorText: error,
                ),
                validator: (v) => v == null || v.trim().isEmpty
                    ? 'Oops! Add the word or phrase first.'
                    : null,
              ),
              DropdownButtonFormField<String>(
                initialValue: action,
                decoration: const InputDecoration(labelText: 'Punishment'),
                items: const [
                  DropdownMenuItem(
                    value: 'block',
                    child: Text('Block the message'),
                  ),
                  DropdownMenuItem(value: 'timeout', child: Text('Timeout')),
                  DropdownMenuItem(
                    value: 'kick',
                    child: Text('Kick from server'),
                  ),
                  DropdownMenuItem(
                    value: 'ban',
                    child: Text('Ban from server'),
                  ),
                ],
                onChanged: busy ? null : (v) => setState(() => action = v!),
              ),
              if (action == 'timeout')
                TextFormField(
                  controller: minutes,
                  enabled: !busy,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Timeout in minutes',
                    helperText: '1 minute to 28 days (40,320 minutes).',
                  ),
                  validator: (v) {
                    final n = int.tryParse(v ?? '');
                    return n == null || n < 1 || n > 40320
                        ? 'Choose 1–40,320 minutes.'
                        : null;
                  },
                ),
            ],
          ),
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: busy ? null : () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: busy ? null : _save,
        child: Text(busy ? 'Saving…' : 'Save rule'),
      ),
    ],
  );
}

Future<int?> showServerTimeoutDialog(BuildContext context) async {
  final form = GlobalKey<FormState>(),
      minutes = TextEditingController(text: '5');
  final route = DialogRoute<int>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Timeout member'),
      content: Form(
        key: form,
        child: TextFormField(
          controller: minutes,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(
            labelText: 'Minutes',
            helperText:
                'Stops messages and voice publishing. Maximum: 28 days.',
          ),
          validator: (v) {
            final n = int.tryParse(v ?? '');
            return n == null || n < 1 || n > 40320
                ? 'Choose 1–40,320 minutes.'
                : null;
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(ctx, 0),
          child: const Text('Remove timeout'),
        ),
        FilledButton(
          onPressed: () {
            if (form.currentState!.validate()) {
              Navigator.pop(ctx, int.parse(minutes.text));
            }
          },
          child: const Text('Apply timeout'),
        ),
      ],
    ),
  );
  final result = await Navigator.of(context, rootNavigator: true).push(route);
  await route.completed;
  minutes.dispose();
  return result;
}
