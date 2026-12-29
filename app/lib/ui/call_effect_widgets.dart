import 'dart:async';
import 'package:flutter/material.dart';
import '../controller.dart';
import '../core/call_expressions.dart';
import '../core/expressions.dart';
import 'expression_picker.dart';
import 'expression_inspection.dart';
import 'motion.dart';

Future<void> showCallExpressions(
  BuildContext context,
  LoopController controller,
) => showDialog<void>(
  context: context,
  builder: (_) => _CallExpressionMenu(controller: controller),
);

class _CallExpressionMenu extends StatefulWidget {
  final LoopController controller;
  const _CallExpressionMenu({required this.controller});
  @override
  State<_CallExpressionMenu> createState() => _CallExpressionMenuState();
}

class _CallExpressionMenuState extends State<_CallExpressionMenu> {
  String? _error;
  bool _busy = false;
  LoopController get c => widget.controller;
  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = error.toString().replaceFirst('Bad state: ', ''),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saved(bool sound) async {
    final item = await showExpressionLibrary(
      context,
      c.expressions,
      kind: sound ? ExpressionKind.sound : ExpressionKind.emoji,
      serverNames: {
        for (final server in c.communities.servers) server.id: server.name,
      },
    );
    if (item == null || !mounted) return;
    await _run(() async {
      if (item.file.bytes > callExpressionLimit ||
          (sound
              ? item.kind != ExpressionKind.sound
              : !item.mime.startsWith('image/'))) {
        throw StateError(
          'For calls, choose a ${sound ? 'sound' : 'picture or GIF'} smaller than 192 KB.',
        );
      }
      final bytes = await c.expressions.cache.bytes(
        item.file,
        maxBytes: callExpressionLimit,
      );
      await c.calls.effects.send(bytes: bytes, mime: item.mime, sound: sound);
      await c.expressions.used(item.id);
    });
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: Listenable.merge([c.calls, c.calls.effects]),
    builder: (ctx, _) {
      final effects = c.calls.effects;
      return AlertDialog(
        title: const Text('Call expressions'),
        content: SizedBox(
          width: 390,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_error != null)
                  Text(
                    _error!,
                    style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                  ),
                Wrap(
                  spacing: 4,
                  runSpacing: 4,
                  children: [
                    for (final emoji in callReactionEmoji)
                      IconButton(
                        tooltip: 'React $emoji',
                        onPressed: _busy || !effects.allowed('react')
                            ? null
                            : () => _run(() => effects.send(emoji: emoji)),
                        icon: Text(emoji, style: const TextStyle(fontSize: 25)),
                      ),
                  ],
                ),
                TextButton.icon(
                  onPressed: _busy || !effects.allowed('react')
                      ? null
                      : () => _saved(false),
                  icon: const Icon(Icons.emoji_emotions_outlined),
                  label: const Text('Saved custom reactions'),
                ),
                const Divider(),
                const Text('Soundboard'),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final pop in [false, true])
                      FilledButton.tonalIcon(
                        onPressed: _busy || !effects.allowed('sound')
                            ? null
                            : () => _run(
                                () => effects.send(
                                  bytes: builtInCallSound(pop: pop),
                                  mime: 'audio/wav',
                                  sound: true,
                                ),
                              ),
                        icon: const Icon(Icons.volume_up_outlined),
                        label: Text(pop ? 'Pop' : 'Chime'),
                      ),
                  ],
                ),
                TextButton.icon(
                  onPressed: _busy || !effects.allowed('sound')
                      ? null
                      : () => _saved(true),
                  icon: const Icon(Icons.audio_file_outlined),
                  label: const Text('Saved sounds'),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Hear soundboards'),
                  subtitle: const Text('Only during calls. Off by default.'),
                  value: effects.sounds,
                  onChanged: _busy
                      ? null
                      : (value) =>
                            _run(() => effects.preferences(sounds: value)),
                ),
                const Text('Soundboard volume'),
                Slider(
                  value: c.store.social.soundboardVolume,
                  onChanged: _busy
                      ? null
                      : (value) =>
                            _run(() => effects.preferences(volume: value)),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Show call reactions'),
                  value: effects.reactions,
                  onChanged: _busy
                      ? null
                      : (value) =>
                            _run(() => effects.preferences(reactions: value)),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Done'),
          ),
        ],
      );
    },
  );
}

class CallReactionStrip extends StatelessWidget {
  final LoopController controller;
  const CallReactionStrip({super.key, required this.controller});
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: controller.calls.effects,
    builder: (ctx, _) => Wrap(
      alignment: WrapAlignment.center,
      spacing: 8,
      runSpacing: 4,
      children: [
        for (final expression in controller.calls.effects.recent)
          MotionReveal(
            key: ValueKey(expression.id),
            animate: !controller.store.social.lowPower,
            child: Semantics(
              label:
                  'Call reaction from ${expression.sender == controller.identity.id ? 'you' : controller.store.friends[expression.sender]?.name ?? 'a server member'}',
              child: expression.kind == 'emoji'
                  ? Text(expression.value, style: const TextStyle(fontSize: 28))
                  : _CustomReaction(
                      expression: expression,
                      lowPower: controller.store.social.lowPower,
                    ),
            ),
          ),
      ],
    ),
  );
}

class _CustomReaction extends StatefulWidget {
  final CallExpression expression;
  final bool lowPower;
  const _CustomReaction({required this.expression, required this.lowPower});
  @override
  State<_CustomReaction> createState() => _CustomReactionState();
}

class _CustomReactionState extends State<_CustomReaction> {
  late final checked = inspectExpression(
    widget.expression.bytes!,
    'reaction',
    ExpressionKind.emoji,
  );
  @override
  Widget build(BuildContext context) => FutureBuilder<InspectedExpression>(
    future: checked,
    builder: (_, value) => SizedBox(
      width: 40,
      height: 40,
      child: !value.hasData
          ? const Icon(Icons.emoji_emotions_outlined)
          : TickerMode(
              enabled:
                  !widget.lowPower && !MediaQuery.disableAnimationsOf(context),
              child: Image.memory(
                widget.expression.bytes!,
                cacheWidth: 64,
                fit: BoxFit.contain,
                errorBuilder: (_, _, _) =>
                    const Icon(Icons.emoji_emotions_outlined),
              ),
            ),
    ),
  );
}
