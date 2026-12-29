import 'dart:async';
import 'dart:math' as math;
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import '../controller.dart';
import '../core/gifs.dart';
import '../core/profile.dart';
import '../platform/gif_catalog.dart';
import 'profile_widgets.dart';
import 'chat_media.dart';
import '../core/expressions.dart';
import 'expression_picker.dart';

class GifSelection {
  final MediaAsset? asset;
  final GifBookmark? bookmark;
  final SavedExpression? expression;
  GifSelection.local(this.asset) : bookmark = null, expression = null;
  GifSelection.online(this.bookmark) : asset = null, expression = null;
  GifSelection.saved(this.expression) : asset = null, bookmark = null;
}

class GifPicker extends StatefulWidget {
  final LoopController controller;
  final GifCatalog? catalog;
  final bool canSend;
  final bool embedded;
  final Future<MediaAsset?> Function()? importFile;
  const GifPicker({
    super.key,
    required this.controller,
    this.catalog,
    this.canSend = true,
    this.embedded = false,
    this.importFile,
  });
  @override
  State<GifPicker> createState() => _GifPickerState();
}

class _GifPickerState extends State<GifPicker> {
  late final GifCatalog _catalog = widget.catalog ?? GifCatalog();
  final _search = TextEditingController();
  String _tab = 'Search', _query = '', _next = '';
  List<CatalogGif> _results = [];
  String? _error;
  bool _busy = false;
  int _generation = 0;
  Timer? _debounce;
  @override
  void initState() {
    super.initState();
    if (_catalog.configured) _load();
  }

  @override
  void dispose() {
    _generation++;
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  Future<void> _action(Future<void> Function() action) async {
    try {
      await action();
    } catch (e) {
      if (mounted) {
        setState(() => _error = e.toString().replaceFirst('Bad state: ', ''));
      }
    }
  }

  Future<void> _import() => _action(() async {
    MediaAsset? asset;
    if (widget.importFile != null) {
      asset = await widget.importFile!();
    } else {
      final file = await openFile(
        acceptedTypeGroups: [
          const XTypeGroup(
            label: 'GIF images',
            extensions: ['gif'],
            mimeTypes: ['image/gif'],
            uniformTypeIdentifiers: ['com.compuserve.gif'],
          ),
        ],
      );
      if (file == null) return;
      if (await file.length() > MediaAsset.maxBytes) {
        throw const FormatException('Choose a GIF smaller than 2 MB.');
      }
      asset = MediaAsset(file.name, await file.readAsBytes());
    }
    if (asset == null) return;
    if (asset.mime != 'image/gif') {
      throw const FormatException('Choose a GIF image.');
    }
    await inspectImage(asset);
    await widget.controller.importGif(asset);
    if (mounted) {
      setState(() {
        _tab = 'My GIFs';
        _error = null;
      });
    }
  });
  Future<void> _load({bool more = false}) async {
    final generation = ++_generation;
    final query = _search.text;
    setState(() {
      _busy = true;
      _error = null;
      if (!more) _results = [];
    });
    try {
      final page = await _catalog.search(query, next: more ? _next : '');
      if (!mounted || generation != _generation) return;
      setState(() {
        _query = query;
        _next = page.next;
        _results = more ? [..._results, ...page.items] : page.items;
      });
    } catch (error) {
      if (mounted && generation == _generation) {
        setState(
          () => _error = error is GifRateLimitException
              ? error.toString()
              : 'Couldn’t load GIFs. Try again with internet.',
        );
      }
    } finally {
      if (mounted && generation == _generation) setState(() => _busy = false);
    }
  }

  Widget _empty(IconData icon, String title, String detail) => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 42),
          const SizedBox(height: 12),
          Text(title, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          Text(detail, textAlign: TextAlign.center),
        ],
      ),
    ),
  );
  Widget _local(MediaAsset asset) {
    final favorite = widget.controller.store.gifs.favorites.contains(asset.id);
    return _tile(
      asset.name,
      InlineMedia(
        key: ValueKey('local-${asset.id}'),
        asset: asset,
        thumbnailPixels: 180,
      ),
      favorite,
      () => _action(() => widget.controller.favoriteGif(asset)),
      widget.canSend
          ? () => Navigator.pop(context, GifSelection.local(asset))
          : null,
    );
  }

  Widget _online(GifBookmark bookmark, {CatalogGif? result}) => _tile(
    bookmark.title,
    RemoteGifPreview(
      key: ValueKey('online-${bookmark.id}'),
      catalog: _catalog,
      bookmark: bookmark,
      result: result,
    ),
    widget.controller.store.gifs.onlineFavorites.containsKey(bookmark.id),
    () => _action(() => widget.controller.favoriteOnlineGif(bookmark)),
    widget.canSend && _catalog.configured
        ? () {
            // Delivery is independent of analytics. A tracking failure cannot lose a message.
            unawaited(
              _catalog
                  .registerShare(bookmark, _query)
                  .catchError((Object _) {}),
            );
            Navigator.pop(context, GifSelection.online(bookmark));
          }
        : null,
  );
  Widget _tile(
    String title,
    Widget image,
    bool favorite,
    VoidCallback star,
    VoidCallback? send,
  ) => Card(
    clipBehavior: Clip.antiAlias,
    child: Column(
      children: [
        Expanded(
          child: GestureDetector(
            onTap: send,
            child: SizedBox.expand(child: image),
          ),
        ),
        Row(
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(left: 8),
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
            IconButton(
              tooltip: favorite
                  ? 'Remove GIF from Favorites'
                  : 'Add GIF to Favorites',
              visualDensity: VisualDensity.compact,
              onPressed: star,
              icon: Icon(
                favorite ? Icons.star_rounded : Icons.star_border_rounded,
              ),
            ),
            if (widget.canSend)
              IconButton(
                tooltip: 'Send GIF',
                visualDensity: VisualDensity.compact,
                onPressed: send,
                icon: const Icon(Icons.send_rounded, size: 19),
              ),
          ],
        ),
      ],
    ),
  );
  Widget _grid(List<Widget> tiles, double width) => GridView.count(
    crossAxisCount: width < 410 ? 2 : 3,
    childAspectRatio: .98,
    mainAxisSpacing: 5,
    crossAxisSpacing: 5,
    children: tiles,
  );
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.controller,
    builder: (_, _) => widget.embedded
        ? _content(context)
        : Dialog(
            insetPadding: const EdgeInsets.all(12),
            child: _content(context),
          ),
  );

  Widget _content(BuildContext context) => SizedBox(
    width: 620,
    height: math.min(650, MediaQuery.sizeOf(context).height - 32),
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        children: [
          Row(
            children: [
              const Icon(Icons.gif_box_outlined),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'GIFs',
                  style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
                ),
              ),
              IconButton(
                tooltip: 'Close GIFs',
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close),
              ),
            ],
          ),
          TextButton.icon(
            onPressed: () async {
              final selected = await showExpressionLibrary(
                context,
                widget.controller.expressions,
                kind: ExpressionKind.gif,
                canSend: widget.canSend,
                serverNames: {
                  for (final server in widget.controller.communities.servers)
                    server.id: server.name,
                },
              );
              if (selected != null && context.mounted) {
                Navigator.pop(context, GifSelection.saved(selected));
              }
            },
            icon: const Icon(Icons.download_done_outlined),
            label: const Text(
              'Downloaded expressions · GIFs, emoji, clips & sounds',
            ),
          ),
          Row(
            children: [
              for (final tab in ['Search', 'Favorites', 'My GIFs'])
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 2),
                    child: TextButton(
                      onPressed: () {
                        _debounce?.cancel();
                        _generation++;
                        setState(() {
                          _tab = tab;
                          _error = null;
                          _busy = false;
                        });
                        if (tab == 'Search' &&
                            _catalog.configured &&
                            _results.isEmpty &&
                            !_busy) {
                          _load();
                        }
                      },
                      style: TextButton.styleFrom(
                        backgroundColor: _tab == tab
                            ? Theme.of(context).colorScheme.primaryContainer
                            : null,
                      ),
                      child: Text(tab, maxLines: 1),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          if (_tab == 'Search' && _catalog.configured)
            TextField(
              controller: _search,
              maxLength: 120,
              decoration: InputDecoration(
                hintText: 'Search GIFs',
                counterText: '',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: IconButton(
                  tooltip: 'Search GIFs',
                  onPressed: () => _load(),
                  icon: const Icon(Icons.arrow_forward),
                ),
              ),
              onSubmitted: (_) => _load(),
              onChanged: (_) {
                _debounce?.cancel();
                _generation++; // Invalidate in-flight old searches immediately.
                _debounce = Timer(
                  const Duration(milliseconds: 500),
                  () => _load(),
                );
              },
            ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.all(6),
              child: Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          if (_busy) const LinearProgressIndicator(),
          Expanded(
            child: LayoutBuilder(
              builder: (_, size) {
                final library = widget.controller.store.gifs;
                if (_tab == 'Search') {
                  if (!_catalog.configured) {
                    return _empty(
                      Icons.public_off,
                      'Online GIF search unavailable in this build',
                      'Use Favorites or My GIFs for saved offline GIFs.',
                    );
                  }
                  if (_results.isEmpty) {
                    return _empty(
                      Icons.search,
                      _busy ? 'Loading GIFs' : 'No GIFs found',
                      'Try another search.',
                    );
                  }
                  return _grid(
                    _results
                        .map((g) => _online(g.bookmark, result: g))
                        .toList(),
                    size.maxWidth,
                  );
                }
                if (_tab == 'My GIFs') {
                  if (library.imported.isEmpty) {
                    return _empty(
                      Icons.gif_box_outlined,
                      'Bring your own GIFs',
                      'Import GIF files up to 2 MB. They stay encrypted on this device.',
                    );
                  }
                  return _grid(
                    library.imported.values.map(_local).toList(),
                    size.maxWidth,
                  );
                }
                final local = library.favorites
                    .map((id) => library.imported[id]!)
                    .toList();
                if (local.isEmpty && library.onlineFavorites.isEmpty) {
                  return _empty(
                    Icons.star_border_rounded,
                    'Your favorite GIFs',
                    'Tap the star on a GIF to keep it here.',
                  );
                }
                // Keep imported files and KLIPY content in separate provider sections.
                final columns = size.maxWidth < 410 ? 2 : 3;
                return CustomScrollView(
                  slivers: [
                    if (local.isNotEmpty) ...[
                      const SliverToBoxAdapter(
                        child: Text('Saved on this device'),
                      ),
                      SliverGrid.builder(
                        itemCount: local.length,
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: columns,
                          childAspectRatio: .98,
                        ),
                        itemBuilder: (_, index) => _local(local[index]),
                      ),
                    ],
                    if (library.onlineFavorites.isNotEmpty) ...[
                      const SliverToBoxAdapter(
                        child: Text('Powered by KLIPY - Needs internet'),
                      ),
                      SliverGrid.builder(
                        itemCount: library.onlineFavorites.length,
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: columns,
                          childAspectRatio: .98,
                        ),
                        itemBuilder: (_, index) => _online(
                          library.onlineFavorites.values.elementAt(index),
                        ),
                      ),
                    ],
                  ],
                );
              },
            ),
          ),
          if (_tab == 'Search' && _catalog.configured)
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'Powered by KLIPY',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
                if (_next.isNotEmpty && _results.length < 60)
                  TextButton(
                    onPressed: _busy ? null : () => _load(more: true),
                    child: const Text('More GIFs'),
                  ),
              ],
            ),
          if (_tab != 'Search')
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: _import,
                icon: const Icon(Icons.add),
                label: const Text('Import GIF'),
              ),
            ),
        ],
      ),
    ),
  );
}

class RemoteGifPreview extends StatefulWidget {
  final GifCatalog catalog;
  final GifBookmark bookmark;
  final CatalogGif? result;
  final bool requireTap;
  final bool chatLayout;
  const RemoteGifPreview({
    super.key,
    required this.catalog,
    required this.bookmark,
    this.result,
    this.requireTap = false,
    this.chatLayout = false,
  });
  @override
  State<RemoteGifPreview> createState() => _RemoteGifPreviewState();
}

class _RemoteGifPreviewState extends State<RemoteGifPreview> {
  MediaAsset? _asset;
  bool _loading = false;
  String? _error;
  @override
  void initState() {
    super.initState();
    if (!widget.requireTap && widget.catalog.configured) _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final gif =
          widget.result ?? await widget.catalog.resolve(widget.bookmark);
      final asset = await widget.catalog.preview(gif);
      await inspectImage(asset);
      if (mounted) setState(() => _asset = asset);
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'GIF unavailable. Try again online.');
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_asset != null) {
      if (widget.chatLayout) return ChatMedia(asset: _asset!);
      return InlineMedia(
        asset: _asset!,
        thumbnailPixels: 180,
        alignment: Alignment.topLeft,
      );
    }
    final placeholder = _loading
        ? const Center(child: CircularProgressIndicator())
        : Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.gif_box_outlined, size: 36),
                Text(
                  _error ?? 'KLIPY • Needs internet',
                  textAlign: TextAlign.center,
                ),
                if (widget.catalog.configured)
                  TextButton(onPressed: _load, child: const Text('Load GIF')),
              ],
            ),
          );
    return widget.chatLayout
        ? Align(
            alignment: Alignment.topLeft,
            widthFactor: 1,
            heightFactor: 1,
            child: SizedBox(width: 260, height: 180, child: placeholder),
          )
        : placeholder;
  }
}
