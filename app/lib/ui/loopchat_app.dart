import 'workspace_split.dart';
import 'installed_version_label.dart';
import 'server_brand_visual.dart';
import 'mention_suggestions.dart';
import 'mention_composer.dart';
import 'reply_preview.dart';
import 'forward_message.dart';
import 'member_profile_dialog.dart';
import 'account_sign_in_panel.dart';
import '../core/account.dart' show AccountSyncState;
import 'reaction_picker.dart';
import 'compact_reaction.dart';
import 'dart:math' as math;
import 'dart:io';
import 'dart:async';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/services.dart';
import '../controller.dart';
import '../core/models.dart';
import '../core/time_labels.dart';
import '../core/social.dart';
import '../core/identity.dart' show randomId;
import '../core/session.dart';
import '../core/usage_agreement.dart';
import '../core/relay_invite.dart';
import '../core/connection_config.dart';
import '../platform/online_directory.dart';
import 'usage_agreement_screen.dart';
import 'motion.dart';
import 'message_row.dart';
import 'message_receipt.dart';
import '../core/message_receipts.dart';
import '../core/alert_policy.dart';
import 'message_index.dart';
import 'windows_startup_tile.dart';
import '../core/profile.dart';
import 'profile_widgets.dart';
import 'color_picker.dart';
import 'ambient_surface.dart';
import '../core/color_effect.dart';
import '../platform/windows_update.dart';
import '../platform/windows_updater.dart';
import 'windows_update_widgets.dart';
import '../platform/vault.dart';
import '../platform/gif_catalog.dart';
import 'gif_picker.dart';
import '../platform/android_update.dart';
import 'android_update_widgets.dart';
import '../platform/chat_notifications.dart';
import '../core/file_attachment.dart';
import '../platform/file_transfers.dart';
import '../platform/clipboard_sharing.dart';
import '../platform/external_links.dart';
import 'file_attachment_card.dart';
import 'message_text.dart';
import 'voice_recorder.dart';
import 'chat_media.dart';
import '../core/polls.dart';
import 'poll_card.dart';
import 'poll_editor.dart';
import 'sticker_picker.dart';
import '../platform/windows_shortcut.dart';
import 'community_screen.dart';
import 'photo_camera.dart';
import 'apple_updates_dialog.dart';
import 'file_image_preview.dart';
import 'call_widgets.dart';
import '../core/live_calls.dart';
import '../core/server_branding.dart';
import 'call_history_row.dart';
import 'create_group_form.dart';
import 'emoji_gif_picker.dart';
import 'problem_feedback.dart';
import 'expression_picker.dart';

part 'workspace_layout.dart';
part 'messaging_polish.dart';
part 'clipboard_controls.dart';

const mint = Color(0xff84c9b6);
const ink = Color(0xff18191c);
const panel = Color(0xff202125);

String _profileStatusLabel(ProfileStatus status) => switch (status) {
  ProfileStatus.available => '🟢 Available',
  ProfileStatus.away => '🟡 Away',
  ProfileStatus.doNotDisturb => '🔴 Do Not Disturb',
  ProfileStatus.invisible => '⚫ Invisible',
  ProfileStatus.gaming => '🎮 Gaming',
  ProfileStatus.sleeping => '💤 Sleeping',
};

ThemeData loopTheme(bool light, {Color accent = mint}) {
  final scheme = ColorScheme.fromSeed(
    seedColor: accent,
    brightness: light ? Brightness.light : Brightness.dark,
    primary: accent,
    onPrimary: ThemeData.estimateBrightnessForColor(accent) == Brightness.dark
        ? Colors.white
        : Colors.black,
    surface: light ? const Color(0xfffafafa) : panel,
    surfaceContainerLowest: light
        ? const Color(0xffe5e7eb)
        : const Color(0xff17191d),
    surfaceContainerLow: light ? const Color(0xffeef0f4) : ChatTokens.sidebar,
    surfaceContainerHighest: light
        ? const Color(0xffe4e7ed)
        : ChatTokens.composer,
    outlineVariant: light ? const Color(0xffd8dce2) : const Color(0xff363940),
  );
  // A chosen black/white accent may disappear against a dialog. Keep exact
  // custom colors for branding/profiles while making action labels readable.
  var actionColor = accent;
  final contrastTarget = light ? Colors.black : Colors.white;
  double contrast(Color a, Color b) {
    final x = a.computeLuminance(), y = b.computeLuminance();
    return (x > y ? (x + .05) / (y + .05) : (y + .05) / (x + .05));
  }

  for (var i = 0; i < 12 && contrast(actionColor, scheme.surface) < 4.5; i++) {
    actionColor = Color.lerp(actionColor, contrastTarget, .18)!;
  }
  return ThemeData(
    useMaterial3: true,
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {
        TargetPlatform.windows: MotionPageTransitions(),
        TargetPlatform.android: MotionPageTransitions(),
      },
    ),
    tooltipTheme: const TooltipThemeData(
      waitDuration: Duration(milliseconds: 400),
    ),
    colorScheme: scheme,
    fontFamily: 'Segoe UI',
    fontFamilyFallback: const ['Segoe UI Emoji', 'Noto Color Emoji'],
    scaffoldBackgroundColor: light ? const Color(0xfff0f0f2) : ink,
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: scheme.surface,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 15),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(foregroundColor: actionColor),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(foregroundColor: actionColor),
    ),
    dividerColor: scheme.outlineVariant,
    dialogTheme: DialogThemeData(
      backgroundColor: scheme.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
    ),
  );
}

class LoopChatApp extends StatefulWidget {
  final LoopController controller;
  final String? initialConversation;
  const LoopChatApp({
    super.key,
    required this.controller,
    this.initialConversation,
  });
  @override
  State<LoopChatApp> createState() => _LoopChatAppState();
}

class _LoopChatAppState extends State<LoopChatApp> {
  final _navigatorKey = GlobalKey<NavigatorState>();
  final _callHostKey = GlobalKey<LoopIncomingCallHostState>();
  LoopController get controller => widget.controller;
  late (bool, int, bool, bool, bool) _appearance;
  late ThemeData _theme;

  (bool, int, bool, bool, bool) get _currentAppearance => (
    controller.lightMode,
    controller.store.themeColor,
    controller.hasAcceptedAgreement,
    controller.store.social.animations,
    controller.store.social.lowPower,
  );

  @override
  void initState() {
    super.initState();
    _appearance = _currentAppearance;
    _theme = loopTheme(_appearance.$1, accent: Color(_appearance.$2));
    controller.addListener(_appearanceChanged);
  }

  void _appearanceChanged() {
    final next = _currentAppearance;
    if (next == _appearance) return;
    setState(() {
      if (next.$1 != _appearance.$1 || next.$2 != _appearance.$2) {
        _theme = loopTheme(next.$1, accent: Color(next.$2));
      }
      _appearance = next;
    });
  }

  @override
  void didUpdateWidget(LoopChatApp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != controller) {
      oldWidget.controller.removeListener(_appearanceChanged);
      controller.addListener(_appearanceChanged);
    }
    _appearanceChanged();
  }

  @override
  void dispose() {
    controller.removeListener(_appearanceChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    navigatorKey: _navigatorKey,
    title: 'LoopChat',
    debugShowCheckedModeBanner: false,
    // HCT palette generation is expensive. Chat receipts, typing and incoming
    // messages update LoopHome directly; only appearance changes rebuild here.
    theme: _theme,
    builder: (context, child) {
      final media = MediaQuery.of(context);
      return MediaQuery(
        data: media.copyWith(
          disableAnimations:
              media.disableAnimations || !_appearance.$4 || _appearance.$5,
        ),
        child: _appearance.$3
            ? LoopIncomingCallHost(
                key: _callHostKey,
                controller: controller,
                navigatorKey: _navigatorKey,
                child: child!,
              )
            : child!,
      );
    },
    home: _appearance.$3
        ? LoopHome(
            controller: controller,
            answerCall: (call) async {
              final host = _callHostKey.currentState;
              if (host != null) await host.answer(call);
            },
            initialConversation: widget.initialConversation,
          )
        : UsageAgreementScreen(onAccept: controller.acceptAgreement),
  );
}

class LoopHome extends StatefulWidget {
  final LoopController controller;
  final String? initialConversation;
  final Future<void> Function(CallSnapshot)? answerCall;
  const LoopHome({
    super.key,
    required this.controller,
    this.initialConversation,
    this.answerCall,
  });
  @override
  State<LoopHome> createState() => _LoopHomeState();
}

class _LoopHomeState extends State<LoopHome> with WidgetsBindingObserver {
  LoopController get c => widget.controller;
  late final _composer = MentionEditingController(
    label: (token) => _mentionName(token.substring(2, token.length - 1)),
  );
  final _search = TextEditingController();
  final _messages = ScrollController(), _folderScroll = ScrollController();
  final _composerFocus = FocusNode();
  late final ChatNotifications _notifications;
  StreamSubscription<ChatMessage>? _messageSubscription;
  bool _foreground = true;
  String? _lastTail;
  String? _selected;
  final Map<String, String> _drafts = {};
  final Map<String, int> _draftRevisions = {};
  final Map<String, List<MediaAsset>> _attachments = {};
  final Map<String, List<FileAttachment>> _pendingFiles = {};
  bool _preparingFiles = false, _pasting = false, _dragActive = false;
  int _lastTypingAt = 0;
  Timer? _draftTimer;
  Timer? _scrollTimer, _highlightTimer;
  String? _highlightedMessage;
  bool _loadingDraft = false;
  bool _restoreScroll = false;
  final Map<String, GlobalKey> _messageKeys = {};
  ChatMessage? _reply;
  bool _sending = false;
  bool _awayFromTail = false;
  String? _firstUnread;
  final Map<String, int> _entryTimes = {};
  final _gifCatalog = GifCatalog();
  final _androidUpdater = AndroidUpdater();
  final _windowsUpdater = WindowsUpdater();
  String _section = 'dms';
  String? _activeServer, _activeServerChannel, _serverAction;
  int _serverActionToken = 0;
  String? _folder;
  int? _historyEnd;
  List<ChatMessage> _visibleHistory = const [];
  final _callTimeline = CallTimelineIndex();
  @override
  void initState() {
    super.initState();
    ClipboardSharing.channel.setMethodCallHandler((call) async {
      if (!mounted) return;
      if (call.method == 'dragActive') {
        _update(() => _dragActive = call.arguments == true);
      }
      if (call.method == 'droppedFiles') {
        _update(() => _dragActive = false);
        if (call.arguments is List) {
          await _stagePaths(List<String>.from(call.arguments));
        }
      }
    });
    _drafts.addAll(c.store.social.drafts);
    _composer.addListener(_draftChanged);
    _composerFocus.addListener(_focusChanged);
    _messages.addListener(_scrollChanged);
    WidgetsBinding.instance.addObserver(this);
    _foreground =
        WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    _notifications = ChatNotifications(
      c,
      answerCall: widget.answerCall,
      visibilityChanged: (visible) {
        _foreground = visible;
        _notifications.foreground = visible;
        c.communities.setForeground(visible);
      },
      beforeQuit: () async {
        _draftTimer?.cancel();
        if (_selected != null) {
          await c.saveDraft(_selected!, _composer.messageText);
        }
        await c.store.save();
        await c.shutdown();
      },
      openConversation: (id) {
        if (mounted) _openConversation(id);
      },
    );
    _notifications.foreground = _foreground;
    unawaited(_notifications.initialize().catchError(c.report));
    _messageSubscription = c.receivedMessages.listen((message) {
      final id = message.groupId ?? message.peerId;
      final viewingServer = c.communities.viewingChannel == id;
      final viewingDm = _section == 'dms' && id == _selected;
      if (viewingDm && _foreground && !_awayFromTail && _historyEnd == null) {
        _entryTimes['${message.senderId}:${message.id}'] =
            DateTime.now().millisecondsSinceEpoch;
        if (_entryTimes.length > 32) _entryTimes.remove(_entryTimes.keys.first);
        unawaited(c.markRead(id).catchError(c.report));
      }
      if (_foreground && !viewingServer && !viewingDm) {
        _incomingToast(message);
      } else if (!_foreground) {
        unawaited(_notifications.show(message).catchError(c.report));
      } else if (c.store.social.notifyWhileViewing ||
          messageNeedsAttention(
            message,
            c.identity.id,
            original: replyOriginal(message, c.store.messages),
          )) {
        unawaited(
          _notifications.playInAppMessageSound(message).catchError(c.report),
        );
      }
    });
    if (Platform.isAndroid) _androidUpdater.start();
    if (Platform.isWindows) _windowsUpdater.start();
    if (widget.initialConversation != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _openConversation(widget.initialConversation!);
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _notifications.foreground = _foreground;
    if (!_foreground && _selected != null) {
      unawaited(
        c.saveDraft(_selected!, _composer.messageText).catchError(c.report),
      );
      _persistScroll();
    }
    if (_foreground) {
      c.relay.retryNow();
      unawaited(c.refreshOnlineFriends());
      if (_selected != null && !_awayFromTail && _historyEnd == null) {
        unawaited(c.markRead(_selected!).catchError(c.report));
      }
    }
    if (Platform.isAndroid && state == AppLifecycleState.resumed) {
      _androidUpdater.resumed();
      unawaited(_notifications.syncPush().catchError(c.report));
    }
    if (Platform.isIOS && state == AppLifecycleState.resumed) {
      // APNs registration/permission may have finished while suspended.
      unawaited(_notifications.syncPush().catchError(c.report));
    }
    if (Platform.isWindows && state == AppLifecycleState.resumed) {
      _windowsUpdater.resumed();
    }
  }

  @override
  void dispose() {
    ClipboardSharing.channel.setMethodCallHandler(null);
    _draftTimer?.cancel();
    _scrollTimer?.cancel();
    _highlightTimer?.cancel();
    _persistScroll();
    if (_selected != null) {
      final text = _composer.messageText;
      _drafts[_selected!] = text;
      unawaited(c.saveDraft(_selected!, text).catchError(c.report));
    }
    _composer.removeListener(_draftChanged);
    _composerFocus.removeListener(_focusChanged);
    _messages.removeListener(_scrollChanged);
    WidgetsBinding.instance.removeObserver(this);
    _androidUpdater.dispose();
    _windowsUpdater.dispose();
    unawaited(_messageSubscription?.cancel());
    _notifications.dispose();
    _composerFocus.dispose();
    _composer.dispose();
    _search.dispose();
    _messages.dispose();
    _folderScroll.dispose();
    super.dispose();
  }

  void _draftChanged() {
    final id = _selected;
    if (_loadingDraft || id == null) return;
    final text = _composer.messageText;
    if (_drafts[id] != text) {
      _draftRevisions[id] = (_draftRevisions[id] ?? 0) + 1;
    }
    _drafts[id] = text;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (text.isEmpty || now - _lastTypingAt > 2000) {
      _lastTypingAt = now;
      unawaited(c.typing(id, text.isNotEmpty).catchError(c.report));
    }
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 450), () {
      unawaited(c.saveDraft(id, text).catchError(c.report));
    });
  }

  void _scrollChanged() {
    if (_selected == null || !_messages.hasClients) return;
    final away = _messages.offset > 140;
    if (away != _awayFromTail) {
      setState(() => _awayFromTail = away);
      if (!away && _historyEnd == null && c.unreadCount(_selected!) > 0) {
        unawaited(c.markRead(_selected!).catchError(c.report));
      }
    }
    _scrollTimer?.cancel();
    _scrollTimer = Timer(const Duration(milliseconds: 700), _persistScroll);
  }

  void _persistScroll() {
    if (_selected == null || !_messages.hasClients) return;
    final anchor =
        _historyEnd != null &&
            _historyEnd! > 0 &&
            _historyEnd! <= _visibleHistory.length
        ? _visibleHistory[_historyEnd! - 1]
        : null;
    unawaited(
      c
          .saveScrollPosition(
            _selected!,
            _messages.offset,
            anchor: anchor == null ? null : '${anchor.senderId}:${anchor.id}',
          )
          .catchError(c.report),
    );
  }

  Color get muted => Theme.of(context).colorScheme.onSurfaceVariant;
  void _update(VoidCallback action) => setState(action);
  bool _isInternetConversation(String id) =>
      c.store.groups.containsKey(id) ||
      c.store.relayInvites.any(
        (route) => route.directoryApproved && route.expectedIdentity == id,
      ) ||
      c.onlineRequests.any(
        (request) => request.invite != null && request.identity == id,
      );

  void _appearance({bool? animations, bool? lowPower, bool? ambient}) =>
      _act(() async {
        final social = c.store.social;
        final previous = (
          social.animations,
          social.lowPower,
          social.ambientWorkspace,
        );
        social.animations = animations ?? social.animations;
        social.lowPower = lowPower ?? social.lowPower;
        social.ambientWorkspace = ambient ?? social.ambientWorkspace;
        try {
          await c.store.save();
        } catch (_) {
          social.animations = previous.$1;
          social.lowPower = previous.$2;
          social.ambientWorkspace = previous.$3;
          rethrow;
        }
        c.notifyListeners();
      });

  Future<void> _diagnostics() => _dialog(
    'Connection diagnostics',
    (_) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          c.internetReachable
              ? 'Internet inbox: connected'
              : 'Internet inbox: waiting for connection',
        ),
        const SizedBox(height: 12),
        Text(c.onlineStatus),
        const SizedBox(height: 12),
        Text(
          'Waiting to send: ${c.store.messages.where((m) => m.senderId == c.identity.id && !m.mailboxUploaded && m.delivery != Delivery.delivered).length}',
        ),
        const SizedBox(height: 12),
        const Text(
          'V0.25 text and events wait for acknowledgement. Encrypted hosted files have a disclosed seven-day retention period.',
        ),
        const SizedBox(height: 12),
        Text(
          Platform.isWindows
              ? 'Windows notifications work while LoopChat is running. After exit, messages sync at next launch.'
              : _notifications.closedAppStatus,
        ),
        const SizedBox(height: 12),
        Text('Nearby: ${c.status}'),
        TextButton.icon(
          onPressed: () => _act(c.refreshOnlineFriends),
          icon: const Icon(Icons.refresh),
          label: const Text('Reconnect'),
        ),
      ],
    ),
  );

  void _markViewingRead() {
    if (_selected == null || _awayFromTail || _visibleHistory.isEmpty) return;
    final count = (_historyEnd ?? _visibleHistory.length).clamp(
      1,
      _visibleHistory.length,
    );
    unawaited(
      c
          .markRead(
            _selected!,
            throughOrder: _visibleHistory[count - 1].timelineOrder,
          )
          .catchError(c.report),
    );
  }

  String _name(String id) =>
      c.store.groups[id]?.name ??
      c.store.friends[id]?.name ??
      c.communities.serverForChannel(id)?.channels[id]?['name'] ??
      'Conversation';
  void _snack(String message) {
    if (mounted) {
      showProblemNotice(context, message);
    }
  }

  Future<void> _act(Future<void> Function() action) async {
    try {
      await action();
    } catch (error) {
      _snack(error.toString());
    }
  }

  late final MessageIndex _messageIndex = MessageIndex(c.store, c.identity.id);
  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.keyK, control: true):
          _quickSwitcher,
      if (Platform.isMacOS || Platform.isIOS)
        const SingleActivator(LogicalKeyboardKey.keyK, meta: true):
            _quickSwitcher,
    },
    child: Focus(
      autofocus: true,
      child: AnimatedBuilder(
        animation: c,
        builder: (_, _) {
          _messageIndex.refresh(c.store, c.identity.id);
          return Scaffold(
            body: AmbientSurface(
              key: const Key('workspaceTheme'),
              color: !c.store.social.ambientWorkspace
                  ? Theme.of(context).scaffoldBackgroundColor.toARGB32()
                  : workspaceThemeColor(
                      c.store.themeColor,
                      c.store.themeEffect,
                    ),
              effect: c.store.social.ambientWorkspace
                  ? c.store.themeEffect
                  : const ColorEffect(),
              child: SafeArea(
                child: Column(
                  children: [
                    if (c.onEnableAccountBackup != null)
                      AccountSignInNotice(
                        state: c.accountSyncState,
                        onOpen: _accountBackup,
                      ),
                    if (_section == 'dms' &&
                        _selected == null &&
                        !c.store.social.notifications &&
                        !c.store.social.notificationPromptDismissed)
                      MaterialBanner(
                        content: const Text(
                          'Get notified when friends message you.',
                        ),
                        leading: const Icon(Icons.notifications_outlined),
                        actions: [
                          TextButton(
                            onPressed: () =>
                                _act(() => _notifications.setEnabled(false)),
                            child: const Text('Not now'),
                          ),
                          TextButton(
                            onPressed: () =>
                                _act(() => _notifications.testNotification()),
                            child: const Text('Enable notifications'),
                          ),
                        ],
                      ),
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, size) {
                          final wide = size.maxWidth >= 820;
                          return WorkspaceSplit(
                            wide: wide,
                            availableWidth: size.maxWidth,
                            navigation:
                                wide ||
                                    _selected == null && _section != 'server'
                                ? _navigation()
                                : null,
                            sidebar:
                                _section != 'server' &&
                                    (wide || _selected == null)
                                ? _inboxSidebar(wide)
                                : null,
                            content:
                                _section == 'server' ||
                                    wide ||
                                    _selected != null
                                ? MotionReveal(
                                    key: ValueKey('view:$_section:$_selected'),
                                    child: _section == 'server'
                                        ? CommunityScreen(
                                            controller: c,
                                            onMessageMember: _openConversation,
                                            embedded: true,
                                            initialServer: _activeServer,
                                            initialChannel:
                                                _activeServerChannel,
                                            initialAction: _serverAction,
                                            actionToken: _serverActionToken,
                                            navigation: _navigation(),
                                            onServerSelected: (id) {
                                              if (mounted &&
                                                  _activeServer != id) {
                                                setState(
                                                  () => _activeServer = id,
                                                );
                                              }
                                            },
                                          )
                                        : _section == 'friends'
                                        ? _peoplePage()
                                        : _section == 'requests'
                                        ? _requestInbox()
                                        : ColoredBox(
                                            color:
                                                c.store.social.ambientWorkspace
                                                ? Colors.transparent
                                                : c.lightMode
                                                ? const Color(0xfff7f8fa)
                                                : ChatTokens.canvas,
                                            child: _conversation(!wide),
                                          ),
                                  )
                                : null,
                          );
                        },
                      ),
                    ),
                    LoopCallShelf(controller: c),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    ),
  );

  Widget _avatar(
    String name, {
    String? id,
    bool self = false,
    bool group = false,
    double size = 42,
  }) => (!group || c.store.groups[id]?.icon != null)
      ? ProfileAvatar(
          profile: group
              ? (UserProfile()..avatar = c.store.groups[id]?.icon)
              : self
              ? c.store.profile
              : c.store.friends[id]?.profile ?? UserProfile(),
          name: name,
          size: size,
        )
      : Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(size / 3),
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
          ),
          alignment: Alignment.center,
          child: group
              ? const Icon(Icons.groups_rounded, color: mint)
              : Text(
                  name.trim().isEmpty
                      ? '?'
                      : name.trim().characters.first.toUpperCase(),
                  style: TextStyle(
                    fontSize: size * .38,
                    fontWeight: FontWeight.bold,
                    color: Colors.white,
                  ),
                ),
        );

  Widget _conversation(bool mobile) {
    if (_selected == null) return _workspaceOverview();
    final id = _selected!, group = c.store.groups[id];
    if (group == null && !c.store.friends.containsKey(id)) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('This conversation is no longer available.'),
            const SizedBox(height: 12),
            TextButton(
              onPressed: () => _changeSection('groups'),
              child: const Text('Back to conversations'),
            ),
          ],
        ),
      );
    }
    final visible = _messageIndex.visible(id);
    _visibleHistory = visible;
    final savedAnchor = c.store.social.scrollAnchors[id];
    if (_restoreScroll && savedAnchor == null && _firstUnread != null) {
      final unreadIndex = visible.indexWhere(
        (m) => '${m.senderId}:${m.id}' == _firstUnread,
      );
      if (unreadIndex >= 0 && unreadIndex + 4 < visible.length) {
        _historyEnd = unreadIndex + 4;
      }
    }
    if (_restoreScroll && savedAnchor != null) {
      final index = visible.indexWhere(
        (message) => '${message.senderId}:${message.id}' == savedAnchor,
      );
      if (index >= 0) _historyEnd = index + 1;
    }
    final historyEnd = (_historyEnd ?? visible.length).clamp(0, visible.length);
    final callHistory = c.store.social.callHistory.values.where(
      (entry) =>
          entry.conversation(c.identity.id) == id &&
          (_historyEnd == null ||
              historyEnd > 0 &&
                  entry.createdAt <= visible[historyEnd - 1].timestamp),
    );
    final timeline = _callTimeline.rows(visible, historyEnd, callHistory);
    final rowPositions = <Key, int>{
      for (var i = 0; i < timeline.length; i++)
        ValueKey(timeline[i].key): timeline.length - 1 - i,
    };
    final tail = timeline.isEmpty ? null : '$id:${timeline.last.key}';
    if (_restoreScroll) {
      _restoreScroll = false;
      _lastTail = tail;
      final saved = c.store.social.scrollPositions[id];
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_messages.hasClients) return;
        if (saved == null) {
          unawaited(_settleAtTail());
        } else {
          _messages.jumpTo(
            saved.clamp(0, _messages.position.maxScrollExtent).toDouble(),
          );
        }
      });
    } else if (_lastTail != tail) {
      final follow =
          _historyEnd == null &&
          (_lastTail == null ||
              !_messages.hasClients ||
              _messages.offset < 140);
      _lastTail = tail;
      if (follow) _scrollToLatest();
    }
    return Column(
      children: [
        Container(
          color: Theme.of(context).colorScheme.surface,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(
            children: [
              if (mobile)
                IconButton(
                  tooltip: 'Back to conversations',
                  onPressed: () => _changeSection(_section),
                  icon: const Icon(Icons.arrow_back_rounded),
                ),
              GestureDetector(
                onTap: group == null ? () => _friendProfile(id) : _details,
                child: _avatar(_name(id), id: id, group: group != null),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _name(id),
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: group != null
                            ? null
                            : Color(c.store.friends[id]!.profile.handleColor),
                      ),
                    ),
                    Text(
                      group != null
                          ? '${group.members.length} members'
                          : _isInternetConversation(id) &&
                                !c.internetReachable &&
                                c.onlineNameRegistered
                          ? 'Connecting…'
                          : 'Direct message',
                      style: TextStyle(color: muted, fontSize: 11),
                    ),
                  ],
                ),
              ),
              if (!mobile) ...[
                LoopCallButton(
                  controller: c,
                  target: group == null
                      ? CallContext.direct(id)
                      : CallContext.group(id),
                ),
                IconButton(
                  tooltip: 'Search messages',
                  onPressed: _messageSearch,
                  icon: const Icon(Icons.search_rounded),
                ),
                IconButton(
                  tooltip: 'Pinned messages',
                  onPressed: _pinnedMessages,
                  icon: const Icon(Icons.push_pin_outlined),
                ),
                IconButton(
                  tooltip: 'Conversation details',
                  onPressed: _details,
                  icon: const Icon(Icons.info_outline_rounded),
                ),
                IconButton(
                  tooltip: 'Reconnect and retry queued messages',
                  onPressed: () => _act(() => c.retryConversation(id)),
                  icon: const Icon(Icons.refresh_rounded),
                ),
              ],
              PopupMenuButton<String>(
                tooltip: 'Conversation menu',
                onSelected: (value) {
                  switch (value) {
                    case 'search':
                      _messageSearch();
                    case 'call':
                      openLoopCall(
                        context,
                        c,
                        group == null
                            ? CallContext.direct(id)
                            : CallContext.group(id),
                      );
                    case 'pins':
                      _pinnedMessages();
                    case 'details':
                      _details();
                    case 'retry':
                      _act(() => c.retryConversation(id));
                    case 'remove':
                      _contactAction(id, block: false);
                    case 'block':
                      _contactAction(id, block: true);
                  }
                },
                itemBuilder: (_) => [
                  const PopupMenuItem(
                    value: 'call',
                    child: Text('Start or join a call'),
                  ),
                  const PopupMenuItem(
                    value: 'search',
                    child: Text('Search messages'),
                  ),
                  const PopupMenuItem(
                    value: 'pins',
                    child: Text('Pinned messages'),
                  ),
                  const PopupMenuItem(
                    value: 'details',
                    child: Text('Conversation details'),
                  ),
                  const PopupMenuItem(
                    value: 'retry',
                    child: Text('Reconnect and retry'),
                  ),
                  if (group == null) ...[
                    const PopupMenuDivider(),
                    const PopupMenuItem(
                      value: 'remove',
                      child: Text('Unfriend'),
                    ),
                    const PopupMenuItem(
                      value: 'block',
                      child: Text('Block user'),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
        if (group == null &&
            c.store.social.permissions[id] == DmPermission.pending)
          _requestActions(id),
        Expanded(
          child: timeline.isEmpty
              ? Center(
                  child: Text(
                    'Your conversation starts here.',
                    style: TextStyle(color: muted),
                  ),
                )
              : ListView.builder(
                  scrollCacheExtent: const ScrollCacheExtent.pixels(200),
                  controller: _messages,
                  reverse: true,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 0,
                    vertical: 8,
                  ),
                  itemCount: timeline.length,
                  // Inserting at the reverse-list tail shifts every index.
                  // Stable sliver keys retain existing row state/selection
                  // instead of reparenting all descendant GlobalKeys.
                  findChildIndexCallback: (key) => rowPositions[key],
                  itemBuilder: (_, index) {
                    index = timeline.length - 1 - index;
                    final entry = timeline[index];
                    final message = entry.message;
                    final day = DateTime.fromMillisecondsSinceEpoch(
                      entry.timestamp,
                    );
                    final previous = index == 0
                        ? null
                        : DateTime.fromMillisecondsSinceEpoch(
                            timeline[index - 1].timestamp,
                          );
                    final newDay =
                        previous == null ||
                        day.year != previous.year ||
                        day.month != previous.month ||
                        day.day != previous.day;
                    final grouped =
                        message != null &&
                        (index > 0 &&
                            timeline[index - 1].message != null &&
                            groupMessageRows(
                              author: message.senderId,
                              timestamp: message.timestamp,
                              previousAuthor:
                                  timeline[index - 1].message!.senderId,
                              previousTimestamp: timeline[index - 1].timestamp,
                              reply: message.replyTo != null,
                              separator:
                                  newDay ||
                                  '${message.senderId}:${message.id}' ==
                                      _firstUnread,
                            ));
                    final block = <ChatMessage>[];
                    if (message != null && !grouped) {
                      block.add(message);
                      for (var j = index + 1; j < timeline.length; j++) {
                        final next = timeline[j].message, last = block.last;
                        if (next == null ||
                            '${next.senderId}:${next.id}' == _firstUnread ||
                            DateTime.fromMillisecondsSinceEpoch(
                                  next.timestamp,
                                ).day !=
                                day.day ||
                            !groupMessageRows(
                              author: next.senderId,
                              timestamp: next.timestamp,
                              previousAuthor: last.senderId,
                              previousTimestamp: last.timestamp,
                              reply: next.replyTo != null,
                            )) {
                          break;
                        }
                        block.add(next);
                      }
                    }
                    return Column(
                      key: ValueKey(entry.key),
                      children: [
                        if (newDay)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            child: Row(
                              children: [
                                const Expanded(child: Divider()),
                                const SizedBox(width: 12),
                                Text(
                                  _dateLabel(entry.timestamp),
                                  style: TextStyle(fontSize: 11, color: muted),
                                ),
                                const SizedBox(width: 12),
                                const Expanded(child: Divider()),
                              ],
                            ),
                          ),
                        if (message != null &&
                            '${message.senderId}:${message.id}' == _firstUnread)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Divider(
                                    color: Theme.of(context).colorScheme.primary
                                        .withValues(alpha: .55),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  'New messages',
                                  style: TextStyle(
                                    fontSize: 10,
                                    color: Theme.of(
                                      context,
                                    ).colorScheme.primary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        if (entry.call != null)
                          CallHistoryRow(
                            entry: entry.call!,
                            identity: c.identity.id,
                            time: chatTime(day),
                          ),
                        if (message != null)
                          _messageRow(
                            message,
                            group,
                            grouped: grouped,
                            receiptMessages: block,
                          ),
                      ],
                    );
                  },
                ),
        ),
        if (_awayFromTail || historyEnd < visible.length)
          TextButton.icon(
            icon: const Icon(Icons.arrow_downward_rounded),
            label: Text(
              c.unreadCount(id) > 0
                  ? '${c.unreadCount(id)} new · Jump to latest'
                  : 'Jump to latest',
            ),
            onPressed: () {
              setState(() {
                _historyEnd = null;
                _awayFromTail = false;
              });
              unawaited(c.markRead(id).catchError(c.report));
              _scrollToLatest();
            },
          ),
        _typingIndicator(id),
        MentionSuggestions(
          controller: _composer,
          focus: _composerFocus,
          candidates: [
            for (final member in group?.members ?? [id])
              if (member != c.identity.id &&
                  c.store.friends.containsKey(member) &&
                  !c.store.blocked.contains(member))
                MentionCandidate(
                  '<@$member>',
                  _actorName(member),
                  detail: c.store.friends[member]!.profile.handle,
                ),
            if (group != null)
              const MentionCandidate(
                '@everyone',
                'everyone',
                detail: 'Everyone in this group',
              ),
            if (group != null)
              const MentionCandidate(
                '@here',
                'here',
                detail: 'Members connected right now',
              ),
          ],
        ),
        if (group != null &&
            (group.deleted || !group.members.contains(c.identity.id)))
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              group.deleted
                  ? 'This group was deleted. History is read-only.'
                  : 'Group access is unavailable. Refresh to check membership.',
            ),
          ),
        if (group == null ||
            (!group.deleted && group.members.contains(c.identity.id))) ...[
          if (_dragActive)
            const Padding(
              padding: EdgeInsets.all(8),
              child: Text('Drop files to preview them before sending'),
            ),
          if (_preparingFiles)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  SizedBox(width: 8),
                  Text('Preparing encrypted attachments…'),
                ],
              ),
            ),
          if ((_pendingFiles[id] ?? const <FileAttachment>[]).isNotEmpty)
            _filePreviews(id),
          if ((_attachments[id] ?? const <MediaAsset>[]).isNotEmpty)
            _attachmentPreviews(id),
          if (_reply != null)
            Container(
              margin: const EdgeInsets.fromLTRB(18, 0, 18, 0),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surface,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  const Icon(Icons.reply_rounded, color: mint),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      replySnippet(
                        _reply,
                        user: _mentionName,
                        role: (_) => 'Role',
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Cancel reply',
                    onPressed: () => setState(() => _reply = null),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: c.lightMode
                    ? const Color(0xffe9ecf1)
                    : ChatTokens.composer,
                border: Border.all(
                  color: _composerFocus.hasFocus
                      ? Theme.of(
                          context,
                        ).colorScheme.primary.withValues(alpha: .6)
                      : Colors.transparent,
                ),
                borderRadius: BorderRadius.circular(9),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    PopupMenuButton<String>(
                      tooltip: 'Add attachments',
                      enabled:
                          c.store.social.permissions[id] !=
                          DmPermission.pending,
                      icon: const Icon(
                        Icons.add_circle_outline_rounded,
                        size: 22,
                      ),
                      onSelected: (value) {
                        switch (value) {
                          case 'file':
                            _attachment();
                          case 'photo':
                            _attachment(photos: true);
                          case 'camera':
                            _cameraPhoto();
                          case 'poll':
                            _poll();
                          case 'sticker':
                            _stickers();
                        }
                      },
                      itemBuilder: (_) => [
                        const PopupMenuItem(
                          value: 'file',
                          child: Text('Attach files or videos'),
                        ),
                        const PopupMenuItem(
                          value: 'photo',
                          child: Text('Attach photos'),
                        ),
                        const PopupMenuItem(
                          value: 'camera',
                          child: Text('Take a photo'),
                        ),
                        if (group != null)
                          const PopupMenuItem(
                            value: 'poll',
                            child: Text('Create a poll'),
                          ),
                        const PopupMenuItem(
                          value: 'sticker',
                          child: Text('Attach or create a sticker'),
                        ),
                      ],
                    ),
                    IconButton(
                      tooltip: 'Emoji & GIFs',
                      onPressed:
                          c.store.social.permissions[id] == DmPermission.pending
                          ? null
                          : _emojiAndGifs,
                      icon: const Icon(
                        Icons.sentiment_satisfied_alt_rounded,
                        size: 22,
                      ),
                    ),
                    IconButton(
                      tooltip: 'Voice message',
                      onPressed:
                          c.store.social.permissions[id] == DmPermission.pending
                          ? null
                          : _voice,
                      icon: const Icon(Icons.mic_none_rounded, size: 22),
                    ),
                    Expanded(
                      child: Focus(
                        onKeyEvent: (_, event) {
                          if (event is KeyDownEvent &&
                              event.logicalKey == LogicalKeyboardKey.keyV &&
                              ((Platform.isMacOS || Platform.isIOS)
                                  ? HardwareKeyboard.instance.isMetaPressed
                                  : HardwareKeyboard
                                        .instance
                                        .isControlPressed)) {
                            unawaited(_pasteAttachments());
                            return KeyEventResult.handled;
                          }
                          if (!Platform.isAndroid &&
                              !Platform.isIOS &&
                              event.logicalKey == LogicalKeyboardKey.enter &&
                              !HardwareKeyboard.instance.isShiftPressed) {
                            if (event is KeyDownEvent &&
                                !_composer.value.composing.isValid) {
                              unawaited(_send());
                            }
                            return _composer.value.composing.isValid
                                ? KeyEventResult.ignored
                                : KeyEventResult.handled;
                          }
                          return KeyEventResult.ignored;
                        },
                        child: TextField(
                          controller: _composer,
                          focusNode: _composerFocus,
                          textInputAction: TextInputAction.newline,
                          enabled:
                              c.store.social.permissions[id] !=
                              DmPermission.pending,
                          maxLines: 4,
                          minLines: 1,
                          maxLength: 4096,
                          style: const TextStyle(fontSize: 14, height: 1.4),
                          decoration: InputDecoration(
                            isDense: true,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 12,
                            ),
                            hintText:
                                'Message ${group == null ? '@' : '#'}${_name(id)}',
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            filled: false,
                            counterText: '',
                          ),
                        ),
                      ),
                    ),
                    ValueListenableBuilder<TextEditingValue>(
                      valueListenable: _composer,
                      builder: (_, value, _) => Padding(
                        padding: const EdgeInsets.all(2),
                        child: MotionPress(
                          child: IconButton.filled(
                            key: const Key('squareSend'),
                            tooltip: 'Send message',
                            style: IconButton.styleFrom(
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              fixedSize: const Size.square(ChatTokens.sendSize),
                              minimumSize: const Size.square(
                                ChatTokens.sendSize,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(
                                  ChatTokens.sendRadius,
                                ),
                              ),
                            ),
                            onPressed:
                                _sending ||
                                    (value.text.trim().isEmpty &&
                                        (_attachments[id]?.isEmpty ?? true) &&
                                        (_pendingFiles[id]?.isEmpty ?? true)) ||
                                    c.store.social.permissions[id] ==
                                        DmPermission.pending
                                ? null
                                : _send,
                            icon: _sending
                                ? const SizedBox(
                                    width: 17,
                                    height: 17,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(
                                    Icons.arrow_upward_rounded,
                                    size: 22,
                                  ),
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
      ],
    );
  }

  Widget _receiptFor(List<ChatMessage> block) {
    final scope = MessageReceiptScope([
      for (final m in block)
        for (final copy in _messageIndex.copies(m)) ReceiptEntry.direct(copy),
    ], block.map((m) => m.id));
    return MessageReceipt(
      scope: scope,
      onDetails: () => _dialog(
        'Message Info',
        (_) => ReceiptDetails(
          scope: scope,
          name: _name,
          openProfile: (id) {
            Navigator.of(context).pop();
            _profilePopover(id);
          },
        ),
      ),
    );
  }

  Widget _messageRow(
    ChatMessage message,
    ChatGroup? group, {
    bool grouped = false,
    List<ChatMessage>? receiptMessages,
  }) {
    final mine = message.senderId == c.identity.id,
        date = DateTime.fromMillisecondsSinceEpoch(message.timestamp);
    final related = _messageIndex.reply(message);
    final copies = _messageIndex.copies(message);
    var delivery = message.delivery;
    if (mine && group != null) {
      if (copies.any((m) => m.delivery == Delivery.failed)) {
        delivery = Delivery.failed;
      } else if (copies.any((m) => m.delivery == Delivery.declined)) {
        delivery = Delivery.declined;
      } else if (copies.any((m) => m.delivery == Delivery.retrying)) {
        delivery = Delivery.retrying;
      } else if (copies.any((m) => m.delivery == Delivery.pending)) {
        delivery = Delivery.pending;
      } else if (copies.any((m) => m.delivery == Delivery.sent)) {
        delivery = Delivery.sent;
      }
    }
    final rowId = '${message.senderId}:${message.id}';
    final author = mine
        ? c.store.profileName
        : c.store.friends[message.senderId]?.name ?? 'Verified member';
    return MotionReveal(
      key: ValueKey('entry:$rowId'),
      animate:
          _entryTimes[rowId] != null &&
          DateTime.now().millisecondsSinceEpoch - _entryTimes[rowId]! < 500,
      child: ChatMessageRow(
        key: _messageKeys.putIfAbsent(rowId, GlobalKey.new),
        name: author,
        time: chatTime(date),
        grouped: grouped,
        receipt: mine && !grouped
            ? _receiptFor(receiptMessages ?? [message])
            : null,
        mine: mine,
        highlighted: _highlightedMessage == message.id,
        mentioned: messageNeedsAttention(
          message,
          c.identity.id,
          original: related,
        ),
        replyPreview: message.replyTo == null
            ? null
            : ChatReplyPreview(
                author: related == null || related.deletedAt != null
                    ? null
                    : _mentionName(related.senderId),
                avatar: related == null || related.deletedAt != null
                    ? null
                    : _avatar(
                        _actorName(related.senderId),
                        id: related.senderId,
                        self: related.senderId == c.identity.id,
                        size: 18,
                      ),
                text: replySnippet(
                  related,
                  user: _mentionName,
                  role: (_) => 'Role',
                ),
                onTap: related == null
                    ? null
                    : () => _jumpToMessage(related.id),
              ),
        nameColor: Color(
          mine
              ? c.store.profile.handleColor
              : c.store.friends[message.senderId]?.profile.handleColor ??
                    0xffc7d0db,
        ),
        avatar: _avatar(
          author,
          id: message.senderId,
          self: mine,
          size: ChatTokens.avatarSize,
        ),
        openProfile: () {
          if (mine) {
            _profile();
          } else if (c.store.friends.containsKey(message.senderId)) {
            _profilePopover(message.senderId);
          } else {
            _details();
          }
        },
        reply: () {
          setState(() => _reply = message);
          _composerFocus.requestFocus();
        },
        react: () async {
          await _customReaction(message);
        },
        edit: mine && message.deletedAt == null
            ? () => _editMessage(message)
            : null,
        forward: c.canForward(message)
            ? () => showForwardMessage(context, c, message)
            : null,
        quickReaction: (emoji) => _act(() => c.toggleReaction(message, emoji)),
        menu: () => _messageActions(message),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            MessageContextActions(
              onMenu: () => _messageActions(message),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.only(right: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (message.deletedAt == null && message.media != null) ...[
                      GestureDetector(
                        onTap: () => _viewMedia(message.media!),
                        child: ChatMedia(
                          key: ValueKey(message.media!.id),
                          asset: message.media!,
                          animate:
                              group != null ||
                              c.store.social.permissions[message.peerId] !=
                                  DmPermission.pending,
                        ),
                      ),
                      const SizedBox(height: 8),
                      if (mine && delivery != Delivery.delivered)
                        SizedBox(
                          width: 260,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (c
                                      .sessionFor(message.peerId)
                                      ?.transferProgress[message.media!.id]
                                  case final progress?) ...[
                                LinearProgressIndicator(value: progress),
                                const SizedBox(height: 4),
                                Text(
                                  'Transmitted ${(progress * 100).round()}% · waiting for receipt',
                                  style: TextStyle(color: muted, fontSize: 10),
                                ),
                              ] else
                                Text(
                                  'Sending attachment…',
                                  style: TextStyle(color: muted, fontSize: 10),
                                ),
                            ],
                          ),
                        ),
                    ],
                    if (message.deletedAt == null && message.gif != null) ...[
                      RemoteGifPreview(
                        key: ValueKey(
                          'remote-${message.id}-${message.gif!.id}',
                        ),
                        catalog: _gifCatalog,
                        bookmark: message.gif!,
                        requireTap: true,
                        chatLayout: true,
                      ),
                      const Text(
                        'Powered by KLIPY',
                        style: TextStyle(fontSize: 11),
                      ),
                      const SizedBox(height: 8),
                    ],
                    if (message.deletedAt == null && message.file != null)
                      FileAttachmentCard(controller: c, message: message),
                    if (PollEvent.parse(
                              message.originalText ?? message.text,
                            )?.kind ==
                            'poll' &&
                        message.deletedAt == null)
                      PollCard(controller: c, message: message)
                    else
                      MessageText(
                        message.deletedAt != null
                            ? 'Message deleted'
                            : message.text,
                        mentionLabel: (id) => id == c.identity.id
                            ? c.store.profileName
                            : c.store.friends[id]?.name,
                        onMention: (id) => id == c.identity.id
                            ? _profile()
                            : _profilePopover(id),
                        onServerInvite: (invite) => _openServer(
                          _activeServer,
                          action: 'invite:$invite',
                        ),
                        key: ValueKey(
                          'message-content:${message.senderId}:${message.id}',
                        ),
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onSurface,
                          height: 1.5,
                          fontStyle: message.deletedAt == null
                              ? FontStyle.normal
                              : FontStyle.italic,
                        ),
                      ),
                  ],
                ),
              ),
            ),
            if (message.reactions.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 5),
                child: Wrap(
                  spacing: 5,
                  runSpacing: 5,
                  children: message.reactions.entries
                      .where((entry) => entry.value.isNotEmpty)
                      .map(
                        (entry) => Tooltip(
                          message: entry.value.map(_actorName).join(', '),
                          child: MessageContextActions(
                            onMenu: () => _dialog(
                              'Reacted ${entry.key}',
                              (_) => Column(
                                children: entry.value
                                    .map(
                                      (id) =>
                                          ListTile(title: Text(_actorName(id))),
                                    )
                                    .toList(),
                              ),
                            ),
                            child: CompactReactionChip(
                              selected: entry.value.contains(c.identity.id),
                              label: ReactionLabel(
                                emoji: entry.key,
                                count: entry.value.length,
                                visual: message.reactionVisuals[entry.key],
                              ),
                              onPressed: () => _act(
                                () => c.toggleReaction(message, entry.key),
                              ),
                            ),
                          ),
                        ),
                      )
                      .toList(),
                ),
              ),
            if (mine ||
                message.editedAt != null ||
                message.pinnedAt != null ||
                message.gif != null ||
                message.media?.mime == 'image/gif')
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 6,
                  children: [
                    if (message.editedAt != null)
                      Text(
                        'Edited',
                        style: TextStyle(color: muted, fontSize: 10),
                      ),
                    if (message.receivedAt - message.timestamp >
                        const Duration(minutes: 5).inMilliseconds)
                      Text(
                        'Delivered late',
                        style: TextStyle(color: muted, fontSize: 10),
                      ),
                    if (message.pinnedAt != null)
                      Icon(Icons.push_pin_outlined, size: 13, color: muted),
                    if (message.media?.mime == 'image/gif' ||
                        message.gif != null)
                      IconButton(
                        tooltip:
                            (message.gif != null
                                ? c.store.gifs.onlineFavorites.containsKey(
                                    message.gif!.id,
                                  )
                                : c.store.gifs.favorites.contains(
                                    message.media!.id,
                                  ))
                            ? 'Remove GIF from Favorites'
                            : 'Add GIF to Favorites',
                        onPressed: () => _act(
                          () => message.gif != null
                              ? c.favoriteOnlineGif(message.gif!)
                              : c.favoriteGif(message.media!),
                        ),
                        icon: Icon(
                          (message.gif != null
                                  ? c.store.gifs.onlineFavorites.containsKey(
                                      message.gif!.id,
                                    )
                                  : c.store.gifs.favorites.contains(
                                      message.media!.id,
                                    ))
                              ? Icons.star_rounded
                              : Icons.star_border_rounded,
                          size: 18,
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

  String _actorName(String id) => id == c.identity.id
      ? 'You'
      : c.store.friends[id]?.name ?? 'Verified member';

  String _mentionName(String id) =>
      id == c.identity.id ? c.store.profileName : _actorName(id);

  void _jumpToMessage(String id) {
    final entry = _messageKeys.entries
        .where((entry) => entry.key.endsWith(':$id'))
        .firstOrNull;
    final target = entry?.value.currentContext;
    if (target == null) {
      final index = _visibleHistory.indexWhere((message) => message.id == id);
      if (index < 0) {
        _snack('The original message is no longer in this conversation.');
        return;
      }
      if (_messages.hasClients) _messages.jumpTo(0);
      setState(() => _historyEnd = index + 1);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _jumpToMessage(id);
      });
      return;
    }
    setState(() => _highlightedMessage = id);
    _highlightTimer?.cancel();
    _highlightTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _highlightedMessage = null);
    });
    unawaited(
      Scrollable.ensureVisible(
        target,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
        alignment: .35,
      ),
    );
  }

  Future<void> _messageActions(ChatMessage message) async {
    final mine = message.senderId == c.identity.id;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                height: 52,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    for (final emoji in const [
                      '👍',
                      '❤️',
                      '😂',
                      '😭',
                      '🔥',
                      '👀',
                    ])
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 2),
                        child: IconButton.filledTonal(
                          tooltip: 'React $emoji',
                          onPressed: () {
                            Navigator.pop(sheetContext);
                            _act(() => c.toggleReaction(message, emoji));
                          },
                          icon: Text(
                            emoji,
                            style: const TextStyle(fontSize: 21),
                          ),
                        ),
                      ),
                    IconButton(
                      tooltip: 'More emoji',
                      onPressed: () async {
                        Navigator.pop(sheetContext);
                        await _customReaction(message);
                      },
                      icon: const Icon(Icons.add_reaction_outlined),
                    ),
                  ],
                ),
              ),
              ListTile(
                leading: const Icon(Icons.reply_rounded),
                title: const Text('Reply'),
                onTap: () {
                  Navigator.pop(sheetContext);
                  setState(() => _reply = message);
                  _composerFocus.requestFocus();
                },
              ),
              if (message.deletedAt == null)
                ListTile(
                  leading: const Icon(Icons.copy_outlined),
                  title: const Text('Copy text'),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    Clipboard.setData(ClipboardData(text: message.text));
                  },
                ),
              if (c.canForward(message))
                ListTile(
                  leading: const Icon(Icons.forward_rounded),
                  title: const Text('Forward'),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    showForwardMessage(context, c, message);
                  },
                ),
              ListTile(
                leading: const Icon(Icons.info_outline),
                title: const Text('Message details'),
                onTap: () {
                  Navigator.pop(sheetContext);
                  _messageDetails(message);
                },
              ),
              if (mine && message.deletedAt == null)
                ListTile(
                  leading: const Icon(Icons.edit_outlined),
                  title: const Text('Edit message'),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    _editMessage(message);
                  },
                ),
              ListTile(
                leading: Icon(
                  message.pinnedAt == null
                      ? Icons.push_pin_outlined
                      : Icons.push_pin,
                ),
                title: Text(
                  message.pinnedAt == null ? 'Pin message' : 'Unpin message',
                ),
                onTap: () {
                  Navigator.pop(sheetContext);
                  _act(() => c.togglePin(message));
                },
              ),
              if (mine &&
                  message.deletedAt == null &&
                  !message.mailboxUploaded &&
                  message.delivery != Delivery.delivered)
                ListTile(
                  leading: const Icon(Icons.refresh_rounded),
                  title: const Text('Retry now'),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    _act(() => c.retryMessage(message));
                  },
                ),
              ListTile(
                leading: const Icon(Icons.delete_outline_rounded),
                title: const Text('Delete for me'),
                onTap: () {
                  Navigator.pop(sheetContext);
                  _confirmDelete(message, everyone: false);
                },
              ),
              if (mine && message.deletedAt == null)
                ListTile(
                  leading: Icon(
                    Icons.delete_forever_outlined,
                    color: Theme.of(context).colorScheme.error,
                  ),
                  title: const Text('Delete for everyone'),
                  onTap: () {
                    Navigator.pop(sheetContext);
                    _confirmDelete(message, everyone: true);
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _editMessage(ChatMessage message) async {
    final text = MentionEditingController(
      label: (token) => _mentionName(token.substring(2, token.length - 1)),
    )..text = message.text;
    final result = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Edit message'),
        content: TextField(
          controller: text,
          autofocus: true,
          minLines: 1,
          maxLines: 6,
          maxLength: 4096,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(dialogContext, text.messageText.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    text.dispose();
    if (result != null && result.isNotEmpty && result != message.text) {
      await _act(() => c.editMessage(message, result));
    }
  }

  Future<void> _confirmDelete(
    ChatMessage message, {
    required bool everyone,
  }) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(everyone ? 'Delete for everyone?' : 'Delete for you?'),
        content: Text(
          everyone
              ? 'The deletion is authenticated and queued for trusted recipients who are offline.'
              : 'This only removes your encrypted local copy.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _act(
      () => everyone
          ? c.deleteMessageForEveryone(message)
          : c.deleteMessageLocally(message),
    );
  }

  Future<void> _viewMedia(MediaAsset asset) => showDialog<void>(
    context: context,
    builder: (dialogContext) => Dialog.fullscreen(
      backgroundColor: Colors.black,
      child: SafeArea(
        child: Stack(
          children: [
            Positioned.fill(
              child: asset.isVideo
                  ? Center(
                      child: InlineMedia(
                        asset: asset,
                        fit: BoxFit.contain,
                        autoplay: false,
                        interactive: true,
                      ),
                    )
                  : InteractiveViewer(
                      minScale: .8,
                      maxScale: 5,
                      child: Center(
                        child: InlineMedia(
                          asset: asset,
                          fit: BoxFit.contain,
                          autoplay: true,
                          interactive: false,
                        ),
                      ),
                    ),
            ),
            Positioned(
              top: 8,
              right: 8,
              child: IconButton.filled(
                tooltip: 'Close viewer',
                onPressed: () => Navigator.pop(dialogContext),
                icon: const Icon(Icons.close_rounded),
              ),
            ),
            Positioned(
              left: 16,
              bottom: 12,
              right: 16,
              child: Text(
                asset.name,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Future<void> _messageSearch() async {
    if (_selected == null) return;
    final search = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (_, update) {
          final results = c.searchMessages(
            search.text,
            conversation: _selected,
          );
          return AlertDialog(
            title: const Text('Search messages'),
            content: SizedBox(
              width: 520,
              height: 430,
              child: Column(
                children: [
                  TextField(
                    controller: search,
                    autofocus: true,
                    onChanged: (_) => update(() {}),
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search_rounded),
                      hintText: 'Search this conversation',
                    ),
                  ),
                  const SizedBox(height: 12),
                  Expanded(
                    child: search.text.trim().isEmpty
                        ? const Center(child: Text('Type to search'))
                        : results.isEmpty
                        ? const Center(child: Text('No matching messages'))
                        : ListView.builder(
                            itemCount: results.length,
                            itemBuilder: (_, index) {
                              final message = results[index];
                              return ListTile(
                                leading: const Icon(Icons.chat_bubble_outline),
                                title: Text(
                                  message.text,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: Text(
                                  '${_actorName(message.senderId)} · ${_dateLabel(message.timestamp)} ${chatTime(DateTime.fromMillisecondsSinceEpoch(message.timestamp))}',
                                ),
                                onTap: () {
                                  Navigator.pop(dialogContext);
                                  WidgetsBinding.instance.addPostFrameCallback(
                                    (_) => _jumpToMessage(message.id),
                                  );
                                },
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Close'),
              ),
            ],
          );
        },
      ),
    );
    search.dispose();
  }

  Future<void> _pinnedMessages() async {
    if (_selected == null) return;
    final pinned =
        c.store.messages
            .where(
              (message) =>
                  message.pinnedAt != null &&
                  message.communityServerId == null &&
                  (message.groupId == _selected ||
                      (message.groupId == null && message.peerId == _selected)),
            )
            .toList()
          ..sort((a, b) => b.pinnedAt!.compareTo(a.pinnedAt!));
    await _dialog(
      'Pinned messages',
      (dialogContext) => pinned.isEmpty
          ? const Text('No pinned messages in this conversation.')
          : Column(
              children: pinned
                  .map(
                    (message) => ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.push_pin),
                      title: Text(
                        message.deletedAt == null
                            ? mentionPreview(
                                message.text,
                                user: _mentionName,
                                role: (_) => 'Role',
                              )
                            : 'Deleted message',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(_actorName(message.senderId)),
                      onTap: () {
                        Navigator.pop(dialogContext);
                        WidgetsBinding.instance.addPostFrameCallback(
                          (_) => _jumpToMessage(message.id),
                        );
                      },
                    ),
                  )
                  .toList(),
            ),
    );
  }

  Future<void> _send() async {
    if (_selected == null || _sending) return;
    final id = _selected!, text = _composer.messageText, reply = _reply;
    final files = List<MediaAsset>.of(_attachments[id] ?? []);
    final generalFiles = List<FileAttachment>.of(_pendingFiles[id] ?? []);
    if (text.trim().isEmpty && files.isEmpty && generalFiles.isEmpty) return;
    _draftTimer?.cancel();
    final revision = _draftRevisions[id] ?? 0;
    setState(() => _sending = true);
    var persisted = false;
    void queued(ChatMessage sent) {
      if (persisted) return;
      persisted = true;
      if (!mounted) return;
      _entryTimes['${sent.senderId}:${sent.id}'] =
          DateTime.now().millisecondsSinceEpoch;
      if (_entryTimes.length > 32) _entryTimes.remove(_entryTimes.keys.first);
      // Do not erase a newer draft, even if the user typed identical text.
      if ((_draftRevisions[id] ?? 0) == revision) {
        _drafts.remove(id);
        if (_selected == id) {
          _draftTimer?.cancel();
          _loadingDraft = true;
          _composer.clear();
          _loadingDraft = false;
        }
      }
      if (_selected == id) {
        _historyEnd = null;
        _awayFromTail = false;
        if (identical(_reply, reply)) _reply = null;
        _composerFocus.requestFocus();
        _scrollToLatest();
      }
      setState(() {});
    }

    try {
      unawaited(c.typing(id, false).catchError(c.report));
      if (files.isEmpty && generalFiles.isEmpty) {
        await c.send(
          id,
          text,
          replyTo: reply?.id,
          clearDraft: true,
          onQueued: queued,
        );
      } else {
        for (final file in files) {
          await c.send(
            id,
            !persisted && text.trim().isNotEmpty ? text : file.name,
            replyTo: !persisted ? reply?.id : null,
            media: file,
            clearDraft: !persisted,
            onQueued: queued,
          );
          _attachments[id]?.remove(file);
        }
        for (final file in generalFiles) {
          await c.send(
            id,
            !persisted && text.trim().isNotEmpty ? text : file.name,
            replyTo: !persisted ? reply?.id : null,
            file: file,
            clearDraft: !persisted,
            onQueued: queued,
          );
          _pendingFiles[id]?.remove(file);
        }
      }
    } catch (error) {
      _snack(error.toString());
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  void _scrollToLatest() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _messages.hasClients) {
        unawaited(_settleAtTail());
      }
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  Future<void> _settleAtTail() async {
    if (!mounted) return;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 120);
    // Offset zero anchors the newest message. Older rows need not be laid out
    // just to calculate the initial bottom position of a long conversation.
    if (_messages.hasClients) {
      await _messages.animateTo(0, duration: duration, curve: Curves.easeOut);
    }
  }

  Future<void> _dialog(
    String title,
    Widget Function(BuildContext) content,
  ) async {
    final route = RawDialogRoute<void>(
      barrierDismissible: true,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      transitionDuration: MotionTokens.duration(context, MotionTokens.dialog),
      transitionBuilder: (context, animation, secondary, child) {
        if (MediaQuery.disableAnimationsOf(context)) return child;
        final curved = animation.drive(CurveTween(curve: MotionTokens.curve));
        return FadeTransition(
          opacity: curved,
          child: ScaleTransition(
            scale: curved.drive(Tween(begin: .98, end: 1.0)),
            child: child,
          ),
        );
      },
      pageBuilder: (dc, _, _) => Dialog(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 500,
            maxHeight: math.max(180, MediaQuery.sizeOf(dc).height - 64),
          ),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        title,
                        style: const TextStyle(
                          fontSize: 23,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close dialog',
                      onPressed: () => Navigator.pop(dc),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Flexible(child: SingleChildScrollView(child: content(dc))),
              ],
            ),
          ),
        ),
      ),
    );
    await Navigator.of(context, rootNavigator: true).push(route);
    await route.completed;
  }

  Widget _statusBox(String text) => Container(
    padding: const EdgeInsets.all(13),
    decoration: BoxDecoration(
      color: mint.withValues(alpha: .07),
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: mint.withValues(alpha: .18)),
    ),
    child: Text(text, style: const TextStyle(fontSize: 12, height: 1.5)),
  );
  Future<void> _addFriend([String? initialUsername]) async {
    var connection = '';
    final username = TextEditingController(text: initialUsername);
    var sending = false, feedback = '';
    unawaited(c.refreshOnlineFriends());
    await _dialog(
      'Add Friend',
      (dc) => StatefulBuilder(
        builder: (_, update) => AnimatedBuilder(
          animation: c,
          builder: (_, _) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('Add your friend with their username.'),
              const SizedBox(height: 8),
              Text(
                'Your online username: @${c.onlineUsername}',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              Text(
                c.onlineStatus,
                style: TextStyle(fontSize: 12, color: muted),
              ),
              const SizedBox(height: 16),
              TextField(
                key: const Key('addFriendUsername'),
                controller: username,
                autocorrect: false,
                decoration: const InputDecoration(
                  labelText: 'Friend’s username',
                  prefixText: '@',
                ),
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                key: const Key('addFriendOnline'),
                onPressed: sending
                    ? null
                    : () async {
                        update(() {
                          sending = true;
                          feedback = '';
                        });
                        try {
                          final result = await c.addFriendByUsername(
                            username.text,
                          );
                          if (dc.mounted) update(() => feedback = result);
                        } catch (error) {
                          if (dc.mounted) {
                            update(
                              () => feedback = error.toString().replaceFirst(
                                'Bad state: ',
                                '',
                              ),
                            );
                          }
                        } finally {
                          if (dc.mounted) update(() => sending = false);
                        }
                      },
                icon: const Icon(Icons.person_add_alt_1_outlined),
                label: Text(sending ? 'Sending…' : 'Add Friend'),
              ),
              if (feedback.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    feedback,
                    key: const Key('friendRequestFeedback'),
                  ),
                ),
              if (!c.onlineNameRegistered)
                TextButton(
                  onPressed: sending
                      ? null
                      : () async {
                          final name = TextEditingController(
                            text: c.onlineUsername,
                          );
                          await _dialog(
                            'Choose your online username',
                            (nameDc) => Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                TextField(
                                  controller: name,
                                  decoration: const InputDecoration(
                                    labelText: 'Your online username',
                                  ),
                                ),
                                const SizedBox(height: 12),
                                FilledButton(
                                  onPressed: () => _act(() async {
                                    await c.registerOnlineName(name.text);
                                    if (nameDc.mounted) Navigator.pop(nameDc);
                                  }),
                                  child: const Text('Save username'),
                                ),
                              ],
                            ),
                          );
                          name.dispose();
                        },
                  child: const Text('Choose a different online username'),
                ),
              const SizedBox(height: 12),
              const Text(
                'Your friend accepts in Requests. Internet is needed for username lookup; Bluetooth is not.',
                style: TextStyle(fontSize: 12, height: 1.5),
              ),
              const SizedBox(height: 24),
              OutlinedButton.icon(
                key: const Key('addFriendNearby'),
                onPressed: () {
                  connection = 'nearby';
                  Navigator.pop(dc);
                },
                icon: const Icon(Icons.near_me_outlined),
                label: const Text('Nearby · Bluetooth or local Wi-Fi'),
              ),
              const SizedBox(height: 8),
              const Text(
                'Works without internet when you are within Bluetooth range or on the same local Wi-Fi network.',
                style: TextStyle(fontSize: 12, height: 1.5),
              ),
            ],
          ),
        ),
      ),
    );
    username.dispose();
    if (!mounted) return;
    if (connection == 'nearby') {
      await _nearbyFriends();
    }
  }

  Future<void> _nearbyFriends() async {
    var query = '';
    _act(c.enableNearby);
    await _dialog(
      'Nearby friends',
      (dc) => StatefulBuilder(
        builder: (_, update) => AnimatedBuilder(
          animation: c,
          builder: (_, _) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Both open Add Friend. Bluetooth and the same local Wi-Fi work without internet. For distant friends, use Online connection.',
              ),
              const SizedBox(height: 16),
              TextField(
                key: const Key('nearbyHandleSearch'),
                onChanged: (value) => update(
                  () =>
                      query = value.trim().replaceFirst('@', '').toLowerCase(),
                ),
                decoration: const InputDecoration(
                  labelText: 'Find an inspected nearby username',
                  prefixIcon: Icon(Icons.search),
                ),
              ),
              const SizedBox(height: 12),
              const Text(
                'Tap Inspect to read a nearby device’s username over encryption. Usernames can be duplicated; verify the code before trusting someone. Global email search is not configured.',
                style: TextStyle(fontSize: 12),
              ),
              ...c.sessions
                  .where(
                    (s) =>
                        s.stage == FriendStage.available &&
                        ('${s.remoteName} ${s.remoteHandle}')
                            .toLowerCase()
                            .contains(query),
                  )
                  .map(
                    (s) => ListTile(
                      title: Text(s.remoteName),
                      subtitle: Text(
                        '@${s.remoteHandle.isEmpty ? 'no_handle' : s.remoteHandle} · unverified',
                      ),
                      trailing: FilledButton(
                        onPressed: () => _act(() async {
                          await s.request();
                          if (dc.mounted) {
                            Navigator.pop(dc);
                            _requests();
                          }
                        }),
                        child: const Text('Add friend'),
                      ),
                    ),
                  ),
              const SizedBox(height: 12),
              _statusBox(c.status),
              const SizedBox(height: 12),
              if (c.nearby.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    children: [
                      Icon(
                        c.scanning
                            ? Icons.bluetooth_searching_rounded
                            : Icons.bluetooth_rounded,
                        size: 40,
                        color: mint,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        c.scanning
                            ? 'Looking for nearby devices…'
                            : 'No compatible devices found',
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ),
                ),
              ...c.nearby.values
                  .where(
                    (p) => !c.sessions.any(
                      (s) =>
                          s.channel.link.id == p.id &&
                          ![
                            FriendStage.closed,
                            FriendStage.declined,
                            FriendStage.blocked,
                          ].contains(s.stage),
                    ),
                  )
                  .map(
                    (peer) => ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.devices_rounded),
                      title: Text(peer.label),
                      subtitle: Text(
                        peer.id.startsWith('lan:')
                            ? 'Local network · unverified'
                            : '${peer.rssi} dBm · unverified',
                      ),
                      trailing: Wrap(
                        spacing: 4,
                        children: [
                          IconButton(
                            tooltip: 'Inspect username',
                            onPressed: () => _act(
                              () => c.connect(peer.id, requestFriend: false),
                            ),
                            icon: const Icon(Icons.person_search_outlined),
                          ),
                          FilledButton(
                            onPressed: () => _act(() async {
                              await c.connect(peer.id);
                              if (dc.mounted) {
                                Navigator.pop(dc);
                                _requests();
                              }
                            }),
                            child: const Text('Request'),
                          ),
                        ],
                      ),
                    ),
                  ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: () => _act(c.enableNearby),
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('Scan again'),
              ),
              OutlinedButton.icon(
                onPressed: _online,
                icon: const Icon(Icons.public_rounded),
                label: const Text('Online connection'),
              ),
              const SizedBox(height: 12),
              Text(
                'Compare the verification code before messaging. Device names do not establish trust.',
                style: TextStyle(color: muted, fontSize: 12),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _requests() => _dialog(
    'Friend requests',
    (_) => AnimatedBuilder(
      animation: c,
      builder: (_, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ...c.onlineRequests
              .where((r) => r.status == 'pending')
              .map(_onlineRequestCard),
          if (c.requests.isEmpty &&
              !c.onlineRequests.any((r) => r.status == 'pending'))
            const Padding(
              padding: EdgeInsets.all(24),
              child: Text('No pending friend requests.'),
            ),
          ...c.requests.map(
            (s) => Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        _avatar(s.remoteName, id: s.remoteId),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            s.remoteName,
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Text(
                      s.stage == FriendStage.requested
                          ? 'Waiting for your friend to accept…'
                          : 'Encrypted channel · verification required',
                    ),
                    if (s.stage == FriendStage.incoming) ...[
                      const SizedBox(height: 14),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          FilledButton(
                            onPressed: () => _act(s.accept),
                            child: const Text('Accept'),
                          ),
                          OutlinedButton(
                            onPressed: () => _act(s.decline),
                            child: const Text('Decline'),
                          ),
                          TextButton(
                            onPressed: () => _act(() => s.decline(block: true)),
                            child: const Text('Block'),
                          ),
                        ],
                      ),
                    ],
                    if (s.stage == FriendStage.verifying) ...[
                      const SizedBox(height: 18),
                      const Text(
                        'Compare this code on both screens, in person or through a trusted channel.',
                      ),
                      const SizedBox(height: 12),
                      SelectableText(
                        s.code,
                        style: const TextStyle(
                          fontSize: 25,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 2,
                          color: mint,
                        ),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 14),
                      if (s.locallyVerified)
                        const Text('Waiting for your friend to confirm…')
                      else
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            FilledButton(
                              onPressed: () => _act(() => s.confirmCode(true)),
                              child: const Text('Codes match'),
                            ),
                            OutlinedButton(
                              onPressed: () => _act(() => s.confirmCode(false)),
                              child: const Text('Codes do not match'),
                            ),
                          ],
                        ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );

  Widget _onlineRequestCard(OnlineFriendRequest request) => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '@${request.username}',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          Text(
            request.incoming
                ? 'Wants to be your friend'
                : 'Friend request sent',
          ),
          if (!request.incoming)
            TextButton.icon(
              icon: const Icon(Icons.close),
              label: const Text('Cancel request'),
              onPressed: () => _act(() => c.cancelFriendRequest(request)),
            ),
          if (request.incoming) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton(
                  key: Key('acceptOnline:${request.id}'),
                  onPressed: () =>
                      _act(() => c.decideOnlineFriend(request, 'accept')),
                  child: const Text('Accept'),
                ),
                OutlinedButton(
                  onPressed: () =>
                      _act(() => c.decideOnlineFriend(request, 'decline')),
                  child: const Text('Decline'),
                ),
                TextButton(
                  onPressed: () =>
                      _act(() => c.decideOnlineFriend(request, 'block')),
                  child: const Text('Block'),
                ),
              ],
            ),
          ],
        ],
      ),
    ),
  );
  Future<void> _profile() async {
    await _dialog(
      'Your profile',
      (dc) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Joined LoopChat: ${_dateLabel(c.store.social.joinedAt)}',
            style: TextStyle(color: muted, fontSize: 12),
          ),
          const SizedBox(height: 16),
          ProfileEditor(
            name: c.store.profileName,
            profile: c.store.profile,
            note: c.store.privateNote,
            uploadBanner: c.uploadBanner,
            loadBanner: c.loadBanner,
            onSave: (name, profile, note) async {
              await c.updateProfile(name, profile, note);
              if (dc.mounted) Navigator.pop(dc);
            },
          ),
          TextButton(
            onPressed: () => Navigator.pop(dc),
            child: const Text('Cancel'),
          ),
          const SizedBox(height: 16),
          const Text('Your security identity'),
          SelectableText(c.identity.id, style: const TextStyle(fontSize: 11)),
          TextButton.icon(
            icon: const Icon(Icons.copy_outlined),
            label: const Text('Copy ID'),
            onPressed: () =>
                Clipboard.setData(ClipboardData(text: c.identity.id)),
          ),
        ],
      ),
    );
  }

  Future<void> _addGroupMembers(String id) async {
    final selected = <String>{};
    final group = c.store.groups[id];
    if (group == null) return;
    String? error;
    var busy = false;
    final choices = c.store.friends.values
        .where(
          (f) =>
              !f.groupContact &&
              !c.store.blocked.contains(f.id) &&
              !group.members.contains(f.id),
        )
        .toList();
    await _dialog(
      'Add group members',
      (dc) => StatefulBuilder(
        builder: (dc, update) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('${group.members.length + selected.length}/15 people'),
            if (group.members.length >= 15)
              const Text(
                'Your group is full! Create a server to bring more people together.',
              ),
            if (choices.isEmpty)
              const Text('Add a friend first to invite someone new.'),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 300),
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final friend in choices)
                    CheckboxListTile(
                      title: Text(friend.name),
                      value: selected.contains(friend.id),
                      onChanged: busy
                          ? null
                          : (value) => update(() {
                              if (value == true &&
                                  group.members.length + selected.length >=
                                      15) {
                                error =
                                    'Group chats fit 15 people, including you.';
                                return;
                              }
                              value == true
                                  ? selected.add(friend.id)
                                  : selected.remove(friend.id);
                              error = null;
                            }),
                    ),
                ],
              ),
            ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(top: 6, bottom: 12),
                child: Text(
                  error!,
                  style: TextStyle(color: Theme.of(dc).colorScheme.error),
                ),
              ),
            FilledButton(
              onPressed: selected.isEmpty || busy
                  ? null
                  : () async {
                      update(() {
                        busy = true;
                        error = null;
                      });
                      try {
                        await c.addGroupMembers(id, selected);
                        if (dc.mounted) Navigator.pop(dc);
                      } catch (problem) {
                        if (dc.mounted) {
                          update(
                            () => error = friendlyProblem(problem.toString()),
                          );
                        }
                      } finally {
                        if (dc.mounted) update(() => busy = false);
                      }
                    },
              child: Text(busy ? 'Adding…' : 'Add members'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _liveDialog(
    String title,
    Widget Function(BuildContext) content,
  ) => _dialog(
    title,
    (context) => AnimatedBuilder(
      animation: c,
      builder: (context, _) => content(context),
    ),
  );

  Future<void> _memberProfile(String id, {String? group}) async {
    if (id == c.identity.id) {
      await _profile();
      return;
    }
    final action = await showDialog<String>(
      context: context,
      builder: (_) =>
          MemberProfileDialog(controller: c, member: id, group: group),
    );
    if (action == 'message' && mounted) _openConversation(id);
  }

  Future<void> _friendProfile(String id) async {
    unawaited(c.refreshProfiles(peer: id).catchError((Object _) {}));
    final friend = c.store.friends[id];
    if (friend == null) return;
    await _liveDialog(
      friend.name,
      (_) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 182,
            child: Stack(
              children: [
                Positioned(
                  left: 0,
                  right: 0,
                  top: 0,
                  height: 132,
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: ProfileBanner(
                      profile: friend.profile,
                      load: c.loadBanner,
                    ),
                  ),
                ),
                Positioned(
                  left: 16,
                  bottom: 0,
                  child: Container(
                    padding: const EdgeInsets.all(5),
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.surface,
                      shape: BoxShape.circle,
                    ),
                    child: ProfileAvatar(
                      profile: friend.profile,
                      name: friend.name,
                      size: 86,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Text(
            friend.name,
            style: TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.w700,
              color: Color(friend.profile.handleColor),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            friend.profile.handle.isEmpty
                ? 'No handle shared'
                : '@${friend.profile.handle}',
            style: TextStyle(
              fontSize: 13,
              color: Color(friend.profile.handleColor),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '${_profileStatusLabel(friend.profile.status)}${friend.profile.statusMessage.isEmpty ? '' : ' · ${friend.profile.statusMessage}'}',
            style: TextStyle(color: muted, fontSize: 12),
          ),
          const SizedBox(height: 24),
          ProfileSurface(
            profile: friend.profile,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'About me',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 8),
                SelectableText(
                  friend.profile.about.isEmpty
                      ? 'Nothing here yet.'
                      : friend.profile.about,
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          ..._profileSocial(id),
          const SizedBox(height: 20),
          FilledButton.icon(
            onPressed: () {
              Navigator.of(context, rootNavigator: true).pop();
              _act(() async {
                await c.openMemberContact(id, message: true);
                if (mounted) _openConversation(id);
              });
            },
            icon: const Icon(Icons.chat_bubble_outline),
            label: const Text('Message user'),
          ),
          if (!friend.groupContact)
            TextButton.icon(
              icon: const Icon(Icons.person_remove_outlined),
              label: const Text('Unfriend'),
              onPressed: () => _contactAction(id, block: false),
            ),
          TextButton.icon(
            icon: const Icon(Icons.block),
            label: const Text('Block user'),
            onPressed: () => _contactAction(id, block: true),
          ),
          const SizedBox(height: 20),
          const Text('Verified device fingerprint'),
          const SizedBox(height: 8),
          SelectableText(friend.id, style: const TextStyle(fontSize: 11)),
        ],
      ),
    );
  }

  Future<void> _online() async {
    final server = TextEditingController(text: defaultRelayUrl),
        invitation = TextEditingController();
    String? invitationError, serverError;
    await _dialog(
      'Online connection',
      (_) => StatefulBuilder(
        builder: (panelContext, update) => AnimatedBuilder(
          animation: c,
          builder: (_, _) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                defaultRelayUrl == ''
                    ? 'Both devices need internet. A running relay must be configured by the app publisher before online connections can work.'
                    : 'Connect from different places with internet. Create and share a private invitation, or paste one from your friend. Bluetooth is not needed.',
              ),
              const SizedBox(height: 12),
              _statusBox(c.status),
              const SizedBox(height: 16),
              if (defaultRelayUrl.isEmpty)
                TextField(
                  controller: server,
                  maxLength: 300,
                  autocorrect: false,
                  decoration: const InputDecoration(
                    labelText: 'Relay address',
                    hintText: 'wss://relay.example.org',
                  ),
                ),
              FilledButton(
                onPressed: () async {
                  try {
                    await c.addOnlineInvite(RelayInvite.create(server.text));
                    if (defaultRelayUrl.isEmpty) server.clear();
                    if (panelContext.mounted) update(() => serverError = null);
                  } catch (e) {
                    if (panelContext.mounted) {
                      update(() => serverError = friendlyProblem(e.toString()));
                    }
                  }
                },
                child: const Text('Create private invitation'),
              ),
              if (serverError != null)
                Text(
                  serverError!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              const SizedBox(height: 16),
              TextField(
                controller: invitation,
                minLines: 2,
                maxLines: 4,
                maxLength: 2000,
                autocorrect: false,
                decoration: InputDecoration(
                  labelText: 'Paste your friend’s invitation',
                  errorText: invitationError,
                ),
              ),
              OutlinedButton(
                onPressed: () async {
                  try {
                    await c.addOnlineInvite(RelayInvite.parse(invitation.text));
                    invitation.clear();
                    if (panelContext.mounted) {
                      update(() => invitationError = null);
                    }
                  } catch (e) {
                    if (panelContext.mounted) {
                      update(
                        () => invitationError = friendlyProblem(e.toString()),
                      );
                    }
                  }
                },
                child: const Text('Join invitation'),
              ),
              const SizedBox(height: 16),
              const Text(
                'Share invitations privately. Compare the identity code through a trusted channel before approving a new friend.',
              ),
              const SizedBox(height: 12),
              ...c.store.relayInvites.map(
                (invite) => Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          '${invite.host ? 'Your invitation' : 'Joined invitation'} · ${invite.room.substring(20)}',
                        ),
                        Text(
                          invite.server.host,
                          style: TextStyle(color: muted),
                        ),
                        if (invite.host) ...[
                          const SizedBox(height: 8),
                          SelectableText(
                            invite.invitation,
                            style: const TextStyle(fontSize: 11),
                          ),
                          TextButton.icon(
                            onPressed: () async {
                              await Clipboard.setData(
                                ClipboardData(text: invite.invitation),
                              );
                              if (mounted) {
                                _snack(
                                  'Invitation copied. Share only with your friend.',
                                );
                              }
                            },
                            icon: const Icon(Icons.copy_rounded),
                            label: const Text('Copy invitation'),
                          ),
                        ],
                        TextButton(
                          onPressed: () =>
                              _act(() => c.removeOnlineInvite(invite)),
                          child: const Text('Remove and disconnect'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'Saved invitations reconnect while the app is open. Remove them to stop online connections. The relay can see connection metadata and public device certificates, but message contents remain end-to-end encrypted.',
                style: TextStyle(fontSize: 12),
              ),
            ],
          ),
        ),
      ),
    );
    server.dispose();
    invitation.dispose();
  }

  Future<void> _settings() => _dialog(
    'Settings',
    (_) => AnimatedBuilder(
      animation: c,
      builder: (_, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Appearance & motion',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
          ),
          const Text('Theme & ambient colors'),
          const SizedBox(height: 12),
          ColorChoices(
            label: 'Theme',
            value: c.store.themeColor,
            effect: c.store.themeEffect.copyWith(lightBase: c.lightMode),
            onChanged: (v) => _act(() => c.setThemeColor(v)),
            onSelected: (selection) => _act(
              () => c.setThemeAppearance(selection.color, selection.effect),
            ),
          ),
          const SizedBox(height: 16),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Animations'),
            subtitle: const Text(
              'Short transitions for messages, menus and navigation.',
            ),
            value: c.store.social.animations,
            onChanged: (v) => _appearance(animations: v),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Low-power mode'),
            subtitle: const Text(
              'Reduce motion and background effects for budget devices.',
            ),
            value: c.store.social.lowPower,
            onChanged: (v) => _appearance(lowPower: v),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Use theme on background'),
            subtitle: const Text(
              'Apply turns this on for solid, ambient and rainbow colors.',
            ),
            value: c.store.social.ambientWorkspace,
            onChanged: (v) => _appearance(ambient: v),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.monitor_heart_outlined),
            title: const Text('Connection diagnostics'),
            onTap: _diagnostics,
          ),
          const Divider(),
          if (c.displayNameWarning != null)
            ListTile(
              leading: const Icon(Icons.person_outline),
              title: const Text('Review your display name'),
              subtitle: Text(c.displayNameWarning!),
              onTap: _profile,
            ),

          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.collections_outlined),
            title: const Text('Saved expressions'),
            subtitle: const Text('Emoji, GIFs, stickers, clips & sounds'),
            onTap: () => showExpressionLibrary(
              context,
              c.expressions,
              canSend: false,
              serverNames: {
                for (final server in c.communities.servers)
                  server.id: server.name,
              },
            ),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.gif_box_outlined),
            title: const Text('GIFs & Favorites'),
            subtitle: const Text('Your saved GIFs, ready offline'),
            onTap: () => _gifs(),
          ),
          const Divider(),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Message notifications'),
            subtitle: const Text('Get alerts when new messages arrive.'),
            value: c.store.social.notifications,
            onChanged: (v) => _act(() => _notifications.setEnabled(v)),
          ),
          if (!Platform.isWindows)
            Text(
              _notifications.closedAppStatus,
              style: TextStyle(fontSize: 12, color: muted),
            ),
          if (Platform.isWindows)
            WindowsStartupTile(
              notificationsEnabled: c.store.social.notifications,
            ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.notifications_active_outlined),
            title: const Text('Test notifications'),
            subtitle: const Text('Enable permission and send a test alert.'),
            onTap: () => _act(() => _notifications.testNotification()),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Notify while viewing the conversation'),
            value: c.store.social.notifyWhileViewing,
            onChanged: (value) => _act(() async {
              final previous = c.store.social.notifyWhileViewing;
              c.store.social.notifyWhileViewing = value;
              try {
                await c.store.save();
              } catch (_) {
                c.store.social.notifyWhileViewing = previous;
                rethrow;
              }
              c.notifyListeners();
            }),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Notification sounds'),
            subtitle: const Text('Play a sound for new message alerts.'),
            value: c.store.social.notificationSounds,
            onChanged: (value) =>
                _act(() => c.setMessagingPrivacy(notificationSounds: value)),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Do not disturb'),
            subtitle: const Text(
              'Silence all message alerts, mention sounds and incoming call ringing.',
            ),
            value: c.store.social.doNotDisturb,
            onChanged: (value) =>
                _act(() => c.setMessagingPrivacy(doNotDisturb: value)),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Allow incoming calls'),
            subtitle: const Text(
              'Friends and group members can invite you to a call.',
            ),
            value: c.calls.incomingAllowed,
            onChanged: (value) => _act(() async {
              await c.calls.preferences(
                incoming: value,
                doNotDisturb: c.store.social.doNotDisturb,
              );
              c.notifyListeners();
            }),
          ),
          FutureBuilder<String>(
            future: _notifications.incomingCallStatus(),
            builder: (_, status) => status.hasData
                ? Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(
                      status.data!,
                      style: TextStyle(fontSize: 12, color: muted),
                    ),
                  )
                : const SizedBox.shrink(),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Show message previews'),
            subtitle: const Text(
              'Names and text may appear on your lock screen.',
            ),
            value: c.store.social.notificationPreviews,
            onChanged: (v) => _act(() => _notifications.setPreviews(v)),
          ),
          const Text(
            'Privacy & requests',
            style: TextStyle(fontWeight: FontWeight.w600),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Read receipts'),
            subtitle: const Text(
              'Let friends know when you open their messages.',
            ),
            value: c.store.social.readReceipts,
            onChanged: (value) =>
                _act(() => c.setMessagingPrivacy(readReceipts: value)),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Allow message requests'),
            subtitle: const Text(
              'New DMs from verified contacts go to Requests before you accept. Existing conversations stay open.',
            ),
            value: c.store.social.allowMessageRequests,
            onChanged: (v) => _act(() => c.setSocialPrivacy(requests: v)),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Share mutual friends'),
            subtitle: const Text(
              'Send your friend identities to verified contacts so they can find friends in common.',
            ),
            value: c.store.social.shareMutualFriends,
            onChanged: (v) => _act(() => c.setSocialPrivacy(mutual: v)),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Share logout date'),
            subtitle: const Text(
              'Share explicit logouts. Going out of range is never treated as logging out.',
            ),
            value: c.store.social.shareActivity,
            onChanged: (v) => _act(() => c.setSocialPrivacy(activity: v)),
          ),
          if (c.store.blocked.isNotEmpty) ...[
            const SizedBox(height: 12),
            const Text(
              'Blocked users',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
            for (final id in c.store.blocked)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(c.store.friends[id]?.name ?? 'Blocked identity'),
                trailing: TextButton(
                  onPressed: () => _act(() => c.unblock(id)),
                  child: const Text('Unblock'),
                ),
              ),
          ],
          const Divider(),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Discoverable nearby'),
            subtitle: const Text(
              'Bluetooth advertising and local Wi-Fi discovery.',
            ),
            value: c.discoverable,
            onChanged: (v) => _act(() async {
              if (v) {
                await c.enableNearby();
              } else {
                await c.setDiscoverable(false);
              }
            }),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Reconnect nearby friends'),
            subtitle: const Text(
              'Bluetooth and local Wi-Fi. Online invitations reconnect separately.',
            ),
            value: c.store.autoReconnect,
            onChanged: (v) => _act(() => c.setAutoReconnect(v)),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Light appearance'),
            value: c.lightMode,
            onChanged: c.setLightMode,
          ),
          const Divider(),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Update LoopChat'),
            subtitle: Text(
              Platform.isWindows
                  ? 'Download and verify updates automatically. Keep your account and chats.'
                  : Platform.isAndroid
                  ? 'Checks and downloads automatically when online. Your data stays saved.'
                  : Platform.isIOS || Platform.isMacOS
                  ? 'Apple releases update through TestFlight or the App Store when available.'
                  : 'Open the official releases page. Install new versions over the same app to keep your account.',
            ),
            leading: const Icon(Icons.system_update_alt),
            onTap: Platform.isWindows
                ? () => showDialog<void>(
                    context: context,
                    builder: (_) => WindowsUpdatesDialog(
                      updater: _windowsUpdater,
                      saveAndExit: _saveAndExitForWindowsUpdate,
                      importArchive: () => _act(_installUpdate),
                    ),
                  )
                : Platform.isAndroid
                ? () => showDialog<void>(
                    context: context,
                    builder: (_) => AndroidUpdatesDialog(
                      updater: _androidUpdater,
                      saveData: _saveBeforeAndroidUpdate,
                    ),
                  )
                : Platform.isMacOS || Platform.isIOS
                ? () => showDialog<void>(
                    context: context,
                    builder: (_) => const AppleUpdatesDialog(),
                  )
                : Platform.isLinux
                ? () => _act(
                    () => ExternalLinks.open(
                      'https://github.com/definatlynotrayyan-byte/loopchat-releases/releases/latest',
                    ),
                  )
                : null,
          ),
          if (Platform.isWindows)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.desktop_windows_outlined),
              title: const Text('Create desktop shortcut'),
              onTap: () =>
                  _act(() => WindowsDesktopShortcut().ensure(requested: true)),
            ),
          if (c.onEnableAccountBackup != null)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.cloud_done_outlined),
              title: const Text('Account & sign-in'),
              subtitle: Text(c.backupStatus),
              onTap: _accountBackup,
            ),
          if (c.onLogout != null)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Log out'),
              subtitle: const Text(
                'Keep your account and chats on this device.',
              ),
              leading: const Icon(Icons.logout),
              onTap: () => _confirmAccountAction(false),
            ),
          if (c.onDeleteAccount != null)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text(
                'Delete local account',
                style: TextStyle(color: Colors.redAccent),
              ),
              subtitle: const Text(
                'Remove this device’s account, chats and keys.',
              ),
              leading: const Icon(Icons.delete_outline),
              onTap: () => _confirmAccountAction(true),
            ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Online connection'),
            subtitle: const Text(
              'Optional encrypted relay for distant friends',
            ),
            trailing: const Icon(Icons.public_rounded),
            onTap: _online,
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Usage agreement'),
            subtitle: const Text('Permissions, privacy and connection limits'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _dialog(
              'Usage agreement',
              (_) => const SelectableText(usageAgreementText),
            ),
          ),
          const Text('Device connection'),
          const SizedBox(height: 10),
          _statusBox(c.status),
          const SizedBox(height: 14),
          Text(
            c.radio.capabilities.detail,
            style: TextStyle(color: muted, fontSize: 12),
          ),
          const SizedBox(height: 24),
          const InstalledVersionLabel(),
          const SizedBox(height: 8),
          const Text(
            'Online usernames and encrypted account backups use the included service. Google sign-in is not configured. Nearby mesh relays are deferred.',
          ),
        ],
      ),
    ),
  );
  Future<void> _installUpdate() async {
    final selected = await openFile(
      acceptedTypeGroups: [
        const XTypeGroup(label: 'LoopChat update', extensions: ['zip']),
      ],
    );
    if (selected == null) return;
    _snack('Verifying update… Keep the signed update files beside the ZIP.');
    await prepareWindowsUpdate(selected.path, _saveAndExitForWindowsUpdate);
  }

  Future<void> _saveAndExitForWindowsUpdate() async {
    _draftTimer?.cancel();
    if (_selected != null) await c.saveDraft(_selected!, _composer.messageText);
    await c.store.save();
    if (c.store is EncryptedVault) await (c.store as EncryptedVault).flush();
    await c.shutdown();
    await c.store.save();
    if (c.store is EncryptedVault) await (c.store as EncryptedVault).flush();
    // Exit only after verification/staging and durable encrypted storage.
    exit(0);
  }

  Future<void> _saveBeforeAndroidUpdate() async {
    await c.store.save();
    if (c.store is EncryptedVault) await (c.store as EncryptedVault).flush();
  }

  Future<void> _confirmAccountAction(bool deleting) async {
    final typed = TextEditingController();
    await _dialog(
      deleting ? 'Delete account?' : 'Log out?',
      (dc) => StatefulBuilder(
        builder: (_, update) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              deleting
                  ? 'This removes your local messages, profile, friendships and identity keys. Online deletion is saved securely and retried when LoopChat is open with internet, even after signing out. Until then, your online username may still appear. Do not uninstall or clear app storage before cleanup finishes. Your friends’ copies of messages remain. This cannot be undone.'
                  : 'Your account and chats stay saved on this device. You will need your password to log in again. If you forgot it, set a new password in Account & sign-in while you are still signed in. Other devices need a completed online save.',
            ),
            if (!deleting &&
                c.accountSyncState == AccountSyncState.needsPassword)
              TextButton(
                onPressed: () {
                  Navigator.pop(dc);
                  unawaited(_accountBackup());
                },
                child: const Text('Finish setting up sign-in first'),
              ),
            if (deleting) ...[
              const SizedBox(height: 16),
              TextField(
                controller: typed,
                onChanged: (_) => update(() {}),
                decoration: const InputDecoration(
                  labelText: 'Type DELETE to confirm',
                ),
              ),
            ],
            const SizedBox(height: 20),
            FilledButton(
              onPressed: deleting && typed.text != 'DELETE'
                  ? null
                  : () => _act(() async {
                      Navigator.of(
                        dc,
                        rootNavigator: true,
                      ).popUntil((route) => route.isFirst);
                      _draftTimer?.cancel();
                      if (_selected != null) {
                        await c.saveDraft(_selected!, _composer.messageText);
                      }
                      await (deleting ? c.onDeleteAccount!() : c.onLogout!());
                    }),
              child: Text(deleting ? 'Delete account permanently' : 'Log out'),
            ),
          ],
        ),
      ),
    );
    typed.dispose();
  }

  Future<void> _newGroup() => _dialog(
    'Create group',
    (dc) => CreateGroupForm(controller: c, onCreated: () => Navigator.pop(dc)),
  );

  Future<void> _customReaction(ChatMessage message) => _act(() async {
    final selection = await pickChatReaction(
      context,
      c.expressions,
      c.store.social.recentEmojis,
      c.store.social.emojiUsage,
    );
    if (selection != null) {
      await c.toggleReaction(message, selection.$1, visual: selection.$2);
    }
  });

  Future<void> _emojiAndGifs() async {
    final id = _selected, reply = _reply?.id;
    if (id == null) return;
    final result = await showDialog<Object>(
      context: context,
      builder: (_) => EmojiGifPicker(controller: c, catalog: _gifCatalog),
    );
    if (!mounted || result == null) return;
    if (result is String) {
      final selection = _composer.selection;
      final start = selection.isValid ? selection.start : _composer.text.length;
      final end = selection.isValid ? selection.end : _composer.text.length;
      _composer.value = TextEditingValue(
        text: _composer.text.replaceRange(start, end, result),
        selection: TextSelection.collapsed(offset: start + result.length),
      );
      await c.rememberEmoji(result);
      _composerFocus.requestFocus();
    } else if (result is GifSelection) {
      await _sendGifSelection(result, id, reply);
    }
  }

  Future<void> _attachment({bool photos = false}) async {
    final id = _selected;
    if (id == null) return;
    try {
      if (_attachmentCount(id) >= 8) {
        _snack('Send these attachments before adding more.');
        return;
      }
      final files = await openFiles(
        acceptedTypeGroups: photos
            ? const [
                XTypeGroup(
                  label: 'Photos',
                  extensions: ['png', 'jpg', 'jpeg', 'webp', 'gif', 'bmp'],
                  mimeTypes: ['image/*'],
                  uniformTypeIdentifiers: [
                    'public.png',
                    'public.jpeg',
                    'org.webmproject.webp',
                    'com.compuserve.gif',
                    'com.microsoft.bmp',
                  ],
                ),
              ]
            : const [],
      );
      if (files.isEmpty || !mounted) return;
      await _stagePaths(
        files.map((file) => file.path).toList(),
        conversation: id,
      );
    } catch (error) {
      _snack(error.toString());
    }
  }

  Future<void> _gifs({String? sendTo}) async {
    final reply = _reply?.id;
    final selection = await showDialog<GifSelection>(
      context: context,
      builder: (_) => GifPicker(
        controller: c,
        catalog: _gifCatalog,
        canSend: sendTo != null,
      ),
    );
    if (selection == null || sendTo == null || !mounted) return;
    await _sendGifSelection(selection, sendTo, reply);
  }

  Future<void> _sendGifSelection(
    GifSelection selection,
    String sendTo,
    String? reply,
  ) async {
    await _act(() async {
      if (selection.expression != null) {
        await c.sendExpression(sendTo, selection.expression!, replyTo: reply);
        if (mounted && _selected == sendTo) setState(() => _reply = null);
        return;
      }
      final text = selection.bookmark?.page ?? selection.asset!.name;
      await c.send(
        sendTo,
        text,
        replyTo: reply,
        media: selection.asset,
        gif: selection.bookmark,
      );
      if (mounted && _selected == sendTo) setState(() => _reply = null);
    });
  }

  Future<void> _contactAction(String id, {required bool block}) async {
    final approved = await showDialog<bool>(
      context: context,
      builder: (dc) => AlertDialog(
        title: Text('${block ? 'Block' : 'Unfriend'} ${_name(id)}?'),
        content: Text(
          block
              ? 'Stop messages and requests from this account. You can unblock them in Settings. Your saved messages stay on this device.'
              : 'Remove this friendship. Your saved messages stay on this device. You can send a new friend request later.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dc, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dc, true),
            child: Text(block ? 'Block' : 'Unfriend'),
          ),
        ],
      ),
    );
    if (approved != true || !mounted) return;
    Navigator.of(
      context,
      rootNavigator: true,
    ).popUntil((route) => route.isFirst);
    await _act(() async {
      if (block) {
        await c.blockFriend(id);
      } else {
        await c.removeFriend(id);
      }
      if (mounted) {
        setState(() {
          if (_selected == id) _selected = null;
        });
      }
    });
  }

  Future<void> _accountBackup() => _dialog(
    'Account & sign-in',
    (_) => AnimatedBuilder(
      animation: c,
      builder: (_, _) => AccountSignInPanel(
        username: c.onlineUsername,
        status: c.backupStatus,
        state: c.accountSyncState,
        enable: c.onEnableAccountBackup!,
        setPassword: c.onSetAccountPassword,
        sync: c.onBackupNow,
      ),
    ),
  );

  Widget? _groupMemberMenu(ChatGroup group, String member) {
    final owner = group.ownerId == c.identity.id;
    if (member == group.ownerId ||
        member == c.identity.id ||
        !group.members.contains(c.identity.id) ||
        !owner &&
            (!group.admins.contains(c.identity.id) ||
                group.admins.contains(member))) {
      return null;
    }
    return PopupMenuButton<String>(
      tooltip: 'Member actions',
      onSelected: (action) => _groupAction(group.id, action, member: member),
      itemBuilder: (_) => [
        const PopupMenuItem(value: 'remove', child: Text('Kick from group')),
        if (owner)
          PopupMenuItem(
            value: group.admins.contains(member) ? 'demote' : 'promote',
            child: Text(
              group.admins.contains(member)
                  ? 'Remove admin role'
                  : 'Make admin',
            ),
          ),
        if (owner)
          const PopupMenuItem(
            value: 'transfer',
            child: Text('Transfer ownership'),
          ),
      ],
    );
  }

  Future<void> _groupAction(
    String group,
    String action, {
    String? member,
  }) async {
    final name = member == null
        ? 'this group'
        : c.store.friends[member]?.name ?? 'this member';
    final label =
        {
          'remove': 'Remove',
          'ban': 'Ban',
          'delete': 'Delete',
          'transfer': 'Transfer ownership to',
          'promote': 'Make admin:',
          'demote': 'Remove admin role from',
        }[action] ??
        action;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dc) => AlertDialog(
        title: Text('$label $name?'),
        content: Text(
          action == 'delete'
              ? 'Future group messaging will stop for everyone. Existing local history is kept.'
              : action == 'transfer'
              ? 'This member becomes the owner. Only the new owner can give ownership back.'
              : 'Group permissions update on the server. Existing local history is kept.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dc, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dc, true),
            child: const Text('Confirm'),
          ),
        ],
      ),
    );
    if (accepted != true || !mounted) return;
    // Close the details modal before replacing membership or selection state.
    Navigator.of(context, rootNavigator: true).pop();
    await _act(() => c.manageGroup(group, action, member: member));
  }

  Future<void> _details() => _dialog(
    'Conversation details',
    (_) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          _name(_selected!),
          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 16),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Mute conversation'),
          subtitle: const Text(
            'Silence messages, mentions and call ringing. Messages still arrive.',
          ),
          value: c.store.social.mutedConversations.contains(_selected),
          onChanged: (value) =>
              _act(() => c.setConversationMuted(_selected!, value)),
        ),
        if (c.store.friends[_selected!] != null) ...[
          const Text('Pinned device fingerprint'),
          const SizedBox(height: 8),
          SelectableText(
            _selected!,
            style: const TextStyle(fontFamily: 'Consolas', fontSize: 12),
          ),
          const SizedBox(height: 16),
          const Text(
            'Messages are stored encrypted for your friend when their app is closed. Nearby transports are optional.',
          ),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            icon: const Icon(Icons.block_rounded),
            label: const Text('Block friend'),
            onPressed: () => _contactAction(_selected!, block: true),
          ),
          TextButton.icon(
            icon: const Icon(Icons.person_remove_outlined),
            label: const Text('Unfriend'),
            onPressed: () => _contactAction(_selected!, block: false),
          ),
        ],
        if (c.store.groups[_selected!] != null) ...[
          if (c.store.groups[_selected!]!.ownerId == c.identity.id) ...[
            FilledButton.tonalIcon(
              icon: const Icon(Icons.person_add_alt_1_outlined),
              label: const Text('Add members'),
              onPressed: () => _addGroupMembers(_selected!),
            ),
            FilledButton.tonalIcon(
              icon: const Icon(Icons.add_photo_alternate_outlined),
              label: const Text('Change group icon · Photo, GIF or clip'),
              onPressed: () => _act(() async {
                final id = _selected!;
                final media = await pickProfileMedia();
                if (media != null) await c.setGroupIcon(id, media);
              }),
            ),
            TextButton(
              onPressed: () => _act(() => c.setGroupIcon(_selected!, null)),
              child: const Text('Remove group icon'),
            ),
          ],
          if (c.store.groups[_selected!]!.ownerId == c.identity.id)
            TextButton.icon(
              icon: const Icon(Icons.delete_outline),
              label: const Text('Delete group'),
              onPressed: () => _groupAction(_selected!, 'delete'),
            ),
          if (c.store.groups[_selected!]!.banned.isNotEmpty &&
              c.store.groups[_selected!]!.ownerId == c.identity.id) ...[
            const Text('Banned members'),
            for (final member in c.store.groups[_selected!]!.banned)
              ListTile(
                title: Text(c.store.friends[member]?.name ?? 'Former member'),
                trailing: TextButton(
                  onPressed: () => _act(
                    () => c.manageGroup(_selected!, 'unban', member: member),
                  ),
                  child: const Text('Unban'),
                ),
              ),
          ],
          const Text('Members'),
          ...c.store.groups[_selected!]!.members.map(
            (id) => ListTile(
              leading: _avatar(
                id == c.identity.id
                    ? c.store.profileName
                    : c.store.friends[id]?.name ?? 'Member',
                id: id,
                self: id == c.identity.id,
              ),
              subtitle: Text(
                id == c.store.groups[_selected!]!.ownerId
                    ? 'Owner'
                    : c.store.groups[_selected!]!.admins.contains(id)
                    ? 'Admin'
                    : 'Member',
              ),
              trailing: _groupMemberMenu(c.store.groups[_selected!]!, id),
              onTap: () => _memberProfile(id, group: _selected),
              title: Text(
                id == c.identity.id
                    ? 'You'
                    : c.store.friends[id]?.name ?? 'Member',
              ),
            ),
          ),
          if (c.store.groups[_selected!]!.ownerId != c.identity.id)
            OutlinedButton.icon(
              icon: const Icon(Icons.logout_rounded),
              label: const Text('Leave group'),
              onPressed: () => _act(() async {
                final id = _selected!;
                await c.leaveGroup(id);
                if (mounted) {
                  Navigator.of(context, rootNavigator: true).pop();
                  setState(() => _selected = null);
                }
              }),
            ),
        ],
      ],
    ),
  );
}
