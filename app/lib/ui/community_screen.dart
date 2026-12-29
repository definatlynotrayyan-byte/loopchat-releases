import 'server_brand_visual.dart';
import 'mention_suggestions.dart';
import 'mention_composer.dart';
import 'reply_preview.dart';
import '../core/alert_policy.dart';
import 'forward_message.dart';
import 'member_profile_dialog.dart';
import 'server_discovery.dart';
import 'role_editor.dart';
import 'reaction_picker.dart';
import 'compact_reaction.dart';
import 'dart:async';
import 'dart:io';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import '../controller.dart';
import '../core/communities.dart';
import '../core/identity.dart';
import '../core/models.dart';
import '../core/time_labels.dart';
import 'message_row.dart';
import 'message_receipt.dart';
import '../core/message_receipts.dart';
import 'message_text.dart';
import 'motion.dart';
import 'profile_widgets.dart';
import 'call_widgets.dart';
import '../core/live_calls.dart';
import '../core/social.dart';
import '../core/file_attachment.dart';
import '../core/profile.dart';
import '../platform/file_transfers.dart';
import '../platform/clipboard_sharing.dart';
import 'file_attachment_card.dart';
import 'voice_recorder.dart';
import 'photo_camera.dart';
import 'expression_picker.dart';
import '../core/server_layout.dart';
import 'server_branding_widgets.dart';
import 'server_expression_library.dart';
import '../platform/server_expressions.dart';
import '../platform/gif_catalog.dart';
import 'gif_picker.dart';
import 'emoji_gif_picker.dart';
import '../core/server_invite.dart';
import 'problem_feedback.dart';
import 'banned_words_dialog.dart';
import 'poll_editor.dart';
import 'poll_card.dart';
import '../core/polls.dart';
part 'community_safety.dart';
part 'community_threads.dart';
part 'community_events.dart';
part 'community_onboarding.dart';
part 'community_channels.dart';
part 'server_navigation.dart';

// A dialog result arrives before its reverse transition finishes. Keep owned
// controllers alive until the route has actually removed its text fields.
Future<T?> _showCommunityDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
}) async {
  final navigator = Navigator.of(context, rootNavigator: true);
  final route = DialogRoute<T>(
    context: context,
    builder: builder,
    barrierDismissible: barrierDismissible,
    themes: InheritedTheme.capture(from: context, to: navigator.context),
  );
  final result = await navigator.push(route);
  await route.completed;
  return result;
}

/// Community navigation extends the current message-row design. Existing DM
/// and group-DM routes remain intact, including drafts, history and transport.
class CommunityScreen extends StatefulWidget {
  final LoopController controller;
  final String? initialChannel;
  final GifCatalog? gifCatalog;
  final bool embedded;
  final String? initialServer, initialAction;
  final int actionToken;
  final Widget? navigation;
  final ValueChanged<String>? onServerSelected, onMessageMember;
  const CommunityScreen({
    super.key,
    required this.controller,
    this.initialChannel,
    this.gifCatalog,
    this.embedded = false,
    this.initialServer,
    this.initialAction,
    this.actionToken = 0,
    this.navigation,
    this.onServerSelected,
    this.onMessageMember,
  });
  @override
  State<CommunityScreen> createState() => _CommunityScreenState();
}

class _CommunityScreenState extends State<CommunityScreen>
    with WidgetsBindingObserver {
  LoopController get c => widget.controller;
  late final _gifCatalog = widget.gifCatalog ?? GifCatalog();
  bool _choosingGif = false;
  late final _text = MentionEditingController(label: _mentionLabel);
  String _mentionLabel(String token) {
    if (token.startsWith('<@&')) {
      return selected?.roles[token.substring(3, token.length - 1)]?['name']
              as String? ??
          'Role';
    }
    return _name(token.substring(2, token.length - 1));
  }

  final _search = TextEditingController();
  final _historySearch = TextEditingController();
  String _messageQuery = '';
  bool _searchingMessages = false, _pinsOnly = false;
  Timer? _historySearchTimer;
  final _scroll = ScrollController(),
      _focus = FocusNode(),
      _scaffold = GlobalKey<ScaffoldState>();
  String? _server, _channel, _reply;
  String? _error;
  bool _busy = false,
      _sending = false,
      _draftLoading = false,
      _members = false,
      _away = false;
  int _newCount = 0;
  int? _historyEnd;
  String? _highlighted;
  Timer? _highlightTimer;
  final _messageKeys = <String, GlobalKey>{};
  List<ChatMessage> _historyRows = [];

  Timer? _draftTimer;
  final _staged = <String, List<FileAttachment>>{};
  final _collapsedCategories = <String>{};
  final _voiceErrors = <String, String>{};
  Map<String, Map<String, ({int messages, int unread, int latest})>> _activity =
      {};
  String _forumSort = 'activity';
  String? _forumTag;
  bool _forumUnread = false;
  ({int messages, int unread, int latest}) _channelActivity(
    String server,
    String channel,
  ) => _activity[server]?[channel] ?? (messages: 0, unread: 0, latest: 0);
  bool _preparing = false, _pasting = false;
  StreamSubscription<ChatMessage>? _arrivals;
  CommunityServer? get selected =>
      c.communities.servers.where((s) => s.id == _server).firstOrNull;
  void _threadUi(VoidCallback action) {
    if (mounted) setState(action);
  }

  Iterable<MapEntry<String, dynamic>> get _shownMembers {
    final server = selected;
    if (server == null) return const [];
    final channel = server.channels[_channel];
    final members = channel?['parent'] == null
        ? null
        : (channel['members'] as List).toSet();
    final rows = server.members.entries
        .where((entry) => members == null || members.contains(entry.key))
        .toList();
    rows.sort((a, b) {
      if (a.key == b.key) return 0;
      if (a.key == server.owner) return -1;
      if (b.key == server.owner) return 1;
      final ah = server.hoistedRole(a.key), bh = server.hoistedRole(b.key);
      final order = (bh?['position'] as int? ?? -1).compareTo(
        ah?['position'] as int? ?? -1,
      );
      return order == 0 ? _name(a.key).compareTo(_name(b.key)) : order;
    });
    return rows;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _channel = widget.initialChannel;
    _server =
        widget.initialServer ??
        (_channel == null
            ? null
            : c.communities.serverForChannel(_channel!)?.id);
    _initialAction();
    c.addListener(_changed);
    unawaited(c.calls.refresh(force: true));
    _text.addListener(_draftChanged);
    _scroll.addListener(_scrolled);
    _loadDraft();
    _arrivals = c.receivedMessages.listen((m) {
      if (!mounted || m.groupId != _channel || m.communityServerId != _server) {
        return;
      }
      if (_away) {
        setState(() => _newCount++);
      } else {
        unawaited(c.communities.markRead(_channel!).catchError(_failed));
        _latest();
      }
    });
    _run(() async {
      if (!c.onlineNameRegistered) await c.refreshOnlineFriends();
      await c.communities.open();
      if (!mounted) return;
      _ensureSelection();
      _latest();
    });
  }

  void _changed() {
    if (!mounted) return;
    setState(_ensureSelection);
  }

  void _ensureSelection() {
    final servers = c.communities.servers;
    if (!servers.any((s) => s.id == _server)) {
      _saveDraft();
      _server = servers.firstOrNull?.id;
      _channel = null;
    }
    final channels = selected?.channels ?? {};
    final channel = channels[_channel];
    final voice =
        channel != null && ['voice', 'stage'].contains(channel['type']);
    if (!channels.containsKey(_channel) ||
        !selected!.can('view', _channel) ||
        !voice && !selected!.can('history', _channel)) {
      _saveDraft();
      _channel = channels.values
          .where(
            (v) =>
                v['permissions'].contains('history') &&
                ['text', 'announcement'].contains(v['type']),
          )
          .map((v) => v['id'] as String)
          .firstOrNull;
      _loadDraft();
    }
    c.communities.viewing(_away ? null : _channel);
  }

  void _failed(Object error) {
    if (mounted) {
      setState(() => _error = friendlyProblem(error.toString()));
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
      if (mounted) setState(() => _error = null);
    } catch (e) {
      _failed(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _loadDraft() {
    _draftLoading = true;
    _text.text = _channel == null ? '' : c.communities.draft(_channel!);
    _draftLoading = false;
  }

  void _draftChanged() {
    if (_draftLoading || _channel == null) return;
    final id = _channel!, draft = _text.messageText;
    _draftTimer?.cancel();
    _draftTimer = Timer(
      const Duration(milliseconds: 500),
      () => unawaited(c.communities.saveDraft(id, draft).catchError(_failed)),
    );
  }

  void _saveDraft() {
    _draftTimer?.cancel();
    if (_channel != null) {
      unawaited(
        c.communities
            .saveDraft(_channel!, _text.messageText)
            .catchError(c.report),
      );
    }
  }

  void _choose(String server, [String? channel]) {
    _saveDraft();
    setState(() {
      _server = server;
      _channel = channel;
      _reply = null;
      _historyEnd = null;
      _highlighted = null;
      _messageKeys.clear();
      _historySearchTimer?.cancel();
      _historySearch.clear();
      _messageQuery = '';
      _searchingMessages = false;
      _pinsOnly = false;
      _away = false;
      _newCount = 0;
      _ensureSelection();
      _loadDraft();
    });
    _latest();
    widget.onServerSelected?.call(server);
    if (_scaffold.currentState?.isDrawerOpen == true) Navigator.pop(context);
  }

  void _initialAction() {
    if (widget.initialAction == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.initialAction!.startsWith('invite:')) {
        _join(invite: widget.initialAction!.substring(7));
        return;
      }
      switch (widget.initialAction) {
        case 'create':
          _create();
        case 'join':
          _join();
        case 'discover':
          _discover();
        case 'folders':
          _serverFolders();
      }
    });
  }

  @override
  void didUpdateWidget(covariant CommunityScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.initialServer != oldWidget.initialServer ||
        widget.initialChannel != oldWidget.initialChannel) {
      final server =
          widget.initialServer ??
          c.communities.serverForChannel(widget.initialChannel ?? '')?.id;
      if (server != null &&
          (server != _server || widget.initialChannel != _channel)) {
        _choose(server, widget.initialChannel);
      }
    }
    if (widget.actionToken != oldWidget.actionToken) _initialAction();
  }

  void _scrolled() {
    if (!_scroll.hasClients) return;
    final away = _historyEnd != null || _scroll.offset > 100;
    if (away != _away) {
      setState(() => _away = away);
      c.communities.viewing(away ? null : _channel);
    }
  }

  void _latest() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scroll.hasClients && !_away) {
        _scroll.jumpTo(0);
      }
    });
  }

  Future<void> _send() async {
    final s = selected, ch = _channel, value = _text.messageText;
    if (_sending || s == null || ch == null) return;
    final files = List<FileAttachment>.of(_staged[ch] ?? []);
    if (value.trim().isEmpty && files.isEmpty) return;
    final reply = _reply;
    var queued = 0;
    _draftTimer?.cancel();
    setState(() {
      _sending = true;
      _draftLoading = true;
      _text.clear();
      _draftLoading = false;
      _reply = null;
    });
    try {
      for (var i = 0; i < (files.isEmpty ? 1 : files.length); i++) {
        await c.communities.sendText(
          s.id,
          ch,
          i == 0 ? value : '',
          file: files.isEmpty ? null : files[i],
          reply: i == 0 ? reply : null,
          clearDraft: i == 0,
        );
        queued++;
        if (files.isNotEmpty) _staged[ch]?.remove(files[i]);
      }
      if (mounted && _channel == ch) {
        _away = false;
        _latest();
        _focus.requestFocus();
      }
    } catch (e) {
      if (queued == 0 && mounted && _channel == ch && _text.text.isEmpty) {
        _text.text = value;
        _reply = reply;
      }
      _failed(e);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _gifs({GifSelection? chosen}) async {
    final channel = _channel, server = selected, reply = _reply;
    if (_choosingGif ||
        channel == null ||
        server == null ||
        !server.can('send', channel) ||
        !server.can('history', channel)) {
      return;
    }
    setState(() => _choosingGif = true);
    FileAttachment? prepared;
    try {
      final selection =
          chosen ??
          await _showCommunityDialog<GifSelection>(
            context: context,
            builder: (_) => GifPicker(controller: c, catalog: _gifCatalog),
          );
      if (selection == null || !mounted) return;
      if (selection.expression != null) {
        await c.sendExpression(
          channel,
          selection.expression!,
          server: server.id,
          replyTo: reply,
        );
      } else if (selection.bookmark != null) {
        await c.communities.sendText(
          server.id,
          channel,
          selection.bookmark!.page,
          gif: selection.bookmark,
          reply: reply,
        );
      } else if (selection.asset != null) {
        if (!_mayAttach(channel)) {
          throw StateError('You cannot upload GIF files in this channel.');
        }
        final asset = selection.asset!;
        prepared = await c.localMedia.importBytes(asset.bytes, asset.name);
        await c.communities.sendText(
          server.id,
          channel,
          '',
          file: prepared,
          reply: reply,
        );
      }
      if (mounted && _channel == channel) {
        setState(() {
          _reply = null;
          _away = false;
        });
        _latest();
      }
    } catch (error) {
      if (prepared != null &&
          !c.store.messages.any((m) => m.file?.id == prepared!.id)) {
        await c.localMedia.remove(prepared).catchError(c.report);
      }
      _failed(error);
    } finally {
      if (mounted) setState(() => _choosingGif = false);
    }
  }

  Future<void> _emojiAndGifs() async {
    final result = await _showCommunityDialog<Object>(
      context: context,
      builder: (_) => EmojiGifPicker(controller: c, catalog: _gifCatalog),
    );
    if (!mounted) return;
    if (result is GifSelection) {
      await _gifs(chosen: result);
    } else if (result is String) {
      final selection = _text.selection;
      final start = selection.isValid ? selection.start : _text.text.length;
      final end = selection.isValid ? selection.end : _text.text.length;
      _text.value = TextEditingValue(
        text: _text.text.replaceRange(start, end, result),
        selection: TextSelection.collapsed(offset: start + result.length),
      );
      await c.rememberEmoji(result);
      _focus.requestFocus();
    }
  }

  bool _mayAttach(String channel) {
    final server = c.communities.serverForChannel(channel);
    return c.communities.supportsMedia &&
        server != null &&
        server.can('view', channel) &&
        server.can('history', channel) &&
        server.can('send', channel) &&
        server.can('upload', channel);
  }

  Future<void> _stagePaths(List<String> paths, String channel) async {
    if (_preparing || !_mayAttach(channel)) return;
    if ((_staged[channel]?.length ?? 0) + paths.length > 8) {
      _failed(StateError('Stage up to eight attachments at a time.'));
      return;
    }
    setState(() => _preparing = true);
    try {
      for (final path in paths) {
        if (await FileSystemEntity.type(path, followLinks: true) !=
            FileSystemEntityType.file) {
          throw StateError('Choose files, not folders.');
        }
        final file = await FileTransfers.stage(File(path));
        if (!mounted) return;
        setState(() => _staged.putIfAbsent(channel, () => []).add(file));
      }
    } catch (error) {
      _failed(error);
    } finally {
      if (mounted) setState(() => _preparing = false);
    }
  }

  Future<void> _stageCapture(MediaAsset asset, String channel) =>
      _stageBytes(asset.bytes, asset.name, channel);
  Future<void> _stageBytes(List<int> bytes, String name, String channel) async {
    if (!safeAttachmentName(name)) {
      throw const FormatException('Invalid capture name');
    }
    final folder = await Directory.systemTemp.createTemp(
      'loopchat-community-capture-',
    );
    try {
      final source = await File(
        '${folder.path}${Platform.pathSeparator}$name',
      ).writeAsBytes(bytes);
      await _stagePaths([source.path], channel);
    } finally {
      if (!folder.absolute.path.startsWith(
        '${Directory.systemTemp.absolute.path}${Platform.pathSeparator}',
      )) {
        throw StateError('Unexpected temporary capture directory');
      }
      await folder.delete(recursive: true);
    }
  }

  Future<void> _attach({String? action}) async {
    final channel = _channel;
    if (channel == null || selected?.can('send', channel) != true) return;
    final selection =
        action ??
        await showModalBottomSheet<String>(
          context: context,
          builder: (ctx) => SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final entry in {
                  'files': 'Photos, videos & files',
                  'poll': 'Create a poll',
                  'camera': 'Camera',
                  'voice': 'Voice message',
                  'expressions': 'Saved GIFs, emoji, stickers & clips',
                  if ((c.communities.state['features'] as List? ?? const [])
                      .contains('expressions-v1'))
                    'server-expressions': 'This server’s expressions',
                }.entries)
                  if (entry.key != 'voice' ||
                      selected!.can('voiceMessage', channel))
                    ListTile(
                      title: Text(entry.value),
                      leading: Icon(
                        entry.key == 'voice'
                            ? Icons.mic_none
                            : entry.key == 'camera'
                            ? Icons.photo_camera_outlined
                            : Icons.attach_file,
                      ),
                      onTap: () => Navigator.pop(ctx, entry.key),
                    ),
              ],
            ),
          ),
        );
    if (!mounted || selection == null) return;
    if (selection == 'poll') {
      final draft = await _showCommunityDialog<PollDraft>(
        context: context,
        builder: (_) => const PollEditor(),
      );
      if (draft != null && mounted) {
        await _run(
          () => c.createPoll(
            channel,
            draft.question,
            draft.options,
            multiple: draft.multiple,
            closesAt: draft.closesAt,
            server: selected!.id,
          ),
        );
      }
      return;
    }
    if (!_mayAttach(channel)) {
      _failed(StateError('You can’t attach files in this channel.'));
      return;
    }
    if (selection == 'server-expressions') {
      await _openServerExpressions(canSend: true);
      return;
    }
    if (selection == 'expressions') {
      final server = c.communities.serverForChannel(channel);
      if (server == null) return;
      final reply = _reply;
      final item = await showExpressionLibrary(
        context,
        c.expressions,
        serverNames: {for (final s in c.communities.servers) s.id: s.name},
      );
      if (item == null || !mounted) return;
      try {
        await c.sendExpression(
          channel,
          item,
          server: server.id,
          replyTo: reply,
        );
        if (mounted && _channel == channel) setState(() => _reply = null);
      } catch (error) {
        _failed(error);
      }
    } else if (selection == 'files') {
      final files = await openFiles();
      if (mounted && files.isNotEmpty) {
        await _stagePaths(files.map((f) => f.path).toList(), channel);
      }
    } else if (selection == 'camera') {
      final asset = await _showCommunityDialog<MediaAsset>(
        context: context,
        barrierDismissible: false,
        builder: (_) => const PhotoCamera(),
      );
      if (asset != null && mounted) await _stageCapture(asset, channel);
    } else {
      if ((_staged[channel]?.length ?? 0) >= 8) {
        _failed(StateError('Stage up to eight attachments at a time.'));
        return;
      }
      final file = await _showCommunityDialog<FileAttachment>(
        context: context,
        barrierDismissible: false,
        builder: (_) => const VoiceRecorder(),
      );
      if (file != null && mounted) {
        setState(() => _staged.putIfAbsent(channel, () => []).add(file));
      }
    }
  }

  Future<void> _paste() async {
    final channel = _channel;
    if (_pasting || channel == null) return;
    _pasting = true;
    try {
      final data = await ClipboardSharing.readAttachments();
      if (!mounted) return;
      if (data.paths.isNotEmpty || data.png != null) {
        if (!_mayAttach(channel)) {
          throw StateError('You cannot attach files in this channel.');
        }
        if (data.paths.isNotEmpty) {
          await _stagePaths(data.paths, channel);
        } else {
          await _stageBytes(data.png!, 'Screenshot.png', channel);
        }
      } else {
        final data = await Clipboard.getData(Clipboard.kTextPlain);
        if (mounted && _channel == channel && data?.text != null) {
          _text.value = ClipboardSharing.pasteText(_text.value, data!.text!);
        }
      }
    } catch (error) {
      _failed(error);
    } finally {
      _pasting = false;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _saveDraft();
      c.communities.setForeground(false);
    } else {
      c.communities.setForeground(true);
      unawaited(c.communities.sync().catchError(_failed));
    }
  }

  @override
  void dispose() {
    _saveDraft();
    _draftTimer?.cancel();
    _arrivals?.cancel();
    c.removeListener(_changed);
    c.communities.viewing(null);
    WidgetsBinding.instance.removeObserver(this);
    _text.dispose();
    _search.dispose();
    _historySearchTimer?.cancel();
    _highlightTimer?.cancel();
    _historySearch.dispose();
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<bool> _confirm(String title, String body) async =>
      await _showCommunityDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Confirm'),
            ),
          ],
        ),
      ) ??
      false;
  Future<String?> _input(
    String title, {
    String initial = '',
    String label = 'Name',
    int maxLength = 80,
    bool multiline = false,
    bool mentions = false,
  }) async {
    final editor = mentions
        ? (MentionEditingController(label: _mentionLabel)..text = initial)
        : TextEditingController(text: initial);
    String resultText() => editor is MentionEditingController
        ? editor.messageText.trim()
        : editor.text.trim();
    final result = await _showCommunityDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(
          controller: editor,
          autofocus: true,
          maxLength: maxLength,
          maxLines: multiline ? 5 : 1,
          decoration: InputDecoration(labelText: label),
          onSubmitted: (_) => Navigator.pop(ctx, resultText()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, resultText()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    editor.dispose();
    return result;
  }

  Future<void> _create() async {
    final name = TextEditingController(), description = TextEditingController();
    var template = 'friends', public = false, creating = false;
    String? nameError, created;
    final okay = await _showCommunityDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          title: const Text('Create a server'),
          content: SizedBox(
            width: 400,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: name,
                    autofocus: true,
                    maxLength: 80,
                    enabled: !creating,
                    onChanged: (_) => update(() => nameError = null),
                    decoration: InputDecoration(
                      labelText: 'Server name',
                      errorText: nameError,
                      errorMaxLines: 3,
                    ),
                  ),
                  TextField(
                    controller: description,
                    maxLength: 500,
                    decoration: const InputDecoration(labelText: 'Description'),
                  ),
                  DropdownButtonFormField<String>(
                    initialValue: template,
                    decoration: const InputDecoration(labelText: 'Template'),
                    items:
                        const [
                              'gaming',
                              'friends',
                              'development',
                              'study',
                              'creative',
                              'custom',
                            ]
                            .map(
                              (v) => DropdownMenuItem(
                                value: v,
                                child: Text(
                                  v[0].toUpperCase() + v.substring(1),
                                ),
                              ),
                            )
                            .toList(),
                    onChanged: (v) => update(() => template = v!),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Public server'),
                    subtitle: const Text(
                      'People can find and join it. Private servers require an invite.',
                    ),
                    value: public,
                    onChanged: (v) => update(() => public = v),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: creating ? null : () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: creating
                  ? null
                  : () async {
                      if (name.text.trim().isEmpty) {
                        update(
                          () => nameError =
                              'Oops, you forgot to name your server.',
                        );
                        return;
                      }
                      update(() {
                        creating = true;
                        nameError = null;
                      });
                      try {
                        created = await c.communities.create(
                          name.text.trim(),
                          description: description.text,
                          public: public,
                          template: template,
                        );
                        if (ctx.mounted) Navigator.pop(ctx, true);
                      } catch (problem) {
                        if (ctx.mounted) {
                          update(
                            () =>
                                nameError = friendlyProblem(problem.toString()),
                          );
                        }
                      } finally {
                        if (ctx.mounted) update(() => creating = false);
                      }
                    },
              child: Text(creating ? 'Creating…' : 'Create'),
            ),
          ],
        ),
      ),
    );
    if (okay == true && created != null && mounted) _choose(created!);
    name.dispose();
    description.dispose();
  }

  Future<void> _join({String? invite}) async {
    final value =
        invite ??
        await _input('Join a server', label: 'Invitation link or code');
    if (value == null || value.isEmpty) return;
    final code = ServerInvite.parse(value);
    if (code == null) {
      _failed(
        StateError(
          'Oops, that invitation link doesn’t look right. Check it and try again.',
        ),
      );
      return;
    }
    await _run(() async {
      final response = await c.communities.previewInvite(code),
          preview = response['preview'];
      if (!mounted) return;
      var notify = false, accepted = preview['rules'].isEmpty;
      final okay = await _showCommunityDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, update) => AlertDialog(
            title: Text('Join ${preview['name']}?'),
            content: SizedBox(
              width: 400,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(preview['description']),
                    if (preview['rules'].isNotEmpty) ...[
                      const SizedBox(height: 16),
                      Text(preview['rules']),
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('I agree to these rules'),
                        value: accepted,
                        onChanged: (v) => update(() => accepted = v == true),
                      ),
                    ],
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Notify me about messages'),
                      value: notify,
                      onChanged: (v) => update(() => notify = v == true),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: accepted ? () => Navigator.pop(ctx, true) : null,
                child: const Text('Join'),
              ),
            ],
          ),
        ),
      );
      if (okay == true) {
        await c.communities.join(
          invite: code,
          rulesVersion: preview['rulesVersion'],
          notify: notify,
        );
        if (mounted) {
          _choose(preview['id']);
          if (_supportsOnboarding) await _welcomeCommunity();
        }
      }
    });
  }

  Future<void> _discover() async {
    await _run(() async {
      if (!mounted) return;
      final choice = await showServerDiscovery(context, c.communities.call);
      if (choice == null || !mounted) return;
      if (!await _confirm(
        'Join ${choice['name']}?',
        choice['rules'].isEmpty
            ? 'Join this public server? Notifications start muted.'
            : choice['rules'],
      )) {
        return;
      }
      await c.communities.join(
        server: choice['id'],
        rulesVersion: choice['rulesVersion'],
      );
      if (mounted) _choose(choice['id']);
    });
  }

  Future<void> _invite() async {
    final s = selected;
    if (s == null) return;
    await _run(() async {
      final result = await c.communities.command(s.id, 'invite');
      final link = ServerInvite.link(result['invite']);
      if (!mounted) return;
      await _showCommunityDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Invite friends'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Send this invitation link to your friends. They can open it in LoopChat to join. It expires in 24 hours and allows 10 joins.',
              ),
              const SizedBox(height: 16),
              SelectableText(
                link,
                style: const TextStyle(fontFamily: 'monospace'),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Close'),
            ),
            FilledButton.icon(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: link));
                if (ctx.mounted) Navigator.pop(ctx);
              },
              icon: const Icon(Icons.copy),
              label: const Text('Copy invite link'),
            ),
          ],
        ),
      );
    });
  }

  Future<void> _channelEditor({String? channel}) async {
    final s = selected;
    if (s == null) return;
    final original = s.channels[channel];
    final name = TextEditingController(text: original?['name'] ?? ''),
        topic = TextEditingController(text: original?['topic'] ?? '');
    var type = original?['type'] ?? 'text', slow = original?['slowMode'] ?? 0;
    var category = original?['category'] as String? ?? '';
    var private =
        original?['overrides']?['everyone']?['deny']?.contains('view') == true;
    final allowed = <String>{};
    for (final entry in (original?['overrides'] as Map? ?? {}).entries) {
      if ((entry.value['allow'] as List? ?? []).contains('view')) {
        allowed.add(entry.key);
      }
    }
    final okay = await _showCommunityDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          title: Text(channel == null ? 'Create a channel' : 'Edit channel'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: name,
                    maxLength: 80,
                    decoration: const InputDecoration(labelText: 'Name'),
                  ),
                  if (channel == null)
                    DropdownButtonFormField<String>(
                      initialValue: type,
                      items: const [
                        DropdownMenuItem(
                          value: 'text',
                          child: Text('Text channel'),
                        ),
                        DropdownMenuItem(
                          value: 'announcement',
                          child: Text('Announcements'),
                        ),
                        DropdownMenuItem(
                          value: 'voice',
                          child: Text('Voice channel'),
                        ),
                        DropdownMenuItem(value: 'stage', child: Text('Stage')),
                        DropdownMenuItem(value: 'forum', child: Text('Forum')),
                      ],
                      onChanged: (v) => update(() => type = v),
                    ),
                  TextField(
                    controller: topic,
                    maxLength: 500,
                    decoration: const InputDecoration(labelText: 'Topic'),
                  ),
                  DropdownButtonFormField<String>(
                    key: const Key('channelCategory'),
                    initialValue: category,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Category'),
                    items: [
                      const DropdownMenuItem(
                        value: '',
                        child: Text('No category'),
                      ),
                      for (final group in _sortedCommunityEntries(
                        s.categories.values,
                      ))
                        DropdownMenuItem(
                          value: group['id'] as String,
                          child: Text(
                            group['name'],
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: (v) => update(() => category = v ?? ''),
                  ),
                  DropdownButtonFormField<int>(
                    initialValue: slow,
                    decoration: const InputDecoration(labelText: 'Slow mode'),
                    items: [0, 5, 10, 30, 60, 300, 3600]
                        .map(
                          (s) => DropdownMenuItem(
                            value: s,
                            child: Text(s == 0 ? 'Off' : '$s seconds'),
                          ),
                        )
                        .toList(),
                    onChanged: (v) => update(() => slow = v!),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Private channel'),
                    value: private,
                    onChanged: (v) => update(() => private = v),
                  ),
                  if (private)
                    for (final role in s.roles.entries.where(
                      (entry) => entry.key != 'everyone',
                    ))
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(role.value['name']),
                        subtitle: const Text('Role access'),
                        value: allowed.contains(role.key),
                        onChanged: (v) => update(
                          () => v == true
                              ? allowed.add(role.key)
                              : allowed.remove(role.key),
                        ),
                      ),
                  if (private)
                    for (final member in s.members.entries.where(
                      (e) => e.key != s.owner,
                    ))
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          member.value['name'] ?? member.key.substring(0, 8),
                        ),
                        subtitle: Text('@${member.value['username'] ?? ''}'),
                        value: allowed.contains(member.key),
                        onChanged: (v) => update(
                          () => v == true
                              ? allowed.add(member.key)
                              : allowed.remove(member.key),
                        ),
                      ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    if (okay == true) {
      await _run(() async {
        final id = channel ?? randomId();
        final overrides = Map<String, dynamic>.from(
          original?['overrides'] ?? {},
        );
        Map<String, dynamic> entry(String subject) =>
            Map<String, dynamic>.from(overrides[subject] ?? {});
        final everyone = entry('everyone');
        final baseAllow = Set<String>.from(everyone['allow'] ?? []);
        final baseDeny = Set<String>.from(everyone['deny'] ?? []);
        if (private) {
          baseDeny.add('view');
          baseAllow.remove('view');
        } else {
          baseDeny.remove('view');
        }
        if (type == 'announcement') {
          baseDeny.add('send');
          baseAllow.remove('send');
        }
        overrides['everyone'] = {
          'allow': baseAllow.toList(),
          'deny': baseDeny.toList(),
        };
        if (private) {
          for (final subject in {
            ...s.members.keys,
            ...s.roles.keys,
          }.where((id) => id != 'everyone' && id != s.owner)) {
            final value = entry(subject),
                grant = Set<String>.from(value['allow'] ?? []),
                deny = Set<String>.from(value['deny'] ?? []);
            if (allowed.contains(subject)) {
              grant.add('view');
              deny.remove('view');
            } else {
              grant.remove('view');
            }
            if (grant.isNotEmpty ||
                deny.isNotEmpty ||
                overrides.containsKey(subject)) {
              overrides[subject] = {
                'allow': grant.toList(),
                'deny': deny.toList(),
              };
            }
          }
        }
        await c.communities.command(
          s.id,
          channel == null ? 'channel-create' : 'channel-edit',
          {
            'channel': id,
            'name': name.text,
            if (channel == null) 'type': type,
            'topic': topic.text,
            'slowMode': slow,
            'category': category.isEmpty ? null : category,
            'overrides': overrides,
          },
        );
        if (mounted) _choose(s.id, id);
      });
    }
    name.dispose();
    topic.dispose();
  }

  Future<void> _settings() async {
    final s = selected;
    if (s == null) return;
    if (!s.can('manageServer')) {
      if (s.can('manageChannel')) await _voiceLimits(s);
      return;
    }
    final name = TextEditingController(text: s.name),
        description = TextEditingController(text: s.description),
        rules = TextEditingController(text: s.data['rules']);
    var visibility = s.data['public'] != true
        ? 'private'
        : s.data['discoverable'] == false
        ? 'unlisted'
        : 'listed';
    final tags = TextEditingController(
      text: (s.data['tags'] as List? ?? []).join(', '),
    );
    var category = s.data['category'] as String? ?? 'other';
    final okay = await _showCommunityDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) => AlertDialog(
          title: const Text('Server settings'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (s.owner == c.identity.id)
                    OutlinedButton.icon(
                      onPressed: () => _bannedWords(s.id),
                      icon: const Icon(Icons.rule),
                      label: const Text('Banned words & punishments'),
                    ),
                  TextField(
                    controller: name,
                    maxLength: 80,
                    decoration: const InputDecoration(labelText: 'Name'),
                  ),
                  TextField(
                    controller: description,
                    maxLength: 500,
                    decoration: const InputDecoration(labelText: 'Description'),
                  ),
                  TextField(
                    controller: rules,
                    maxLength: 4096,
                    minLines: 2,
                    maxLines: 6,
                    decoration: const InputDecoration(labelText: 'Rules'),
                  ),
                  DropdownButtonFormField<String>(
                    initialValue: visibility,
                    decoration: const InputDecoration(labelText: 'Visibility'),
                    items: const [
                      DropdownMenuItem(
                        value: 'private',
                        child: Text('Private · invitation only'),
                      ),
                      DropdownMenuItem(
                        value: 'unlisted',
                        child: Text('Public · unlisted'),
                      ),
                      DropdownMenuItem(
                        value: 'listed',
                        child: Text('Public · discoverable'),
                      ),
                    ],
                    onChanged: (v) => update(() => visibility = v!),
                  ),
                  DropdownButtonFormField<String>(
                    initialValue: category,
                    decoration: const InputDecoration(labelText: 'Category'),
                    items: [
                      for (final value in [
                        'gaming',
                        'development',
                        'art',
                        'study',
                        'friends',
                        'other',
                      ])
                        DropdownMenuItem(value: value, child: Text(value)),
                    ],
                    onChanged: (v) => update(() => category = v!),
                  ),
                  TextField(
                    controller: tags,
                    maxLength: 198,
                    decoration: const InputDecoration(
                      labelText: 'Tags',
                      helperText: 'Up to 8 short tags, separated by commas',
                    ),
                  ),
                  if (s.can('manageChannel'))
                    TextButton.icon(
                      onPressed: () => _voiceLimits(s),
                      icon: const Icon(Icons.headphones_outlined),
                      label: const Text('Voice channel member limits'),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    if (okay == true) {
      await _run(
        () => c.communities.command(s.id, 'edit', {
          'name': name.text,
          'description': description.text,
          'rules': rules.text,
          'public': visibility != 'private',
          'discoverable': visibility == 'listed',
          'category': category,
          'tags': tags.text
              .split(',')
              .map((v) => v.trim())
              .where((v) => v.isNotEmpty)
              .toList(),
        }),
      );
    }
    name.dispose();
    description.dispose();
    rules.dispose();
    tags.dispose();
  }

  Future<void> _roleEditor() async {
    final s = selected;
    if (s == null || !s.can('manageRole')) return;
    final choice = await _showCommunityDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Manage roles'),
        children: [
          for (final role
              in s.roles.values.toList()..sort(
                (a, b) =>
                    (b['position'] as int).compareTo(a['position'] as int),
              ))
            ListTile(
              title: Text('${role['icon'] ?? ''} ${role['name']}'.trim()),
              subtitle: Text('Position ${role['position']}'),
              enabled: s.canManageRole(c.identity.id, role['id']),
              onTap: s.canManageRole(c.identity.id, role['id'])
                  ? () => Navigator.pop(ctx, role['id'])
                  : null,
            ),
          ListTile(
            leading: const Icon(Icons.add),
            title: const Text('Create a role'),
            enabled: s.memberRank(c.identity.id) > 1,
            onTap: s.memberRank(c.identity.id) > 1
                ? () => Navigator.pop(ctx, randomId())
                : null,
          ),
        ],
      ),
    );
    if (choice == null || !mounted) return;
    await _showCommunityDialog<void>(
      context: context,
      builder: (_) => RoleEditorDialog(
        server: s,
        role: choice,
        actor: c.identity.id,
        save: (op, data) async {
          await c.communities.command(s.id, op, data);
        },
      ),
    );
  }

  Future<void> _memberMenu(String id) async {
    final s = selected;
    if (s == null) return;
    final member = s.members[id];
    if (member is! Map) return;
    final action = await _showCommunityDialog<String>(
      context: context,
      builder: (_) =>
          MemberProfileDialog(controller: c, member: id, server: s.id),
    );
    if (action == null || !mounted) return;
    if (action == 'message') {
      widget.onMessageMember?.call(id);
      return;
    }
    if (action == 'edit-profile') {
      await _showCommunityDialog<void>(
        context: context,
        builder: (ctx) => Dialog(
          child: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: ProfileEditor(
                name: c.store.profileName,
                profile: c.store.profile,
                note: c.store.privateNote,
                uploadBanner: c.uploadBanner,
                loadBanner: c.loadBanner,
                onSave: (name, profile, note) async {
                  await c.updateProfile(name, profile, note);
                  if (ctx.mounted) Navigator.pop(ctx);
                },
              ),
            ),
          ),
        ),
      );
      return;
    }
    if (action == 'nickname') {
      final value = await _input(
        'Server nickname',
        label: 'Nickname · leave empty to reset',
        initial: member['nickname'] as String? ?? '',
        maxLength: 48,
      );
      if (value != null) {
        await _run(
          () => c.communities.command(s.id, 'nickname', {
            'member': id,
            'nickname': value,
          }),
        );
      }
      return;
    }
    if (action == 'timeout') {
      final minutes = await showServerTimeoutDialog(context);
      if (minutes != null) {
        await _run(
          () => c.communities.command(s.id, 'timeout', {
            'member': id,
            'until': minutes == 0
                ? 0
                : DateTime.now().millisecondsSinceEpoch + minutes * 60000,
          }),
        );
      }
      return;
    }
    if (action == 'roles') {
      final picked = Set<String>.from(member['roles']);
      final okay = await _showCommunityDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, update) => AlertDialog(
            title: const Text('Member roles'),
            content: SizedBox(
              width: 360,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final role in s.roles.entries.where(
                      (e) =>
                          e.key != 'everyone' &&
                          (s.owner == c.identity.id ||
                              e.value['position'] <
                                  (s.members[c.identity.id]['roles'] as List)
                                      .fold<int>(
                                        0,
                                        (n, r) =>
                                            s.roles[r]?['selfAssignable'] ==
                                                true
                                            ? n
                                            : (s.roles[r]?['position']
                                                          as int? ??
                                                      0) >
                                                  n
                                            ? s.roles[r]['position'] as int
                                            : n,
                                      )) &&
                          (s.owner == c.identity.id ||
                              (e.value['allow'] as List).every(
                                (p) => s.can(p),
                              )),
                    ))
                      CheckboxListTile(
                        title: Text(role.value['name']),
                        value: picked.contains(role.key),
                        onChanged: (v) => update(
                          () => v == true
                              ? picked.add(role.key)
                              : picked.remove(role.key),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Save'),
              ),
            ],
          ),
        ),
      );
      if (okay == true) {
        await _run(
          () => c.communities.command(s.id, 'member-roles', {
            'member': id,
            'roles': picked.toList(),
          }),
        );
      }
      return;
    }
    if (await _confirm(
      'Confirm $action',
      'Apply this action to @${member['username']}?',
    )) {
      await _run(
        () => c.communities.command(s.id, action, {
          'member': id,
          if (action == 'timeout')
            'until': DateTime.now().millisecondsSinceEpoch + 3600000,
        }),
      );
    }
  }

  Future<void> _openServerExpressions({bool canSend = false}) async {
    final s = selected, channel = _channel;
    final reply = _reply;
    if (s == null) return;
    final item = await showServerExpressionLibrary(
      context,
      server: s,
      remote: ServerExpressions(
        (op, data) => c.communities.call(op, {'server': s.id, ...data}),
      ),
      library: c.expressions,
      canSend: canSend && channel != null && _mayAttach(channel),
    );
    if (item == null || channel == null || !mounted) return;
    await _run(
      () => c.sendServerExpression(
        s.id,
        channel,
        item.asset,
        item.bytes,
        replyTo: reply,
      ),
    );
    if (mounted && _channel == channel) setState(() => _reply = null);
  }

  Future<void> _serverMenu(String value) async {
    final s = selected;
    if (s == null) return;
    switch (value) {
      case 'expressions':
        await _openServerExpressions();
        return;
      case 'branding':
        final kind = await _showCommunityDialog<String>(
          context: context,
          builder: (ctx) => SimpleDialog(
            title: const Text('Server appearance'),
            children: [
              for (final item in {
                'icon': 'Change icon',
                'banner': 'Change banner',
                'remove-icon': 'Remove icon',
                'remove-banner': 'Remove banner',
              }.entries)
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(ctx, item.key),
                  child: Text(item.value),
                ),
            ],
          ),
        );
        if (kind == null || !mounted) return;
        await _run(() async {
          final key = kind.replaceFirst('remove-', '');
          final image = kind.startsWith('remove-')
              ? null
              : await pickServerBrand(context, key);
          if (!kind.startsWith('remove-') && image == null || !mounted) return;
          await c.communities.command(s.id, 'branding-set', {
            key: image?.still.toJson(),
            if (!kind.startsWith('remove-') &&
                (c.communities.state['features'] as List? ?? const []).contains(
                  'animated-branding-v1',
                ))
              '${key}Animation': image?.animation?.toJson(),
          });
        });
      case 'events':
        await _showEvents();
      case 'welcome':
        await _welcomeCommunity();
      case 'onboarding':
        await _onboardingEditor();
      case 'words':
        await _bannedWords(s.id);
        return;
      case 'bans':
        await _bannedMembers();
        return;
      case 'safety':
        await _safetySettings();
      case 'reports':
        await _reports();
      case 'integrations':
        await _integrations();
      case 'commands':
        await _commands();
      case 'directory-reports':
        await _run(() async {
          final result = await c.communities.call('discovery-reports', {
            'server': s.id,
          });
          if (!mounted) return;
          await _showCommunityDialog<void>(
            context: context,
            builder: (ctx) => SimpleDialog(
              title: const Text('Directory reports'),
              children: [
                for (final report in result['reports'])
                  ListTile(
                    title: Text(report['reason']),
                    subtitle: Text(
                      DateTime.fromMillisecondsSinceEpoch(
                        report['at'],
                      ).toLocal().toString(),
                    ),
                  ),
                if ((result['reports'] as List).isEmpty)
                  const Padding(
                    padding: EdgeInsets.all(20),
                    child: Text('No reports.'),
                  ),
              ],
            ),
          );
        });
      case 'settings':
        await _settings();
      case 'invite':
        await _invite();
      case 'role':
        await _roleEditor();
      case 'category':
        await _categoryEditor();
      case 'mute':
        await _run(
          () => c.communities.setMuted(
            s.id,
            !c.communities.mutedServers.contains(s.id),
          ),
        );
      case 'leave':
      case 'delete':
        if (await _confirm(
          value == 'delete' ? 'Delete server?' : 'Leave server?',
          value == 'delete'
              ? 'This revokes access to every channel for every member.'
              : 'You will need a new invite to return to a private server.',
        )) {
          await _run(() => c.communities.command(s.id, value));
        }
      case 'audit':
        await _run(() async {
          final result = await c.communities.call('audit', {'server': s.id});
          if (!mounted) return;
          await _showCommunityDialog<void>(
            context: context,
            builder: (ctx) => SimpleDialog(
              title: const Text('Audit log'),
              children: [
                for (final row in (result['entries'] as List).reversed.take(
                  100,
                ))
                  ListTile(
                    dense: true,
                    title: Text(row['action']),
                    subtitle: Text(
                      '${row['actor'].toString().substring(0, 8)} · ${DateTime.fromMillisecondsSinceEpoch(row['at']).toLocal()}',
                    ),
                  ),
              ],
            ),
          );
        });
    }
  }

  String _name(String actor) {
    final member = selected?.members[actor];
    for (final name in [
      if (actor == c.identity.id) c.store.profileName,
      member?['nickname'],
      c.store.friends[actor]?.name,
      c.communities.map('names')[actor],
      member?['name'],
    ]) {
      if (name is String && name.trim().isNotEmpty) {
        return member?['bot'] == true ? '$name · Bot' : name;
      }
    }
    return 'Member';
  }

  Color _roleColor(String actor) {
    final s = selected, member = s?.members[actor];
    final roles = [
      for (final id in member?['roles'] ?? [])
        if (s?.roles[id] != null) s!.roles[id] as Map,
    ]..sort((a, b) => (b['position'] as int).compareTo(a['position'] as int));
    final color = Color(
      roles.isNotEmpty
          ? roles.first['color'] as int? ?? 0xffc7d0db
          : actor == c.identity.id
          ? c.store.profile.handleColor
          : c.store.friends[actor]?.profile.handleColor ?? 0xffc7d0db,
    );
    final bg = Theme.of(context).colorScheme.surface.computeLuminance();
    final target = bg < .5 ? Colors.white : Colors.black;
    for (var n = 0; n <= 20; n++) {
      final candidate = Color.lerp(color, target, n / 20)!;
      final lum = candidate.computeLuminance();
      if ((lum > bg ? (lum + .05) / (bg + .05) : (bg + .05) / (lum + .05)) >=
          4.5) {
        return candidate;
      }
    }
    return target;
  }

  Widget _avatar(String actor, {double size = 32}) {
    final profile = actor == c.identity.id
        ? c.store.profile
        : c.store.friends[actor]?.profile;
    if (profile != null) {
      return ProfileAvatar(
        profile: profile,
        name: _name(actor),
        size: size,
        animateVideo: !MediaQuery.disableAnimationsOf(context),
      );
    }
    return CircleAvatar(
      radius: size / 2,
      backgroundColor: Theme.of(context).colorScheme.primaryContainer,
      child: Text(_name(actor).characters.first.toUpperCase()),
    );
  }

  Future<void> _showMembers() async {
    if (MediaQuery.sizeOf(context).width >= 900) {
      setState(() => _members = !_members);
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: SizedBox(
          height: MediaQuery.sizeOf(ctx).height * .6,
          child: ListView(
            children: [
              const Padding(
                padding: EdgeInsets.all(16),
                child: Text(
                  'Members',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
              for (final member in _shownMembers)
                ListTile(
                  leading: _avatar(member.key),
                  title: Text(
                    _name(member.key),
                    style: TextStyle(color: _roleColor(member.key)),
                  ),
                  subtitle: Text(
                    member.key == selected?.owner ? 'Owner' : 'Member',
                  ),
                  onTap: () {
                    Navigator.pop(ctx);
                    _memberMenu(member.key);
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _rail() => SizedBox(
    width: 72,
    child: Material(
      color: Theme.of(context).colorScheme.surfaceContainerLowest,
      child: Column(
        children: [
          const SizedBox(height: 12),
          IconButton(
            tooltip: 'Back to direct messages',
            onPressed: () => Navigator.pop(context),
            icon: const Icon(Icons.all_inclusive),
          ),
          const Divider(indent: 18, endIndent: 18),
          Expanded(child: ListView(children: _serverRailItems())),
          IconButton(
            tooltip: 'Server folders',
            onPressed: _busy ? null : _serverFolders,
            icon: const Icon(Icons.folder_copy_outlined),
          ),
          IconButton(
            tooltip: 'Create server',
            onPressed: _busy ? null : _create,
            icon: const Icon(Icons.add),
          ),
          IconButton(
            tooltip: 'Join a server',
            onPressed: _busy ? null : _join,
            icon: const Icon(Icons.login),
          ),
          IconButton(
            tooltip: 'Discover servers',
            onPressed: _busy ? null : _discover,
            icon: const Icon(Icons.explore_outlined),
          ),
          const SizedBox(height: 12),
        ],
      ),
    ),
  );
  Widget _sidebar() {
    final s = selected;
    return SizedBox(
      width: 250,
      child: Material(
        color: Theme.of(context).colorScheme.surfaceContainerLow,
        child: s == null
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.hub_outlined, size: 36),
                      const SizedBox(height: 16),
                      const Text('A place for your people'),
                      const SizedBox(height: 14),
                      FilledButton(
                        onPressed: _busy ? null : _create,
                        child: const Text('Create server'),
                      ),
                      TextButton(
                        onPressed: _busy ? null : _join,
                        child: const Text('Join with a code'),
                      ),
                    ],
                  ),
                ),
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (s.banner != null)
                    AspectRatio(
                      aspectRatio: 4,
                      child: ServerBrandVisual(
                        poster: s.banner!,
                        animation: s.animation('banner'),
                        active: true,
                        lowPower: c.store.social.lowPower,
                      ),
                    ),
                  ListTile(
                    title: Text(
                      s.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    trailing: PopupMenuButton<String>(
                      tooltip: 'Server menu',
                      onSelected: _serverMenu,
                      itemBuilder: (ctx) => [
                        if ((c.communities.state['features'] as List? ??
                                const [])
                            .contains('expressions-v1'))
                          const PopupMenuItem(
                            value: 'expressions',
                            child: Text('Server expressions'),
                          ),
                        if (_supportsOnboarding) ...[
                          const PopupMenuItem(
                            value: 'welcome',
                            child: Text('Welcome & roles'),
                          ),
                          if (s.can('manageServer'))
                            const PopupMenuItem(
                              value: 'onboarding',
                              child: Text('Set up welcome'),
                            ),
                        ],
                        if ((c.communities.state['features'] as List? ??
                                const [])
                            .contains('events-v1'))
                          const PopupMenuItem(
                            value: 'events',
                            child: Text('Events'),
                          ),
                        if (s.can('invite'))
                          const PopupMenuItem(
                            value: 'invite',
                            child: Text('Invite friends'),
                          ),
                        PopupMenuItem(
                          value: 'mute',
                          child: Text(
                            c.communities.mutedServers.contains(s.id)
                                ? 'Unmute server'
                                : 'Mute server',
                          ),
                        ),
                        if (s.owner == c.identity.id)
                          const PopupMenuItem(
                            value: 'words',
                            child: Text('Banned words'),
                          ),
                        if (s.can('ban'))
                          const PopupMenuItem(
                            value: 'bans',
                            child: Text('Banned members'),
                          ),
                        if (s.can('manageServer'))
                          const PopupMenuItem(
                            value: 'safety',
                            child: Text('Safety rules'),
                          ),
                        if (s.can('manageServer') ||
                            s.can('manageMessage', _channel))
                          const PopupMenuItem(
                            value: 'reports',
                            child: Text('Reports'),
                          ),
                        if (s.can('manageServer'))
                          const PopupMenuItem(
                            value: 'integrations',
                            child: Text('Bots & integrations'),
                          ),
                        const PopupMenuItem(
                          value: 'commands',
                          child: Text('Slash commands'),
                        ),
                        if (s.can('manageServer') || s.can('manageChannel'))
                          const PopupMenuItem(
                            value: 'settings',
                            child: Text('Settings'),
                          ),
                        if (s.can('manageServer'))
                          const PopupMenuItem(
                            value: 'branding',
                            child: Text('Server appearance'),
                          ),
                        if (s.owner == c.identity.id)
                          const PopupMenuItem(
                            value: 'directory-reports',
                            child: Text('Directory reports'),
                          ),
                        if (s.can('manageRole'))
                          const PopupMenuItem(
                            value: 'role',
                            child: Text('Create role'),
                          ),
                        if (s.can('manageChannel'))
                          const PopupMenuItem(
                            value: 'category',
                            child: Text('Create category'),
                          ),
                        if (s.can('audit'))
                          const PopupMenuItem(
                            value: 'audit',
                            child: Text('Audit log'),
                          ),
                        PopupMenuItem(
                          value: s.owner == c.identity.id ? 'delete' : 'leave',
                          child: Text(
                            s.owner == c.identity.id
                                ? 'Delete server'
                                : 'Leave server',
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (s.description.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                      child: Text(
                        s.description,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: TextField(
                      controller: _search,
                      onChanged: (_) => setState(() {}),
                      decoration: const InputDecoration(
                        hintText: 'Find a channel',
                        prefixIcon: Icon(Icons.search),
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Expanded(child: _channelList(s)),
                  if (s.can('manageChannel'))
                    TextButton.icon(
                      onPressed: _busy ? null : () => _channelEditor(),
                      icon: const Icon(Icons.add, size: 18),
                      label: const Text('Create channel'),
                    ),
                  const SizedBox(height: 8),
                ],
              ),
      ),
    );
  }

  Future<void> _reactTo(ChatMessage message, [String? selected]) =>
      _run(() async {
        final picked = selected == null
            ? await pickChatReaction(
                context,
                c.expressions,
                c.store.social.recentEmojis,
                c.store.social.emojiUsage,
              )
            : null;
        final emoji = selected ?? picked?.$1;
        if (emoji == null || !mounted) return;
        await c.communities.changeMessage(
          message,
          MutationKind.reaction,
          emoji: emoji,
          visual: picked?.$2 ?? message.reactionVisuals[emoji],
          active: message.reactions[emoji]?.contains(c.identity.id) != true,
        );
      });

  Future<void> _editText(ChatMessage message) async {
    final value = await _input(
      'Edit message',
      initial: message.text,
      label: 'Message',
      maxLength: 4096,
      multiline: true,
      mentions: true,
    );
    if (value == null || value.isEmpty || !mounted || value == message.text) {
      return;
    }
    await _run(
      () =>
          c.communities.changeMessage(message, MutationKind.edit, text: value),
    );
  }

  Future<void> _removeMessage(ChatMessage message) async {
    if (await _confirm(
      'Delete message?',
      'This removes the message for the conversation.',
    )) {
      await _run(
        () => c.communities.changeMessage(message, MutationKind.delete),
      );
    }
  }

  Widget _communityReceipt(List<ChatMessage> block) {
    final entries = <ReceiptEntry>[], unresolved = <ReceiptState>[];
    for (final message in block) {
      final r = c.communities.map('receipts')[message.id] as Map?;
      final delivered = r?['delivered'] as Map? ?? {},
          read = r?['read'] as Map? ?? {};
      final recipients = (r?['recipients'] as List? ?? []).where(
        (id) => id != c.identity.id,
      );
      if (r == null) {
        unresolved.add(
          message.delivery == Delivery.failed
              ? ReceiptState.failed
              : message.mailboxUploaded
              ? ReceiptState.sent
              : ReceiptState.queued,
        );
      } else {
        for (final id in recipients) {
          entries.add(
            ReceiptEntry(
              message.id,
              id,
              read.containsKey(id)
                  ? ReceiptState.seen
                  : delivered.containsKey(id)
                  ? ReceiptState.delivered
                  : ReceiptState.sent,
              deliveredAt: delivered[id] as int?,
              seenAt: read[id] as int?,
            ),
          );
        }
      }
    }
    final scope = MessageReceiptScope(
      entries,
      block.map((m) => m.id),
      unresolved: unresolved,
    );
    return MessageReceipt(
      scope: scope,
      onDetails: () => _showCommunityDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Message Info'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: ReceiptDetails(
                scope: scope,
                name: _name,
                openProfile: (id) {
                  Navigator.pop(ctx);
                  _memberMenu(id);
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _message(
    ChatMessage m,
    ChatMessage? previous, {
    List<ChatMessage>? receiptMessages,
  }) {
    final mine = m.senderId == c.identity.id;
    final server = selected;
    final pending = c.communities.changePending(m);
    final actionable =
        server != null &&
        c.communities.supportsControls &&
        m.communityServerId == server.id &&
        m.deletedAt == null &&
        !pending &&
        (!mine || m.mailboxUploaded);
    final canReact = actionable && server.can('react', _channel);
    final canEdit = actionable && mine && server.can('send', _channel);
    final canDelete =
        actionable && (mine || server.can('manageMessage', _channel));
    final canPin = actionable && server.can('pin', _channel);
    final original = replyOriginal(m, _historyRows);
    return ChatMessageRow(
      key: ValueKey('${m.senderId}:${m.id}'),
      mentioned: messageNeedsAttention(m, c.identity.id, original: original),
      replyPreview: m.replyTo == null
          ? null
          : ChatReplyPreview(
              author: original == null || original.deletedAt != null
                  ? null
                  : _name(original.senderId),
              avatar: original == null || original.deletedAt != null
                  ? null
                  : _avatar(original.senderId, size: 18),
              text: replySnippet(
                original,
                user: _name,
                role: (id) => server?.roles[id]?['name'] as String? ?? 'Role',
              ),
              onTap: original == null
                  ? null
                  : () => _jumpToMessage(original.id),
            ),
      receipt:
          mine &&
              (previous == null ||
                  !groupMessageRows(
                    author: m.senderId,
                    timestamp: m.timestamp,
                    previousAuthor: previous.senderId,
                    previousTimestamp: previous.timestamp,
                    reply: m.replyTo != null,
                  ))
          ? _communityReceipt(receiptMessages ?? [m])
          : null,
      avatar: _avatar(m.senderId, size: ChatTokens.avatarSize),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (m.deletedAt != null)
            Text(
              'Message removed',
              style: TextStyle(
                fontStyle: FontStyle.italic,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            )
          else ...[
            if (m.gif != null) ...[
              RemoteGifPreview(
                key: ValueKey('remote-${m.id}-${m.gif!.id}'),
                catalog: _gifCatalog,
                bookmark: m.gif!,
                requireTap: true,
                chatLayout: true,
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'Powered by KLIPY',
                    style: TextStyle(fontSize: 11),
                  ),
                  IconButton(
                    tooltip: c.store.gifs.onlineFavorites.containsKey(m.gif!.id)
                        ? 'Remove GIF from Favorites'
                        : 'Add GIF to Favorites',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(
                      c.store.gifs.onlineFavorites.containsKey(m.gif!.id)
                          ? Icons.star_rounded
                          : Icons.star_outline_rounded,
                      size: 18,
                    ),
                    onPressed: () => _run(() => c.favoriteOnlineGif(m.gif!)),
                  ),
                ],
              ),
            ],
            if (PollEvent.parse(m.originalText ?? m.text)?.kind == 'poll')
              PollCard(controller: c, message: m)
            else if (m.text.isNotEmpty)
              MessageText(
                m.text,
                mentionLabel: (id) => id.startsWith('&')
                    ? (selected?.roles[id.substring(1)]?['name'] as String?)
                    : selected?.members.containsKey(id) == true
                    ? _name(id)
                    : null,
                onMention: (id) {
                  if (!id.startsWith('&')) {
                    _memberMenu(id);
                    return;
                  }
                  final role = selected?.roles[id.substring(1)];
                  if (role != null) {
                    _showCommunityDialog<void>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: Text(role['name']),
                        content: Text(
                          role['description'] as String? ?? 'Server role',
                        ),
                        actions: [
                          TextButton(
                            onPressed: () => Navigator.pop(ctx),
                            child: const Text('Close'),
                          ),
                        ],
                      ),
                    );
                  }
                },
                onServerInvite: (invite) => _join(invite: invite),
              ),
            if (m.file != null) FileAttachmentCard(controller: c, message: m),
            if (m.file != null && m.delivery == Delivery.failed)
              Text(
                c.communities.map('failures')[m.id] as String? ??
                    'Attachment not sent',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
          ],
          if (m.editedAt != null && m.deletedAt == null)
            Text('edited', style: Theme.of(context).textTheme.labelSmall),
          if (m.pinnedAt != null && m.deletedAt == null)
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Text(
                'Pinned',
                style: Theme.of(context).textTheme.labelSmall,
              ),
            ),
          if (m.deletedAt == null && m.reactions.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 5),
              child: Wrap(
                spacing: 5,
                runSpacing: 5,
                children: [
                  for (final reaction in m.reactions.entries.where(
                    (entry) => entry.value.isNotEmpty,
                  ))
                    Tooltip(
                      message: reaction.value.map(_name).join(', '),
                      child: CompactReactionChip(
                        selected: reaction.value.contains(c.identity.id),
                        label: ReactionLabel(
                          emoji: reaction.key,
                          count: reaction.value.length,
                          visual: m.reactionVisuals[reaction.key],
                        ),
                        onPressed: canReact
                            ? () => _reactTo(m, reaction.key)
                            : null,
                      ),
                    ),
                ],
              ),
            ),
          if (pending)
            Text(
              'Change queued',
              style: Theme.of(context).textTheme.labelSmall,
            ),
          if (c.communities.changeFailed(m))
            InkWell(
              onTap: () => _run(() => c.communities.retryChanges(m)),
              child: Text(
                'Change not sent · Retry',
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
            ),
        ],
      ),
      name: _name(m.senderId),
      time: chatTime(
        DateTime.fromMillisecondsSinceEpoch(m.timestamp).toLocal(),
      ),
      nameColor: _roleColor(m.senderId),
      grouped:
          previous != null &&
          groupMessageRows(
            author: m.senderId,
            timestamp: m.timestamp,
            previousAuthor: previous.senderId,
            previousTimestamp: previous.timestamp,
            reply: m.replyTo != null,
          ),
      mine: mine,
      openProfile: () => _memberMenu(m.senderId),
      reply: () => setState(() => _reply = m.id),
      react: () => _reactTo(m),
      quickReaction: (emoji) => _reactTo(m, emoji),
      forward: c.canForward(m) ? () => showForwardMessage(context, c, m) : null,
      canReact: canReact,
      edit: canEdit ? () => _editText(m) : null,
      menu: () => showModalBottomSheet<void>(
        context: context,
        builder: (ctx) => SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  leading: const Icon(Icons.reply),
                  title: const Text('Reply'),
                  onTap: () {
                    Navigator.pop(ctx);
                    setState(() => _reply = m.id);
                    _focus.requestFocus();
                  },
                ),
                if (c.canForward(m))
                  ListTile(
                    leading: const Icon(Icons.forward_rounded),
                    title: const Text('Forward'),
                    onTap: () {
                      Navigator.pop(ctx);
                      showForwardMessage(context, c, m);
                    },
                  ),
                ListTile(
                  leading: const Icon(Icons.copy),
                  title: const Text('Copy text'),
                  onTap: () {
                    Clipboard.setData(ClipboardData(text: m.text));
                    Navigator.pop(ctx);
                  },
                ),
                if (_supportsThreads &&
                    m.deletedAt == null &&
                    selected?.channels[_channel]?['parent'] == null &&
                    (!mine || m.mailboxUploaded) &&
                    selected!.can('createThread', _channel))
                  ListTile(
                    leading: const Icon(Icons.forum_outlined),
                    title: const Text('Threads'),
                    onTap: () {
                      Navigator.pop(ctx);
                      _showDiscussions(m);
                    },
                  ),
                if (canReact)
                  ListTile(
                    leading: const Icon(Icons.add_reaction_outlined),
                    title: const Text('Add reaction'),
                    onTap: () {
                      Navigator.pop(ctx);
                      _reactTo(m);
                    },
                  ),
                if (m.mailboxUploaded || !mine)
                  ListTile(
                    leading: const Icon(Icons.flag_outlined),
                    title: const Text('Report message'),
                    onTap: () {
                      Navigator.pop(ctx);
                      _reportMessage(m);
                    },
                  ),
                if (canEdit)
                  ListTile(
                    leading: const Icon(Icons.edit_outlined),
                    title: const Text('Edit message'),
                    onTap: () {
                      Navigator.pop(ctx);
                      _editText(m);
                    },
                  ),
                if (canPin)
                  ListTile(
                    leading: const Icon(Icons.push_pin_outlined),
                    title: Text(
                      m.pinnedAt == null ? 'Pin message' : 'Unpin message',
                    ),
                    onTap: () {
                      Navigator.pop(ctx);
                      _run(
                        () => c.communities.changeMessage(
                          m,
                          MutationKind.pin,
                          active: m.pinnedAt == null,
                        ),
                      );
                    },
                  ),
                if (canDelete)
                  ListTile(
                    leading: const Icon(Icons.delete_outline),
                    title: const Text('Delete message'),
                    onTap: () {
                      Navigator.pop(ctx);
                      _removeMessage(m);
                    },
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _jumpToMessage(String id) {
    final index = _historyRows.indexWhere(
      (m) => m.id == id && m.deletedAt == null,
    );
    if (index < 0) return;
    setState(() {
      _messageQuery = '';
      _historySearch.clear();
      _pinsOnly = false;
      _historyEnd = index + 1;
      _highlighted = id;
      _away = true;
    });
    c.communities.viewing(null);
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _highlightTimer?.cancel();
    _highlightTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _highlighted = null);
    });
  }

  List<Widget> _memberTiles() {
    final result = <Widget>[];
    String? previous;
    for (final member in _shownMembers) {
      final role = selected!.hoistedRole(member.key);
      final heading = member.key == selected!.owner
          ? 'Owner'
          : role == null
          ? 'Members'
          : '${role['icon'] ?? ''} ${role['name']}'.trim();
      if (heading != previous) {
        result.add(
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 8, 4),
            child: Text(heading, style: Theme.of(context).textTheme.labelSmall),
          ),
        );
        previous = heading;
      }
      result.add(
        ListTile(
          dense: true,
          leading: _avatar(member.key),
          title: Text(
            _name(member.key),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: _roleColor(member.key)),
          ),
          onTap: () => _memberMenu(member.key),
        ),
      );
    }
    return result;
  }

  Widget _chat() {
    final s = selected, ch = s?.channels[_channel];
    if (s == null || ch == null) {
      return const Center(
        child: Text('Create or join a server to get started.'),
      );
    }
    if (ch['type'] == 'forum') return _forum(s, ch);
    if (['voice', 'stage'].contains(ch['type'])) return _voiceLobby(s, ch);
    final query = _messageQuery.trim().toLowerCase();
    final names = {
      for (final id in s.members.keys) id: _name(id).toLowerCase(),
    };
    final canRead = s.can('view', _channel) && s.can('history', _channel);
    final allRows =
        c.store.messages
            .where(
              (m) =>
                  canRead &&
                  m.groupId == _channel &&
                  (m.communityServerId == _server ||
                      m.communityServerId == null &&
                          !c.store.groups.containsKey(_channel)) &&
                  !c.store.blocked.contains(m.senderId) &&
                  (PollEvent.parse(m.originalText ?? m.text)?.kind ?? 'poll') ==
                      'poll',
            )
            .toList()
          ..sort((a, b) => a.timelineOrder.compareTo(b.timelineOrder));
    _historyRows = allRows;
    final filteredRows = allRows
        .where(
          (m) =>
              (!_pinsOnly || m.pinnedAt != null && m.deletedAt == null) &&
              (query.isEmpty ||
                  m.deletedAt == null &&
                      (m.text.toLowerCase().contains(query) ||
                          (names[m.senderId] ?? '').contains(query))),
        )
        .toList();
    final end = (_historyEnd ?? filteredRows.length).clamp(
      0,
      filteredRows.length,
    );
    final start = (end - 100).clamp(0, end);
    final rows = filteredRows.sublist(start, end);
    final canSend = s.can('send', _channel) && s.can('history', _channel);
    final rowPositions = <Key, int>{
      for (var i = 0; i < rows.length; i++)
        ValueKey('${rows[i].senderId}:${rows[i].id}'): rows.length - 1 - i,
    };
    final compact = MediaQuery.sizeOf(context).width < 600;
    return Column(
      children: [
        SizedBox(
          height:
              58 *
              (MediaQuery.textScalerOf(context).scale(14) / 14).clamp(1, 2),
          child: Row(
            children: [
              if (MediaQuery.sizeOf(context).width < 900)
                IconButton(
                  tooltip: 'Channels',
                  onPressed: () => _scaffold.currentState?.openDrawer(),
                  icon: const Icon(Icons.menu),
                ),
              const SizedBox(width: 16),
              const Icon(Icons.tag, size: 20),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      ch['name'],
                      key: const Key('communityChannelName'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    if (ch['topic'].isNotEmpty)
                      Text(
                        ch['topic'],
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Search messages',
                onPressed: canRead
                    ? () => setState(() {
                        _searchingMessages = !_searchingMessages;
                        if (!_searchingMessages) {
                          _historySearch.clear();
                          _messageQuery = '';
                          _focus.requestFocus();
                        }
                      })
                    : null,
                icon: const Icon(Icons.search),
              ),
              if (!compact)
                IconButton(
                  tooltip: _pinsOnly ? 'Show all messages' : 'Pinned messages',
                  onPressed: canRead
                      ? () => setState(() => _pinsOnly = !_pinsOnly)
                      : null,
                  icon: Icon(
                    _pinsOnly ? Icons.push_pin : Icons.push_pin_outlined,
                    color: _pinsOnly
                        ? Theme.of(context).colorScheme.primary
                        : null,
                  ),
                ),
              if (!compact)
                IconButton(
                  tooltip: 'Members',
                  onPressed: _showMembers,
                  icon: const Icon(Icons.people_outline),
                ),
              if (compact || ch['parent'] != null || s.can('manageChannel'))
                PopupMenuButton<String>(
                  tooltip: 'Channel settings',
                  onSelected: (value) async {
                    if (value == 'view-members') {
                      _showMembers();
                      return;
                    }
                    if (value == 'pinned') {
                      setState(() => _pinsOnly = !_pinsOnly);
                      return;
                    }
                    if (ch['parent'] != null) {
                      await _threadAction(value, ch);
                      return;
                    }
                    if (value == 'edit') {
                      await _channelEditor(channel: _channel);
                    } else if (await _confirm(
                      'Delete channel?',
                      'All members will lose access to this channel.',
                    )) {
                      await _run(
                        () => c.communities.command(s.id, 'channel-delete', {
                          'channel': _channel,
                        }),
                      );
                    }
                  },
                  itemBuilder: (_) => [
                    if (compact) ...[
                      const PopupMenuItem(
                        value: 'view-members',
                        child: Text('Members'),
                      ),
                      if (canRead)
                        PopupMenuItem(
                          value: 'pinned',
                          child: Text(
                            _pinsOnly ? 'Show all messages' : 'Pinned messages',
                          ),
                        ),
                    ],
                    if (ch['parent'] != null) ...[
                      const PopupMenuItem(
                        value: 'parent',
                        child: Text('Back to parent channel'),
                      ),
                      if (ch['threadPrivate'] != true)
                        PopupMenuItem(
                          value: 'follow',
                          child: Text(
                            (ch['members'] as List).contains(c.identity.id)
                                ? 'Unfollow discussion'
                                : 'Follow discussion',
                          ),
                        ),
                      if (ch['creator'] == c.identity.id ||
                          s.can('manageThread', _channel)) ...[
                        PopupMenuItem(
                          value: 'close',
                          child: Text(
                            ch['closed'] == true
                                ? 'Reopen discussion'
                                : 'Close discussion',
                          ),
                        ),
                        const PopupMenuItem(
                          value: 'rename',
                          child: Text('Rename discussion'),
                        ),
                        const PopupMenuItem(
                          value: 'members',
                          child: Text('Manage discussion members'),
                        ),
                        const PopupMenuItem(
                          value: 'delete',
                          child: Text('Delete discussion'),
                        ),
                      ],
                    ] else if (s.can('manageChannel')) ...const [
                      PopupMenuItem(value: 'edit', child: Text('Edit channel')),
                      PopupMenuItem(
                        value: 'delete',
                        child: Text('Delete channel'),
                      ),
                    ],
                  ],
                ),
            ],
          ),
        ),
        const Divider(height: 1),
        if (_searchingMessages)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
            child: TextField(
              key: const Key('communityMessageSearch'),
              controller: _historySearch,
              autofocus: true,
              decoration: const InputDecoration(
                hintText: 'Search this channel',
                prefixIcon: Icon(Icons.search),
                isDense: true,
              ),
              onChanged: (value) {
                _historySearchTimer?.cancel();
                _historySearchTimer = Timer(
                  const Duration(milliseconds: 150),
                  () {
                    if (mounted) setState(() => _messageQuery = value);
                  },
                );
              },
            ),
          ),
        Expanded(
          child: rows.isEmpty
              ? Center(
                  child: Text(
                    !canRead
                        ? 'You cannot read this channel.'
                        : query.isNotEmpty
                        ? 'No messages found.'
                        : _pinsOnly
                        ? 'No pinned messages yet.'
                        : 'Start the conversation.',
                  ),
                )
              : ListView.builder(
                  controller: _scroll,
                  reverse: true,
                  findChildIndexCallback: (key) => rowPositions[key],
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  itemCount: rows.length + (start > 0 ? 1 : 0),
                  itemBuilder: (ctx, index) {
                    if (index == rows.length) {
                      return TextButton(
                        onPressed: () {
                          setState(() {
                            _historyEnd = end - 80;
                            _away = true;
                          });
                          c.communities.viewing(null);
                          if (_scroll.hasClients) _scroll.jumpTo(0);
                        },
                        child: const Text('Load earlier messages'),
                      );
                    }
                    final i = rows.length - 1 - index;
                    final block = <ChatMessage>[rows[i]];
                    final previous = i == 0 ? null : rows[i - 1];
                    if (previous == null ||
                        !groupMessageRows(
                          author: rows[i].senderId,
                          timestamp: rows[i].timestamp,
                          previousAuthor: previous.senderId,
                          previousTimestamp: previous.timestamp,
                          reply: rows[i].replyTo != null,
                        )) {
                      for (var j = i + 1; j < rows.length; j++) {
                        if (!groupMessageRows(
                          author: rows[j].senderId,
                          timestamp: rows[j].timestamp,
                          previousAuthor: rows[j - 1].senderId,
                          previousTimestamp: rows[j - 1].timestamp,
                          reply: rows[j].replyTo != null,
                        )) {
                          break;
                        }
                        block.add(rows[j]);
                      }
                    }
                    return KeyedSubtree(
                      key: ValueKey('${rows[i].senderId}:${rows[i].id}'),
                      child: AnimatedContainer(
                        key: _messageKeys.putIfAbsent(
                          rows[i].id,
                          GlobalKey.new,
                        ),
                        duration: const Duration(milliseconds: 180),
                        color: _highlighted == rows[i].id
                            ? Theme.of(
                                context,
                              ).colorScheme.primary.withValues(alpha: .12)
                            : Colors.transparent,
                        child: _message(
                          rows[i],
                          previous,
                          receiptMessages: block,
                        ),
                      ),
                    );
                  },
                ),
        ),
        if (_away || _historyEnd != null)
          TextButton.icon(
            icon: const Icon(Icons.arrow_downward_rounded),
            label: Text(
              _newCount > 0
                  ? '$_newCount new messages · Jump to latest'
                  : 'Jump to latest',
            ),
            onPressed: () {
              setState(() {
                _historyEnd = null;
                _away = false;
                _newCount = 0;
              });
              c.communities.viewing(_channel);
              if (_channel != null) {
                unawaited(
                  c.communities.markRead(_channel!).catchError(_failed),
                );
              }
              _latest();
            },
          ),
        MentionSuggestions(
          controller: _text,
          focus: _focus,
          candidates: [
            for (final member in s.members.entries)
              if (member.key != c.identity.id &&
                  !c.store.blocked.contains(member.key))
                MentionCandidate(
                  '<@${member.key}>',
                  _name(member.key),
                  detail: member.value['username'] as String? ?? '',
                ),
            for (final role in s.roles.values)
              if (role['id'] != 'everyone' &&
                  (role['mentionable'] == true ||
                      s.can('mentionEveryone', _channel)))
                MentionCandidate(
                  '<@&${role['id']}>',
                  role['name'],
                  detail: 'Role',
                ),
            if (s.can('mentionEveryone', _channel)) ...[
              const MentionCandidate(
                '@everyone',
                'everyone',
                detail: 'All members with channel access',
              ),
              const MentionCandidate(
                '@here',
                'here',
                detail: 'Online members with channel access',
              ),
            ],
          ],
        ),
        if (_away)
          TextButton.icon(
            onPressed: () {
              setState(() {
                _away = false;
                _newCount = 0;
              });
              c.communities.viewing(_channel);
              _latest();
            },
            icon: const Icon(Icons.arrow_downward, size: 16),
            label: Text(
              _newCount > 0 ? '$_newCount new messages' : 'Jump to latest',
            ),
          ),
        if (_reply != null)
          ListTile(
            dense: true,
            title: const Text('Replying to a message'),
            trailing: IconButton(
              tooltip: 'Cancel reply',
              onPressed: () => setState(() => _reply = null),
              icon: const Icon(Icons.close, size: 18),
            ),
          ),
        if ((_staged[_channel]?.isNotEmpty ?? false))
          SizedBox(
            height: 62,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              children: [
                for (final file in _staged[_channel]!)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: InputChip(
                      avatar: Icon(
                        file.voiceRecording
                            ? Icons.mic_none
                            : file.imageCandidate
                            ? Icons.photo_outlined
                            : Icons.attach_file,
                        size: 18,
                      ),
                      label: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 180),
                        child: Text(
                          file.voiceRecording ? 'Voice message' : file.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      onDeleted: _sending
                          ? null
                          : () =>
                                setState(() => _staged[_channel]?.remove(file)),
                      deleteButtonTooltipMessage: 'Remove ${file.name}',
                    ),
                  ),
              ],
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 14),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: ChatTokens.composer,
              borderRadius: BorderRadius.circular(9),
            ),
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  IconButton(
                    tooltip: _preparing
                        ? 'Preparing attachments'
                        : 'Attach files',
                    onPressed: canSend && !_preparing ? _attach : null,
                    icon: Icon(
                      _preparing
                          ? Icons.hourglass_top
                          : Icons.add_circle_outline,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Emoji & GIFs',
                    onPressed: canSend && !_choosingGif ? _emojiAndGifs : null,
                    icon: const Icon(Icons.sentiment_satisfied_alt_rounded),
                  ),
                  IconButton(
                    tooltip: 'Voice message',
                    onPressed:
                        canSend &&
                            _mayAttach(_channel!) &&
                            selected!.can('voiceMessage', _channel) &&
                            !_preparing
                        ? () => _attach(action: 'voice')
                        : null,
                    icon: const Icon(Icons.mic_none_rounded),
                  ),
                  Expanded(
                    child: CallbackShortcuts(
                      bindings: {
                        const SingleActivator(
                          LogicalKeyboardKey.keyV,
                          control: true,
                        ): () =>
                            unawaited(_paste()),
                        if (Platform.isMacOS || Platform.isIOS)
                          const SingleActivator(
                            LogicalKeyboardKey.keyV,
                            meta: true,
                          ): () =>
                              unawaited(_paste()),
                        const SingleActivator(LogicalKeyboardKey.enter): () {
                          if (canSend &&
                              !(_text.value.composing.isValid &&
                                  !_text.value.composing.isCollapsed)) {
                            unawaited(_send());
                          }
                        },
                      },
                      child: TextField(
                        key: const Key('communityComposer'),
                        controller: _text,
                        focusNode: _focus,
                        enabled: canSend,
                        minLines: 1,
                        maxLines: 5,
                        maxLength: 4096,
                        decoration: InputDecoration(
                          hintText: canSend
                              ? 'Message #${ch['name']}'
                              : 'This channel is read-only',
                          counterText: '',
                          filled: false,
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                          disabledBorder: InputBorder.none,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 10,
                          ),
                        ),
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 42,
                    height: 42,
                    child: Tooltip(
                      message: 'Send message',
                      child: FilledButton(
                        key: const Key('communitySend'),
                        style: FilledButton.styleFrom(
                          padding: EdgeInsets.zero,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(9),
                          ),
                        ),
                        onPressed: canSend && !_sending ? _send : null,
                        child: Icon(
                          _sending
                              ? Icons.more_horiz
                              : Icons.arrow_upward_rounded,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    _activity = c.communities.activityIndex();
    final wide = MediaQuery.sizeOf(context).width >= 900;
    return Scaffold(
      key: _scaffold,
      appBar: wide
          ? null
          : AppBar(
              title: Text(selected?.name ?? 'Servers'),
              actions: [
                IconButton(
                  tooltip: 'Refresh servers',
                  onPressed: _busy
                      ? null
                      : () => _run(() => c.communities.sync(force: true)),
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
      drawer: wide
          ? null
          : Drawer(
              child: SafeArea(
                child: Row(
                  children: [
                    widget.embedded && widget.navigation != null
                        ? widget.navigation!
                        : _rail(),
                    Expanded(child: _sidebar()),
                  ],
                ),
              ),
            ),
      body: SafeArea(
        child: Column(
          children: [
            if (_busy) const LinearProgressIndicator(minHeight: 2),
            if (!widget.embedded) LoopCallShelf(controller: c),
            if (_error != null)
              Material(
                color: Theme.of(context).colorScheme.errorContainer,
                child: ListTile(
                  dense: true,
                  title: Text(_error!, maxLines: 3),
                  trailing: IconButton(
                    tooltip: 'Dismiss',
                    onPressed: () => setState(() => _error = null),
                    icon: const Icon(Icons.close),
                  ),
                ),
              ),
            Expanded(
              child: Row(
                children: [
                  if (wide) ...[
                    if (!widget.embedded) _rail(),
                    _sidebar(),
                    const VerticalDivider(width: 1),
                  ],
                  Expanded(
                    child: MotionReveal(
                      key: ValueKey(_channel),
                      child: _chat(),
                    ),
                  ),
                  if (_members && wide && selected != null)
                    SizedBox(
                      width: 210,
                      child: ListView(
                        children: [
                          const Padding(
                            padding: EdgeInsets.all(16),
                            child: Text(
                              'Members',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                          ),
                          ..._memberTiles(),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
