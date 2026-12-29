part of 'community_screen.dart';

extension _CommunityThreads on _CommunityScreenState {
  bool get _supportsThreads =>
      (c.communities.state['features'] as List? ?? const []).contains(
        'threads-v1',
      );

  Future<void> _createDiscussion(String parent, {ChatMessage? source}) async {
    final server = selected;
    if (server == null ||
        !_supportsThreads ||
        !server.can('createThread', parent)) {
      return;
    }
    final forum = server.channels[parent]?['type'] == 'forum';
    final channel = randomId();
    final title = TextEditingController(),
        body = TextEditingController(),
        tags = TextEditingController();
    final people = <String>{c.identity.id};
    var private = false;
    var submitting = false;
    String? validation;
    Map<String, dynamic>? result;
    try {
      result = await _showCommunityDialog<Map<String, dynamic>>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, update) => PopScope(
            canPop: !submitting,
            child: AlertDialog(
              title: Text(forum ? 'Create post' : 'Start thread'),
              content: SizedBox(
                width: 460,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (validation != null)
                        Text(
                          validation!,
                          style: TextStyle(
                            color: Theme.of(ctx).colorScheme.error,
                          ),
                        ),
                      TextField(
                        controller: title,
                        autofocus: true,
                        maxLength: 80,
                        decoration: const InputDecoration(labelText: 'Title'),
                      ),
                      TextField(
                        controller: body,
                        minLines: 3,
                        maxLines: 7,
                        maxLength: 4096,
                        decoration: InputDecoration(
                          labelText: forum ? 'Post' : 'First reply (optional)',
                        ),
                      ),
                      if (forum)
                        TextField(
                          controller: tags,
                          maxLength: 180,
                          decoration: const InputDecoration(
                            labelText: 'Tags, separated by commas',
                          ),
                        ),
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Private discussion'),
                        subtitle: const Text(
                          'Invited members must also have access to the parent channel.',
                        ),
                        value: private,
                        onChanged: (v) => update(() => private = v ?? false),
                      ),
                      if (private) ...[
                        const Text('Invite members'),
                        for (final member in server.members.keys.where(
                          (id) => id != c.identity.id,
                        ))
                          CheckboxListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(_name(member)),
                            value: people.contains(member),
                            onChanged: (v) => update(() {
                              v == true
                                  ? people.add(member)
                                  : people.remove(member);
                            }),
                          ),
                      ],
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: submitting ? null : () => Navigator.pop(ctx),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: submitting
                      ? null
                      : () async {
                          final labels = tags.text
                              .split(',')
                              .map((t) => t.trim())
                              .where((t) => t.isNotEmpty)
                              .toSet()
                              .toList();
                          if (title.text.trim().isEmpty ||
                              title.text.length > 80 ||
                              forum && body.text.trim().isEmpty ||
                              body.text.length > 4096 ||
                              labels.length > 8 ||
                              labels.any((t) => t.length > 24)) {
                            update(
                              () => validation =
                                  'Add a title, a post body and up to eight short tags.',
                            );
                            return;
                          }
                          final draft = <String, dynamic>{
                            'name': title.text.trim(),
                            'body': body.text,
                            'private': private,
                            'members': people
                                .where((id) => id != c.identity.id)
                                .toList(),
                            'tags': labels,
                          };
                          update(() {
                            submitting = true;
                            validation = null;
                          });
                          try {
                            await c.communities
                                .command(server.id, 'thread-create', {
                                  'channel': channel,
                                  'parent': parent,
                                  'source': ?source?.id,
                                  'name': draft['name'],
                                  'private': draft['private'],
                                  'members': draft['members'],
                                  'tags': draft['tags'],
                                });
                            if (ctx.mounted) Navigator.pop(ctx, draft);
                          } catch (error) {
                            if (ctx.mounted) {
                              update(() {
                                submitting = false;
                                validation = error.toString().replaceFirst(
                                  'Bad state: ',
                                  '',
                                );
                              });
                            }
                          }
                        },
                  child: Text(submitting ? 'Creating…' : 'Create'),
                ),
              ],
            ),
          ),
        ),
      );
    } finally {
      title.dispose();
      body.dispose();
      tags.dispose();
    }
    if (result == null || !mounted) return;
    final draft = result;
    await _run(() async {
      if (!mounted) return;
      _choose(server.id, channel);
      if ((draft['body'] as String).trim().isNotEmpty) {
        _text.text = draft['body'];
        await c.communities.saveDraft(channel, _text.messageText);
        await _send();
      }
    });
  }

  Future<void> _showDiscussions(ChatMessage source) async {
    final server = selected;
    if (server == null) return;
    final threads = server.channels.values
        .where((v) => v['parent'] == source.groupId && v['source'] == source.id)
        .toList();
    if (threads.isEmpty) {
      return _createDiscussion(source.groupId!, source: source);
    }
    final action = await _showCommunityDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Threads'),
        children: [
          for (final thread in threads)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, thread['id']),
              child: Text(thread['name']),
            ),
          if (_supportsThreads && server.can('createThread', source.groupId))
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, 'new'),
              child: const Text('Start another thread'),
            ),
        ],
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'new') {
      await _createDiscussion(source.groupId!, source: source);
    } else {
      _choose(server.id, action);
    }
  }

  Widget _forum(CommunityServer server, Map<String, dynamic> forum) {
    final query = _messageQuery.trim().toLowerCase();
    final tags = {
      for (final post in server.channels.values.where(
        (v) => v['parent'] == forum['id'],
      ))
        ...List<String>.from(post['tags']),
    }.toList()..sort();
    final tag = tags.contains(_forumTag) ? _forumTag : null;
    final posts =
        server.channels.values
            .where(
              (v) =>
                  v['parent'] == forum['id'] &&
                  (tag == null || (v['tags'] as List).contains(tag)) &&
                  (!_forumUnread ||
                      _channelActivity(server.id, v['id']).unread > 0) &&
                  (query.isEmpty ||
                      v['name'].toString().toLowerCase().contains(query) ||
                      (v['tags'] as List).any(
                        (tag) => tag.toString().toLowerCase().contains(query),
                      )),
            )
            .toList()
          ..sort((a, b) {
            final left = _channelActivity(server.id, a['id']),
                right = _channelActivity(server.id, b['id']);
            final order = switch (_forumSort) {
              'newest' => (b['createdAt'] as int? ?? 0).compareTo(
                a['createdAt'] as int? ?? 0,
              ),
              'oldest' => (a['createdAt'] as int? ?? 0).compareTo(
                b['createdAt'] as int? ?? 0,
              ),
              'replies' => right.messages.compareTo(left.messages),
              _ => right.latest.compareTo(left.latest),
            };
            return order != 0
                ? order
                : (a['id'] as String).compareTo(b['id'] as String);
          });
    final canPost =
        _supportsThreads &&
        server.can('createThread', forum['id']) &&
        server.can('send', forum['id']);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: Wrap(
            spacing: 12,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (MediaQuery.sizeOf(context).width < 900)
                IconButton(
                  tooltip: 'Channels',
                  onPressed: () => _scaffold.currentState?.openDrawer(),
                  icon: const Icon(Icons.menu),
                ),
              Text(
                forum['name'],
                style: Theme.of(context).textTheme.titleLarge,
              ),
              FilledButton.icon(
                onPressed: canPost
                    ? () => _createDiscussion(forum['id'])
                    : null,
                icon: const Icon(Icons.add),
                label: const Text('Create post'),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: TextField(
            key: const Key('forumSearch'),
            controller: _historySearch,
            decoration: const InputDecoration(
              hintText: 'Search posts or tags',
              prefixIcon: Icon(Icons.search),
            ),
            onChanged: (v) => _threadUi(() => _messageQuery = v),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Wrap(
            spacing: 12,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              DropdownButton<String>(
                key: const Key('forumSort'),
                value: _forumSort,
                items: [
                  for (final entry in {
                    'activity': 'Recent activity',
                    'newest': 'Newest posts',
                    'oldest': 'Oldest posts',
                    'replies': 'Most replies',
                  }.entries)
                    DropdownMenuItem(
                      value: entry.key,
                      child: Text(entry.value),
                    ),
                ],
                onChanged: (v) => _threadUi(() => _forumSort = v!),
              ),
              if (tags.isNotEmpty)
                DropdownButton<String?>(
                  key: const Key('forumTag'),
                  value: tag,
                  items: [
                    const DropdownMenuItem<String?>(
                      value: null,
                      child: Text('All tags'),
                    ),
                    for (final value in tags)
                      DropdownMenuItem(value: value, child: Text(value)),
                  ],
                  onChanged: (v) => _threadUi(() => _forumTag = v),
                ),
              FilterChip(
                label: const Text('Unread'),
                selected: _forumUnread,
                onSelected: (v) => _threadUi(() => _forumUnread = v),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Expanded(
          child: posts.isEmpty
              ? const Center(child: Text('No posts found.'))
              : ListView.builder(
                  itemCount: posts.length,
                  itemBuilder: (ctx, index) {
                    final post = posts[index],
                        unread = _channelActivity(server.id, post['id']).unread;
                    return Card(
                      key: ValueKey('forumPost:${post['id']}'),
                      margin: const EdgeInsets.fromLTRB(12, 4, 12, 4),
                      child: ListTile(
                        leading: Icon(
                          post['closed'] == true
                              ? Icons.lock_outline
                              : Icons.forum_outlined,
                        ),
                        title: Text(post['name']),
                        subtitle: Text(
                          [
                            if ((post['tags'] as List).isNotEmpty)
                              (post['tags'] as List).join(' · '),
                            '${(post['members'] as List).length} following',
                            '${(_channelActivity(server.id, post['id']).messages - 1).clamp(0, 2147483647)} replies loaded',
                            if (post['threadPrivate'] == true) 'Private',
                          ].join(' · '),
                        ),
                        trailing: unread > 0
                            ? Badge(label: Text('$unread'))
                            : const Icon(Icons.chevron_right),
                        onTap: () => _choose(server.id, post['id']),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Future<void> _threadAction(String action, Map<String, dynamic> thread) async {
    final server = selected;
    if (server == null) return;
    if (action == 'parent') {
      _choose(server.id, thread['parent']);
      return;
    }
    if (action == 'close') {
      await _run(
        () => c.communities.command(server.id, 'thread-edit', {
          'channel': thread['id'],
          'closed': thread['closed'] != true,
        }),
      );
    } else if (action == 'follow') {
      await _run(
        () => c.communities.command(server.id, 'thread-follow', {
          'channel': thread['id'],
          'follow': !(thread['members'] as List).contains(c.identity.id),
        }),
      );
    } else if (action == 'members') {
      final chosen = Set<String>.from(thread['members']);
      final accept = await _showCommunityDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, update) => AlertDialog(
            title: const Text('Discussion members'),
            content: SizedBox(
              width: 420,
              height: 340,
              child: ListView(
                children: [
                  for (final id in server.members.keys)
                    CheckboxListTile(
                      title: Text(_name(id)),
                      value: chosen.contains(id),
                      onChanged: id == c.identity.id || id == thread['creator']
                          ? null
                          : (v) => update(() {
                              v == true ? chosen.add(id) : chosen.remove(id);
                            }),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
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
      if (accept == true) {
        await _run(
          () => c.communities.command(server.id, 'thread-edit', {
            'channel': thread['id'],
            'members': chosen.where((id) => id != c.identity.id).toList(),
          }),
        );
      }
    } else if (action == 'rename') {
      final name = await _input(
        'Rename discussion',
        initial: thread['name'],
        label: 'Title',
      );
      if (name != null) {
        await _run(
          () => c.communities.command(server.id, 'thread-edit', {
            'channel': thread['id'],
            'name': name,
          }),
        );
      }
    } else if (action == 'delete' &&
        await _confirm(
          'Delete discussion?',
          'All members will lose access to its encrypted history.',
        )) {
      await _run(
        () => c.communities.command(server.id, 'thread-delete', {
          'channel': thread['id'],
        }),
      );
    }
  }
}
