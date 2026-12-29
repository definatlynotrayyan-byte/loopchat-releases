import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'motion.dart';
import 'reply_preview.dart';

abstract final class ChatTokens {
  static const canvas = Color(0xff25272c);
  static const sidebar = Color(0xff1e2025);
  static const composer = Color(0xff34373e);
  static const avatarSize = 38.0;
  static const sendSize = 42.0;
  static const sendRadius = 9.0;
}

bool groupMessageRows({
  required String author,
  required int timestamp,
  required String previousAuthor,
  required int previousTimestamp,
  bool reply = false,
  bool separator = false,
}) =>
    !reply &&
    !separator &&
    author == previousAuthor &&
    timestamp >= previousTimestamp &&
    timestamp - previousTimestamp < 5 * 60 * 1000;

class ChatMessageRow extends StatefulWidget {
  final Widget avatar, content;
  final Widget? receipt, replyPreview;
  final String name, time;
  final Color nameColor;
  final bool grouped, mine;
  final bool canReact, highlighted, mentioned;
  final VoidCallback openProfile, reply, react, menu;
  final VoidCallback? edit, forward;
  final ValueChanged<String>? quickReaction;
  const ChatMessageRow({
    super.key,
    required this.avatar,
    required this.content,
    this.receipt,
    this.replyPreview,
    required this.name,
    required this.time,
    required this.nameColor,
    required this.grouped,
    required this.mine,
    required this.openProfile,
    required this.reply,
    required this.react,
    this.edit,
    this.forward,
    this.quickReaction,
    this.canReact = true,
    this.highlighted = false,
    this.mentioned = false,
    required this.menu,
  });
  @override
  State<ChatMessageRow> createState() => _ChatMessageRowState();
}

class _ChatMessageRowState extends State<ChatMessageRow> {
  bool _hovered = false, _focused = false;
  @override
  Widget build(BuildContext context) {
    final active = _hovered || _focused;
    final mobile = MediaQuery.sizeOf(context).width < 820;
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return LayoutBuilder(
      builder: (context, constraints) {
        final compactActions = constraints.maxWidth < 600;
        return FocusableActionDetector(
          onShowFocusHighlight: (value) => setState(() => _focused = value),
          onShowHoverHighlight: (value) => setState(() => _hovered = value),
          child: MouseRegion(
            onEnter: (_) => setState(() => _hovered = true),
            onExit: (_) => setState(() => _hovered = false),
            child: Material(
              color: widget.mentioned
                  ? const Color(
                      0xfff0b232,
                    ).withValues(alpha: active ? .14 : .09)
                  : widget.highlighted
                  ? Theme.of(context).colorScheme.primary.withValues(alpha: .12)
                  : active
                  ? Theme.of(
                      context,
                    ).colorScheme.onSurface.withValues(alpha: .04)
                  : Colors.transparent,
              child: MessageContextActions(
                onMenu: widget.menu,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    if (widget.mentioned)
                      const Positioned(
                        left: 0,
                        top: 0,
                        bottom: 0,
                        child: SizedBox(
                          width: 3,
                          child: ColoredBox(color: Color(0xfff0b232)),
                        ),
                      ),
                    Padding(
                      padding: EdgeInsets.fromLTRB(
                        mobile ? 12 : 20,
                        widget.grouped ? 2 : 12,
                        mobile ? 12 : 20,
                        2,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (widget.replyPreview != null)
                            Row(
                              children: [
                                SizedBox(
                                  width: ChatTokens.avatarSize + 12,
                                  height: 24,
                                  child: CustomPaint(
                                    painter: ReplyConnector(
                                      muted.withValues(alpha: .45),
                                    ),
                                  ),
                                ),
                                Expanded(child: widget.replyPreview!),
                                const SizedBox(width: 44),
                              ],
                            ),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              SizedBox(
                                width: ChatTokens.avatarSize,
                                height: widget.grouped
                                    ? null
                                    : ChatTokens.avatarSize,
                                child: widget.grouped
                                    ? Padding(
                                        padding: const EdgeInsets.only(top: 5),
                                        child: Tooltip(
                                          message: widget.time,
                                          child: Semantics(
                                            label: widget.time,
                                            child: Text(
                                              active || mobile
                                                  ? widget.time
                                                  : '',
                                              maxLines: 1,
                                              style: TextStyle(
                                                fontSize: 9,
                                                color: muted,
                                              ),
                                            ),
                                          ),
                                        ),
                                      )
                                    : Tooltip(
                                        message: 'View ${widget.name} profile',
                                        child: InkResponse(
                                          onTap: widget.openProfile,
                                          radius: 22,
                                          child: widget.avatar,
                                        ),
                                      ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    if (!widget.grouped)
                                      Padding(
                                        padding: const EdgeInsets.only(
                                          bottom: 3,
                                        ),
                                        child: Wrap(
                                          crossAxisAlignment:
                                              WrapCrossAlignment.center,
                                          spacing: 8,
                                          children: [
                                            InkWell(
                                              onTap: widget.openProfile,
                                              child: Text(
                                                widget.name,
                                                style: TextStyle(
                                                  fontWeight: FontWeight.w600,
                                                  fontSize: 14,
                                                  color: widget.nameColor,
                                                ),
                                              ),
                                            ),
                                            Text(
                                              widget.time,
                                              style: TextStyle(
                                                fontSize: 10,
                                                color: muted,
                                              ),
                                            ),
                                            if (widget.mine)
                                              Text(
                                                'You',
                                                style: TextStyle(
                                                  fontSize: 10,
                                                  color: muted,
                                                ),
                                              ),
                                          ],
                                        ),
                                      ),
                                    widget.content,
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              SizedBox(width: 36, child: widget.receipt),
                            ],
                          ),
                        ],
                      ),
                    ),
                    if (active && !mobile)
                      Positioned(
                        right: 68,
                        top: 0,
                        child: Material(
                          elevation: 2,
                          color: Theme.of(context).colorScheme.surface,
                          borderRadius: BorderRadius.circular(7),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (!compactActions &&
                                  widget.quickReaction != null &&
                                  widget.canReact)
                                for (final emoji in ['❤️', '👍', '✅'])
                                  IconButton(
                                    tooltip: 'React $emoji',
                                    visualDensity: VisualDensity.compact,
                                    icon: Text(
                                      emoji,
                                      style: const TextStyle(fontSize: 16),
                                    ),
                                    onPressed: () =>
                                        widget.quickReaction!(emoji),
                                  ),
                              if (!compactActions)
                                MotionPress(
                                  child: IconButton(
                                    tooltip: 'Reply',
                                    visualDensity: VisualDensity.compact,
                                    icon: const Icon(
                                      Icons.reply_rounded,
                                      size: 18,
                                    ),
                                    onPressed: widget.reply,
                                  ),
                                ),
                              if (widget.canReact && !compactActions)
                                MotionPress(
                                  child: IconButton(
                                    tooltip: 'React',
                                    visualDensity: VisualDensity.compact,
                                    icon: const Icon(
                                      Icons.add_reaction_outlined,
                                      size: 18,
                                    ),
                                    onPressed: widget.react,
                                  ),
                                ),
                              if (widget.forward != null && !compactActions)
                                IconButton(
                                  tooltip: 'Forward',
                                  visualDensity: VisualDensity.compact,
                                  icon: const Icon(
                                    Icons.forward_rounded,
                                    size: 18,
                                  ),
                                  onPressed: widget.forward,
                                ),
                              if (widget.edit != null && !compactActions)
                                MotionPress(
                                  child: IconButton(
                                    tooltip: 'Edit message',
                                    visualDensity: VisualDensity.compact,
                                    icon: const Icon(
                                      Icons.edit_outlined,
                                      size: 18,
                                    ),
                                    onPressed: widget.edit,
                                  ),
                                ),
                              MotionPress(
                                child: IconButton(
                                  tooltip: 'Message actions',
                                  visualDensity: VisualDensity.compact,
                                  icon: const Icon(Icons.more_horiz, size: 18),
                                  onPressed: widget.menu,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Input type, rather than OS or viewport, decides how context actions open.
/// A touchscreen Windows laptop keeps touch hold; mouse hold does nothing.
class MessageContextActions extends StatelessWidget {
  final Widget child;
  final VoidCallback onMenu;
  const MessageContextActions({
    super.key,
    required this.child,
    required this.onMenu,
  });
  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.translucent,
    supportedDevices: const {
      PointerDeviceKind.mouse,
      PointerDeviceKind.trackpad,
    },
    onSecondaryTap: onMenu,
    child: GestureDetector(
      behavior: HitTestBehavior.translucent,
      supportedDevices: const {
        PointerDeviceKind.touch,
        PointerDeviceKind.stylus,
        PointerDeviceKind.invertedStylus,
      },
      onLongPress: onMenu,
      child: child,
    ),
  );
}
