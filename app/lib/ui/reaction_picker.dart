import 'dart:async';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import '../core/expression_store.dart';
import '../core/reaction_visual.dart';
import 'emoji_picker.dart';
import 'expression_creator.dart';
import 'expression_picker.dart';

Future<(String, ReactionVisual?)?> pickChatReaction(
  BuildContext context,
  ExpressionStore library,
  List<String> recent,
  Map<String, int> usage,
) async {
  final custom = await showDialog<bool>(
    context: context,
    builder: (ctx) => SimpleDialog(
      title: const Text('Add reaction'),
      children: [
        SimpleDialogOption(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Emoji'),
        ),
        SimpleDialogOption(
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('Saved custom expression'),
        ),
      ],
    ),
  );
  if (custom == null || !context.mounted) return null;
  if (!custom) {
    final emoji = await showDialog<String>(
      context: context,
      builder: (_) => LoopEmojiPicker(recent: recent, usage: usage),
    );
    return emoji == null ? null : (emoji, null);
  }
  final item = await showExpressionLibrary(
    context,
    library,
    actionLabel: 'React',
  );
  if (item == null || !context.mounted) return null;
  if (!item.mime.startsWith('image/')) {
    throw const FormatException('Create an image or animated expression first');
  }
  final source = await library.cache.bytes(
    item.file,
    maxBytes: 8 * 1024 * 1024,
  );
  // At most 24 small frames. Retry smaller if a detailed GIF exceeds the wire budget.
  for (final size in [64, 48]) {
    try {
      final bytes = await createExpression(
        [source],
        size: size,
        end: 4,
        fps: 6,
        maxBytes: 16384,
      );
      final visual = ReactionVisual(
        name: item.name,
        mime: bytes[0] == 71 ? 'image/gif' : 'image/png',
        bytes: bytes,
      );
      return (visual.key, visual);
    } on FormatException {
      if (size == 48) rethrow;
    }
  }
  return null;
}

class ReactionLabel extends StatelessWidget {
  final String emoji;
  final int count;
  final ReactionVisual? visual;
  const ReactionLabel({
    super.key,
    required this.emoji,
    required this.count,
    this.visual,
  });
  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (visual == null)
        Text(ReactionVisual.customKey(emoji) ? '◇' : emoji)
      else
        Semantics(
          label: visual!.name,
          image: true,
          child: _ReactionImage(visual: visual!),
        ),
      const SizedBox(width: 4),
      Text('$count'),
    ],
  );
}

class _ReactionImage extends StatefulWidget {
  final ReactionVisual visual;
  const _ReactionImage({required this.visual});
  @override
  State<_ReactionImage> createState() => _ReactionImageState();
}

class _ReactionImageState extends State<_ReactionImage> {
  static int active = 0;
  ui.Codec? _codec;
  ui.Image? _frame;
  Timer? _timer;
  int _generation = 0;
  bool _slot = false;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _load();
  }

  @override
  void didUpdateWidget(covariant _ReactionImage old) {
    super.didUpdateWidget(old);
    if (old.visual.key != widget.visual.key) _load();
  }

  void _stop() {
    _generation++;
    _timer?.cancel();
    _codec?.dispose();
    _codec = null;
    if (_slot) {
      active--;
      _slot = false;
    }
  }

  Future<void> _load() async {
    _stop();
    final generation = _generation;
    final animate =
        !MediaQuery.disableAnimationsOf(context) &&
        TickerMode.valuesOf(context).enabled &&
        active < 4;
    if (animate) {
      active++;
      _slot = true;
    }
    try {
      final codec = await ui.instantiateImageCodec(
        widget.visual.bytes,
        targetWidth: 32,
        targetHeight: 32,
      );
      if (!mounted || generation != _generation) {
        codec.dispose();
        return;
      }
      _codec = codec;
      await _next(generation, animate && codec.frameCount > 1);
    } catch (_) {
      if (mounted && generation == _generation) _stop();
    }
  }

  Future<void> _next(int generation, bool animate) async {
    final codec = _codec;
    if (codec == null) return;
    try {
      final frame = await codec.getNextFrame();
      if (!mounted || generation != _generation) {
        frame.image.dispose();
        return;
      }
      setState(() {
        _frame?.dispose();
        _frame = frame.image;
      });
      if (animate) {
        _timer = Timer(
          Duration(
            milliseconds: frame.duration.inMilliseconds.clamp(50, 10000),
          ),
          () => _next(generation, true),
        );
      } else {
        _stop();
      }
    } catch (_) {
      if (generation == _generation) _stop();
    }
  }

  @override
  void dispose() {
    _stop();
    _frame?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 19,
    height: 19,
    child: _frame == null
        ? const Icon(Icons.image_outlined, size: 18)
        : RawImage(image: _frame, fit: BoxFit.contain),
  );
}
