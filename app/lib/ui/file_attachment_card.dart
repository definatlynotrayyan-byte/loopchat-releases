import 'package:flutter/material.dart';
import '../controller.dart';
import '../core/models.dart';
import '../core/file_attachment.dart';
import '../platform/attachment_export.dart';
import 'file_media_player.dart';
import 'file_image_preview.dart';
import 'profile_widgets.dart';
import '../core/expressions.dart';
import 'expression_inspection.dart';

class FileAttachmentCard extends StatefulWidget {
  final LoopController controller;
  final ChatMessage message;
  const FileAttachmentCard({
    super.key,
    required this.controller,
    required this.message,
  });
  @override
  State<FileAttachmentCard> createState() => _FileAttachmentCardState();
}

class _FileAttachmentCardState extends State<FileAttachmentCard> {
  bool busy = false;
  String? error;
  Future<void> saveExpression() async {
    final file = widget.message.file!, c = widget.controller;
    final name = TextEditingController(
      text: file.name
          .replaceFirst(RegExp(r'\.[^.]+$'), '')
          .substring(
            0,
            file.name.replaceFirst(RegExp(r'\.[^.]+$'), '').length.clamp(0, 48),
          ),
    );
    final route = DialogRoute<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Save expression'),
        content: TextField(
          controller: name,
          maxLength: 48,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Name'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              if (name.text.trim().isNotEmpty) {
                Navigator.pop(ctx, name.text.trim());
              }
            },
            child: const Text('Save to Favorites'),
          ),
        ],
      ),
    );
    final selected = await Navigator.of(context).push(route);
    await route.completed;
    name.dispose();
    if (selected == null || !mounted) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final bytes = await c.imageFilePreview(
        file,
        () => mounted && widget.message.deletedAt == null,
      );
      final kind = file.name.startsWith('loop-emoji.')
          ? ExpressionKind.emoji
          : file.name.toLowerCase().endsWith('.gif')
          ? ExpressionKind.gif
          : ExpressionKind.sticker;
      final inspected = await inspectExpression(bytes, file.name, kind);
      if (!mounted || widget.message.deletedAt != null) return;
      final server = c.communities.servers
          .where((server) => server.id == widget.message.communityServerId)
          .firstOrNull;
      await c.expressions.import(
        bytes: bytes,
        name: selected,
        mime: inspected.mime,
        kind: kind,
        thumbnail: inspected.thumbnail,
        favorite: true,
        originServer: server?.id,
        originName: server?.name,
        originAsset: server == null ? null : widget.message.id,
      );
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> importPack() async {
    setState(() => busy = true);
    try {
      final pack = await widget.controller.previewStickerPack(
        widget.message.file!,
      );
      for (final asset in pack.stickers) {
        await inspectImage(asset);
      }
      if (!mounted) return;
      final accept = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('Add ${pack.name}?'),
          content: Text(
            '${pack.stickers.length} stickers will be added to My Packs. Shared packs are never installed automatically.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Add pack'),
            ),
          ],
        ),
      );
      if (accept == true) await widget.controller.installStickerPack(pack);
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> save() async {
    final file = widget.message.file!;
    final destination = await AttachmentExport.choose(file);
    if (destination == null || !mounted) return;
    if (file.executable) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Save executable package?'),
          content: Text(
            '${file.name} can contain software or scripts. Only run it if you trust its source. Saving does not install or execute it.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Save file'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await widget.controller.exportFile(file, destination);
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final file = widget.message.file!, c = widget.controller;
    final mine = widget.message.senderId == c.identity.id;
    final audio = file.audioCandidate;
    final progress = c.fileProgress[file.id];
    final paused = widget.message.filePaused;
    final state =
        progress?.state ??
        (mine && !widget.message.fileUploaded
            ? paused
                  ? 'Paused'
                  : 'Queued'
            : 'Ready to download');
    if (file.imageCandidate && file.bytes <= 20 * 1024 * 1024) {
      final emoji = file.name.startsWith('loop-emoji.');
      return ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            FileImagePreview(
              file: file,
              load: c.imageFilePreview,
              animate: !c.store.social.lowPower,
            ),
            Wrap(
              spacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (!emoji)
                  Text(
                    fileSize(file.bytes),
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
                IconButton(
                  tooltip: 'Download and save ${file.name}',
                  visualDensity: VisualDensity.compact,
                  onPressed: busy ? null : save,
                  icon: const Icon(Icons.download_outlined, size: 18),
                ),
                if (file.bytes <= 8 * 1024 * 1024)
                  IconButton(
                    tooltip: 'Save to expression Favorites',
                    visualDensity: VisualDensity.compact,
                    onPressed: busy ? null : saveExpression,
                    icon: const Icon(Icons.star_border_rounded, size: 18),
                  ),
                if (mine &&
                    !widget.message.fileUploaded &&
                    widget.message.delivery != Delivery.declined) ...[
                  Text(state, style: Theme.of(context).textTheme.labelSmall),
                  IconButton(
                    tooltip: paused ? 'Resume upload' : 'Pause upload',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => c.pauseFile(file, !paused),
                    icon: Icon(
                      paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
                      size: 18,
                    ),
                  ),
                ],
              ],
            ),
            if (progress != null &&
                {'Uploading', 'Downloading'}.contains(state))
              LinearProgressIndicator(value: progress.fraction),
            if (error != null || progress?.error != null)
              Text(
                error ?? progress!.error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
          ],
        ),
      );
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 440),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (file.imageCandidate && file.bytes <= 20 * 1024 * 1024) ...[
                FileImagePreview(
                  file: file,
                  load: c.imageFilePreview,
                  animate: !c.lightMode,
                ),
                const SizedBox(height: 8),
              ],
              Row(
                children: [
                  Icon(
                    file.executable
                        ? Icons.warning_amber_rounded
                        : audio
                        ? Icons.mic_none_rounded
                        : file.videoCandidate
                        ? Icons.movie_outlined
                        : file.imageCandidate
                        ? Icons.photo_outlined
                        : Icons.insert_drive_file_outlined,
                    size: 30,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          file.voiceRecording ? 'Voice message' : file.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          fileSize(file.bytes),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  if (!file.voiceRecording &&
                      (!mine || widget.message.fileUploaded))
                    IconButton(
                      tooltip: 'Download and save ${file.name}',
                      onPressed: busy ? null : save,
                      icon: const Icon(Icons.download_outlined),
                    ),
                  if (mine &&
                      !widget.message.fileUploaded &&
                      widget.message.delivery != Delivery.declined) ...[
                    IconButton(
                      tooltip: paused ? 'Resume upload' : 'Pause upload',
                      onPressed: () => c.pauseFile(file, !paused),
                      icon: Icon(
                        paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
                      ),
                    ),
                    IconButton(
                      tooltip: 'Cancel upload',
                      onPressed: () async {
                        try {
                          await c.cancelFile(widget.message);
                        } catch (e) {
                          if (mounted) setState(() => error = e.toString());
                        }
                      },
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ],
              ),
              if (progress != null &&
                  {'Uploading', 'Downloading'}.contains(state)) ...[
                const SizedBox(height: 8),
                LinearProgressIndicator(value: progress.fraction),
              ],
              const SizedBox(height: 5),
              if (file.name.endsWith('.loopstickers.json'))
                TextButton.icon(
                  onPressed: busy ? null : importPack,
                  icon: const Icon(Icons.add_photo_alternate_outlined),
                  label: const Text('Review sticker pack'),
                ),
              if (file.mediaCandidate)
                FileMediaPlayer(
                  key: ValueKey(file.fingerprint),
                  file: file,
                  controller: c,
                ),
              if ((!audio && !file.imageCandidate) ||
                  (mine && !widget.message.fileUploaded) ||
                  busy)
                Text(state, style: Theme.of(context).textTheme.bodySmall),
              if (!audio && !file.imageCandidate)
                Text(
                  'Encrypted hosting retention: 7 days after upload begins.',
                  style: Theme.of(context).textTheme.labelSmall,
                ),
              if (error != null || progress?.error != null)
                Text(
                  error ?? progress!.error!,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.error,
                    fontSize: 12,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
