import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../controller.dart';
import '../platform/gif_catalog.dart';
import 'emoji_picker.dart';
import 'gif_picker.dart';

class EmojiGifPicker extends StatefulWidget {
  final LoopController controller;
  final GifCatalog? catalog;
  const EmojiGifPicker({super.key, required this.controller, this.catalog});
  @override
  State<EmojiGifPicker> createState() => _EmojiGifPickerState();
}

class _EmojiGifPickerState extends State<EmojiGifPicker> {
  int _tab = 0;
  @override
  Widget build(BuildContext context) => Dialog(
    insetPadding: const EdgeInsets.all(12),
    child: SizedBox(
      width: 620,
      height: math.min(690, MediaQuery.sizeOf(context).height - 32),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
            child: SegmentedButton<int>(
              segments: const [
                ButtonSegment(
                  value: 0,
                  label: Text('Emoji'),
                  icon: Icon(Icons.sentiment_satisfied_alt),
                ),
                ButtonSegment(
                  value: 1,
                  label: Text('GIFs'),
                  icon: Icon(Icons.gif_box_outlined),
                ),
              ],
              selected: {_tab},
              onSelectionChanged: (value) =>
                  setState(() => _tab = value.single),
            ),
          ),
          Expanded(
            child: _tab == 0
                ? LoopEmojiPicker(
                    embedded: true,
                    recent: widget.controller.store.social.recentEmojis,
                    usage: widget.controller.store.social.emojiUsage,
                  )
                : GifPicker(
                    embedded: true,
                    controller: widget.controller,
                    catalog: widget.catalog,
                  ),
          ),
        ],
      ),
    ),
  );
}
