part of 'community_screen.dart';

extension _ServerNavigation on _CommunityScreenState {
  List<Widget> _serverRailItems() {
    final layout = c.communities.layout;
    final mentionCounts = c.communities.mentionCounts();
    final servers = {
      for (final server in c.communities.servers) server.id: server,
    };
    return [
      for (final entry in layout.folders.entries) ...[
        _folderChip(entry.key, entry.value, layout),
        if (!entry.value.collapsed)
          for (final id in layout.order.where(entry.value.servers.contains))
            if (servers[id] != null)
              _serverChip(
                servers[id]!,
                layout,
                mentions: mentionCounts[id] ?? 0,
              ),
      ],
      DragTarget<String>(
        onWillAcceptWithDetails: (value) =>
            layout.folderFor(value.data) != null,
        onAcceptWithDetails: (value) => _run(
          () => c.communities.saveLayout(c.communities.layout.move(value.data)),
        ),
        builder: (_, values, _) => values.isEmpty
            ? const SizedBox(height: 6)
            : const SizedBox(
                height: 48,
                child: Tooltip(
                  message: 'Move outside folders',
                  child: Icon(Icons.drive_file_move_outline),
                ),
              ),
      ),
      for (final id in layout.order.where((id) => layout.folderFor(id) == null))
        if (servers[id] != null)
          _serverChip(servers[id]!, layout, mentions: mentionCounts[id] ?? 0),
    ];
  }

  Widget _folderChip(String id, ServerFolder folder, ServerLayout layout) {
    final unread =
        folder.collapsed &&
        folder.servers.any(
          (server) =>
              (_activity[server]?.values ?? []).any((row) => row.unread > 0),
        );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: DragTarget<String>(
        onWillAcceptWithDetails: (value) => layout.order.contains(value.data),
        onAcceptWithDetails: (value) => _run(
          () => c.communities.saveLayout(
            c.communities.layout.move(value.data, folder: id),
          ),
        ),
        builder: (_, candidates, _) => Tooltip(
          message: folder.name,
          child: Badge(
            isLabelVisible: unread,
            child: Material(
              color: candidates.isNotEmpty
                  ? Theme.of(context).colorScheme.primaryContainer
                  : Theme.of(context).colorScheme.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(12),
              child: InkWell(
                onTap: () => _run(
                  () => c.communities.saveLayout(
                    c.communities.layout.folder(
                      id,
                      folder.name,
                      collapsed: !folder.collapsed,
                    ),
                  ),
                ),
                child: SizedBox(
                  height: 48,
                  child: Icon(
                    folder.collapsed
                        ? Icons.folder_outlined
                        : Icons.folder_open_outlined,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _serverChip(
    CommunityServer server,
    ServerLayout layout, {
    int mentions = 0,
  }) {
    final letters = server.name.characters.take(2).toString().toUpperCase();
    final tile = Tooltip(
      message: server.name,
      child: Badge(
        isLabelVisible:
            mentions > 0 ||
            (_activity[server.id]?.values ?? []).any((row) => row.unread > 0),
        label: mentions > 0 ? Text('$mentions') : null,
        child: Material(
          color: server.id == _server
              ? Theme.of(context).colorScheme.primaryContainer
              : Theme.of(context).colorScheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(server.id == _server ? 14 : 24),
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: () => _choose(server.id),
            child: SizedBox(
              height: 48,
              width: 48,
              child: Center(
                child: server.icon != null
                    ? ClipRRect(
                        borderRadius: BorderRadius.circular(14),
                        child: ServerBrandVisual(
                          poster: server.icon!,
                          animation: server.animation('icon'),
                          active: server.id == _server,
                          lowPower: c.store.social.lowPower,
                          width: 48,
                          height: 48,
                        ),
                      )
                    : Text(
                        letters,
                        maxLines: 1,
                        overflow: TextOverflow.clip,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
              ),
            ),
          ),
        ),
      ),
    );
    final feedback = Material(
      borderRadius: BorderRadius.circular(24),
      color: Theme.of(context).colorScheme.primaryContainer,
      child: SizedBox(
        width: 48,
        height: 48,
        child: Center(child: Text(letters)),
      ),
    );
    final touch =
        defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      child: DragTarget<String>(
        onWillAcceptWithDetails: (value) =>
            value.data != server.id && layout.order.contains(value.data),
        onAcceptWithDetails: (value) => _run(
          () => c.communities.saveLayout(
            c.communities.layout.move(
              value.data,
              folder: c.communities.layout.folderFor(server.id),
              before: server.id,
            ),
          ),
        ),
        builder: (_, values, _) => AnimatedContainer(
          key: ValueKey('server:${server.id}'),
          duration: MotionTokens.duration(context, MotionTokens.quick),
          decoration: BoxDecoration(
            border: Border(
              top: BorderSide(
                width: values.isEmpty ? 0 : 3,
                color: Theme.of(context).colorScheme.primary,
              ),
            ),
          ),
          child: touch
              ? LongPressDraggable<String>(
                  data: server.id,
                  feedback: feedback,
                  childWhenDragging: Opacity(opacity: .35, child: tile),
                  child: tile,
                )
              : Draggable<String>(
                  data: server.id,
                  feedback: feedback,
                  childWhenDragging: Opacity(opacity: .35, child: tile),
                  child: tile,
                ),
        ),
      ),
    );
  }

  Future<void> _folderName([String? id]) async {
    final name = await _input(
      id == null ? 'Create server folder' : 'Rename server folder',
      label: 'Folder name (up to 48 characters)',
    );
    if (name == null || !mounted) return;
    await _run(
      () => c.communities.saveLayout(
        c.communities.layout.folder(id ?? randomId(), name.trim()),
      ),
    );
  }

  Future<void> _serverFolders() async {
    final layout = c.communities.layout;
    final result = await _showCommunityDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('My server folders'),
        children: [
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 24, vertical: 8),
            child: Text(
              'Drag servers to reorder them or drop them onto a folder. You can also choose a folder below.',
            ),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, 'create'),
            child: const Text('Create folder'),
          ),
          for (final folder in layout.folders.entries)
            ListTile(
              title: Text(folder.value.name),
              trailing: PopupMenuButton<String>(
                tooltip: 'Manage folder ${folder.value.name}',
                onSelected: (action) =>
                    Navigator.pop(ctx, '$action:${folder.key}'),
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'rename', child: Text('Rename')),
                  PopupMenuItem(value: 'remove', child: Text('Remove folder')),
                ],
              ),
            ),
          for (final server in c.communities.servers)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    server.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  DropdownButton<String?>(
                    isExpanded: true,
                    value: layout.folderFor(server.id),
                    items: [
                      const DropdownMenuItem<String?>(
                        value: null,
                        child: Text('Outside folders'),
                      ),
                      for (final folder in layout.folders.entries)
                        DropdownMenuItem(
                          value: folder.key,
                          child: Text(
                            folder.value.name,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: (value) {
                      Navigator.pop(ctx, 'move:${server.id}:${value ?? ''}');
                    },
                  ),
                ],
              ),
            ),
        ],
      ),
    );
    if (!mounted || result == null) return;
    if (result == 'create') {
      await _folderName();
    } else if (result.startsWith('rename:')) {
      await _folderName(result.substring(7));
    } else if (result.startsWith('remove:')) {
      await _run(
        () => c.communities.saveLayout(
          c.communities.layout.removeFolder(result.substring(7)),
        ),
      );
    } else if (result.startsWith('move:')) {
      final values = result.split(':');
      await _run(
        () => c.communities.saveLayout(
          c.communities.layout.move(
            values[1],
            folder: values[2].isEmpty ? null : values[2],
          ),
        ),
      );
    }
  }
}
