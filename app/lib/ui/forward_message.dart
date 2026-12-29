import 'package:flutter/material.dart';
import '../controller.dart';
import '../core/models.dart';
import 'problem_feedback.dart';

Future<void> showForwardMessage(
  BuildContext context,
  LoopController controller,
  ChatMessage source,
) => showDialog<void>(
  context: context,
  builder: (_) => _ForwardMessage(controller: controller, source: source),
);

class _ForwardMessage extends StatefulWidget {
  final LoopController controller;
  final ChatMessage source;
  const _ForwardMessage({required this.controller, required this.source});
  @override
  State<_ForwardMessage> createState() => _ForwardState();
}

class _ForwardState extends State<_ForwardMessage> {
  final chosen = <String>{}, sent = <String>{};
  String query = '';
  bool busy = false;
  String? error;
  Future<void> _send() async {
    setState(() {
      busy = true;
      error = null;
    });
    for (final destination in chosen.toList()) {
      try {
        await widget.controller.forwardMessage(widget.source, destination);
        if (!mounted) return;
        setState(() {
          sent.add(destination);
          chosen.remove(destination);
        });
      } catch (e) {
        if (mounted) setState(() => error = friendlyProblem(e.toString()));
        break;
      }
    }
    if (!mounted) return;
    setState(() => busy = false);
    if (chosen.isEmpty && error == null) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    final destinations = <String, String>{
      for (final f in c.store.friends.values)
        if (c.canDirectMessage(f.id) && !c.store.blocked.contains(f.id))
          f.id: f.name,
      for (final g in c.store.groups.values)
        if (!g.deleted && g.members.contains(c.identity.id)) g.id: g.name,
      for (final s in c.communities.servers)
        for (final channel in s.channels.values)
          if (['text', 'announcement'].contains(channel['type']) &&
              s.can('send', channel['id']) &&
              s.can('history', channel['id']))
            'channel:${s.id}:${channel['id']}':
                '${s.name} / #${channel['name']}',
    };
    final rows = destinations.entries
        .where((e) => e.value.toLowerCase().contains(query))
        .toList();
    return AlertDialog(
      title: const Text('Forward message'),
      content: SizedBox(
        width: 480,
        height: 420,
        child: Column(
          children: [
            const Text(
              'A new encrypted copy is shared with each chosen destination. Private server messages and voice notes cannot be forwarded.',
            ),
            TextField(
              onChanged: (v) => setState(() => query = v.toLowerCase()),
              decoration: const InputDecoration(
                labelText: 'Find a conversation',
              ),
            ),
            Expanded(
              child: ListView.builder(
                itemCount: rows.length,
                itemBuilder: (_, i) => CheckboxListTile(
                  title: Text(rows[i].value),
                  subtitle: sent.contains(rows[i].key)
                      ? const Text('Queued')
                      : null,
                  value: chosen.contains(rows[i].key),
                  onChanged: busy || sent.contains(rows[i].key)
                      ? null
                      : (v) => setState(() {
                          v == true
                              ? chosen.add(rows[i].key)
                              : chosen.remove(rows[i].key);
                        }),
                ),
              ),
            ),
            if (error != null)
              Text(
                error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: busy ? null : () => Navigator.pop(context),
          child: const Text('Close'),
        ),
        FilledButton(
          onPressed: busy || chosen.isEmpty ? null : _send,
          child: Text(busy ? 'Forwarding…' : 'Forward'),
        ),
      ],
    );
  }
}
