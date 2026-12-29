part of 'community_screen.dart';

extension _CommunityEvents on _CommunityScreenState {
  String _eventTime(int epoch) {
    final date = DateTime.fromMillisecondsSinceEpoch(epoch).toLocal();
    return '${date.day}/${date.month}/${date.year} · ${chatTime(date)}';
  }

  Future<void> _editEvent([Map<String, dynamic>? event]) async {
    final server = selected;
    if (server == null) return;
    final channels = server.channels.values
        .where(
          (v) => v['parent'] == null && server.can('manageChannel', v['id']),
        )
        .toList();
    if (channels.isEmpty) return;
    final title = TextEditingController(text: event?['name'] ?? ''),
        description = TextEditingController(text: event?['description'] ?? '');
    var channel =
        event?['channel'] as String? ?? channels.first['id'] as String;
    var host = event?['host'] as String? ?? c.identity.id;
    var starts = event == null
        ? DateTime.now().add(const Duration(hours: 1))
        : DateTime.fromMillisecondsSinceEpoch(event['startsAt']).toLocal();
    var saving = false;
    String? error;
    try {
      await _showCommunityDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, update) => PopScope(
            canPop: !saving,
            child: AlertDialog(
              title: Text(event == null ? 'Schedule event' : 'Edit event'),
              content: SizedBox(
                width: 440,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (error != null)
                        Text(
                          error!,
                          style: TextStyle(
                            color: Theme.of(ctx).colorScheme.error,
                          ),
                        ),
                      TextField(
                        controller: title,
                        maxLength: 80,
                        decoration: const InputDecoration(
                          labelText: 'Event name',
                        ),
                      ),
                      TextField(
                        controller: description,
                        maxLength: 2000,
                        minLines: 2,
                        maxLines: 5,
                        decoration: const InputDecoration(
                          labelText: 'Description',
                        ),
                      ),
                      DropdownButtonFormField<String>(
                        initialValue: channel,
                        isExpanded: true,
                        decoration: const InputDecoration(labelText: 'Channel'),
                        items: [
                          for (final v in channels)
                            DropdownMenuItem(
                              value: v['id'],
                              child: Text(
                                v['name'],
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: saving
                            ? null
                            : (v) => update(() => channel = v!),
                      ),
                      DropdownButtonFormField<String>(
                        initialValue: host,
                        isExpanded: true,
                        decoration: const InputDecoration(labelText: 'Host'),
                        items: [
                          for (final id in server.members.keys)
                            DropdownMenuItem(
                              value: id,
                              child: Text(
                                _name(id),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: saving
                            ? null
                            : (v) => update(() => host = v!),
                      ),
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        icon: const Icon(Icons.schedule),
                        label: Text(_eventTime(starts.millisecondsSinceEpoch)),
                        onPressed: saving
                            ? null
                            : () async {
                                final today = DateUtils.dateOnly(
                                  DateTime.now(),
                                );
                                final date = await showDatePicker(
                                  context: ctx,
                                  initialDate: starts.isBefore(today)
                                      ? today
                                      : starts,
                                  firstDate: today,
                                  lastDate: today.add(
                                    const Duration(days: 730),
                                  ),
                                );
                                if (date == null || !ctx.mounted) return;
                                final time = await showTimePicker(
                                  context: ctx,
                                  initialTime: TimeOfDay.fromDateTime(starts),
                                );
                                if (time != null && ctx.mounted) {
                                  update(
                                    () => starts = DateTime(
                                      date.year,
                                      date.month,
                                      date.day,
                                      time.hour,
                                      time.minute,
                                    ),
                                  );
                                }
                              },
                      ),
                      const Text(
                        'Times use your device’s time zone. Interested members receive a reminder ten minutes before the event.',
                      ),
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: saving ? null : () => Navigator.pop(ctx),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: saving
                      ? null
                      : () async {
                          update(() {
                            saving = true;
                            error = null;
                          });
                          try {
                            await c.communities.command(
                              server.id,
                              event == null ? 'event-create' : 'event-edit',
                              {
                                'event': event?['id'] ?? randomId(),
                                'name': title.text.trim(),
                                'description': description.text,
                                'channel': channel,
                                'host': host,
                                'startsAt': starts.millisecondsSinceEpoch,
                              },
                            );
                            if (ctx.mounted) Navigator.pop(ctx);
                          } catch (e) {
                            if (ctx.mounted) {
                              update(() {
                                saving = false;
                                error = e.toString().replaceFirst(
                                  'Bad state: ',
                                  '',
                                );
                              });
                            }
                          }
                        },
                  child: Text(
                    saving
                        ? 'Saving…'
                        : event == null
                        ? 'Create event'
                        : 'Save',
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    } finally {
      title.dispose();
      description.dispose();
    }
  }

  Future<void> _showEvents() async {
    final original = selected;
    if (original == null) return;
    var working = false;
    String? error;
    final chosen = await _showCommunityDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AnimatedBuilder(
          animation: c,
          builder: (ctx, _) {
            final server = c.communities.servers
                .where((s) => s.id == original.id)
                .firstOrNull;
            if (server == null) {
              return AlertDialog(
                title: const Text('Server unavailable'),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('Close'),
                  ),
                ],
              );
            }
            final events = server.events.values.toList()
              ..sort(
                (a, b) =>
                    (a['startsAt'] as int).compareTo(b['startsAt'] as int),
              );
            Future<void> command(String op, Map<String, dynamic> data) async {
              update(() {
                working = true;
                error = null;
              });
              try {
                await c.communities.command(server.id, op, data);
              } catch (e) {
                error = e.toString().replaceFirst('Bad state: ', '');
              } finally {
                if (ctx.mounted) update(() => working = false);
              }
            }

            return AlertDialog(
              title: const Text('Events'),
              content: SizedBox(
                width: 520,
                height: 420,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (error != null)
                      Text(
                        error!,
                        style: TextStyle(
                          color: Theme.of(ctx).colorScheme.error,
                        ),
                      ),
                    Expanded(
                      child: events.isEmpty
                          ? const Center(
                              child: Text('Plan something together.'),
                            )
                          : ListView.builder(
                              itemCount: events.length,
                              itemBuilder: (ctx, index) {
                                final e = Map<String, dynamic>.from(
                                  events[index],
                                );
                                final upcoming =
                                    e['cancelled'] != true &&
                                    e['startsAt'] >
                                        DateTime.now().millisecondsSinceEpoch;
                                final interested = (e['interested'] as List)
                                    .contains(c.identity.id);
                                final manage = server.can(
                                  'manageChannel',
                                  e['channel'],
                                );
                                return Card(
                                  key: ValueKey('event:${e['id']}'),
                                  child: Padding(
                                    padding: const EdgeInsets.all(12),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          e['name'],
                                          style: Theme.of(
                                            ctx,
                                          ).textTheme.titleMedium,
                                        ),
                                        Text(
                                          '${_eventTime(e['startsAt'])}${e['cancelled'] == true ? ' · Cancelled' : ''}',
                                        ),
                                        Text(
                                          '${_name(e['host'])} · #${server.channels[e['channel']]?['name'] ?? 'channel'}',
                                        ),
                                        if ((e['description'] as String)
                                            .isNotEmpty)
                                          Text(e['description']),
                                        Text(
                                          '${(e['interested'] as List).length} interested',
                                        ),
                                        Wrap(
                                          spacing: 8,
                                          runSpacing: 4,
                                          children: [
                                            FilterChip(
                                              label: const Text('Interested'),
                                              selected: interested,
                                              onSelected: working || !upcoming
                                                  ? null
                                                  : (v) =>
                                                        command('event-rsvp', {
                                                          'event': e['id'],
                                                          'interested': v,
                                                        }),
                                            ),
                                            TextButton(
                                              onPressed: () => Navigator.pop(
                                                ctx,
                                                e['channel'],
                                              ),
                                              child: const Text('Open channel'),
                                            ),
                                            if (manage && upcoming)
                                              TextButton(
                                                onPressed: working
                                                    ? null
                                                    : () => _editEvent(e),
                                                child: const Text('Edit'),
                                              ),
                                            if ((manage ||
                                                    e['creator'] ==
                                                        c.identity.id) &&
                                                upcoming)
                                              TextButton(
                                                onPressed: working
                                                    ? null
                                                    : () async {
                                                        if (await _confirm(
                                                          'Cancel event?',
                                                          'Interested members will no longer receive its reminder.',
                                                        )) {
                                                          if (ctx.mounted) {
                                                            await command(
                                                              'event-cancel',
                                                              {
                                                                'event':
                                                                    e['id'],
                                                              },
                                                            );
                                                          }
                                                        }
                                                      },
                                                child: const Text(
                                                  'Cancel event',
                                                ),
                                              ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              },
                            ),
                    ),
                  ],
                ),
              ),
              actions: [
                if (server.channels.keys.any(
                  (id) => server.can('manageChannel', id),
                ))
                  TextButton(
                    onPressed: working ? null : () => _editEvent(),
                    child: const Text('Schedule event'),
                  ),
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Close'),
                ),
              ],
            );
          },
        ),
      ),
    );
    if (chosen != null && mounted) _choose(original.id, chosen);
  }
}
