import 'package:flutter/material.dart';
import '../controller.dart';
import '../core/models.dart';
import '../core/polls.dart';
import 'problem_feedback.dart';

class PollCard extends StatefulWidget {
  final LoopController controller;
  final ChatMessage message;
  const PollCard({super.key, required this.controller, required this.message});
  @override
  State<PollCard> createState() => _PollCardState();
}

class _PollCardState extends State<PollCard> {
  String? _error;
  String _voterName(String id) {
    final c = widget.controller;
    if (id == c.identity.id) return '${c.store.profileName} (You)';
    final friend = c.store.friends[id];
    if (friend != null) return friend.name;
    final server = c.communities.servers
        .where((s) => s.id == widget.message.communityServerId)
        .firstOrNull;
    final member = server?.members[id];
    return member?['name'] as String? ??
        member?['username'] as String? ??
        'Member ${id.substring(0, 6)}';
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller, message = widget.message;
    final event = PollEvent.parse(message.originalText ?? message.text)!;
    final members = controller.pollMembers(message);
    final results = PollResults.project(
      message,
      controller.store.messages,
      members,
    );
    final deadline = event.data['closes'] as int?;
    final closed =
        results.closedByCreator ||
        deadline != null && DateTime.now().millisecondsSinceEpoch >= deadline;
    final mine = results.voters[controller.identity.id] ?? [];
    final options = List<String>.from(event.data['options']);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 440),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                event.data['question'],
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Text(
                'Named poll · voters can see each other’s choices',
                style: TextStyle(fontSize: 11),
              ),
              const SizedBox(height: 6),
              Text(
                closed
                    ? 'Poll closed'
                    : event.data['multiple'] == true
                    ? 'Choose one or more'
                    : 'Choose one',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              for (var index = 0; index < options.length; index++)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: OutlinedButton(
                    onPressed: closed
                        ? null
                        : () async {
                            final choices = event.data['multiple'] == true
                                ? [...mine]
                                : <int>[];
                            if (mine.contains(index)) {
                              choices.remove(index);
                            } else {
                              choices.add(index);
                            }
                            try {
                              await controller.votePoll(message, choices);
                              if (mounted) setState(() => _error = null);
                            } catch (e) {
                              if (mounted) {
                                setState(
                                  () => _error = friendlyProblem(e.toString()),
                                );
                              }
                            }
                          },
                    child: Row(
                      children: [
                        Icon(
                          mine.contains(index)
                              ? Icons.check_circle_rounded
                              : Icons.radio_button_unchecked,
                          size: 18,
                        ),
                        const SizedBox(width: 8),
                        Expanded(child: Text(options[index])),
                        Text('${results.counts[index]}'),
                      ],
                    ),
                  ),
                ),
              if (_error != null)
                Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              const SizedBox(height: 8),
              TextButton.icon(
                icon: const Icon(Icons.people_outline, size: 17),
                label: Text(
                  '${results.voters.values.where((v) => v.isNotEmpty).length} voters',
                ),
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (dialog) => AlertDialog(
                    title: const Text('Who voted'),
                    content: SizedBox(
                      width: 380,
                      child: SingleChildScrollView(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            for (
                              var option = 0;
                              option < options.length;
                              option++
                            ) ...[
                              Padding(
                                padding: const EdgeInsets.only(
                                  top: 12,
                                  bottom: 6,
                                ),
                                child: Text(
                                  options[option],
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              if (!results.voters.values.any(
                                (choices) => choices.contains(option),
                              ))
                                const Text('No votes yet'),
                              for (final voter in results.voters.entries.where(
                                (entry) => entry.value.contains(option),
                              ))
                                ListTile(
                                  dense: true,
                                  contentPadding: EdgeInsets.zero,
                                  leading: const Icon(
                                    Icons.check_circle_outline,
                                    size: 18,
                                  ),
                                  title: Text(_voterName(voter.key)),
                                ),
                            ],
                          ],
                        ),
                      ),
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(dialog),
                        child: const Text('Done'),
                      ),
                    ],
                  ),
                ),
              ),
              if (!closed && message.senderId == controller.identity.id)
                TextButton(
                  onPressed: () async {
                    try {
                      await controller.closePoll(message);
                      if (mounted) setState(() => _error = null);
                    } catch (error) {
                      if (mounted) {
                        setState(
                          () => _error = friendlyProblem(error.toString()),
                        );
                      }
                    }
                  },
                  child: const Text('Close poll'),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
