class ServerFolder {
  final String name;
  final List<String> servers;
  final bool collapsed;
  ServerFolder(this.name, Iterable<String> servers, {this.collapsed = false})
    : servers = List.unmodifiable(servers);
  Map<String, dynamic> toJson() => {
    'name': name,
    'servers': servers,
    'collapsed': collapsed,
  };
}

/// Personal navigation preferences only; never changes membership or authority.
class ServerLayout {
  final List<String> order;
  final Map<String, ServerFolder> folders;
  static final _id = RegExp(r'^[A-Za-z0-9_-]{24}$');
  ServerLayout({
    Iterable<String> order = const [],
    Map<String, ServerFolder> folders = const {},
  }) : order = List.unmodifiable(order),
       folders = Map.unmodifiable(folders) {
    final assigned = this.folders.values.expand((f) => f.servers).toList();
    if (this.order.length > 100 ||
        this.order.toSet().length != this.order.length ||
        this.order.any((v) => !_id.hasMatch(v)) ||
        this.folders.length > 100 ||
        this.folders.entries.any(
          (e) =>
              !_id.hasMatch(e.key) ||
              e.value.name.trim().isEmpty ||
              e.value.name.length > 48 ||
              RegExp(r'[\x00-\x1f]').hasMatch(e.value.name),
        ) ||
        assigned.length > 100 ||
        assigned.toSet().length != assigned.length ||
        assigned.any((v) => !this.order.contains(v))) {
      throw const FormatException('Invalid server folders');
    }
  }
  Map<String, dynamic> toJson() => {
    'order': order,
    'folders': folders.map((id, f) => MapEntry(id, f.toJson())),
  };
  factory ServerLayout.fromJson(dynamic value) {
    if (value == null) return ServerLayout();
    if (value is! Map ||
        value.length != 2 ||
        value['order'] is! List ||
        value['order'].any((id) => id is! String) ||
        value['folders'] is! Map) {
      throw const FormatException('Invalid server folders');
    }
    final folders = <String, ServerFolder>{};
    for (final entry in (value['folders'] as Map).entries) {
      final data = entry.value;
      if (entry.key is! String ||
          data is! Map ||
          data.length != 3 ||
          data['name'] is! String ||
          data['servers'] is! List ||
          data['servers'].any((v) => v is! String) ||
          data['collapsed'] is! bool) {
        throw const FormatException('Invalid server folder');
      }
      folders[entry.key] = ServerFolder(
        data['name'],
        List<String>.from(data['servers']),
        collapsed: data['collapsed'],
      );
    }
    return ServerLayout(
      order: List<String>.from(value['order']),
      folders: folders,
    );
  }
  String? folderFor(String server) => folders.entries
      .where((entry) => entry.value.servers.contains(server))
      .firstOrNull
      ?.key;
  ServerLayout synchronize(Iterable<String> current) {
    final ids = current.toSet();
    return ServerLayout(
      order: [
        ...order.where(ids.contains),
        ...ids.where((id) => !order.contains(id)),
      ],
      folders: {
        for (final f in folders.entries)
          f.key: ServerFolder(
            f.value.name,
            f.value.servers.where(ids.contains),
            collapsed: f.value.collapsed,
          ),
      },
    );
  }

  ServerLayout folder(String id, String name, {bool? collapsed}) =>
      ServerLayout(
        order: order,
        folders: {
          ...folders,
          id: ServerFolder(
            name,
            folders[id]?.servers ?? [],
            collapsed: collapsed ?? folders[id]?.collapsed ?? false,
          ),
        },
      );
  ServerLayout removeFolder(String id) =>
      ServerLayout(order: order, folders: Map.of(folders)..remove(id));
  ServerLayout move(String server, {String? folder, String? before}) {
    if (!order.contains(server) ||
        folder != null && !folders.containsKey(folder) ||
        before != null && !order.contains(before)) {
      throw const FormatException('Unknown server or folder');
    }
    final next = order.where((id) => id != server).toList();
    if (before == server) {
      next.insert(order.indexOf(server), server);
    } else if (before == null) {
      next.add(server);
    } else {
      next.insert(next.indexOf(before), server);
    }
    return ServerLayout(
      order: next,
      folders: {
        for (final f in folders.entries)
          f.key: ServerFolder(f.value.name, [
            ...f.value.servers.where((id) => id != server),
            if (f.key == folder) server,
          ], collapsed: f.value.collapsed),
      },
    );
  }
}
