part of 'community_screen.dart';

extension _CommunitySafety on _CommunityScreenState {
  Future<void> _bannedWords(String server) async {
    if (c.communities.server(server).owner != c.identity.id) return;
    await _showCommunityDialog<void>(
      context: context,
      builder: (_) => BannedWordsDialog(
        remote: (op, data) => op == 'word-list'
            ? c.communities.call(op, {'server': server, ...data})
            : c.communities.command(server, op, data),
      ),
    );
  }

  Future<void> _bannedMembers() async {
    final server = selected;
    if (server == null || !server.can('ban')) return;
    final ids = List<String>.from(server.data['banned'] ?? []);
    String? error;
    bool saving = false;
    await _showCommunityDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          title: const Text('Banned members'),
          content: SizedBox(
            width: 420,
            height: 320,
            child: Column(
              children: [
                if (error != null)
                  Text(
                    error!,
                    style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                  ),
                Expanded(
                  child: ids.isEmpty
                      ? const Center(child: Text('No banned members.'))
                      : ListView.builder(
                          itemCount: ids.length,
                          itemBuilder: (_, i) {
                            final id = ids[i];
                            return ListTile(
                              title: Text(
                                c.store.friends[id]?.name ?? 'Former member',
                              ),
                              subtitle: Text(
                                id,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              trailing: TextButton(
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
                                            'unban',
                                            {'member': id},
                                          );
                                          if (ctx.mounted) {
                                            update(() => ids.remove(id));
                                          }
                                        } catch (e) {
                                          if (ctx.mounted) {
                                            update(
                                              () => error = friendlyProblem(
                                                e.toString(),
                                              ),
                                            );
                                          }
                                        } finally {
                                          if (ctx.mounted) {
                                            update(() => saving = false);
                                          }
                                        }
                                      },
                                child: const Text('Unban'),
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: saving ? null : () => Navigator.pop(ctx),
              child: const Text('Done'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _safetySettings() => _run(() async {
    final s = selected!;
    final result = await c.communities.call('safety-get', {'server': s.id});
    if (!mounted) return;
    final rules = Map<String, dynamic>.from(result['rules']);
    final save = await _showCommunityDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          title: const Text('Server safety'),
          content: SizedBox(
            width: 430,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'The server enforces message rate limits. Mention and link checks run on sending devices so message text stays encrypted. Repeating the same text is allowed.',
                  ),
                  for (final field in [
                    ('burst', 'Messages per window', 3, 60),
                    ('window', 'Window in seconds', 1, 60),
                    ('mentions', 'Mentions per message', 1, 50),
                    ('links', 'Links per message', 0, 30),
                  ]) ...[
                    Text('${field.$2}: ${rules[field.$1]}'),
                    Slider(
                      value: (rules[field.$1] as num).toDouble(),
                      min: field.$3.toDouble(),
                      max: field.$4.toDouble(),
                      divisions: field.$4 - field.$3,
                      onChanged: (v) =>
                          update(() => rules[field.$1] = v.round()),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    if (save == true) {
      await c.communities.command(s.id, 'safety-set', {'rules': rules});
      await c.communities.sync(force: true);
    }
  });

  Future<void> _reportMessage(ChatMessage message) => _run(() async {
    final reason = await _input(
      'Report message',
      label: 'Reason',
      maxLength: 500,
      multiline: true,
    );
    if (reason == null || reason.trim().isEmpty || !mounted) return;
    final include = await _showCommunityDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Include message text?'),
        content: const Text(
          'Moderators receive your reason and the message reference. Include text only if you want to share this message’s text with moderators. Attachments are not uploaded.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          OutlinedButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Reference only'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Include text'),
          ),
        ],
      ),
    );
    if (include == null) return;
    await c.communities.call('report-create', {
      'server': message.communityServerId,
      'channel': message.groupId,
      'message': message.id,
      'reason': reason,
      if (include && message.text.trim().isNotEmpty)
        'evidence': message.text.substring(
          0,
          message.text.length.clamp(0, 2000),
        ),
    });
  });

  Future<void> _reports() => _run(() async {
    final s = selected!,
        result = await c.communities.call('report-list', {
          'server': selected!.id,
        });
    if (!mounted) return;
    final rows = List<Map<String, dynamic>>.from(
      (result['reports'] as List).map((r) => Map<String, dynamic>.from(r)),
    );
    await _showCommunityDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          title: const Text('Reports'),
          content: SizedBox(
            width: 480,
            height: 360,
            child: rows.isEmpty
                ? const Center(child: Text('No reports you can review.'))
                : ListView.builder(
                    itemCount: rows.length,
                    itemBuilder: (_, i) {
                      final r = rows[i];
                      return ListTile(
                        title: Text(r['reason']),
                        subtitle: Text(
                          '${_name(r['reporter'])} · #${s.channels[r['channel']]?['name'] ?? 'channel'}\n${r['evidence'] ?? 'No text shared'}',
                        ),
                        isThreeLine: true,
                        trailing: IconButton(
                          tooltip: 'Resolve report',
                          icon: const Icon(Icons.check),
                          onPressed: () async {
                            try {
                              await c.communities.call('report-resolve', {
                                'server': s.id,
                                'report': r['id'],
                              });
                            } catch (error) {
                              _failed(error);
                              return;
                            }
                            if (ctx.mounted) update(() => rows.remove(r));
                          },
                        ),
                      );
                    },
                  ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Close'),
            ),
          ],
        ),
      ),
    );
  });

  Future<void> _commands() async {
    final commands = (selected?.data['commands'] as List? ?? const [])
        .where((v) => v['channel'] == _channel)
        .toList();
    await _showCommunityDialog<void>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Slash commands'),
        children: commands.isEmpty
            ? [
                const Padding(
                  padding: EdgeInsets.all(20),
                  child: Text('No bot commands are installed in this channel.'),
                ),
              ]
            : [
                for (final item in commands)
                  ListTile(
                    title: Text('/${item['command']}'),
                    subtitle: Text('${item['name']} · Bot'),
                    onTap: () {
                      Navigator.pop(ctx);
                      _text.text = '/${item['command']} ';
                      _focus.requestFocus();
                    },
                  ),
              ],
      ),
    );
  }

  Future<void> _integrations() => _run(() async {
    final s = selected!,
        result = await c.communities.call('integration-list', {
          'server': selected!.id,
        });
    if (!mounted) return;
    final rows = result['integrations'] as List;
    final install = await _showCommunityDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Bots & integrations'),
        content: SizedBox(
          width: 470,
          height: 310,
          child: ListView(
            children: [
              const Text(
                'Bots use a separate registered identity. They can decrypt messages only in channels you grant. Webhooks require signed, encrypted messages. Tokens expire in 30 days.',
              ),
              for (final bot in rows)
                ListTile(
                  title: Text('${bot['name']} · Bot'),
                  subtitle: Text(
                    bot['revoked'] == true
                        ? 'Revoked'
                        : '${(bot['channels'] as List).length} channels · ${(bot['commands'] as List).length} commands',
                  ),
                  trailing: s.owner == c.identity.id && bot['revoked'] != true
                      ? IconButton(
                          tooltip: 'Revoke integration',
                          icon: const Icon(Icons.block),
                          onPressed: () async {
                            if (!await _confirm(
                              'Revoke this bot?',
                              'This removes its server access and invalidates its integration token.',
                            )) {
                              return;
                            }
                            await c.communities.command(
                              s.id,
                              'integration-revoke',
                              {'member': bot['member']},
                            );
                            await c.communities.sync(force: true);
                            if (ctx.mounted) Navigator.pop(ctx);
                          },
                        )
                      : null,
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
          if (s.owner == c.identity.id)
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Install bot'),
            ),
        ],
      ),
    );
    if (install != true || !mounted) return;
    final candidates = s.members.keys.where((v) => v != s.owner).toList();
    if (candidates.isEmpty) {
      throw StateError('Invite a separate bot account to this server first.');
    }
    var member = candidates.first;
    final channels = <String>{};
    final send = <String>{'view', 'history'};
    final name = TextEditingController(), commands = TextEditingController();
    final route = DialogRoute<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          title: const Text('Install a bot identity'),
          content: SizedBox(
            width: 440,
            height: 390,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'Choose a dedicated bot account, not a friend’s personal account. It will be restricted to these grants.',
                  ),
                  DropdownButton<String>(
                    value: member,
                    isExpanded: true,
                    items: [
                      for (final m in candidates)
                        DropdownMenuItem(value: m, child: Text(_name(m))),
                    ],
                    onChanged: (v) => update(() => member = v!),
                  ),
                  TextField(
                    controller: name,
                    maxLength: 48,
                    decoration: const InputDecoration(labelText: 'Bot name'),
                  ),
                  TextField(
                    controller: commands,
                    maxLength: 398,
                    decoration: const InputDecoration(
                      labelText: 'Commands, separated by commas',
                      hintText: 'help, ping',
                    ),
                  ),
                  for (final permission in ['send', 'react', 'upload'])
                    CheckboxListTile(
                      title: Text('Allow $permission'),
                      value: send.contains(permission),
                      onChanged: (v) => update(
                        () =>
                            v! ? send.add(permission) : send.remove(permission),
                      ),
                    ),
                  const Text('Allowed channels'),
                  for (final ch in s.channels.values.where(
                    (v) => v['parent'] == null && v['type'] == 'text',
                  ))
                    CheckboxListTile(
                      title: Text('#${ch['name']}'),
                      value: channels.contains(ch['id']),
                      onChanged: (v) => update(
                        () => v!
                            ? channels.add(ch['id'])
                            : channels.remove(ch['id']),
                      ),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                if (name.text.trim().isNotEmpty && channels.isNotEmpty) {
                  Navigator.pop(ctx, true);
                }
              },
              child: const Text('Install'),
            ),
          ],
        ),
      ),
    );
    final approved = await Navigator.of(context).push(route);
    await route.completed;
    final label = name.text.trim(),
        names = commands.text
            .split(',')
            .map((v) => v.trim())
            .where((v) => v.isNotEmpty)
            .toList();
    name.dispose();
    commands.dispose();
    if (approved != true || !mounted) return;
    final answer = await c.communities.command(s.id, 'integration-install', {
      'member': member,
      'name': label,
      'channels': channels.toList(),
      'scopes': send.toList(),
      'events': ['message', 'command'],
      'commands': names,
      'expiresIn': 2592000,
    });
    await c.communities.sync(force: true);
    if (!mounted) return;
    await _showCommunityDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Integration token'),
        content: SelectableText(
          'Save this once for your bot operator. Keep it private.\n\n${answer['token']}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Done'),
          ),
        ],
      ),
    );
  });
}
