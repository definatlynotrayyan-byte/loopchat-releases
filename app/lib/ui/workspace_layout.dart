part of 'loopchat_app.dart';

extension _WorkspaceDesign on _LoopHomeState {
  Color get accent => Theme.of(context).colorScheme.primary;

  void _changeSection(String section) {
    if (section == 'groups') section = 'dms';
    if (section == 'communities') {
      _openServer(_activeServer ?? c.communities.servers.firstOrNull?.id);
      return;
    }
    _persistScroll();
    if (_selected != null) {
      _drafts[_selected!] = _composer.messageText;
      unawaited(
        c.saveDraft(_selected!, _composer.messageText).catchError(c.report),
      );
      _markViewingRead();
    }
    _update(() {
      _section = section;
      _selected = null;
      _reply = null;
      _folder = null;
    });
  }

  void _openServer(String? server, {String? channel, String? action}) {
    _persistScroll();
    if (_selected != null) {
      _drafts[_selected!] = _composer.messageText;
      unawaited(
        c.saveDraft(_selected!, _composer.messageText).catchError(c.report),
      );
    }
    _update(() {
      _selected = null;
      _reply = null;
      _section = 'server';
      _activeServer = server;
      _activeServerChannel = channel;
      _serverAction = action;
      if (action != null) {
        _serverActionToken++;
      }
    });
  }

  void _openConversation(String id) {
    final server = c.communities.serverForChannel(id);
    if (server != null) {
      _openServer(server.id, channel: id);
      return;
    }
    _persistScroll();
    if (_selected != null) {
      unawaited(c.typing(_selected!, false).catchError(c.report));
    }
    _lastTypingAt = 0;
    _markViewingRead();
    _lastTail = null;
    normalizeTimeline(c.store.messages);
    final unread =
        c.store.messages
            .where(
              (m) =>
                  m.senderId != c.identity.id &&
                  !c.store.social.hiddenMessages.contains(
                    '${m.senderId}:${m.id}',
                  ) &&
                  (m.groupId == id || (m.groupId == null && m.peerId == id)) &&
                  (c.store.social.readOrder.containsKey(id)
                      ? m.timelineOrder > c.store.social.readOrder[id]!
                      : m.timestamp > (c.store.social.readAt[id] ?? 0)),
            )
            .toList()
          ..sort((a, b) => a.timelineOrder.compareTo(b.timelineOrder));
    _firstUnread = unread.isEmpty
        ? null
        : '${unread.first.senderId}:${unread.first.id}';
    _messageKeys.clear();
    _entryTimes.clear();
    _awayFromTail = false;
    c.relay.retryNow();
    if (_selected != null) {
      _drafts[_selected!] = _composer.messageText;
      unawaited(
        c.saveDraft(_selected!, _composer.messageText).catchError(c.report),
      );
    }
    _update(() {
      _selected = id;
      _historyEnd = null;
      _restoreScroll = true;
      _loadingDraft = true;
      _composer.text = _drafts[id] ?? '';
      _loadingDraft = false;
      _reply = null;
      _section = 'dms';
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _markViewingRead();
    });
  }

  Widget _navigation() {
    final mentions = c.communities.mentionCounts();
    return Container(
      width: 72,
      color: Theme.of(context).colorScheme.surfaceContainerLowest.withValues(
        alpha: c.store.social.ambientWorkspace ? .75 : 1,
      ),
      child: Column(
        children: [
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: AmbientSurface(
              key: const Key('themeLogo'),
              color: c.store.themeColor,
              effect: c.store.themeEffect,
              child: SizedBox(
                width: 42,
                height: 42,
                child: Icon(
                  Icons.all_inclusive,
                  size: 28,
                  color: c.store.themeEffect.mode == ColorMode.solid
                      ? Theme.of(context).colorScheme.onPrimary
                      : c.store.themeEffect.lightBase
                      ? Colors.black
                      : Colors.white,
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: ListView(
              padding: EdgeInsets.zero,
              children: [
                _navItem(
                  'dms',
                  'Direct messages',
                  Icons.chat_bubble_outline,
                  count: _messageIndex.unread.entries.fold<int>(
                    0,
                    (n, e) =>
                        n +
                        (c.store.groups.containsKey(e.key)
                            ? (_messageIndex.mentions[e.key]?.length ?? 0)
                            : e.value.length),
                  ),
                ),
                _navItem('friends', 'Friends', Icons.people_outline),
                _navItem(
                  'requests',
                  'Requests',
                  Icons.inbox_outlined,
                  count:
                      c.requests.length +
                      c.messageRequests.length +
                      c.onlineRequests
                          .where((r) => r.incoming && r.status == 'pending')
                          .length,
                ),
                const Divider(indent: 18, endIndent: 18),
                for (final server in c.communities.servers)
                  _serverRailButton(
                    server.id,
                    server.name,
                    server.icon,
                    mentions: mentions[server.id] ?? 0,
                  ),
                IconButton(
                  tooltip: 'Create server',
                  onPressed: () => _openServer(_activeServer, action: 'create'),
                  icon: const Icon(Icons.add_rounded),
                ),
                IconButton(
                  tooltip: 'Discover servers',
                  onPressed: () =>
                      _openServer(_activeServer, action: 'discover'),
                  icon: const Icon(Icons.explore_outlined),
                ),
                IconButton(
                  tooltip: 'Join a server',
                  onPressed: () => _openServer(_activeServer, action: 'join'),
                  icon: const Icon(Icons.login_rounded),
                ),
                IconButton(
                  tooltip: 'Server folders',
                  onPressed: () =>
                      _openServer(_activeServer, action: 'folders'),
                  icon: const Icon(Icons.folder_copy_outlined),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Add Friend',
            onPressed: _addFriend,
            icon: const Icon(Icons.person_add_alt_1_outlined),
          ),
          IconButton(
            tooltip: 'Settings',
            onPressed: _settings,
            icon: const Icon(Icons.settings_outlined),
          ),
          const SizedBox(height: 8),
        ],
      ),
    );
  }

  Widget _serverRailButton(
    String id,
    String name,
    ServerBrandImage? icon, {
    int mentions = 0,
  }) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
    child: Badge(
      label: Text('$mentions'),
      isLabelVisible: mentions > 0,
      backgroundColor: Colors.red,
      child: IconButton.filledTonal(
        tooltip: name,
        onPressed: () => _openServer(id),
        style: IconButton.styleFrom(
          minimumSize: const Size(48, 48),
          padding: EdgeInsets.zero,
          backgroundColor: _section == 'server' && _activeServer == id
              ? accent.withValues(alpha: .2)
              : Theme.of(context).colorScheme.surfaceContainerHigh,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(
              _section == 'server' && _activeServer == id ? 14 : 24,
            ),
          ),
        ),
        icon: icon == null
            ? Text(name.characters.take(2).toString().toUpperCase())
            : ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: ServerBrandVisual(
                  poster: icon,
                  animation: c.communities.server(id).animation('icon'),
                  active: _section == 'server' && _activeServer == id,
                  lowPower: c.store.social.lowPower,
                  width: 48,
                  height: 48,
                ),
              ),
      ),
    ),
  );

  Widget _navItem(String id, String label, IconData icon, {int count = 0}) =>
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Tooltip(
          message: label,
          child: Material(
            color: _section == id
                ? accent.withValues(alpha: .13)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () => _changeSection(id),
              child: SizedBox(
                width: 48,
                height: 46,
                child: Badge(
                  isLabelVisible: count > 0,
                  label: Text('$count'),
                  child: Icon(
                    icon,
                    color: _section == id ? accent : muted,
                    size: 22,
                  ),
                ),
              ),
            ),
          ),
        ),
      );

  String get _sectionTitle => switch (_section) {
    'groups' => 'Groups',
    'friends' => 'Friends',
    'requests' => 'Requests',
    _ => 'Direct messages',
  };

  Widget _inboxSidebar(bool wide) {
    final compact = MediaQuery.sizeOf(context).height < 500;
    final query = _search.text.trim().toLowerCase();
    final folder = c.store.social.folders[_folder];
    final ids = <String>{...c.store.groups.keys, ...c.store.friends.keys}
        .where((id) => folder == null || folder.groups.contains(id))
        .where(
          (id) =>
              _name(id).toLowerCase().contains(query) ||
              (c.store.friends[id]?.profile.handle.contains(query) ?? false),
        )
        .where(
          (id) =>
              c.store.groups.containsKey(id) ||
              c.store.social.permissions[id] != DmPermission.pending &&
                  c.canDirectMessage(id) &&
                  c.store.social.permissions[id] != DmPermission.declined &&
                  !c.store.blocked.contains(id),
        )
        .toList();
    int latest(String id) => _messageIndex.latest[id]?.timelineOrder ?? 0;
    ids.sort((a, b) {
      final recent = latest(b).compareTo(latest(a));
      return recent == 0 ? _name(a).compareTo(_name(b)) : recent;
    });
    return Material(
      color: Theme.of(context).colorScheme.surface.withValues(
        alpha: c.store.social.ambientWorkspace ? .78 : 1,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!compact)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 10, 12),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      'LoopChat',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -.5,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Quick Switcher (Ctrl+K)',
                    onPressed: _quickSwitcher,
                    icon: const Icon(Icons.search_rounded, size: 20),
                  ),
                  IconButton(
                    tooltip: 'Add Friend',
                    onPressed: _addFriend,
                    icon: const Icon(Icons.person_add_alt_1_outlined, size: 20),
                  ),
                  if (!wide)
                    IconButton(
                      tooltip: 'Settings',
                      onPressed: _settings,
                      icon: const Icon(Icons.settings_outlined, size: 20),
                    ),
                ],
              ),
            ),
          if (!wide)
            SizedBox(
              height: 42,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Row(
                  children: [
                    for (final section in ['dms', 'friends', 'requests'])
                      Expanded(
                        child: TextButton(
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            minimumSize: const Size(0, 36),
                            foregroundColor: _section == section
                                ? accent
                                : muted,
                            backgroundColor: _section == section
                                ? accent.withValues(alpha: .1)
                                : null,
                          ),
                          onPressed: () => _changeSection(section),
                          child: Text(switch (section) {
                            'dms' => 'DMs',
                            'groups' => 'Groups',
                            'communities' => 'Servers',
                            'friends' => 'Friends',
                            _ => 'Requests',
                          }, style: const TextStyle(fontSize: 12)),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 12, 12, 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    _sectionTitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 14,
                    ),
                  ),
                ),
                if (_section == 'dms') ...[
                  IconButton(
                    tooltip: 'Create folder',
                    onPressed: () => _folderEditor(),
                    icon: const Icon(
                      Icons.create_new_folder_outlined,
                      size: 19,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Create group',
                    onPressed: _newGroup,
                    icon: const Icon(Icons.add, size: 20),
                  ),
                ],
                if (compact && !wide) ...[
                  IconButton(
                    tooltip: 'Search conversations',
                    onPressed: () => _dialog(
                      'Find a conversation',
                      (_) => TextField(
                        controller: _search,
                        onChanged: (_) => _update(() {}),
                        decoration: const InputDecoration(
                          labelText: 'Search names',
                        ),
                      ),
                    ),
                    icon: const Icon(Icons.search, size: 19),
                  ),
                  PopupMenuButton<String>(
                    tooltip: 'More conversation options',
                    onSelected: (value) =>
                        value == 'friend' ? _addFriend() : _settings(),
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 'friend', child: Text('Add Friend')),
                      PopupMenuItem(value: 'settings', child: Text('Settings')),
                    ],
                    icon: const Icon(Icons.more_horiz, size: 19),
                  ),
                ],
              ],
            ),
          ),
          if (_section != 'requests' && !compact)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
              child: TextField(
                controller: _search,
                onChanged: (_) => _update(() {}),
                decoration: const InputDecoration(
                  hintText: 'Search',
                  prefixIcon: Icon(Icons.search, size: 19),
                  isDense: true,
                  contentPadding: EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                ),
              ),
            ),
          if (_section == 'dms' && c.store.social.folders.isNotEmpty)
            SizedBox(
              height: 42,
              child: ListView(
                key: const Key('dmFolderStrip'),
                controller: _folderScroll,
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                children: [
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      label: const Text('All conversations'),
                      showCheckmark: false,
                      selected: _folder == null,
                      onSelected: (_) => _update(() => _folder = null),
                    ),
                  ),
                  for (final folder in c.store.social.folders.values)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: GestureDetector(
                        onLongPress: () => _folderEditor(folder),
                        child: ChoiceChip(
                          label: Text(folder.name),
                          showCheckmark: false,
                          selected: _folder == folder.id,
                          onSelected: (_) => _update(() => _folder = folder.id),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          if (_section == 'dms' && _folder != null && !compact)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () => _folderEditor(c.store.social.folders[_folder]),
                icon: const Icon(Icons.edit_outlined, size: 14),
                label: const Text('Edit folder'),
              ),
            ),
          Expanded(
            child: !wide && _section == 'requests'
                ? _requestInbox()
                : !wide && _section == 'friends'
                ? _peoplePage()
                : _section == 'requests'
                ? Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${c.messageRequests.length} message requests',
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          '${c.requests.length} friend requests',
                          style: TextStyle(color: muted),
                        ),
                        const SizedBox(height: 20),
                        Text(
                          'Review requests before starting a conversation.',
                          style: TextStyle(color: muted, height: 1.5),
                        ),
                      ],
                    ),
                  )
                : ids.isEmpty
                ? _listEmpty(query)
                : ListView.builder(
                    scrollCacheExtent: const ScrollCacheExtent.pixels(0),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    itemCount: ids.length,
                    itemBuilder: (_, index) => _conversationRow(ids[index]),
                  ),
          ),
          const Divider(height: 1),
          InkWell(
            onTap: _profile,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
              child: Row(
                children: [
                  _avatar(c.store.profileName, self: true, size: 36),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          c.store.profileName,
                          key: const Key('selfProfileName'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            color: Color(c.store.profile.handleColor),
                            fontSize: 13,
                          ),
                        ),
                        Text(
                          'View your profile',
                          style: TextStyle(color: muted, fontSize: 11),
                        ),
                      ],
                    ),
                  ),
                  const Icon(Icons.chevron_right, size: 18),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _listEmpty(String query) => Center(
    child: SingleChildScrollView(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              _section == 'groups'
                  ? Icons.workspaces_outline
                  : Icons.chat_bubble_outline,
              color: muted,
              size: 30,
            ),
            const SizedBox(height: 14),
            Text(
              query.isNotEmpty
                  ? 'No matches'
                  : _section == 'groups'
                  ? 'No groups here yet'
                  : 'No conversations yet',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            Text(
              _section == 'groups'
                  ? 'Create a group with your friends.'
                  : 'Add a friend to start chatting.',
              style: TextStyle(color: muted),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            OutlinedButton(
              onPressed: _section == 'groups' ? _newGroup : _addFriend,
              child: Text(_section == 'groups' ? 'Create group' : 'Add Friend'),
            ),
          ],
        ),
      ),
    ),
  );

  Future<void> _conversationMenu(String id, Offset point) async {
    final muted = c.store.social.mutedConversations.contains(id);
    final choice = await showMenu<bool>(
      context: context,
      position: RelativeRect.fromRect(
        Rect.fromPoints(point, point),
        Offset.zero & MediaQuery.sizeOf(context),
      ),
      popUpAnimationStyle: MotionTokens.menu,
      items: [
        PopupMenuItem(
          value: !muted,
          child: ListTile(
            dense: true,
            leading: Icon(
              muted
                  ? Icons.notifications_active_outlined
                  : Icons.notifications_off_outlined,
            ),
            title: Text(muted ? 'Unmute this chat' : 'Mute this chat'),
            subtitle: const Text('Messages, mentions and calls'),
          ),
        ),
      ],
    );
    if (choice != null && mounted) {
      await _act(() => c.setConversationMuted(id, choice));
    }
  }

  Widget _conversationRow(String id) {
    final group = c.store.groups.containsKey(id);
    final last = _messageIndex.latest[id];
    final unread = _messageIndex.unread[id]?.length ?? 0;
    final badge = group ? (_messageIndex.mentions[id]?.length ?? 0) : unread;
    return GestureDetector(
      onSecondaryTapUp: (details) =>
          _conversationMenu(id, details.globalPosition),
      onLongPressStart: (details) =>
          _conversationMenu(id, details.globalPosition),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: ListTile(
          selected: _selected == id,
          selectedTileColor: Theme.of(
            context,
          ).colorScheme.surfaceContainerHighest,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 10,
            vertical: 2,
          ),
          leading: _avatar(_name(id), id: id, group: group, size: 40),
          title: Text(
            _name(id),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: group
                  ? null
                  : Color(c.store.friends[id]!.profile.handleColor),
            ),
          ),
          subtitle: Text(
            last == null
                ? (group
                      ? '${c.store.groups[id]!.members.length} members'
                      : c.sessionFor(id) == null
                      ? 'Not connected'
                      : 'Connected')
                : last.deletedAt != null
                ? 'Message deleted'
                : '${last.senderId == c.identity.id ? 'You: ' : ''}${last.media == null
                      ? mentionPreview(last.text, user: _mentionName, role: (_) => 'Role')
                      : last.media!.isVideo
                      ? 'Video'
                      : 'Photo / GIF'}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 11, color: muted),
          ),
          trailing: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              if (last != null)
                Text(
                  _shortTime(last.timestamp),
                  style: TextStyle(fontSize: 10, color: muted),
                ),
              if (badge > 0 &&
                  (_selected != id || _awayFromTail || _historyEnd != null))
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Badge(
                    label: Text(badge > 99 ? '99+' : '$badge'),
                    backgroundColor: const Color(0xffed4245),
                    textColor: Colors.white,
                  ),
                ),
            ],
          ),
          onTap: () => _openConversation(id),
        ),
      ),
    );
  }

  Widget _workspaceOverview() => LayoutBuilder(
    builder: (_, constraints) => SingleChildScrollView(
      child: Center(
        child: Container(
          constraints: const BoxConstraints(maxWidth: 600),
          padding: const EdgeInsets.all(40),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _section == 'groups' ? 'Your groups' : 'Messages',
                style: const TextStyle(
                  fontSize: 30,
                  fontWeight: FontWeight.w600,
                  letterSpacing: -.8,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                'Pick a conversation to continue.',
                style: TextStyle(color: muted, fontSize: 14),
              ),
              const SizedBox(height: 32),
              const Divider(),
              const SizedBox(height: 20),
              Row(
                children: [
                  Icon(Icons.people_outline, color: muted, size: 20),
                  const SizedBox(width: 12),
                  Text(
                    '${c.store.friends.values.where((f) => !f.groupContact).length} friends',
                  ),
                  const Spacer(),
                  TextButton(
                    onPressed: () => _changeSection('friends'),
                    child: const Text('View friends'),
                  ),
                ],
              ),
              Row(
                children: [
                  Icon(Icons.workspaces_outline, color: muted, size: 20),
                  const SizedBox(width: 12),
                  Text('${c.store.groups.length} groups'),
                  const Spacer(),
                  TextButton(
                    onPressed: _newGroup,
                    child: const Text('Create group'),
                  ),
                ],
              ),
              Row(
                children: [
                  Icon(Icons.inbox_outlined, color: muted, size: 20),
                  const SizedBox(width: 12),
                  Text(
                    '${c.messageRequests.length + c.requests.length} requests',
                  ),
                  const Spacer(),
                  TextButton(
                    onPressed: () => _changeSection('requests'),
                    child: const Text('Review'),
                  ),
                ],
              ),
              const SizedBox(height: 24),
              const Divider(),
              const SizedBox(height: 20),
              Row(
                children: [
                  Icon(
                    c.sessions.any((s) => s.stage == FriendStage.trusted)
                        ? Icons.circle
                        : Icons.circle_outlined,
                    size: 8,
                    color: accent,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    c.sessions.any((s) => s.stage == FriendStage.trusted)
                        ? 'Connected to a friend'
                        : 'No friends connected',
                    style: TextStyle(color: muted, fontSize: 12),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                'Saved chats are always available. Messages wait for a connection.',
                style: TextStyle(color: muted, fontSize: 12, height: 1.5),
              ),
              const SizedBox(height: 16),
              OutlinedButton.icon(
                onPressed: _addFriend,
                icon: const Icon(Icons.person_add_alt_1_outlined, size: 18),
                label: const Text('Add Friend'),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  Widget _peoplePage() {
    final friends = c.store.friends.values
        .where(
          (f) =>
              !f.groupContact &&
              !c.store.blocked.contains(f.id) &&
              (f.name.toLowerCase().contains(_search.text.toLowerCase()) ||
                  f.profile.handle.contains(_search.text.toLowerCase())),
        )
        .toList();
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Row(
          children: [
            const Expanded(
              child: Text(
                'Friends',
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600),
              ),
            ),
            TextButton.icon(
              onPressed: _addFriend,
              icon: const Icon(Icons.person_add_alt_1_outlined, size: 18),
              label: const Text('Add Friend'),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Text(
          '${friends.length} friends',
          style: TextStyle(color: muted, fontSize: 12),
        ),
        const SizedBox(height: 16),
        if (friends.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 30),
            child: Text(
              'Your friends will appear here after you both verify your identities.',
              style: TextStyle(color: muted, height: 1.5),
            ),
          ),
        for (final friend in friends)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: _avatar(friend.name, id: friend.id),
            title: Text(
              friend.name,
              style: TextStyle(color: Color(friend.profile.handleColor)),
            ),
            subtitle: Text(
              c.sessionFor(friend.id) == null ? 'Not connected' : 'Connected',
              style: TextStyle(color: muted, fontSize: 12),
            ),
            onTap: () => _friendProfile(friend.id),
            trailing: IconButton(
              tooltip: 'Message ${friend.name}',
              onPressed: () => _openConversation(friend.id),
              icon: const Icon(Icons.chat_bubble_outline, size: 20),
            ),
          ),
      ],
    );
  }

  Widget _requestInbox() => ListView(
    padding: const EdgeInsets.all(24),
    children: [
      const Text(
        'Requests',
        style: TextStyle(fontSize: 24, fontWeight: FontWeight.w600),
      ),
      const SizedBox(height: 8),
      Text(
        'You decide who gets a conversation.',
        style: TextStyle(color: muted),
      ),
      const SizedBox(height: 26),
      const Text(
        'MESSAGE REQUESTS',
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          letterSpacing: 1,
        ),
      ),
      const SizedBox(height: 12),
      if (c.messageRequests.isEmpty)
        Text('No message requests', style: TextStyle(color: muted)),
      for (final id in c.messageRequests)
        Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: _avatar(_name(id), id: id),
                    title: Text(_name(id)),
                    subtitle: const Text('Verified contact · new conversation'),
                    onTap: () => _friendProfile(id),
                  ),
                  Text(
                    c.store.messages
                            .where((m) => m.peerId == id && m.groupId == null)
                            .firstOrNull
                            ?.text ??
                        'Wants to message you',
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 8),
                  TextButton(
                    onPressed: () => _openConversation(id),
                    child: const Text('Preview conversation'),
                  ),
                  _requestActions(id),
                ],
              ),
            ),
          ),
        ),
      const SizedBox(height: 28),
      const Divider(),
      const SizedBox(height: 20),
      const Text(
        'FRIEND REQUESTS',
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          letterSpacing: 1,
        ),
      ),
      const SizedBox(height: 12),
      TextButton.icon(
        onPressed: () => _act(c.refreshOnlineFriends),
        icon: const Icon(Icons.refresh),
        label: const Text('Refresh friend requests'),
      ),
      for (final request in c.onlineRequests.where(
        (r) => r.status == 'pending',
      ))
        _onlineRequestCard(request),
      if (c.requests.isEmpty &&
          !c.onlineRequests.any((r) => r.status == 'pending'))
        Text('No friend requests', style: TextStyle(color: muted)),
      for (final session in c.requests)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.person_add_alt_1_outlined),
          title: Text(session.remoteName),
          subtitle: Text(switch (session.stage) {
            FriendStage.requested => 'Request sent',
            FriendStage.verifying => 'Compare identity codes',
            _ => 'Wants to be your friend',
          }),
          trailing: TextButton(
            onPressed: _requests,
            child: const Text('Review'),
          ),
          onTap: _requests,
        ),
      const SizedBox(height: 28),
      TextButton.icon(
        onPressed: _settings,
        icon: const Icon(Icons.tune, size: 18),
        label: const Text('Message request settings'),
      ),
    ],
  );

  Widget _requestActions(String id) => Padding(
    padding: const EdgeInsets.all(10),
    child: Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        FilledButton(
          onPressed: () => _act(() async {
            await c.decideMessageRequest(id, accept: true);
            _openConversation(id);
          }),
          child: const Text('Accept message request'),
        ),
        OutlinedButton(
          onPressed: () => _act(() async {
            await c.decideMessageRequest(id, accept: false);
            if (_selected == id) _changeSection('requests');
          }),
          child: const Text('Decline'),
        ),
        TextButton(
          onPressed: () => _act(() async {
            await c.decideMessageRequest(id, accept: false, block: true);
            if (_selected == id) _changeSection('requests');
          }),
          child: const Text('Block'),
        ),
      ],
    ),
  );

  Future<void> _folderEditor([ChatFolder? existing]) async {
    final name = TextEditingController(text: existing?.name ?? '');
    final groups = {...?existing?.groups};
    await _dialog(
      existing == null ? 'Create folder' : 'Edit folder',
      (dc) => StatefulBuilder(
        builder: (_, update) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              key: const Key('folderName'),
              controller: name,
              maxLength: 32,
              decoration: const InputDecoration(labelText: 'Folder name'),
            ),
            const SizedBox(height: 16),
            const Text('Groups in this folder'),
            if (c.store.groups.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: Text(
                  'Create a group first, or save an empty folder for later.',
                  style: TextStyle(color: muted),
                ),
              ),
            for (final group in c.store.groups.values)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(group.name),
                value: groups.contains(group.id),
                onChanged: (v) => update(() {
                  v == true ? groups.add(group.id) : groups.remove(group.id);
                }),
              ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () => _act(() async {
                final folder = ChatFolder(
                  existing?.id ?? randomId(),
                  name.text.trim(),
                  groups,
                );
                await c.saveFolder(folder);
                if (mounted) _update(() => _folder = folder.id);
                if (dc.mounted) Navigator.pop(dc);
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted && _folderScroll.hasClients && existing == null) {
                    _folderScroll.jumpTo(
                      _folderScroll.position.maxScrollExtent,
                    );
                  }
                });
              }),
              child: const Text('Save folder'),
            ),
            if (existing != null)
              TextButton(
                onPressed: () => _act(() async {
                  await c.removeFolder(existing.id);
                  _update(() => _folder = null);
                  if (dc.mounted) Navigator.pop(dc);
                }),
                child: const Text('Delete folder'),
              ),
          ],
        ),
      ),
    );
    name.dispose();
  }

  List<Widget> _profileSocial(String id) {
    final friend = c.store.friends[id];
    if (friend == null) return [];
    final mutual = c.mutualFriends(id), groups = c.sharedGroups(id);
    return [
      const Divider(),
      const SizedBox(height: 12),
      Text(
        'Joined LoopChat · ${_dateLabel(friend.joinedAt)}',
        style: TextStyle(color: muted, fontSize: 12),
      ),
      const SizedBox(height: 8),
      Text(
        'Last reported logout · ${friend.lastLogoutAt == null ? 'Not shared' : _dateLabel(friend.lastLogoutAt)}',
        style: TextStyle(color: muted, fontSize: 12),
      ),
      const SizedBox(height: 20),
      const Text(
        'Mutual friends',
        style: TextStyle(fontWeight: FontWeight.w600),
      ),
      const SizedBox(height: 8),
      if (friend.sharedFriendIds == null)
        Text(
          'Friend list is private or has not synced.',
          style: TextStyle(color: muted, fontSize: 12),
        )
      else if (mutual.isEmpty)
        Text(
          'No shared friends known',
          style: TextStyle(color: muted, fontSize: 12),
        )
      else
        for (final person in mutual)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: _avatar(person.name, id: person.id),
            title: Text(person.name),
            onTap: () => _friendProfile(person.id),
          ),
      const SizedBox(height: 20),
      const Text(
        'Shared groups',
        style: TextStyle(fontWeight: FontWeight.w600),
      ),
      const SizedBox(height: 8),
      if (groups.isEmpty)
        Text('No shared groups', style: TextStyle(color: muted, fontSize: 12)),
      for (final group in groups)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.workspaces_outline),
          title: Text(group.name),
          subtitle: Text('${group.members.length} members'),
          onTap: () {
            Navigator.of(context, rootNavigator: true).pop();
            _openConversation(group.id);
          },
        ),
    ];
  }

  String _dateLabel(int? value) {
    if (value == null) return 'Not recorded';
    final date = DateTime.fromMillisecondsSinceEpoch(value);
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    return '${date.day} ${months[date.month - 1]} ${date.year}';
  }

  String _shortTime(int value) {
    final date = DateTime.fromMillisecondsSinceEpoch(value),
        now = DateTime.now();
    return date.year == now.year &&
            date.month == now.month &&
            date.day == now.day
        ? chatTime(date)
        : '${date.day}/${date.month}';
  }
}
