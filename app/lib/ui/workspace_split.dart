import 'package:flutter/material.dart';

/// Keep pointer-driven resizing below the conversation state. The same child
/// widget instances are reused during a drag: history only relayouts to fit.
class WorkspaceSplit extends StatefulWidget {
  final Widget? navigation, sidebar, content;
  final bool wide;
  final double availableWidth;
  const WorkspaceSplit({
    super.key,
    required this.wide,
    required this.availableWidth,
    this.navigation,
    this.sidebar,
    this.content,
  });
  @override
  State<WorkspaceSplit> createState() => _WorkspaceSplitState();
}

class _WorkspaceSplitState extends State<WorkspaceSplit> {
  double _width = 304;
  double get _maximum =>
      (widget.availableWidth - 450).clamp(240, 420).toDouble();
  @override
  Widget build(BuildContext context) => Row(
    children: [
      if (widget.navigation != null) widget.navigation!,
      if (widget.sidebar != null)
        SizedBox(
          width: widget.wide
              ? _width.clamp(240, _maximum)
              : (widget.availableWidth - 72).clamp(0, double.infinity),
          child: widget.sidebar,
        ),
      if (widget.wide && widget.sidebar != null)
        MouseRegion(
          cursor: SystemMouseCursors.resizeColumn,
          child: GestureDetector(
            key: const Key('conversation-sidebar-resize'),
            behavior: HitTestBehavior.opaque,
            onHorizontalDragUpdate: (details) => setState(
              () => _width = (_width + details.delta.dx).clamp(240, _maximum),
            ),
            child: SizedBox(
              width: 5,
              child: VerticalDivider(
                width: 1,
                color: Theme.of(context).dividerColor,
              ),
            ),
          ),
        ),
      if (widget.content != null) Expanded(child: widget.content!),
    ],
  );
}
