import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import '../controller.dart';
import '../core/profile.dart';
import 'profile_widgets.dart';

class StickerPicker extends StatefulWidget {
  final LoopController controller;
  final String conversation;
  const StickerPicker({
    super.key,
    required this.controller,
    required this.conversation,
  });
  @override
  State<StickerPicker> createState() => _StickerPickerState();
}

class _StickerPickerState extends State<StickerPicker> {
  String section = 'My Packs';
  Future<void> add() async {
    try {
      final asset = await pickProfileMedia();
      if (asset == null || !mounted) return;
      if (asset.isVideo) {
        throw StateError('Choose an image or animated GIF for a sticker.');
      }
      await inspectImage(asset);
      if (!mounted) return;
      final cropped = asset.mime == 'image/gif'
          ? asset
          : await showDialog<MediaAsset>(
              context: context,
              builder: (_) => StickerCrop(asset: asset),
            );
      if (cropped == null || !mounted) return;
      final name = TextEditingController(text: 'My Stickers');
      final pack = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Sticker pack'),
          content: TextField(
            controller: name,
            maxLength: 32,
            decoration: const InputDecoration(labelText: 'Pack name'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, name.text.trim()),
              child: const Text('Add sticker'),
            ),
          ],
        ),
      );
      name.dispose();
      if (pack == null || pack.isEmpty) return;
      await widget.controller.addSticker(pack, cropped);
      if (mounted) setState(() {});
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.toString())));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final library = widget.controller.store.stickers;
    final all = library.packs.values.expand((p) => p.stickers).toList();
    final assets = section == 'Favorites'
        ? all.where((a) => library.favorites.contains(a.id)).toList()
        : section == 'Recent'
        ? library.recent
              .map((id) => all.where((a) => a.id == id).firstOrNull)
              .whereType<MediaAsset>()
              .toList()
        : library.packs.values
              .where((p) => section == 'My Packs' || p.category == section)
              .expand((p) => p.stickers)
              .toList();
    return Dialog(
      child: SizedBox(
        width: 540,
        height: 510,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Stickers',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Import sticker',
                    onPressed: add,
                    icon: const Icon(Icons.add),
                  ),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              SizedBox(
                height: 42,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    for (final tab in [
                      'My Packs',
                      'Favorites',
                      'Recent',
                      'Memes',
                      'Reactions',
                      'Gaming',
                      'Animals',
                    ])
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          label: Text(tab),
                          selected: section == tab,
                          onSelected: (_) => setState(() => section = tab),
                        ),
                      ),
                  ],
                ),
              ),
              Expanded(
                child: assets.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Text('Add your own pictures and GIFs.'),
                            TextButton.icon(
                              onPressed: add,
                              icon: const Icon(
                                Icons.add_photo_alternate_outlined,
                              ),
                              label: const Text('Create a sticker'),
                            ),
                          ],
                        ),
                      )
                    : GridView.builder(
                        gridDelegate:
                            const SliverGridDelegateWithMaxCrossAxisExtent(
                              maxCrossAxisExtent: 120,
                              mainAxisSpacing: 8,
                              crossAxisSpacing: 8,
                            ),
                        itemCount: assets.length,
                        itemBuilder: (_, index) {
                          final asset = assets[index];
                          return Stack(
                            children: [
                              Positioned.fill(
                                child: InkWell(
                                  onTap: () async {
                                    await widget.controller.rememberSticker(
                                      asset.id,
                                    );
                                    if (context.mounted) {
                                      Navigator.pop(context, asset);
                                    }
                                  },
                                  child: TickerMode(
                                    enabled: !MediaQuery.disableAnimationsOf(
                                      context,
                                    ),
                                    child: Image.memory(
                                      asset.bytes,
                                      cacheWidth: 128,
                                      fit: BoxFit.contain,
                                    ),
                                  ),
                                ),
                              ),
                              Positioned(
                                right: 0,
                                top: 0,
                                child: IconButton(
                                  tooltip: library.favorites.contains(asset.id)
                                      ? 'Unfavorite sticker'
                                      : 'Favorite sticker',
                                  onPressed: () async {
                                    await widget.controller.favoriteSticker(
                                      asset.id,
                                    );
                                    if (mounted) setState(() {});
                                  },
                                  icon: Icon(
                                    library.favorites.contains(asset.id)
                                        ? Icons.star
                                        : Icons.star_border,
                                    size: 18,
                                  ),
                                ),
                              ),
                            ],
                          );
                        },
                      ),
              ),
              if (library.packs.isNotEmpty)
                PopupMenuButton<String>(
                  tooltip: 'Manage packs',
                  onSelected: (value) async {
                    if (value.startsWith('share:')) {
                      await widget.controller.shareStickerPack(
                        widget.conversation,
                        value.substring(6),
                      );
                    } else {
                      await widget.controller.removeStickerPack(
                        value.substring(7),
                      );
                      if (mounted) setState(() {});
                    }
                  },
                  itemBuilder: (_) => [
                    for (final pack in library.packs.values) ...[
                      PopupMenuItem(
                        value: 'share:${pack.name}',
                        child: Text('Share ${pack.name}'),
                      ),
                      PopupMenuItem(
                        value: 'remove:${pack.name}',
                        child: Text('Remove ${pack.name}'),
                      ),
                    ],
                  ],
                  child: const Padding(
                    padding: EdgeInsets.all(10),
                    child: Text('Manage or share packs'),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class StickerCrop extends StatefulWidget {
  final MediaAsset asset;
  const StickerCrop({super.key, required this.asset});
  @override
  State<StickerCrop> createState() => _StickerCropState();
}

class _StickerCropState extends State<StickerCrop> {
  double zoom = 1, x = .5, y = .5;
  bool busy = false;
  Future<void> crop() async {
    setState(() => busy = true);
    ui.Codec? codec;
    ui.Image? image;
    ui.Picture? picture;
    ui.Image? output;
    try {
      final size = await inspectImage(widget.asset);
      codec = await ui.instantiateImageCodec(
        widget.asset.bytes,
        targetWidth: size.width,
        targetHeight: size.height,
      );
      image = (await codec.getNextFrame()).image;
      final edge =
          (image.width < image.height ? image.width : image.height) / zoom;
      final recorder = ui.PictureRecorder(), canvas = Canvas(recorder);
      canvas.drawImageRect(
        image,
        Rect.fromLTWH(
          (image.width - edge) * x,
          (image.height - edge) * y,
          edge,
          edge,
        ),
        const Rect.fromLTWH(0, 0, 512, 512),
        Paint()..filterQuality = FilterQuality.high,
      );
      picture = recorder.endRecording();
      output = await picture.toImage(512, 512);
      final bytes = await output.toByteData(format: ui.ImageByteFormat.png);
      final asset = MediaAsset('Sticker.png', bytes!.buffer.asUint8List());
      if (mounted) Navigator.pop(context, asset);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.toString())));
      }
    } finally {
      output?.dispose();
      picture?.dispose();
      image?.dispose();
      codec?.dispose();
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Crop sticker'),
    content: SizedBox(
      width: 320,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 220,
            height: 220,
            child: ClipRect(
              child: Transform.scale(
                scale: zoom,
                child: Image.memory(
                  widget.asset.bytes,
                  cacheWidth: 512,
                  fit: BoxFit.cover,
                  alignment: Alignment(x * 2 - 1, y * 2 - 1),
                ),
              ),
            ),
          ),
          Slider(
            value: zoom,
            min: 1,
            max: 4,
            label: 'Zoom',
            onChanged: (v) => setState(() => zoom = v),
          ),
          Slider(
            value: x,
            label: 'Horizontal crop',
            onChanged: (v) => setState(() => x = v),
          ),
          Slider(
            value: y,
            label: 'Vertical crop',
            onChanged: (v) => setState(() => y = v),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: busy ? null : crop,
        child: const Text('Use 512 × 512 sticker'),
      ),
    ],
  );
}
