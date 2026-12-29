import 'package:flutter/material.dart';
import 'dart:math' as math;
import '../core/profile.dart';
import 'profile_widgets.dart';

/// Chat media keeps its natural aspect ratio, beneath the author's row. The
/// small profile/avatar renderer remains independent of this larger preview.
class ChatMedia extends StatefulWidget {
  final MediaAsset asset;
  final bool animate;
  const ChatMedia({super.key, required this.asset, this.animate = true});
  @override
  State<ChatMedia> createState() => _ChatMediaState();
}

class _ChatMediaState extends State<ChatMedia> {
  double aspect = 1.2;
  int _generation = 0;
  @override
  void initState() {
    super.initState();
    if (!widget.asset.isVideo) inspect();
  }

  Future<void> inspect() async {
    final generation = ++_generation;
    try {
      final size = await inspectImage(widget.asset);
      if (mounted && generation == _generation) {
        setState(() => aspect = size.width / size.height);
      }
    } catch (_) {
      /* InlineMedia displays its bounded decoding error. */
    }
  }

  @override
  void didUpdateWidget(ChatMedia oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.asset.id != widget.asset.id) {
      _generation++;
      aspect = 1.2;
      if (!widget.asset.isVideo) inspect();
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = math.min(
        math.min(constraints.maxWidth, 480.0),
        480.0 * aspect,
      );
      final height = width / aspect;
      return Align(
        alignment: Alignment.topLeft,
        widthFactor: 1,
        heightFactor: 1,
        child: SizedBox(
          width: width,
          height: height,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: InlineMedia(
              asset: widget.asset,
              autoplay: !widget.asset.isVideo && widget.animate,
              fit: BoxFit.contain,
              alignment: Alignment.topLeft,
            ),
          ),
        ),
      );
    },
  );
}
