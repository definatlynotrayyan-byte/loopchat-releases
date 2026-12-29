import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../core/communities.dart';
import '../core/expression_store.dart';
import '../core/server_expression.dart';
import '../platform/server_expressions.dart';
import 'expression_inspection.dart';
import 'expression_picker.dart';

class SelectedServerExpression {
  final ServerExpression asset;
  final Uint8List bytes;
  const SelectedServerExpression(this.asset, this.bytes);
}

Future<SelectedServerExpression?> showServerExpressionLibrary(
  BuildContext context, {
  required CommunityServer server,
  required ServerExpressions remote,
  required ExpressionStore library,
  bool canSend = false,
}) => showDialog<SelectedServerExpression>(
  context: context,
  builder: (_) => ServerExpressionLibrary(
    server: server,
    remote: remote,
    library: library,
    canSend: canSend,
  ),
);

class ServerExpressionLibrary extends StatefulWidget {
  final CommunityServer server;
  final ServerExpressions remote;
  final ExpressionStore library;
  final bool canSend;
  const ServerExpressionLibrary({
    super.key,
    required this.server,
    required this.remote,
    required this.library,
    this.canSend = false,
  });
  @override
  State<ServerExpressionLibrary> createState() =>
      _ServerExpressionLibraryState();
}

class _ServerExpressionLibraryState extends State<ServerExpressionLibrary> {
  ServerExpressionPage? _page;
  String? _error;
  String _query = '';
  bool _busy = false;
  bool _waitingDialog = false;
  double? _progress;
  final _search = TextEditingController();
  final _thumbnails = <String, Future<Uint8List?>>{};
  @override
  void initState() {
    super.initState();
    unawaited(_run(_refresh));
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _progress = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = error
              .toString()
              .replaceFirst('Bad state: ', '')
              .replaceFirst('FormatException: ', ''),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _progress = null;
          _waitingDialog = false;
        });
      }
    }
  }

  Future<void> _refresh() async {
    final value = await widget.remote.list(cancelled: () => !mounted);
    if (mounted) {
      setState(() {
        _page = value;
        _thumbnails.clear();
      });
    }
  }

  void _onProgress(double value) {
    if (mounted) setState(() => _progress = value);
  }

  Future<InspectedExpression> _inspect(
    Uint8List bytes,
    ServerExpression item,
  ) async {
    if (item.mime.startsWith('image/')) {
      return inspectExpression(bytes, item.filename, item.kind);
    }
    // Native media decoders require a file; this single temporary preview is
    // removed after inspection. The saved library and outgoing bytes are sealed.
    final dir = await Directory.systemTemp.createTemp(
      'loop-expression-inspect-',
    );
    try {
      final file = await File(
        '${dir.path}${Platform.pathSeparator}${item.filename}',
      ).writeAsBytes(bytes, flush: true);
      return await inspectExpression(
        bytes,
        item.filename,
        item.kind,
        source: file,
      );
    } finally {
      final absolute = dir.absolute.path,
          root = Directory.systemTemp.absolute.path;
      if (!absolute.startsWith('$root${Platform.pathSeparator}') ||
          !dir.path
              .split(Platform.pathSeparator)
              .last
              .startsWith('loop-expression-inspect-')) {
        throw StateError('Unexpected expression preview directory');
      }
      await dir.delete(recursive: true);
    }
  }

  Future<void> _save(ServerExpression item) async {
    final bytes = await widget.remote.download(
      item,
      save: true,
      cancelled: () => !mounted,
      progress: _onProgress,
    );
    final inspected = await _inspect(bytes, item);
    if (inspected.mime != item.mime) {
      throw const FormatException(
        'Expression media type does not match its contents',
      );
    }
    if (!mounted) return;
    final exists = widget.library.catalog.entries.values.any(
      (e) =>
          e.originServer == widget.server.id &&
          e.originAsset == item.id &&
          e.file.sha256 == item.sha256,
    );
    if (!exists) {
      await widget.library.import(
        bytes: bytes,
        name: item.name,
        mime: item.mime,
        kind: item.kind,
        keywords: item.keywords,
        thumbnail: inspected.thumbnail,
        favorite: true,
        originServer: widget.server.id,
        originName: widget.server.name,
        originAsset: item.id,
      );
    }
    if (mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(
            exists
                ? 'Already in Favorites'
                : 'Saved to Favorites for offline use',
          ),
        ),
      );
    }
  }

  Future<void> _use(ServerExpression item) async {
    final bytes = await widget.remote.download(
      item,
      save: false,
      cancelled: () => !mounted,
      progress: _onProgress,
    );
    final inspected = await _inspect(bytes, item);
    if (inspected.mime != item.mime) {
      throw const FormatException(
        'Expression media type does not match its contents',
      );
    }
    if (mounted) Navigator.pop(context, SelectedServerExpression(item, bytes));
  }

  Future<T?> _dialog<T>(WidgetBuilder builder) async {
    final route = DialogRoute<T>(context: context, builder: builder);
    setState(() => _waitingDialog = true);
    try {
      final result = await Navigator.of(context).push(route);
      await route.completed;
      return result;
    } finally {
      if (mounted) setState(() => _waitingDialog = false);
    }
  }

  Future<void> _edit(ServerExpression item) async {
    final name = TextEditingController(text: item.name),
        words = TextEditingController(text: item.keywords.join(', '));
    var exportable = item.exportable;
    try {
      final yes = await _dialog<bool>(
        (ctx) => StatefulBuilder(
          builder: (ctx, update) => AlertDialog(
            title: const Text('Edit server expression'),
            content: SizedBox(
              width: 400,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextField(
                      controller: name,
                      maxLength: 48,
                      decoration: const InputDecoration(labelText: 'Name'),
                    ),
                    TextField(
                      controller: words,
                      maxLength: 527,
                      decoration: const InputDecoration(
                        labelText: 'Keywords, separated by commas',
                      ),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Allow saved copies'),
                      value: exportable,
                      onChanged: (v) => update(() => exportable = v),
                    ),
                  ],
                ),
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
      if (yes != true || !mounted) return;
      await widget.remote.request('expression-edit', {
        'asset': item.id,
        'revision': _page!.revision,
        'name': name.text.trim(),
        'keywords': words.text
            .split(',')
            .map((v) => v.trim())
            .where((v) => v.isNotEmpty)
            .toList(),
        'exportable': exportable,
      });
      await _refresh();
    } finally {
      name.dispose();
      words.dispose();
    }
  }

  Future<void> _remove(ServerExpression item) async {
    final yes = await _dialog<bool>(
      (ctx) => AlertDialog(
        title: Text('Remove ${item.name}?'),
        content: const Text(
          'Remove this server asset and stop future downloads. Previously permitted saved copies remain on their owners’ devices.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    await widget.remote.request('expression-delete', {'asset': item.id});
    await _refresh();
  }

  Future<void> _upload() async {
    setState(() => _waitingDialog = true);
    final saved = await showExpressionLibrary(
      context,
      widget.library,
      actionLabel: 'Upload to server',
    );
    if (mounted) setState(() => _waitingDialog = false);
    if (saved == null || !mounted) return;
    await widget.remote.upload(
      widget.library,
      saved,
      cancelled: () => !mounted,
      progress: _onProgress,
    );
    await _refresh();
  }

  Future<void> _policy() async {
    final page = _page!;
    var save = page.canSave, all = page.policy['useRoles'] == null;
    final uploads = Set<String>.from(page.policy['uploadRoles']),
        uses = Set<String>.from(page.policy['useRoles'] ?? []);
    final okay = await _dialog<bool>(
      (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          title: const Text('Expression permissions'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Server managers can upload, rename and remove assets. These settings apply to other members.',
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Allow saved copies outside this server'),
                    value: save,
                    onChanged: (v) => update(() => save = v),
                  ),
                  const Text('Who can upload'),
                  for (final role in widget.server.roles.entries)
                    CheckboxListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(role.value['name']),
                      value: uploads.contains(role.key),
                      onChanged: (v) => update(
                        () => v == true
                            ? uploads.add(role.key)
                            : uploads.remove(role.key),
                      ),
                    ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Everyone can use the library'),
                    value: all,
                    onChanged: (v) => update(() => all = v),
                  ),
                  if (!all)
                    for (final role in widget.server.roles.entries)
                      CheckboxListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(role.value['name']),
                        value: uses.contains(role.key),
                        onChanged: (v) => update(
                          () => v == true
                              ? uses.add(role.key)
                              : uses.remove(role.key),
                        ),
                      ),
                  const Text(
                    'Server media is stored on LoopChat’s backend with access controls. Saved copies can be used globally; changing permission cannot erase copies already saved.',
                  ),
                ],
              ),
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
    if (okay != true || !mounted) return;
    await widget.remote.request('expression-policy', {
      'revision': page.revision,
      'uploadRoles': uploads.toList(),
      'useRoles': all ? null : uses.toList(),
      'allowSave': save,
    });
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final page = _page;
    final terms = _query.toLowerCase().trim().split(RegExp(r'\s+'));
    final items =
        page?.assets
            .where(
              (e) => terms.every(
                '${e.name} ${e.keywords.join(' ')}'.toLowerCase().contains,
              ),
            )
            .toList() ??
        [];
    return Dialog(
      insetPadding: const EdgeInsets.all(12),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640, maxHeight: 720),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: CustomScrollView(
            shrinkWrap: true,
            slivers: [
              SliverToBoxAdapter(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Expressions',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                              Text(
                                widget.server.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: 'Close',
                          onPressed: () => Navigator.pop(context),
                          icon: const Icon(Icons.close),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _search,
                      onChanged: (v) => setState(() => _query = v),
                      decoration: const InputDecoration(
                        isDense: true,
                        prefixIcon: Icon(Icons.search),
                        hintText: 'Search names and keywords',
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        if (page?.canUpload == true)
                          TextButton.icon(
                            onPressed: _busy ? null : () => _run(_upload),
                            icon: const Icon(Icons.add),
                            label: const Text('Add from my library'),
                          ),
                        if (page?.canManage == true)
                          TextButton.icon(
                            onPressed: _busy ? null : () => _run(_policy),
                            icon: const Icon(Icons.tune),
                            label: const Text('Permissions'),
                          ),
                        IconButton(
                          tooltip: 'Refresh library',
                          onPressed: _busy ? null : () => _run(_refresh),
                          icon: const Icon(Icons.refresh),
                        ),
                      ],
                    ),
                    if (_busy && !_waitingDialog)
                      LinearProgressIndicator(value: _progress),
                    if (_error != null)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Text(
                          _error!,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ),
                    if (page != null)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          '${(page.used / 1048576).toStringAsFixed(1)} / ${(page.budget / 1048576).round()} MB server storage',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                    const SizedBox(height: 8),
                  ],
                ),
              ),
              if (items.isEmpty)
                const SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: Text(
                      'No expressions here yet. Add one from your saved library.',
                    ),
                  ),
                )
              else
                SliverList(
                  delegate: SliverChildBuilderDelegate((context, i) {
                    final item = items[i];
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            width: 48,
                            height: 48,
                            child: FutureBuilder<Uint8List?>(
                              future: _thumbnails.putIfAbsent(
                                item.id,
                                () => widget.remote.thumbnail(item.id),
                              ),
                              builder: (context, snapshot) => snapshot.hasData
                                  ? Image.memory(
                                      snapshot.data!,
                                      cacheWidth: 96,
                                      cacheHeight: 96,
                                      fit: BoxFit.contain,
                                      errorBuilder: (_, _, _) => const Icon(
                                        Icons.broken_image_outlined,
                                      ),
                                    )
                                  : Icon(
                                      item.mime.startsWith('audio/')
                                          ? Icons.graphic_eq
                                          : item.mime.startsWith('video/')
                                          ? Icons.movie_outlined
                                          : Icons.emoji_emotions_outlined,
                                    ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  item.name,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                Text(
                                  '${item.kind.name} · ${(item.bytes / 1024).round()} KB${item.ready ? '' : ' · Incomplete upload'}',
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                                Wrap(
                                  spacing: 4,
                                  children: [
                                    if (widget.canSend && item.ready)
                                      TextButton(
                                        onPressed: _busy
                                            ? null
                                            : () => _run(() => _use(item)),
                                        child: const Text('Use here'),
                                      ),
                                    if (page!.canSave &&
                                        item.exportable &&
                                        item.ready)
                                      TextButton(
                                        onPressed: _busy
                                            ? null
                                            : () => _run(() => _save(item)),
                                        child: const Text('Save to Favorites'),
                                      ),
                                    if (page.canManage)
                                      PopupMenuButton<String>(
                                        tooltip: 'Manage ${item.name}',
                                        enabled: !_busy,
                                        onSelected: (v) => _run(
                                          () => v == 'edit'
                                              ? _edit(item)
                                              : _remove(item),
                                        ),
                                        itemBuilder: (_) => [
                                          const PopupMenuItem(
                                            value: 'edit',
                                            child: Text('Rename & sharing'),
                                          ),
                                          const PopupMenuItem(
                                            value: 'remove',
                                            child: Text('Remove'),
                                          ),
                                        ],
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    );
                  }, childCount: items.length),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
