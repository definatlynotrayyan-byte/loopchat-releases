import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:video_player/video_player.dart';
import '../core/expression_store.dart';
import '../core/expressions.dart';
import '../core/profile.dart';
import 'expression_inspection.dart';
import 'file_image_preview.dart';
import 'expression_creator.dart';

Future<SavedExpression?> showExpressionLibrary(
  BuildContext context,
  ExpressionStore library, {
  ExpressionKind? kind,
  bool canSend = true,
  String actionLabel = 'Send',
  Map<String, String> serverNames = const {},
}) => showDialog<SavedExpression>(
  context: context,
  builder: (_) => ExpressionPicker(
    library: library,
    initialKind: kind,
    canSend: canSend,
    actionLabel: actionLabel,
    serverNames: serverNames,
  ),
);

class ExpressionPicker extends StatefulWidget {
  final ExpressionStore library;
  final ExpressionKind? initialKind;
  final bool canSend;
  final String actionLabel;
  final Map<String, String> serverNames;
  final Future<XFile?> Function()? pickFile;
  const ExpressionPicker({
    super.key,
    required this.library,
    this.initialKind,
    this.canSend = true,
    this.actionLabel = 'Send',
    this.serverNames = const {},
    this.pickFile,
  });
  @override
  State<ExpressionPicker> createState() => _ExpressionPickerState();
}

class _ExpressionPickerState extends State<ExpressionPicker> {
  final _search = TextEditingController();
  late ExpressionKind? _kind = widget.initialKind;
  String _tab = 'Downloaded', _query = '';
  String? _origin, _error, _pack;
  bool _busy = false;
  Timer? _debounce;
  ExpressionStore get library => widget.library;
  bool get _hasLegacy =>
      library.store.gifs.imported.isNotEmpty ||
      library.store.stickers.packs.isNotEmpty;
  Future<void> _copyLegacy() => _action(() async {
    final items = <(MediaAsset, ExpressionKind, bool)>[
      for (final asset in library.store.gifs.imported.values)
        (
          asset,
          ExpressionKind.gif,
          library.store.gifs.favorites.contains(asset.id),
        ),
      for (final pack in library.store.stickers.packs.values)
        for (final asset in pack.stickers)
          (
            asset,
            ExpressionKind.sticker,
            library.store.stickers.favorites.contains(asset.id),
          ),
    ];
    for (final (asset, kind, favorite) in items) {
      if (!mounted) break;
      if (library.catalog.entries.values.any(
        (item) => item.file.sha256 == asset.id && item.kind == kind,
      )) {
        continue;
      }
      final inspected = await inspectExpression(asset.bytes, asset.name, kind);
      await library.import(
        bytes: asset.bytes,
        name: asset.name.substring(0, math.min(48, asset.name.length)),
        mime: inspected.mime,
        kind: kind,
        thumbnail: inspected.thumbnail,
        favorite: favorite,
      );
      if (mounted) setState(() {});
    }
  });
  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  Future<void> _action(Future<void> Function() run) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await run();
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
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<(String, List<String>)?> _details(
    String title,
    String current,
    List<String> words,
  ) async {
    final name = TextEditingController(text: current),
        keywords = TextEditingController(text: words.join(', '));
    final route = DialogRoute<(String, List<String>)>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: name,
                maxLength: 48,
                autofocus: true,
                decoration: const InputDecoration(labelText: 'Name'),
              ),
              TextField(
                controller: keywords,
                maxLength: 527,
                decoration: const InputDecoration(
                  labelText: 'Keywords, separated by commas',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              if (name.text.trim().isEmpty) return;
              Navigator.pop(ctx, (
                name.text.trim(),
                keywords.text
                    .split(',')
                    .map((s) => s.trim())
                    .where((s) => s.isNotEmpty)
                    .toSet()
                    .toList(),
              ));
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
    final result = await Navigator.of(context).push(route);
    await route.completed;
    name.dispose();
    keywords.dispose();
    return result;
  }

  Future<void> _import() => _action(() async {
    var kind = _kind ?? ExpressionKind.sticker;
    final file =
        await (widget.pickFile?.call() ??
            openFile(
              acceptedTypeGroups: [
                XTypeGroup(
                  label: 'Expression media',
                  extensions: kind == ExpressionKind.clip
                      ? ['mp4', 'webm']
                      : kind == ExpressionKind.sound
                      ? ['mp3', 'm4a', 'ogg', 'wav']
                      : ['png', 'jpg', 'jpeg', 'webp', 'gif'],
                  uniformTypeIdentifiers: kind == ExpressionKind.clip
                      ? ['public.mpeg-4', 'org.webmproject.webm']
                      : kind == ExpressionKind.sound
                      ? [
                          'public.mp3',
                          'public.mpeg-4-audio',
                          'org.xiph.ogg-audio',
                          'com.microsoft.waveform-audio',
                        ]
                      : [
                          'public.png',
                          'public.jpeg',
                          'org.webmproject.webp',
                          'com.compuserve.gif',
                        ],
                ),
              ],
            ));
    if (file == null || !mounted) return;
    if (await file.length() >
        (kind == ExpressionKind.clip ? 64 : 8) * 1024 * 1024) {
      throw const FormatException('Choose media up to 8 MB.');
    }
    var bytes = kind == ExpressionKind.clip
        ? Uint8List(0)
        : await file.readAsBytes();
    var filename = file.name;
    if (kind != ExpressionKind.sound) {
      double duration = 8;
      final video = kind == ExpressionKind.clip;
      if (video) {
        final player = VideoPlayerController.file(File(file.path));
        try {
          await player.initialize().timeout(const Duration(seconds: 12));
          duration = player.value.duration.inMilliseconds / 1000;
          if (duration <= 0 || duration > 300) {
            throw const FormatException(
              'Choose a video up to five minutes long',
            );
          }
        } finally {
          await player.dispose();
        }
      }
      if (!video) await inspectExpression(bytes, filename, kind);
      if (!mounted) return;
      final edited = await showExpressionCreator(
        context,
        bytes,
        videoPath: video ? file.path : null,
        duration: duration,
      );
      if (edited == null || !mounted) return;
      bytes = edited;
      final gif = bytes.length > 6 && bytes[0] == 71 && bytes[1] == 73;
      filename = gif ? 'expression.gif' : 'expression.png';
      if (video || kind == ExpressionKind.gif && !gif) {
        kind = gif ? ExpressionKind.gif : ExpressionKind.sticker;
      }
    }
    final inspected = await inspectExpression(
      bytes,
      filename,
      kind,
      source: kind == ExpressionKind.sound ? File(file.path) : null,
    );
    if (!mounted) return;
    final details = await _details(
      'Save ${kind.name}',
      file.name
          .replaceFirst(RegExp(r'\.[^.]+$'), '')
          .substring(
            0,
            math.min(
              48,
              file.name.replaceFirst(RegExp(r'\.[^.]+$'), '').length,
            ),
          ),
      const [],
    );
    if (details == null || !mounted) return;
    await library.import(
      bytes: bytes,
      name: details.$1,
      keywords: details.$2,
      mime: inspected.mime,
      kind: kind,
      thumbnail: inspected.thumbnail,
    );
    if (mounted) {
      setState(() {
        _tab = 'Downloaded';
        _origin = null;
      });
    }
  });

  Future<void> _storage() async {
    final catalog = library.catalog;
    final value = await showDialog<int>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(
          '${(catalog.usedBytes / 1048576).toStringAsFixed(1)} MB saved on this device',
        ),
        children: [
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text(
              'Explicitly saved media stays until you remove it. Account backups contain its metadata, not the downloaded media bytes.',
            ),
          ),
          for (final mb in [16, 32, 64, 128, 256, 512])
            ListTile(
              title: Text('$mb MB library budget'),
              leading: Icon(
                catalog.budget == mb * 1048576
                    ? Icons.radio_button_checked
                    : Icons.radio_button_unchecked,
              ),
              onTap: catalog.usedBytes <= mb * 1048576
                  ? () => Navigator.pop(ctx, mb * 1048576)
                  : null,
            ),
        ],
      ),
    );
    if (value != null && mounted) await _action(() => library.setBudget(value));
  }

  Future<void> _menu(SavedExpression item, String action) async {
    if (action == 'rename') {
      final result = await _details(
        'Edit expression',
        item.name,
        item.keywords,
      );
      if (result != null && mounted) {
        await _action(
          () => library.edit(item.id, name: result.$1, keywords: result.$2),
        );
      }
    } else if (action == 'pack') {
      final result = await _details(
        'Sound pack',
        item.pack ?? 'My sounds',
        const [],
      );
      if (result != null && mounted) {
        await _action(() => library.edit(item.id, pack: result.$1));
      }
    } else if (action == 'remove') {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Remove ${item.name}?'),
          content: const Text(
            'This removes the saved copy from this device. Messages you already sent stay in their conversations.',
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
      if (confirm == true && mounted) {
        await _action(() => library.remove(item.id));
      }
    } else {
      await _action(() => library.edit(item.id, favorite: !item.favorite));
    }
  }

  Future<void> _preview(SavedExpression item) async {
    final send = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(item.name),
        content: SizedBox(
          width: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (item.mime.startsWith('image/'))
                FileImagePreview(
                  file: item.file,
                  animate: true,
                  load: (file, active) => library.cache.bytes(file),
                )
              else
                _ExpressionPlayback(library: library, expression: item),
              const SizedBox(height: 8),
              Text(
                '${(item.file.bytes / 1024).toStringAsFixed(0)} KB · Saved on this device',
                style: Theme.of(ctx).textTheme.bodySmall,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Close'),
          ),
          if (widget.canSend)
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(widget.actionLabel),
            ),
        ],
      ),
    );
    if (send == true &&
        mounted &&
        library.catalog.entries.containsKey(item.id)) {
      Navigator.pop(context, library.catalog.entries[item.id]);
    }
  }

  @override
  Widget build(BuildContext context) {
    final catalog = library.catalog;
    if (_pack != null && !catalog.entries.values.any((e) => e.pack == _pack)) {
      _pack = null;
    }
    final items = catalog.search(
      _query,
      favorites: _tab == 'Favorites',
      recent: _tab == 'Recent',
      kind: _kind,
      origin: _origin,
      pack: _pack,
    );
    final origins = {
      for (final item in catalog.entries.values)
        if (item.originServer != null)
          item.originServer!:
              widget.serverNames[item.originServer] ??
              '${item.originName ?? 'Former server'} (saved copy)',
    };
    return Dialog(
      insetPadding: const EdgeInsets.all(12),
      child: SizedBox(
        width: 640,
        height: math.min(650, MediaQuery.sizeOf(context).height * .84),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Expressions',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Saved-media storage',
                    onPressed: _busy ? null : _storage,
                    icon: const Icon(Icons.storage_outlined),
                  ),
                  IconButton(
                    tooltip: 'Close expressions',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              TextField(
                controller: _search,
                maxLength: 120,
                decoration: const InputDecoration(
                  hintText: 'Search names, keywords or server',
                  counterText: '',
                  prefixIcon: Icon(Icons.search),
                ),
                onChanged: (value) {
                  _debounce?.cancel();
                  _debounce = Timer(const Duration(milliseconds: 120), () {
                    if (mounted) setState(() => _query = value);
                  });
                },
              ),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final tab in ['Downloaded', 'Favorites', 'Recent'])
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          label: Text(tab),
                          selected: _tab == tab,
                          onSelected: (_) => setState(() => _tab = tab),
                        ),
                      ),
                  ],
                ),
              ),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    ChoiceChip(
                      label: const Text('All'),
                      selected: _kind == null,
                      onSelected: (_) => setState(() => _kind = null),
                    ),
                    for (final kind in ExpressionKind.values)
                      Padding(
                        padding: const EdgeInsets.only(left: 6),
                        child: ChoiceChip(
                          label: Text(
                            kind.name == 'gif' ? 'GIFs' : '${kind.name}s',
                          ),
                          selected: _kind == kind,
                          onSelected: (_) => setState(() => _kind = kind),
                        ),
                      ),
                  ],
                ),
              ),
              if (_kind == ExpressionKind.sound)
                DropdownButton<String?>(
                  isExpanded: true,
                  value: _pack,
                  hint: const Text('All sound packs'),
                  items: [
                    const DropdownMenuItem<String?>(
                      value: null,
                      child: Text('All sound packs'),
                    ),
                    for (final pack
                        in catalog.entries.values
                            .where(
                              (e) =>
                                  e.kind == ExpressionKind.sound &&
                                  e.pack != null,
                            )
                            .map((e) => e.pack!)
                            .toSet()
                            .toList()
                          ..sort())
                      DropdownMenuItem(value: pack, child: Text(pack)),
                  ],
                  onChanged: (v) => setState(() => _pack = v),
                ),
              if (origins.isNotEmpty)
                DropdownButton<String?>(
                  isExpanded: true,
                  value: _origin,
                  items: [
                    const DropdownMenuItem<String?>(
                      value: null,
                      child: Text('All origins'),
                    ),
                    for (final origin in origins.entries)
                      DropdownMenuItem(
                        value: origin.key,
                        child: Text(
                          origin.value,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: (value) => setState(() => _origin = value),
                ),
              if (_error != null)
                Text(
                  _error!,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              if (_busy) const LinearProgressIndicator(),
              if (_hasLegacy)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: _busy ? null : _copyLegacy,
                    icon: const Icon(Icons.library_add_outlined, size: 18),
                    label: const Text('Copy old GIFs & stickers'),
                  ),
                ),
              Expanded(
                child: items.isEmpty
                    ? Center(
                        child: Text(
                          _query.isNotEmpty
                              ? 'No saved expressions match.'
                              : 'Import an expression to use it in any chat.\nSaved media works offline.',
                          textAlign: TextAlign.center,
                        ),
                      )
                    : GridView.builder(
                        scrollCacheExtent: const ScrollCacheExtent.pixels(0),
                        gridDelegate:
                            const SliverGridDelegateWithMaxCrossAxisExtent(
                              maxCrossAxisExtent: 155,
                              mainAxisExtent: 154,
                              crossAxisSpacing: 8,
                              mainAxisSpacing: 8,
                            ),
                        itemCount: items.length,
                        itemBuilder: (ctx, i) {
                          final item = items[i];
                          return Card(
                            clipBehavior: Clip.antiAlias,
                            child: Column(
                              children: [
                                Expanded(
                                  child: InkWell(
                                    onTap: _busy ? null : () => _preview(item),
                                    child: SizedBox.expand(
                                      child: _ExpressionThumbnail(
                                        key: ValueKey(item.id),
                                        library: library,
                                        item: item,
                                      ),
                                    ),
                                  ),
                                ),
                                Row(
                                  children: [
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        item.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    if (item.favorite)
                                      const Icon(Icons.star, size: 14),
                                    PopupMenuButton<String>(
                                      tooltip: 'Manage ${item.name}',
                                      onSelected: (action) =>
                                          _menu(item, action),
                                      itemBuilder: (_) => [
                                        PopupMenuItem(
                                          value: 'favorite',
                                          child: Text(
                                            item.favorite
                                                ? 'Unfavorite'
                                                : 'Favorite',
                                          ),
                                        ),
                                        const PopupMenuItem(
                                          value: 'rename',
                                          child: Text('Rename & keywords'),
                                        ),
                                        if (item.kind == ExpressionKind.sound)
                                          const PopupMenuItem(
                                            value: 'pack',
                                            child: Text('Move to sound pack'),
                                          ),
                                        const PopupMenuItem(
                                          value: 'remove',
                                          child: Text('Remove saved copy'),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                                if (item.originServer != null)
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                    ),
                                    child: Text(
                                      origins[item.originServer]!,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: Theme.of(
                                        context,
                                      ).textTheme.labelSmall,
                                    ),
                                  ),
                              ],
                            ),
                          );
                        },
                      ),
              ),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '${catalog.entries.length} saved · ${(catalog.usedBytes / 1048576).toStringAsFixed(1)} MB',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelSmall,
                    ),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: _busy ? null : _import,
                    icon: const Icon(Icons.add),
                    label: const Text('Import'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ExpressionThumbnail extends StatefulWidget {
  final ExpressionStore library;
  final SavedExpression item;
  const _ExpressionThumbnail({
    super.key,
    required this.library,
    required this.item,
  });
  @override
  State<_ExpressionThumbnail> createState() => _ExpressionThumbnailState();
}

class _ExpressionThumbnailState extends State<_ExpressionThumbnail> {
  late final Future<Uint8List>? bytes = widget.item.thumbnail == null
      ? null
      : widget.library.preview(widget.item.id);
  @override
  Widget build(BuildContext context) => bytes == null
      ? Icon(
          widget.item.kind == ExpressionKind.sound
              ? Icons.volume_up_outlined
              : Icons.movie_outlined,
          size: 36,
        )
      : FutureBuilder<Uint8List>(
          future: bytes,
          builder: (_, value) => value.hasData
              ? Padding(
                  padding: const EdgeInsets.all(8),
                  child: Image.memory(
                    value.data!,
                    cacheWidth: 96,
                    fit: BoxFit.contain,
                    errorBuilder: (_, _, _) =>
                        const Icon(Icons.broken_image_outlined),
                  ),
                )
              : Icon(
                  value.hasError
                      ? Icons.broken_image_outlined
                      : Icons.image_outlined,
                ),
        );
}

class _ExpressionPlayback extends StatefulWidget {
  final ExpressionStore library;
  final SavedExpression expression;
  const _ExpressionPlayback({required this.library, required this.expression});
  @override
  State<_ExpressionPlayback> createState() => _ExpressionPlaybackState();
}

class _ExpressionPlaybackState extends State<_ExpressionPlayback> {
  VideoPlayerController? _player;
  File? _temporary;
  String? _error;
  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    File? file;
    VideoPlayerController? player;
    try {
      final root = await widget.library.cache.root();
      await root.create(recursive: true);
      final temp = await Directory(
        '${root.path}${Platform.pathSeparator}playback',
      ).create(recursive: true);
      file = File(
        '${temp.path}${Platform.pathSeparator}${widget.expression.id}.${widget.expression.file.name.split('.').last}',
      );
      await widget.library.cache.save(widget.expression.file, file);
      player = VideoPlayerController.file(file);
      await player.initialize().timeout(const Duration(seconds: 12));
      if (!mounted) {
        await player.dispose();
        await file.delete();
        return;
      }
      await player.setLooping(widget.expression.kind == ExpressionKind.clip);
      setState(() {
        _temporary = file;
        _player = player;
      });
    } catch (error) {
      await player?.dispose();
      if (file != null && await file.exists()) await file.delete();
      if (mounted) setState(() => _error = 'Couldn’t play saved media.');
    }
  }

  @override
  void dispose() {
    final player = _player, temporary = _temporary;
    unawaited(() async {
      await player?.dispose();
      if (temporary != null && await temporary.exists()) {
        await temporary.delete();
      }
    }());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final player = _player;
    if (_error != null) return Text(_error!);
    if (player == null) {
      return const SizedBox(
        height: 100,
        child: Center(child: CircularProgressIndicator()),
      );
    }
    return ValueListenableBuilder<VideoPlayerValue>(
      valueListenable: player,
      builder: (_, value, _) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.expression.kind == ExpressionKind.clip)
            AspectRatio(
              aspectRatio: value.aspectRatio,
              child: VideoPlayer(player),
            ),
          IconButton(
            tooltip: value.isPlaying ? 'Pause preview' : 'Play preview',
            onPressed: () => value.isPlaying ? player.pause() : player.play(),
            icon: Icon(value.isPlaying ? Icons.pause : Icons.play_arrow),
          ),
        ],
      ),
    );
  }
}
