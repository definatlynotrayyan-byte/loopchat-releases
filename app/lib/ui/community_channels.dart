part of 'community_screen.dart';

List<Map<String, dynamic>> _sortedCommunityEntries(Iterable<dynamic> entries) =>
    entries.map((v) => Map<String, dynamic>.from(v as Map)).toList()
      ..sort((a, b) {
        final position = (a['position'] as int? ?? 0).compareTo(
          b['position'] as int? ?? 0,
        );
        return position != 0
            ? position
            : (a['id'] as String).compareTo(b['id'] as String);
      });

extension _CommunityChannels on _CommunityScreenState {
  Widget _channelList(CommunityServer server) {
    final query = _search.text.trim().toLowerCase();
    final channels = _sortedCommunityEntries(server.channels.values)
        .where(
          (ch) =>
              ch['parent'] == null ||
              ch['parent'] == _channel ||
              ch['parent'] == server.channels[_channel]?['parent'],
        )
        .toList();
    bool matches(Map<String, dynamic> channel) =>
        query.isEmpty ||
        channel['name'].toString().toLowerCase().contains(query);
    bool matchesParent(Map<String, dynamic> channel) =>
        matches(channel) ||
        channels.any((ch) => ch['parent'] == channel['id'] && matches(ch));
    final rows = <(Map<String, dynamic>, bool)>[];
    void addChannels(String? category) {
      for (final channel in channels.where(
        (ch) =>
            ch['parent'] == null &&
            ch['category'] == category &&
            matchesParent(ch),
      )) {
        rows.add((channel, false));
        for (final thread in channels.where(
          (ch) => ch['parent'] == channel['id'] && matches(ch),
        )) {
          rows.add((thread, false));
        }
      }
    }

    addChannels(null);
    for (final category in _sortedCommunityEntries(server.categories.values)) {
      final children = channels.where(
        (ch) =>
            ch['parent'] == null &&
            ch['category'] == category['id'] &&
            matchesParent(ch),
      );
      if (children.isEmpty &&
          (query.isNotEmpty || !server.can('manageChannel'))) {
        continue;
      }
      rows.add((category, true));
      if (query.isNotEmpty ||
          !_collapsedCategories.contains('${server.id}:${category['id']}')) {
        addChannels(category['id']);
      }
    }
    return ListView.builder(
      key: ValueKey('channelList:${server.id}'),
      itemCount: rows.length,
      itemBuilder: (context, index) {
        final (entry, header) = rows[index];
        if (!header) return _channelTile(server, entry);
        final key = '${server.id}:${entry['id']}';
        final collapsed = query.isEmpty && _collapsedCategories.contains(key);
        final unread = server.channels.values
            .where((ch) => ch['category'] == entry['id'])
            .fold<int>(
              0,
              (n, ch) => n + _channelActivity(server.id, ch['id']).unread,
            );
        return Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Row(
            children: [
              Expanded(
                child: Semantics(
                  expanded: !collapsed,
                  child: ListTile(
                    key: ValueKey('category:${entry['id']}'),
                    dense: true,
                    contentPadding: const EdgeInsets.only(left: 10),
                    minLeadingWidth: 12,
                    horizontalTitleGap: 4,
                    leading: Icon(
                      collapsed ? Icons.chevron_right : Icons.expand_more,
                      size: 18,
                    ),
                    title: Text(
                      entry['name'],
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelMedium,
                    ),
                    trailing: collapsed && unread > 0
                        ? Badge(label: Text('$unread'))
                        : null,
                    onTap: query.isNotEmpty
                        ? null
                        : () => _threadUi(() {
                            collapsed
                                ? _collapsedCategories.remove(key)
                                : _collapsedCategories.add(key);
                          }),
                  ),
                ),
              ),
              if (server.can('manageChannel'))
                PopupMenuButton<String>(
                  tooltip: 'Category settings: ${entry['name']}',
                  iconSize: 18,
                  onSelected: (value) async {
                    if (value == 'edit') {
                      await _categoryEditor(category: entry);
                    } else if (await _confirm(
                      'Delete category?',
                      'Channels and their messages will stay. They will move outside this category.',
                    )) {
                      await _run(
                        () => c.communities.command(
                          server.id,
                          'category-delete',
                          {'category': entry['id']},
                        ),
                      );
                    }
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'edit', child: Text('Edit category')),
                    PopupMenuItem(
                      value: 'delete',
                      child: Text('Delete category'),
                    ),
                  ],
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _channelTile(CommunityServer server, Map<String, dynamic> channel) {
    if (['voice', 'stage'].contains(channel['type'])) {
      return AnimatedBuilder(
        animation: c.calls,
        builder: (_, _) => _channelTileContents(server, channel),
      );
    }
    return _channelTileContents(server, channel);
  }

  List<String> _voiceMembers(CommunityServer server, String channel) =>
      voiceChannelMembers(
        [...c.calls.calls, if (c.calls.current != null) c.calls.current!],
        server.id,
        channel,
        DateTime.now().millisecondsSinceEpoch,
      );

  Widget _channelTileContents(
    CommunityServer server,
    Map<String, dynamic> channel,
  ) {
    final unread = _channelActivity(server.id, channel['id']).unread;
    final voice = ['voice', 'stage'].contains(channel['type']);
    final members = voice
        ? _voiceMembers(server, channel['id'])
        : const <String>[];
    final limit = channel['userLimit'] as int? ?? 0;
    final tile = ListTile(
      key: ValueKey('channel:${channel['id']}'),
      dense: true,
      contentPadding: EdgeInsets.only(
        left: channel['parent'] == null ? 16 : 30,
        right: 16,
      ),
      selected: channel['id'] == _channel,
      selectedTileColor: Theme.of(
        context,
      ).colorScheme.primary.withValues(alpha: .12),
      leading: Icon(
        channel['type'] == 'voice'
            ? Icons.volume_up_outlined
            : channel['type'] == 'stage'
            ? Icons.podcasts_outlined
            : channel['type'] == 'forum' || channel['parent'] != null
            ? Icons.forum_outlined
            : channel['type'] == 'announcement'
            ? Icons.campaign_outlined
            : channel['overrides']?['everyone']?['deny']?.contains('view') ==
                  true
            ? Icons.lock_outline
            : Icons.tag,
        size: 20,
      ),
      title: Text(channel['name'], overflow: TextOverflow.ellipsis),
      trailing: voice
          ? Text(
              limit > 0 ? '${members.length}/$limit' : '${members.length}',
              semanticsLabel:
                  '${members.length} in voice${limit > 0 ? ', capacity $limit' : ''}',
            )
          : unread > 0
          ? Badge(label: Text('$unread'))
          : null,
      onTap: () {
        if (['voice', 'stage'].contains(channel['type'])) {
          if (server.can('connect', channel['id'])) {
            _joinVoiceChannel(server, channel);
          }
        } else {
          _choose(server.id, channel['id']);
        }
      },
    );
    if (!voice) return tile;
    return GestureDetector(
      onSecondaryTapUp: (d) =>
          _voiceChannelMenu(server, channel, d.globalPosition),
      onLongPressStart: (d) =>
          _voiceChannelMenu(server, channel, d.globalPosition),
      child: Container(
        key: ValueKey('voice-occupancy:${channel['id']}'),
        margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(7),
          border: Border.all(
            color: members.isEmpty ? Colors.transparent : Colors.white,
            width: 1,
          ),
          boxShadow: members.isEmpty
              ? null
              : [
                  BoxShadow(
                    color: Colors.white.withValues(alpha: .12),
                    blurRadius: 5,
                  ),
                ],
        ),
        child: tile,
      ),
    );
  }

  Future<void> _joinVoiceChannel(
    CommunityServer server,
    Map<String, dynamic> channel,
  ) async {
    _choose(server.id, channel['id']);
    final members = _voiceMembers(server, channel['id']),
        limit = channel['userLimit'] as int? ?? 0;
    if (limit > 0 &&
        members.length >= limit &&
        !members.contains(c.identity.id)) {
      _threadUi(() => _voiceErrors[channel['id']] = voiceChannelFullMessage);
      return;
    }
    _threadUi(() => _voiceErrors.remove(channel['id']));
    await openLoopCall(
      context,
      c,
      CallContext.channel(server.id, channel['id']),
      onError: (error) {
        _threadUi(
          () => _voiceErrors[channel['id']] = error is VoiceChannelFullException
              ? voiceChannelFullMessage
              : 'Couldn’t join voice. Check your connection and microphone permission, then try again.',
        );
      },
    );
  }

  Future<void> _voiceChannelMenu(
    CommunityServer server,
    Map<String, dynamic> channel,
    Offset point,
  ) async {
    unawaited(c.calls.refresh(force: true));
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        Rect.fromPoints(point, point),
        Offset.zero & MediaQuery.sizeOf(context),
      ),
      popUpAnimationStyle: MotionTokens.menu,
      items: [
        const PopupMenuItem(value: 'members', child: Text("See who's here")),
        if (server.can('manageChannel'))
          const PopupMenuItem(value: 'limit', child: Text('Amount of members')),
      ],
    );
    if (!mounted) return;
    if (choice == 'members') await _showVoiceMembers(server, channel);
    if (choice == 'limit') await _voiceLimitEditor(server, channel);
  }

  Future<void> _showVoiceMembers(
    CommunityServer server,
    Map<String, dynamic> channel,
  ) => _showCommunityDialog<void>(
    context: context,
    builder: (dialog) => AnimatedBuilder(
      animation: c.calls,
      builder: (_, _) {
        final ids = _voiceMembers(server, channel['id']);
        return AlertDialog(
          title: Text("Who's in ${channel['name']}?"),
          content: SizedBox(
            width: 360,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 360),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (ids.isEmpty)
                      const Padding(
                        padding: EdgeInsets.all(16),
                        child: Text('Nobody is here yet. Hop in!'),
                      ),
                    for (final id in ids)
                      ListTile(
                        leading: ProfileAvatar(
                          profile: id == c.identity.id
                              ? c.store.profile
                              : c.store.friends[id]?.profile ?? UserProfile(),
                          name: callMemberName(c, id),
                          size: 36,
                        ),
                        title: Text(callMemberName(c, id)),
                        subtitle: id == c.identity.id
                            ? const Text('You')
                            : null,
                      ),
                  ],
                ),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('Close'),
            ),
            if (server.can('connect', channel['id']))
              FilledButton(
                onPressed: () {
                  Navigator.pop(dialog);
                  _joinVoiceChannel(server, channel);
                },
                child: const Text('Join voice'),
              ),
          ],
        );
      },
    ),
  );

  Future<void> _voiceLimits(CommunityServer server) =>
      _showCommunityDialog<void>(
        context: context,
        builder: (dialog) => AnimatedBuilder(
          animation: c,
          builder: (_, _) => AlertDialog(
            title: const Text('Voice channel member limits'),
            content: SizedBox(
              width: 400,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final channel
                        in (c.communities.servers
                                    .where((s) => s.id == server.id)
                                    .firstOrNull ??
                                server)
                            .channels
                            .values
                            .where(
                              (ch) => ['voice', 'stage'].contains(ch['type']),
                            ))
                      ListTile(
                        title: Text(channel['name']),
                        subtitle: Text(
                          (channel['userLimit'] ?? 0) == 0
                              ? 'No channel limit'
                              : '${channel['userLimit']} members',
                        ),
                        trailing: const Icon(Icons.edit_outlined),
                        onTap: () => _voiceLimitEditor(
                          server,
                          Map<String, dynamic>.from(channel),
                        ),
                      ),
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
      );

  Future<void> _voiceLimitEditor(
    CommunityServer server,
    Map<String, dynamic> channel,
  ) async {
    if (!server.can('manageChannel')) return;
    var unlimited = (channel['userLimit'] ?? 0) == 0, saving = false;
    final number = TextEditingController(
      text:
          '${channel['userLimit'] == null || channel['userLimit'] == 0 ? 6 : channel['userLimit']}',
    );
    String? error;
    try {
      await _showCommunityDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialog) => StatefulBuilder(
          builder: (dialog, update) => AlertDialog(
            title: Text('Amount of members · ${channel['name']}'),
            scrollable: true,
            content: SizedBox(
              width: 380,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('No limit'),
                    subtitle: const Text('Use the call host’s full capacity'),
                    value: unlimited,
                    onChanged: saving
                        ? null
                        : (value) => update(() {
                            unlimited = value;
                            error = null;
                          }),
                  ),
                  if (!unlimited)
                    TextField(
                      key: const Key('voice-user-limit'),
                      controller: number,
                      enabled: !saving,
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      decoration: InputDecoration(
                        labelText: 'Maximum members',
                        helperText: '1–64 on the current call host',
                        helperMaxLines: 3,
                        errorText: error,
                        errorMaxLines: 3,
                      ),
                      onChanged: (_) => update(() => error = null),
                    ),
                  if (unlimited && error != null)
                    Text(
                      error!,
                      style: TextStyle(
                        color: Theme.of(dialog).colorScheme.error,
                      ),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: saving ? null : () => Navigator.pop(dialog),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: saving
                    ? null
                    : () async {
                        final limit = unlimited ? 0 : int.tryParse(number.text);
                        if (limit == null ||
                            !unlimited && (limit < 1 || limit > 64)) {
                          update(
                            () => error = 'Choose a whole number from 1 to 64.',
                          );
                          return;
                        }
                        update(() {
                          saving = true;
                          error = null;
                        });
                        try {
                          await c.communities.command(
                            server.id,
                            'channel-edit',
                            {'channel': channel['id'], 'userLimit': limit},
                          );
                          if (dialog.mounted) Navigator.pop(dialog);
                        } catch (_) {
                          if (dialog.mounted) {
                            update(() {
                              saving = false;
                              error =
                                  'Couldn’t save this limit. Check your permissions and connection.';
                            });
                          }
                        }
                      },
                child: Text(saving ? 'Saving…' : 'Save'),
              ),
            ],
          ),
        ),
      );
    } finally {
      number.dispose();
    }
  }

  Future<void> _categoryEditor({Map<String, dynamic>? category}) async {
    final server = selected;
    if (server == null || !server.can('manageChannel')) return;
    final name = TextEditingController(text: category?['name'] ?? '');
    final position = TextEditingController(
      text: '${category?['position'] ?? server.categories.length}',
    );
    final id = category?['id'] ?? randomId();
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
              title: Text(
                category == null ? 'Create category' : 'Edit category',
              ),
              content: SizedBox(
                width: 400,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (error != null)
                        Text(
                          error!,
                          style: TextStyle(
                            color: Theme.of(ctx).colorScheme.error,
                          ),
                        ),
                      TextField(
                        key: const Key('categoryName'),
                        controller: name,
                        enabled: !saving,
                        autofocus: true,
                        maxLength: 80,
                        decoration: const InputDecoration(
                          labelText: 'Category name',
                        ),
                      ),
                      TextField(
                        controller: position,
                        enabled: !saving,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          labelText: 'Position',
                          helperText: 'Lower numbers appear first.',
                        ),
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
                          final order = int.tryParse(position.text);
                          if (name.text.trim().isEmpty ||
                              order == null ||
                              order < 0 ||
                              order > 9999) {
                            update(
                              () => error =
                                  'Add a name and a position from 0 to 9999.',
                            );
                            return;
                          }
                          update(() {
                            saving = true;
                            error = null;
                          });
                          try {
                            await c.communities.command(
                              server.id,
                              'category-set',
                              {
                                'category': id,
                                'name': name.text,
                                'position': order,
                              },
                            );
                            if (ctx.mounted) Navigator.pop(ctx);
                          } catch (failure) {
                            if (ctx.mounted) {
                              update(() {
                                saving = false;
                                error = failure.toString().replaceFirst(
                                  'Bad state: ',
                                  '',
                                );
                              });
                            }
                          }
                        },
                  child: Text(saving ? 'Saving…' : 'Save category'),
                ),
              ],
            ),
          ),
        ),
      );
    } finally {
      name.dispose();
      position.dispose();
    }
  }
}
