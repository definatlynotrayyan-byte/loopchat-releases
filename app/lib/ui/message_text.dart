import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/gestures.dart';
import '../core/message_links.dart';
import '../core/emoji_content.dart';
import '../core/message_markup.dart';
import '../platform/external_links.dart';
import 'message_row.dart';
import 'mention_composer.dart';
import 'link_preview_card.dart';
import '../core/server_invite.dart';

class _InviteScope extends InheritedWidget {
  final ValueChanged<String>? onInvite;
  const _InviteScope({required this.onInvite, required super.child});
  @override
  bool updateShouldNotify(_InviteScope oldWidget) =>
      onInvite != oldWidget.onInvite;
}

class _MentionScope extends InheritedWidget {
  final String? Function(String)? label;
  final ValueChanged<String>? open;
  const _MentionScope({
    required this.label,
    required this.open,
    required super.child,
  });
  @override
  bool updateShouldNotify(_MentionScope old) =>
      label != old.label || open != old.open;
}

/// Links require a deliberate click. Spoilers never fetch a remote preview.
class MessageText extends StatefulWidget {
  final String text;
  final TextStyle? style;
  final ValueChanged<String>? onServerInvite;
  final bool enlargeEmoji;
  final String? Function(String)? mentionLabel;
  final ValueChanged<String>? onMention;
  const MessageText(
    this.text, {
    super.key,
    this.style,
    this.onServerInvite,
    this.enlargeEmoji = true,
    this.mentionLabel,
    this.onMention,
  });
  @override
  State<MessageText> createState() => _MessageTextState();
}

class _MessageTextState extends State<MessageText> {
  late MessageMarkup _markup;
  @override
  void initState() {
    super.initState();
    _markup = MessageMarkup.parse(
      widget.text.startsWith('↪ Forwarded\n')
          ? widget.text.substring(12)
          : widget.text,
    );
  }

  @override
  void didUpdateWidget(covariant MessageText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) {
      _markup = MessageMarkup.parse(
        widget.text.startsWith('↪ Forwarded\n')
            ? widget.text.substring(12)
            : widget.text,
      );
    }
  }

  TextStyle? _style(MessageRun run) {
    final decorations = <TextDecoration>[
      if (widget.style?.decoration != null) widget.style!.decoration!,
      if (run.format & MessageRun.underline != 0) TextDecoration.underline,
      if (run.format & MessageRun.strike != 0) TextDecoration.lineThrough,
    ];
    if (run.format == 0 && !run.code) return widget.style;
    return (widget.style ?? const TextStyle()).copyWith(
      fontWeight: run.format & MessageRun.bold != 0 ? FontWeight.w700 : null,
      fontStyle: run.format & MessageRun.italic != 0 ? FontStyle.italic : null,
      decoration: decorations.isEmpty
          ? null
          : TextDecoration.combine(decorations),
      fontFamily: run.code ? 'monospace' : null,
      backgroundColor: run.code
          ? Theme.of(context).colorScheme.surfaceContainerHighest
          : null,
    );
  }

  Widget _block(MessageBlock block, int index) {
    if (block.kind == MessageBlockKind.code) {
      return Container(
        key: ValueKey('messageCodeBlock:$index'),
        width: double.infinity,
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (block.language.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(
                  block.language,
                  style: Theme.of(context).textTheme.labelSmall,
                ),
              ),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: _PointerText(
                block.runs.first.text,
                style: (widget.style ?? const TextStyle()).copyWith(
                  fontFamily: 'monospace',
                ),
              ),
            ),
          ],
        ),
      );
    }
    final content = Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final run in block.runs)
          if (run.spoiler)
            _Spoiler(text: run.text, style: _style(run))
          else if (run.code)
            _PointerText(run.text, style: _style(run))
          else
            _LinkedText(text: run.text, style: _style(run)),
      ],
    );
    return block.kind == MessageBlockKind.quote
        ? Container(
            key: ValueKey('messageQuote:$index'),
            margin: const EdgeInsets.symmetric(vertical: 4),
            padding: const EdgeInsets.only(left: 10),
            decoration: BoxDecoration(
              border: Border(
                left: BorderSide(
                  color: Theme.of(context).colorScheme.outline,
                  width: 3,
                ),
              ),
            ),
            child: content,
          )
        : content;
  }

  @override
  Widget build(BuildContext context) =>
      widget.enlargeEmoji && enlargedEmojiCount(widget.text) > 0
      ? _PointerText(
          widget.text,
          style: (widget.style ?? const TextStyle()).copyWith(
            fontSize: 30,
            height: 1.25,
          ),
        )
      : _InviteScope(
          onInvite: widget.onServerInvite,
          child: _MentionScope(
            label: widget.mentionLabel,
            open: widget.onMention,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (widget.text.startsWith('↪ Forwarded\n'))
                  const Text(
                    'Forwarded',
                    style: TextStyle(fontSize: 10, fontStyle: FontStyle.italic),
                  ),
                for (var i = 0; i < _markup.blocks.length; i++)
                  _block(_markup.blocks[i], i),
                for (final link
                    in _markup.previewLinks
                        .where(
                          (link) =>
                              ServerInvite.parse(link.destination.toString()) ==
                              null,
                        )
                        .take(1))
                  LinkPreviewCard(
                    link.destination.toString(),
                    key: ValueKey(link.destination.toString()),
                  ),
              ],
            ),
          ),
        );
}

class _LinkedText extends StatelessWidget {
  final String text;
  final TextStyle? style;
  const _LinkedText({required this.text, this.style});
  @override
  Widget build(BuildContext context) {
    final mentions = RegExp(
      r'<@(&[A-Za-z0-9_-]{24}|[a-f0-9]{64})>|(^|\s)(@(everyone|here))\b',
    ).allMatches(text).toList();
    if (mentions.isNotEmpty) {
      final scope = context.dependOnInheritedWidgetOfExactType<_MentionScope>();
      var cursor = 0;
      final children = <Widget>[];
      for (final m in mentions) {
        if (m.start > cursor) {
          children.add(
            _LinkedText(text: text.substring(cursor, m.start), style: style),
          );
        }
        final id = m[1], name = id == null ? m[4] : scope?.label?.call(id);
        if (id == null && m[2]!.isNotEmpty) {
          children.add(_PointerText(m[2]!, style: style));
        }
        children.add(
          MentionChip(
            name ?? 'Unknown member',
            style: style,
            onTap: id == null || name == null || scope?.open == null
                ? null
                : () => scope!.open!(id),
          ),
        );
        cursor = m.end;
      }
      if (cursor < text.length) {
        children.add(_LinkedText(text: text.substring(cursor), style: style));
      }
      return Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        children: children,
      );
    }
    final links = MessageLink.parse(text);
    if (links.isEmpty) return _PointerText(text, style: style);
    final children = <Widget>[];
    var cursor = 0;
    for (final link in links) {
      if (link.start > cursor) {
        children.add(
          _PointerText(text.substring(cursor, link.start), style: style),
        );
      }
      final address = link.destination.toString();
      children.add(_Link(address: address, domain: link.domain, style: style));
      cursor = link.end;
    }
    if (cursor < text.length) {
      children.add(_PointerText(text.substring(cursor), style: style));
    }
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: children,
    );
  }
}

// Mouse selection remains available. Touch/stylus holds belong to the message
// action menu rather than a competing text-selection long-press recognizer.
class _PointerText extends StatefulWidget {
  final String text;
  final TextStyle? style;
  const _PointerText(this.text, {this.style});
  @override
  State<_PointerText> createState() => _PointerTextState();
}

class _PointerTextState extends State<_PointerText> {
  bool _mouse = false;
  void _setMouse(bool value) {
    if (value != _mouse) setState(() => _mouse = value);
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: (event) {
      if (event.kind == PointerDeviceKind.mouse) _setMouse(true);
    },
    child: Listener(
      onPointerDown: (event) =>
          _setMouse(event.kind == PointerDeviceKind.mouse),
      child: _mouse
          ? SelectableText(widget.text, style: widget.style)
          : Text(widget.text, style: widget.style),
    ),
  );
}

class _Link extends StatefulWidget {
  final String address, domain;
  final TextStyle? style;
  const _Link({required this.address, required this.domain, this.style});
  @override
  State<_Link> createState() => _LinkState();
}

class _LinkState extends State<_Link> {
  bool hover = false;
  Future<void> open() async {
    final address = widget.address, domain = widget.domain;
    final invite = ServerInvite.parse(address);
    final handler = context
        .getInheritedWidgetOfExactType<_InviteScope>()
        ?.onInvite;
    if (invite != null && handler != null) {
      handler(invite);
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Open $domain?'),
        content: SelectableText(address),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Open link'),
          ),
        ],
      ),
    );
    // An edit/delete during the confirmation must never substitute another
    // destination after the user approved the original address.
    if (confirmed != true || !mounted || widget.address != address) return;
    try {
      await ExternalLinks.open(address);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not open this link.')),
        );
      }
    }
  }

  Future<void> menu() async {
    final address = widget.address, domain = widget.domain;
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(title: Text(domain), subtitle: Text(address, maxLines: 2)),
            ListTile(
              leading: const Icon(Icons.open_in_new),
              title: const Text('Open link'),
              onTap: () => Navigator.pop(context, 'open'),
            ),
            ListTile(
              leading: const Icon(Icons.copy),
              title: const Text('Copy link'),
              onTap: () => Navigator.pop(context, 'copy'),
            ),
          ],
        ),
      ),
    );
    if (action == 'copy') {
      await Clipboard.setData(ClipboardData(text: address));
    }
    if (action == 'open' && mounted && widget.address == address) await open();
  }

  @override
  Widget build(BuildContext context) => Tooltip(
    message: widget.domain,
    child: MessageContextActions(
      onMenu: menu,
      child: InkWell(
        onTap: open,
        onHover: (value) => setState(() => hover = value),
        borderRadius: BorderRadius.circular(3),
        child: Semantics(
          link: true,
          label: 'Open link to ${widget.domain}',
          child: Text(
            widget.address,
            style: (widget.style ?? const TextStyle()).copyWith(
              color: Theme.of(context).brightness == Brightness.dark
                  ? const Color(0xff6bb7ff)
                  : const Color(0xff0066cc),
              decoration: hover
                  ? TextDecoration.underline
                  : TextDecoration.none,
            ),
          ),
        ),
      ),
    ),
  );
}

class _Spoiler extends StatefulWidget {
  final String text;
  final TextStyle? style;
  const _Spoiler({required this.text, this.style});
  @override
  State<_Spoiler> createState() => _SpoilerState();
}

class _SpoilerState extends State<_Spoiler> {
  bool revealed = false;
  @override
  void didUpdateWidget(covariant _Spoiler oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) revealed = false;
  }

  @override
  Widget build(BuildContext context) => revealed
      ? Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: _LinkedText(text: widget.text, style: widget.style),
            ),
            IconButton(
              tooltip: 'Hide spoiler',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.visibility_off_outlined, size: 16),
              onPressed: () => setState(() => revealed = false),
            ),
          ],
        )
      : TextButton(
          onPressed: () => setState(() => revealed = true),
          style: TextButton.styleFrom(
            backgroundColor: Theme.of(
              context,
            ).colorScheme.surfaceContainerHighest,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          ),
          child: const Text('Reveal spoiler'),
        );
}
