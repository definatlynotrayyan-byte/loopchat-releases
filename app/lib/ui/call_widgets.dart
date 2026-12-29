import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import '../controller.dart';
import '../core/live_calls.dart';
import '../core/profile.dart';
import '../platform/live_call_media.dart';
import 'profile_widgets.dart';
import 'call_effect_widgets.dart';
import '../platform/call_audio_input.dart';

String callMemberName(LoopController c, String id) {
  if (id == c.identity.id) return c.store.profileName;
  final friend = c.store.friends[id];
  if (friend != null) return friend.name;
  for (final server in c.communities.servers) {
    final name = server.members[id]?['name'];
    if (name is String && name.isNotEmpty) return name;
  }
  return 'LoopChat member';
}

String callTitle(LoopController c, CallContext target) => switch (target.kind) {
  'direct' => callMemberName(c, target.peer!),
  'group' => c.store.groups[target.group]?.name ?? 'Group call',
  _ =>
    c.communities.servers
            .where((s) => s.id == target.server)
            .firstOrNull
            ?.channels[target.channel]?['name'] ??
        'Voice channel',
};

Widget _avatar(LoopController c, String id, {double size = 48}) =>
    ProfileAvatar(
      profile: id == c.identity.id
          ? c.store.profile
          : c.store.friends[id]?.profile ?? UserProfile(),
      name: callMemberName(c, id),
      size: size,
    );

Future<void> _tryCall(
  BuildContext context,
  Future<void> Function() action, {
  void Function(Object)? onError,
}) async {
  try {
    await action();
  } catch (error) {
    if (onError != null) {
      onError(error);
      return;
    }
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            error is CallMicrophoneException
                ? error.message
                : 'Could not complete the call action. Check your connection and device permissions.',
          ),
        ),
      );
    }
  }
}

/// Device capture is never started by a notification or by opening this dialog.
Future<void> openLoopCall(
  BuildContext context,
  LoopController c,
  CallContext target, {
  CallSnapshot? invitation,
  void Function(Object)? onError,
}) async {
  final calls = c.calls;
  if (calls.busy) return;
  if (calls.current?.context.toJson().toString() ==
      target.toJson().toString()) {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => LoopCallScreen(controller: c)),
    );
    return;
  }
  var microphone = false;
  final okay = await showDialog<bool>(
    context: context,
    builder: (dialog) => StatefulBuilder(
      builder: (dialog, update) => AlertDialog(
        title: Text('Join ${callTitle(c, target)}'),
        content: SizedBox(
          width: 390,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (calls.active)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 12),
                    child: Text('Joining will leave your current call.'),
                  ),
                const Text(
                  'Calls use LiveKit’s encrypted transport. Call audio and video are not end-to-end encrypted.',
                ),
                const SizedBox(height: 12),
                const Text(
                  'Your camera stays off. You choose when to share your screen.',
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Turn on my microphone'),
                  value: microphone,
                  onChanged: (value) =>
                      update(() => microphone = value == true),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(microphone ? 'Join call' : 'Join muted'),
          ),
        ],
      ),
    ),
  );
  if (okay != true || !context.mounted) return;
  await _tryCall(context, () async {
    c.store.social.callPreferences['privacyReviewed'] = true;
    await c.store.save();
    final call = invitation ?? await calls.start(target);
    await calls.join(call, microphone: microphone);
    if (context.mounted && calls.active) {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => LoopCallScreen(controller: c)),
      );
    }
  }, onError: onError);
}

class LoopCallButton extends StatelessWidget {
  final LoopController controller;
  final CallContext target;
  const LoopCallButton({
    super.key,
    required this.controller,
    required this.target,
  });
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: controller.calls,
    builder: (_, _) => IconButton(
      tooltip: 'Start or join a call',
      icon: const Icon(Icons.call_outlined),
      onPressed: controller.calls.busy
          ? null
          : () => openLoopCall(context, controller, target),
    ),
  );
}

/// The invitation lives in the root overlay so settings/routes cannot hide it.
/// Opening it never starts device capture; Answer retains the join choices.
class LoopIncomingCallHost extends StatefulWidget {
  final LoopController controller;
  final Widget child;
  final GlobalKey<NavigatorState> navigatorKey;
  const LoopIncomingCallHost({
    super.key,
    required this.controller,
    required this.child,
    required this.navigatorKey,
  });
  @override
  State<LoopIncomingCallHost> createState() => LoopIncomingCallHostState();
}

class LoopIncomingCallHostState extends State<LoopIncomingCallHost> {
  bool _visible = false;
  bool _handling = false, _scheduled = false;
  CallSnapshot? get _incoming => widget.controller.calls.active
      ? null
      : widget.controller.calls.incoming.firstOrNull;
  @override
  void initState() {
    super.initState();
    widget.controller.calls.addListener(_sync);
    widget.controller.addListener(_sync);
    _sync();
  }

  @override
  void didUpdateWidget(covariant LoopIncomingCallHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.calls.removeListener(_sync);
      oldWidget.controller.removeListener(_sync);
      widget.controller.calls.addListener(_sync);
      widget.controller.addListener(_sync);
    }
    _sync();
  }

  void _sync() {
    if (_scheduled || !mounted) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted) return;
      final visible = _incoming != null && !_handling;
      if (visible != _visible) setState(() => _visible = visible);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _respond(CallSnapshot call, bool answer) async {
    if (_handling || _incoming?.id != call.id) return;
    _handling = true;
    setState(() => _visible = false);
    final callContext = widget.navigatorKey.currentState?.overlay?.context;
    if (callContext == null) {
      _handling = false;
      _sync();
      return;
    }
    try {
      if (answer) {
        await openLoopCall(
          callContext,
          widget.controller,
          call.context.kind == 'direct'
              ? CallContext.direct(call.owner)
              : call.context,
          invitation: call,
        );
      } else {
        await _tryCall(
          callContext,
          () => widget.controller.calls.decline(call),
        );
      }
    } finally {
      _handling = false;
      _sync();
    }
  }

  Future<void> answer(CallSnapshot call) => _respond(call, true);

  @override
  void dispose() {
    widget.controller.calls.removeListener(_sync);
    widget.controller.removeListener(_sync);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      widget.child,
      if (_visible)
        AnimatedBuilder(
          animation: widget.controller.calls,
          builder: (context, _) {
            final call = _incoming;
            if (call == null || _handling) return const SizedBox.shrink();
            final c = widget.controller;
            final title = call.context.kind == 'direct'
                ? callMemberName(c, call.owner)
                : callTitle(c, call.context);
            return Positioned.fill(
              child: Stack(
                children: [
                  const ModalBarrier(
                    dismissible: false,
                    color: Color(0x66000000),
                  ),
                  SafeArea(
                    child: Center(
                      child: Dialog(
                        key: const Key('incomingCallOverlay'),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 390),
                          child: SingleChildScrollView(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  _avatar(c, call.owner, size: 72),
                                  const SizedBox(height: 16),
                                  Text(
                                    title,
                                    textAlign: TextAlign.center,
                                    style: Theme.of(
                                      context,
                                    ).textTheme.headlineSmall,
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    call.context.kind == 'group'
                                        ? 'Incoming group call'
                                        : 'Incoming voice call',
                                  ),
                                  const SizedBox(height: 24),
                                  Wrap(
                                    alignment: WrapAlignment.center,
                                    spacing: 16,
                                    runSpacing: 12,
                                    children: [
                                      FilledButton.icon(
                                        onPressed: () => _respond(call, false),
                                        style: FilledButton.styleFrom(
                                          backgroundColor: Theme.of(
                                            context,
                                          ).colorScheme.error,
                                        ),
                                        icon: const Icon(Icons.call_end),
                                        label: const Text('Decline'),
                                      ),
                                      FilledButton.icon(
                                        onPressed: () => _respond(call, true),
                                        icon: const Icon(Icons.call),
                                        label: const Text('Answer'),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
    ],
  );
}

/// A small persistent shelf; participant volume changes rebuild this subtree,
/// not the message list or composer.
class LoopCallShelf extends StatelessWidget {
  final LoopController controller;
  const LoopCallShelf({super.key, required this.controller});
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: controller.calls,
    builder: (_, _) {
      final calls = controller.calls,
          current = calls.current,
          incoming = calls.incoming.firstOrNull;
      if (current == null && incoming == null) return const SizedBox.shrink();
      final color = Theme.of(context).colorScheme;
      return Material(
        color: color.surfaceContainerHigh,
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Row(
              children: [
                Icon(
                  current == null
                      ? Icons.ring_volume_rounded
                      : Icons.headset_mic_outlined,
                  size: 21,
                  color: color.primary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: InkWell(
                    onTap: current == null
                        ? null
                        : () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (_) =>
                                  LoopCallScreen(controller: controller),
                            ),
                          ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          current == null && incoming!.context.kind == 'direct'
                              ? callMemberName(controller, incoming.owner)
                              : callTitle(
                                  controller,
                                  (current ?? incoming!).context,
                                ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        Text(
                          current == null
                              ? 'Incoming call'
                              : calls.phase == CallPhase.connected
                              ? '${calls.media.peers.length} connected · tap to open'
                              : calls.phase.name,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                ),
                if (current != null) ...[
                  IconButton(
                    tooltip: calls.muted
                        ? 'Unmute microphone'
                        : 'Mute microphone',
                    onPressed: calls.controlBusy
                        ? null
                        : () => _tryCall(context, calls.toggleMicrophone),
                    icon: Icon(
                      calls.muted ? Icons.mic_off_outlined : Icons.mic_none,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Leave call',
                    onPressed: () => _tryCall(context, calls.leave),
                    icon: Icon(Icons.call_end_rounded, color: color.error),
                  ),
                ] else ...[
                  TextButton(
                    onPressed: () =>
                        _tryCall(context, () => calls.decline(incoming!)),
                    child: const Text('Decline'),
                  ),
                  FilledButton(
                    onPressed: () => openLoopCall(
                      context,
                      controller,
                      incoming!.context.kind == 'direct'
                          ? CallContext.direct(incoming.owner)
                          : incoming.context,
                      invitation: incoming,
                    ),
                    child: const Text('Answer'),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    },
  );
}

class LoopCallScreen extends StatefulWidget {
  final LoopController controller;
  const LoopCallScreen({super.key, required this.controller});
  @override
  State<LoopCallScreen> createState() => _LoopCallScreenState();
}

class _LoopCallScreenState extends State<LoopCallScreen> {
  LoopController get c => widget.controller;
  bool get _stage => c.calls.current?.stage == true;
  bool _speaker(String id) => c.calls.current?.speakers.contains(id) == true;
  final _talkFocus = FocusNode();
  bool _talkMode = false, _talkHeld = false;
  @override
  void dispose() {
    unawaited(c.calls.pushToTalk(false));
    _talkFocus.dispose();
    super.dispose();
  }

  Future<void> _share() async {
    if (c.calls.sharing) return c.calls.screen(false);
    String? source;
    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      // Public picker in the pinned LiveKit SDK; no private SDK APIs are used.
      // ignore: experimental_member_use
      source = await lk.ScreenSelectDialog.show(context);
      if (source == null) return;
    }
    if (!mounted) return;
    final okay = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Share your screen?'),
        content: const Text(
          'People in this call can see what you share, including visible notifications. Screen sharing stops when you leave. System audio is not shared.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Share'),
          ),
        ],
      ),
    );
    if (okay == true) await c.calls.screen(true, source: source);
  }

  Future<void> _devices() async {
    final devices = await c.calls.media.devices();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Call devices'),
        children: [
          if (devices.isEmpty)
            const Padding(
              padding: EdgeInsets.all(20),
              child: Text('Your system manages call devices.'),
            ),
          for (final device in devices)
            SimpleDialogOption(
              onPressed: () => _tryCall(ctx, () async {
                await c.calls.selectDevice(device);
                if (ctx.mounted) Navigator.pop(ctx);
              }),
              child: ListTile(
                dense: true,
                leading: Icon(
                  device.kind == 'audioinput'
                      ? Icons.mic_none
                      : device.kind == 'videoinput'
                      ? Icons.videocam_outlined
                      : Icons.headphones,
                ),
                title: Text(
                  device.label.isEmpty ? 'System device' : device.label,
                ),
                subtitle: Text(switch (device.kind) {
                  'audioinput' => 'Microphone',
                  'audiooutput' => 'Speakers / headphones',
                  _ => 'Camera',
                }),
                trailing:
                    device.kind == 'audioinput' &&
                        device.deviceId == c.calls.media.inputDeviceId
                    ? const Icon(Icons.check_rounded)
                    : null,
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _raisedHands() async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AnimatedBuilder(
        animation: c.calls,
        builder: (ctx, _) {
          final call = c.calls.current;
          final server = c.communities.servers
              .where((s) => s.id == call?.context.server)
              .firstOrNull;
          final raised = call?.raised ?? const <String>[];
          return AlertDialog(
            title: const Text('Raised hands'),
            content: SizedBox(
              width: 360,
              height: 280,
              child: raised.isEmpty
                  ? const Center(child: Text('Nobody has raised a hand.'))
                  : ListView(
                      children: [
                        for (final id in raised)
                          ListTile(
                            title: Text(callMemberName(c, id)),
                            leading: const Icon(Icons.front_hand_outlined),
                            trailing: IconButton(
                              tooltip: 'Invite to speak',
                              icon: const Icon(Icons.mic_none),
                              onPressed:
                                  c.calls.controlBusy ||
                                      server?.mayModerate(
                                            c.calls.identity,
                                            id,
                                            'manageChannel',
                                            call?.context.channel,
                                          ) !=
                                          true
                                  ? null
                                  : () => _tryCall(
                                      ctx,
                                      () =>
                                          c.calls.moderate(id, 'speaker', true),
                                    ),
                            ),
                          ),
                      ],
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
      ),
    );
  }

  Future<void> _person(CallPeer peer) async {
    var volume = 1.0;
    final call = c.calls.current;
    final server = c.communities.servers
        .where((s) => s.id == call?.context.server)
        .firstOrNull;
    final group = c.store.groups[call?.context.group];
    bool mayModerate(String action) {
      if (call == null || peer.local || peer.identity == c.identity.id) {
        return false;
      }
      if (call.context.kind == 'channel') {
        return server?.mayModerate(
              c.calls.identity,
              peer.identity,
              action == 'disconnect'
                  ? 'move'
                  : action == 'speaker'
                  ? 'manageChannel'
                  : 'mute',
              call.context.channel,
            ) ==
            true;
      }
      if (call.context.kind != 'group' || group == null) return false;
      if (!group.members.contains(peer.identity) ||
          peer.identity == group.ownerId) {
        return false;
      }
      return group.ownerId == c.identity.id ||
          group.admins.contains(c.identity.id) &&
              !group.admins.contains(peer.identity);
    }

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          title: Text(callMemberName(c, peer.identity)),
          content: SizedBox(
            width: 320,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('Volume for you'),
                  Slider(
                    value: volume,
                    onChanged: (v) {
                      update(() => volume = v);
                      unawaited(c.calls.media.volume(peer.identity, v));
                    },
                  ),
                  const Text('Soundboard volume for you'),
                  Slider(
                    value: c.calls.effects.volumes[peer.identity] ?? 1.0,
                    onChanged: (value) {
                      update(() {});
                      unawaited(
                        _tryCall(
                          ctx,
                          () => c.calls.effects.volume(peer.identity, value),
                        ),
                      );
                    },
                  ),
                  if (call?.stage == true)
                    Text(_speaker(peer.identity) ? 'Speaker' : 'Audience'),
                  if (call?.raised.contains(peer.identity) == true)
                    const Text('Hand raised'),
                  for (final action in [
                    if (call?.stage == true) 'speaker',
                    'mute',
                    'deafen',
                    'disconnect',
                  ])
                    if (mayModerate(action))
                      ListTile(
                        title: Text(switch (action) {
                          'mute' =>
                            call!.moderated(peer.identity, 'muted')
                                ? 'Remove server mute'
                                : 'Mute for everyone',
                          'deafen' =>
                            call!.moderated(peer.identity, 'deafened')
                                ? 'Restore hearing'
                                : 'Deafen participant',
                          'speaker' =>
                            _speaker(peer.identity)
                                ? 'Move to audience'
                                : 'Invite to speak',
                          _ => 'Disconnect participant',
                        }),
                        onTap: () => _tryCall(ctx, () async {
                          await c.calls.moderate(
                            peer.identity,
                            action,
                            action == 'speaker'
                                ? !_speaker(peer.identity)
                                : !call!.moderated(
                                    peer.identity,
                                    action == 'mute'
                                        ? 'muted'
                                        : action == 'deafen'
                                        ? 'deafened'
                                        : 'disconnected',
                                  ),
                          );
                          if (ctx.mounted) Navigator.pop(ctx);
                        }),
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
        ),
      ),
    );
  }

  Widget _peer(CallPeer peer) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surfaceContainer,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => _person(peer),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: peer.speaking ? colors.primary : colors.outlineVariant,
              width: peer.speaking ? 2 : 1,
            ),
          ),
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (peer.videos.isNotEmpty)
                ClipRRect(
                  borderRadius: BorderRadius.circular(13),
                  child: lk.VideoTrackRenderer(
                    peer.videos.first.track,
                    fit: peer.videos.first.screen
                        ? lk.VideoViewFit.contain
                        : lk.VideoViewFit.cover,
                  ),
                )
              else
                Center(child: _avatar(c, peer.identity, size: 68)),
              Align(
                alignment: Alignment.bottomCenter,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: colors.surface.withValues(alpha: .9),
                    borderRadius: const BorderRadius.vertical(
                      bottom: Radius.circular(13),
                    ),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${callMemberName(c, peer.identity)}${peer.local ? ' · You' : ''}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            if (_stage)
                              Text(
                                '${_speaker(peer.identity) ? 'Speaker' : 'Audience'}${c.calls.current!.raised.contains(peer.identity) ? ' · Hand raised' : ''}',
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                          ],
                        ),
                      ),
                      if (peer.muted)
                        const Icon(Icons.mic_off_outlined, size: 16),
                      Tooltip(
                        message: 'Connection: ${peer.quality}',
                        child: Icon(
                          Icons.signal_cellular_alt,
                          size: 15,
                          color:
                              peer.quality == 'poor' || peer.quality == 'lost'
                              ? colors.error
                              : colors.primary,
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
    );
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: c.calls,
    builder: (_, _) {
      final calls = c.calls;
      final peers = calls.media.peers.toList();
      if (_stage) {
        peers.sort(
          (a, b) => (_speaker(b.identity) ? 1 : 0).compareTo(
            _speaker(a.identity) ? 1 : 0,
          ),
        );
      }
      return Scaffold(
        appBar: AppBar(
          title: Text(
            calls.current == null
                ? 'Call ended'
                : callTitle(c, calls.current!.context),
          ),
          actions: [
            IconButton(
              tooltip: 'Call devices',
              onPressed: calls.connected
                  ? () => _tryCall(context, _devices)
                  : null,
              icon: const Icon(Icons.settings_input_component_outlined),
            ),
          ],
        ),
        body: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
                child: Text(
                  calls.error ??
                      switch (calls.phase) {
                        CallPhase.connected =>
                          'Connected · ${peers.length} ${peers.length == 1 ? 'person' : 'people'}',
                        CallPhase.reconnecting => 'Reconnecting…',
                        CallPhase.joining => 'Connecting…',
                        _ => 'You left the call.',
                      },
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
              CallReactionStrip(controller: c),
              Expanded(
                child: peers.isEmpty
                    ? Center(
                        child: Text(
                          calls.active
                              ? 'Connecting to the call…'
                              : 'Your microphone and camera are off.',
                        ),
                      )
                    : LayoutBuilder(
                        builder: (context, box) {
                          final columns = peers.length.clamp(
                            1,
                            box.maxWidth < 620
                                ? 1
                                : box.maxWidth < 1000
                                ? 2
                                : 3,
                          );
                          final width =
                              ((box.maxWidth - 32 - (columns - 1) * 12) /
                                      columns)
                                  .clamp(1.0, double.infinity);
                          final height = (width / 1.6).clamp(
                            150.0,
                            (box.maxHeight - 32).clamp(150.0, 440.0),
                          );
                          return GridView.builder(
                            padding: const EdgeInsets.all(16),
                            itemCount: peers.length,
                            gridDelegate:
                                SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: columns,
                                  mainAxisExtent: height,
                                  crossAxisSpacing: 12,
                                  mainAxisSpacing: 12,
                                ),
                            itemBuilder: (_, index) => _peer(peers[index]),
                          );
                        },
                      ),
              ),
              if (calls.active)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  child: Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      IconButton.filledTonal(
                        tooltip: 'Call reactions & soundboard',
                        onPressed: calls.connected
                            ? () => showCallExpressions(context, c)
                            : null,
                        icon: const Icon(Icons.add_reaction_outlined),
                      ),
                      if (_stage && !_speaker(calls.identity))
                        FilledButton.tonalIcon(
                          onPressed: !calls.connected || calls.controlBusy
                              ? null
                              : () => _tryCall(
                                  context,
                                  () => calls.raiseHand(
                                    !calls.current!.raised.contains(
                                      calls.identity,
                                    ),
                                  ),
                                ),
                          icon: const Icon(Icons.front_hand_outlined),
                          label: Text(
                            calls.current!.raised.contains(calls.identity)
                                ? 'Lower hand'
                                : 'Raise hand',
                          ),
                        ),
                      if (_stage)
                        OutlinedButton.icon(
                          onPressed: _raisedHands,
                          icon: const Icon(Icons.front_hand_outlined),
                          label: Text(
                            'Raised hands (${calls.current!.raised.length})',
                          ),
                        ),
                      IconButton.filledTonal(
                        tooltip: calls.muted
                            ? 'Unmute microphone'
                            : 'Mute microphone',
                        onPressed:
                            calls.controlBusy ||
                                !calls.publishSources.contains('microphone')
                            ? null
                            : () => _tryCall(context, calls.toggleMicrophone),
                        icon: Icon(
                          calls.muted ? Icons.mic_off_outlined : Icons.mic_none,
                        ),
                      ),
                      IconButton.filledTonal(
                        tooltip: calls.deafened ? 'Undeafen' : 'Deafen',
                        onPressed: calls.controlBusy
                            ? null
                            : () => _tryCall(context, calls.toggleDeafen),
                        icon: Icon(
                          calls.deafened
                              ? Icons.headset_off_outlined
                              : Icons.headphones,
                        ),
                      ),
                      IconButton.filledTonal(
                        tooltip: calls.cameraOn
                            ? 'Turn camera off'
                            : 'Turn camera on',
                        onPressed:
                            calls.controlBusy ||
                                !calls.publishSources.contains('camera')
                            ? null
                            : () => _tryCall(context, calls.toggleCamera),
                        icon: Icon(
                          calls.cameraOn
                              ? Icons.videocam
                              : Icons.videocam_off_outlined,
                        ),
                      ),
                      IconButton.filledTonal(
                        tooltip: calls.sharing
                            ? 'Stop screen sharing'
                            : 'Share screen',
                        onPressed:
                            calls.controlBusy ||
                                !calls.publishSources.contains('screen_share')
                            ? null
                            : () => _tryCall(context, _share),
                        icon: Icon(
                          calls.sharing
                              ? Icons.stop_screen_share_outlined
                              : Icons.screen_share_outlined,
                        ),
                      ),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: Theme.of(context).colorScheme.error,
                          foregroundColor: Theme.of(
                            context,
                          ).colorScheme.onError,
                        ),
                        onPressed: () => _tryCall(context, calls.leave),
                        icon: const Icon(Icons.call_end),
                        label: const Text('Leave'),
                      ),
                    ],
                  ),
                ),
              if (calls.active && calls.publishSources.contains('microphone'))
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      FilterChip(
                        label: const Text('Push to talk'),
                        selected: _talkMode,
                        onSelected: (v) {
                          setState(() => _talkMode = v);
                          if (v && !calls.muted) {
                            unawaited(
                              _tryCall(context, calls.toggleMicrophone),
                            );
                          }
                        },
                      ),
                      if (_talkMode)
                        Padding(
                          padding: const EdgeInsets.only(left: 10),
                          child: Focus(
                            focusNode: _talkFocus,
                            onFocusChange: (focus) {
                              if (!focus) {
                                _talkHeld = false;
                                unawaited(
                                  _tryCall(
                                    context,
                                    () => calls.pushToTalk(false),
                                  ),
                                );
                              }
                            },
                            onKeyEvent: (_, event) {
                              if (event.logicalKey !=
                                  LogicalKeyboardKey.space) {
                                return KeyEventResult.ignored;
                              }
                              if (event is KeyDownEvent && !_talkHeld) {
                                _talkHeld = true;
                                unawaited(
                                  _tryCall(
                                    context,
                                    () => calls.pushToTalk(true),
                                  ),
                                );
                              }
                              if (event is KeyUpEvent) {
                                _talkHeld = false;
                                unawaited(
                                  _tryCall(
                                    context,
                                    () => calls.pushToTalk(false),
                                  ),
                                );
                              }
                              return KeyEventResult.handled;
                            },
                            child: Listener(
                              onPointerDown: (_) => _tryCall(
                                context,
                                () => calls.pushToTalk(true),
                              ),
                              onPointerUp: (_) => _tryCall(
                                context,
                                () => calls.pushToTalk(false),
                              ),
                              onPointerCancel: (_) => _tryCall(
                                context,
                                () => calls.pushToTalk(false),
                              ),
                              child: OutlinedButton(
                                onPressed: () => _talkFocus.requestFocus(),
                                child: const Text(
                                  'Hold to talk · Space when focused',
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );
}
