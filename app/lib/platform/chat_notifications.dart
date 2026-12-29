import '../core/alert_policy.dart';
import '../core/live_calls.dart';
import 'incoming_call_alerts.dart';
import 'dart:convert';
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import '../controller.dart';
import '../core/models.dart';
import '../core/polls.dart';
import '../core/connection_config.dart';
import '../core/community_event_reminders.dart';
import 'notification_settings.dart';

/// Toasts never supply proof of delivery. Their routing data contains no text,
/// account credentials or executable URLs and is checked against the open vault.
class ChatNotifications {
  final LoopController controller;
  final void Function(String) openConversation;
  final void Function(bool)? visibilityChanged;
  final Future<void> Function()? beforeQuit;
  final Future<void> Function(CallSnapshot)? answerCall;
  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  Future<void>? _initializing;
  bool _disposed = false;
  bool _foreground = false;
  bool get foreground => _foreground;
  set foreground(bool visible) {
    if (_foreground == visible || _disposed) return;
    _foreground = visible;
    if (defaultTargetPlatform == TargetPlatform.windows && !_isAndroid) {
      _callsChanged();
    }
  }

  final _messageAlerts = <String>{};
  Timer? _eventTimer;
  bool _eventsReady = false;
  late final _callAlerts = IncomingCallAlerts(
    ring: _ringCall,
    cancel: _cancelCall,
    report: controller.report,
  );
  String? _eventSchedule;
  Future<void>? _pushSync;
  bool _pushAgain = false;
  String? _backgroundAccount;
  String? _pushAccount, _pushToken;
  DateTime? _pushRegisteredAt;
  final bool _isAndroid;
  bool get _isAppleMobile =>
      !_isAndroid && defaultTargetPlatform == TargetPlatform.iOS;
  bool get _hasPushBridge => _isAndroid || _isAppleMobile;
  String? _preferenceSignature;
  String? _registeredPreferences;
  DateTime? _lastRegistrationAttempt;
  String closedAppStatus = 'Enable notifications for background alerts';
  static const _push = MethodChannel('dev.loopchat/push');
  static const _background = MethodChannel('dev.loopchat/background');
  ChatNotifications(
    this.controller, {
    required this.openConversation,
    this.visibilityChanged,
    this.beforeQuit,
    this.answerCall,
    bool? android,
  }) : _isAndroid = android ?? defaultTargetPlatform == TargetPlatform.android {
    controller.addListener(_preferencesChanged);
    controller.calls.addListener(_callsChanged);
  }

  void _preferencesChanged() {
    _callsChanged();
    _scheduleEvents();
    if (defaultTargetPlatform == TargetPlatform.windows &&
        !_isAndroid &&
        !_disposed) {
      unawaited(_syncPreferences().catchError(controller.report));
    }
    if (_hasPushBridge && !_disposed) {
      unawaited(_syncPreferences().catchError(controller.report));
      if (controller.store.social.notifications &&
          ((_isAndroid && _backgroundAccount == null) ||
              _pushAccount == null ||
              _pushRegisteredAt == null ||
              DateTime.now().difference(_pushRegisteredAt!).inHours >= 24) &&
          controller.internetReachable &&
          (_lastRegistrationAttempt == null ||
              DateTime.now().difference(_lastRegistrationAttempt!).inSeconds >=
                  30)) {
        unawaited(syncPush().catchError(controller.report));
      }
    }
  }

  Map<String, dynamic> _preferences() {
    final social = controller.store.social;
    return {
      'enabled': social.notifications,
      'account': controller.identity.id,
      'doNotDisturb': social.doNotDisturb,
      'sound': social.notificationSounds,
      'incomingCalls': controller.calls.incomingAllowed,
      if (_isAndroid)
        'blocked': controller.store.blocked.take(500).toList()..sort(),
      'muted': {
        ...controller.store.blocked,
        ...social.mutedConversations,
        ...controller.communities.mutedChannels,
        for (final server in controller.communities.servers)
          if (controller.communities.mutedServers.contains(server.id))
            ...server.channels.keys,
      }.take(500).toList()..sort(),
    };
  }

  Future<void> _syncPreferences() async {
    final social = controller.store.social;
    final preferences = _preferences();
    final signature = jsonEncode(preferences);
    if (_preferenceSignature == signature) return;
    if (defaultTargetPlatform == TargetPlatform.windows && !_isAndroid) {
      try {
        await _background.invokeMethod<void>('configure', {
          'enabled': social.notifications,
        });
      } on MissingPluginException {
        /* Old runners still support visible-window alerts. */
      }
    } else if (_hasPushBridge) {
      await _push.invokeMethod<void>('configure', preferences);
    }
    _preferenceSignature = signature;
    if (_isAppleMobile &&
        (_pushToken != null || _pushSync != null) &&
        _registeredPreferences != signature) {
      unawaited(syncPush().catchError(controller.report));
    }
  }

  Future<void> initialize() {
    // Incoming calls must not wait for toast permissions or push registration.
    _callsChanged();
    return _initializing ??= _initialize().catchError((Object error) {
      _initializing = null;
      throw error;
    });
  }

  Future<void> _initialize() async {
    if (defaultTargetPlatform == TargetPlatform.macOS ||
        defaultTargetPlatform == TargetPlatform.linux) {
      closedAppStatus =
          'Notifications work while LoopChat is running. After quitting, messages sync at next launch.';
    }
    if (defaultTargetPlatform == TargetPlatform.windows && !_isAndroid) {
      _background.setMethodCallHandler((call) async {
        if (call.method == 'visibility' && call.arguments is bool) {
          visibilityChanged?.call(call.arguments as bool);
        }
        if (call.method == 'quit') await beforeQuit?.call();
        if (call.method == 'callAction' && call.arguments is Map) {
          final data = call.arguments as Map;
          if (data['account'] == controller.identity.id) {
            if (data['callAction'] == 'answer') {
              _open(jsonEncode(data));
            } else if (data['callAction'] == 'decline') {
              await _openCall(data);
            }
          }
        }
      });
      await _syncPreferences();
      try {
        // A launch into the tray may precede this Dart handler. Read the
        // current native state so catch-up alerts cannot become hidden toasts.
        final state = await _background.invokeMapMethod<String, dynamic>(
          'inspect',
        );
        if (state?['visible'] is bool) {
          visibilityChanged?.call(state!['visible'] as bool);
        }
      } on MissingPluginException {
        // Older runners keep their existing visible-window behavior.
      }
    }
    // Connectivity recovery is independent of toast initialization/permission.
    if (_hasPushBridge) {
      _push.setMethodCallHandler((call) async {
        if (call.method == 'open') _open(jsonEncode(call.arguments));
        if (call.method == 'mailWaiting' && !_disposed) {
          await controller.syncMailbox();
        }
        if (call.method == 'callWaiting' && !_disposed) {
          await controller.calls.refresh(force: true);
        }
        if (call.method == 'networkRecovered' && !_disposed) {
          await controller.relay.networkRecovered();
          await controller.refreshOnlineFriends();
          await syncPush();
        }
        if (call.method == 'pushTokenChanged' && !_disposed) {
          _pushAccount = null;
          _pushToken = null;
          _pushRegisteredAt = null;
          await syncPush();
        }
      });
    }
    await _plugin.initialize(
      settings: loopNotificationSettings,
      onDidReceiveNotificationResponse: (response) => _open(response.payload),
    );
    final launch = await _plugin.getNotificationAppLaunchDetails();
    if (launch?.didNotificationLaunchApp == true) {
      _open(launch?.notificationResponse?.payload);
    }
    if (_hasPushBridge) {
      final pushLaunch = await _push.invokeMethod<Map<dynamic, dynamic>>(
        'launch',
      );
      if (pushLaunch != null) _open(jsonEncode(pushLaunch));
      await syncPush();
    }
    _eventsReady = true;
    _scheduleEvents();
    _callsChanged();
  }

  void _callsChanged() {
    if (_disposed) return;
    final incoming = controller.calls.active
        ? null
        : controller.calls.incoming
              .where(
                (c) => incomingCallAllowed(
                  controller.store,
                  c,
                  DateTime.now().millisecondsSinceEpoch,
                ),
              )
              .firstOrNull;
    unawaited(
      _callAlerts.update(
        incoming,
        sound: controller.store.social.notificationSounds,
        // Android handles its OS foreground transition in LoopCallAlerts.
        // Desktop calls must re-present when a visible ringing app is hidden.
        background:
            defaultTargetPlatform == TargetPlatform.windows &&
            !_isAndroid &&
            !foreground,
      ),
    );
  }

  Future<void> _ringCall(CallSnapshot call, bool sound) async {
    if (_disposed ||
        !incomingCallAllowed(
          controller.store,
          call,
          DateTime.now().millisecondsSinceEpoch,
        )) {
      return;
    }
    final chat = callConversation(call), until = call.createdAt + 60000;
    if (_isAndroid) {
      await _syncPreferences();
      await _push.invokeMethod<void>('ringCall', {
        'account': controller.identity.id,
        'chat': chat,
        'actor': call.owner,
        'until': until,
      });
      return;
    }
    if (defaultTargetPlatform == TargetPlatform.windows) {
      // Use our bundled ringtone even if Windows toast sounds are unavailable.
      // Native playback is cancelled independently of the toast plugin.
      final context = call.context;
      final name = context.kind == 'group'
          ? controller.store.groups[context.group]?.name ?? 'Group call'
          : controller.store.friends[call.owner]?.name ?? 'LoopChat caller';
      await _background.invokeMethod<void>('ringCall', {
        'sound': sound,
        'account': controller.identity.id,
        'chat': chat,
        'call': call.id,
        'caller': name.trim().isEmpty
            ? 'LoopChat caller'
            : String.fromCharCodes(name.runes.take(120)),
        'popup': !foreground,
        'durationMs': (until - DateTime.now().millisecondsSinceEpoch).clamp(
          1,
          60000,
        ),
      });
    }
    unawaited(_showCallToast(call, sound).catchError(controller.report));
  }

  Future<void> _showCallToast(CallSnapshot call, bool sound) async {
    await initialize();
    if (_disposed ||
        controller.calls.active ||
        !incomingCallAllowed(
          controller.store,
          call,
          DateTime.now().millisecondsSinceEpoch,
        ) ||
        !controller.calls.incoming.any((c) => c.id == call.id)) {
      return;
    }
    final chat = callConversation(call);
    await _plugin.show(
      id: call.id.hashCode & 0x7fffffff,
      title: call.context.kind == 'group'
          ? 'Incoming group call'
          : 'Incoming LoopChat call',
      body: 'Open LoopChat to answer or decline.',
      payload: jsonEncode({
        'account': controller.identity.id,
        'chat': chat,
        'call': call.id,
      }),
      notificationDetails: NotificationDetails(
        windows: WindowsNotificationDetails(
          duration: WindowsNotificationDuration.long,
          scenario: WindowsNotificationScenario.incomingCall,
          audio: sound && defaultTargetPlatform != TargetPlatform.windows
              ? WindowsNotificationAudio.preset(
                  sound: WindowsNotificationSound.call1,
                  shouldLoop: true,
                )
              : WindowsNotificationAudio.silent(),
        ),
        iOS: DarwinNotificationDetails(
          presentSound: sound,
          threadIdentifier: chat,
        ),
        macOS: DarwinNotificationDetails(
          presentSound: sound,
          threadIdentifier: chat,
        ),
        linux: LinuxNotificationDetails(
          suppressSound: !sound,
          sound: sound ? ThemeLinuxSound('phone-incoming-call') : null,
          defaultActionName: 'Open LoopChat',
        ),
      ),
    );
  }

  Future<void> _cancelCall(CallSnapshot call) async {
    if (_isAndroid) {
      await _push.invokeMethod<void>('cancelCall', {
        'chat': callConversation(call),
        'until': call.createdAt + 60000,
      });
    } else {
      try {
        if (defaultTargetPlatform == TargetPlatform.windows) {
          await _background.invokeMethod<void>('cancelCall');
        }
      } finally {
        await _plugin.cancel(id: call.id.hashCode & 0x7fffffff);
      }
    }
  }

  Future<void> playInAppMessageSound(ChatMessage message) async {
    if (_disposed ||
        !controller.store.social.notificationSounds ||
        !_messageAllowed(message) ||
        !_claimMessageAlert(message)) {
      return;
    }
    if (_isAndroid) {
      await _push.invokeMethod<void>('messageSound');
    } else if (defaultTargetPlatform == TargetPlatform.windows) {
      try {
        await _background.invokeMethod<void>('messageSound');
      } on MissingPluginException {
        await SystemSound.play(SystemSoundType.alert);
      }
    } else {
      await SystemSound.play(SystemSoundType.alert);
    }
  }

  void _scheduleEvents() {
    if (_disposed || !_eventsReady || _hasPushBridge) return;
    final social = controller.store.social;
    final signature =
        '${social.notifications}:${social.doNotDisturb}:'
        '${controller.communities.servers.map((s) => '${s.id}:${s.revision}').join(',')}:'
        '${controller.communities.mutedServers.join(',')}:${social.mutedConversations.join(',')}';
    if (signature == _eventSchedule) return;
    _eventSchedule = signature;
    _eventTimer?.cancel();
    if (!social.notifications || social.doNotDisturb) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final plan = communityReminderPlan(
      servers: controller.communities.servers,
      account: controller.identity.id,
      now: now,
      seen: controller.communities.map('eventReminders'),
      muted: {
        ...controller.communities.mutedServers,
        ...social.mutedConversations,
      },
    );
    if (plan.due.isEmpty && plan.nextAt == null) return;
    final delay = plan.due.isNotEmpty
        ? 1
        : (plan.nextAt! - now).clamp(1, 86400000);
    _eventTimer = Timer(
      Duration(milliseconds: delay),
      () => unawaited(_eventReminders()),
    );
  }

  Future<void> _eventReminders() async {
    _eventSchedule = null;
    if (_disposed ||
        !controller.store.social.notifications ||
        controller.store.social.doNotDisturb) {
      return;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final seen = controller.communities.map('eventReminders');
    final before = Map<String, dynamic>.from(seen);
    final plan = communityReminderPlan(
      servers: controller.communities.servers,
      account: controller.identity.id,
      now: now,
      seen: seen,
      muted: {
        ...controller.communities.mutedServers,
        ...controller.store.social.mutedConversations,
      },
    );
    try {
      if (plan.due.isNotEmpty) {
        seen.removeWhere((_, until) => until is int && until <= now);
        // Keep at most one bounded batch; a backlog cannot flood the tray.
        final batch = plan.due.take(16).toList();
        for (final reminder in batch) {
          seen[reminder.key] = reminder.startsAt;
        }
        try {
          await controller.store.save();
        } catch (_) {
          seen
            ..clear()
            ..addAll(before);
          rethrow;
        }
        if (_disposed) return;
        for (final reminder in batch) {
          await _plugin.show(
            id: reminder.key.hashCode & 0x7fffffff,
            title: 'LoopChat event',
            body:
                'An event you’re interested in starts soon. Open LoopChat for details.',
            payload: jsonEncode({
              'account': controller.identity.id,
              'chat': reminder.channel,
            }),
            notificationDetails: loopNotificationDetails(
              sound: controller.store.social.notificationSounds,
              conversation: reminder.channel,
            ),
          );
        }
      }
      if (plan.due.length > 16) {
        _eventTimer = Timer(
          const Duration(seconds: 30),
          () => unawaited(_eventReminders()),
        );
      } else {
        _scheduleEvents();
      }
    } catch (error) {
      controller.report(error);
      if (!_disposed) {
        _eventTimer = Timer(
          const Duration(seconds: 30),
          () => unawaited(_eventReminders()),
        );
      }
    }
  }

  void _open(String? payload) {
    if (_disposed || payload == null || payload.length > 512) return;
    try {
      final data = jsonDecode(payload);
      if (data is! Map ||
          data['account'] != controller.identity.id ||
          data['chat'] is! String) {
        return;
      }
      final id = data['chat'] as String;
      if ((!controller.store.friends.containsKey(id) &&
              !controller.store.groups.containsKey(id) &&
              controller.communities.serverForChannel(id)?.can('history', id) !=
                  true) ||
          controller.store.blocked.contains(id)) {
        return;
      }
      openConversation(id);
      if (data['call'] != null || data['callUntil'] != null) {
        unawaited(_openCall(data).catchError(controller.report));
      }
      if ([
        TargetPlatform.windows,
        TargetPlatform.macOS,
        TargetPlatform.linux,
      ].contains(defaultTargetPlatform)) {
        const MethodChannel(
          'dev.loopchat/capabilities',
        ).invokeMethod<void>('activate').catchError(controller.report);
      }
    } catch (_) {
      /* Ignore malformed or another account's stale toast. */
    }
  }

  Future<void> _openCall(Map data) async {
    await controller.calls.refresh(force: true);
    if (_disposed || data['account'] != controller.identity.id) return;
    final until = int.tryParse('${data['callUntil']}');
    final call = controller.calls.incoming
        .where(
          (call) =>
              call.incoming &&
              callConversation(call) == data['chat'] &&
              (until == null
                  ? call.id == data['call']
                  : call.createdAt + 60000 == until),
        )
        .firstOrNull;
    if (call != null && data['callAction'] == 'decline') {
      // The native hint can silence a ringtone, but only the signed-in session
      // can decline a real invitation. Answer opens the normal call controls.
      await controller.calls.decline(call);
    } else if (call != null && data['callAction'] == 'answer') {
      await answerCall?.call(call);
    }
  }

  Future<void> setEnabled(bool enabled) async {
    if (enabled) {
      await initialize();
      if (_isAndroid) {
        final granted = await _plugin
            .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin
            >()
            ?.requestNotificationsPermission();
        if (granted != true) {
          throw StateError(
            'Notifications are disabled by Android. You can enable them in app settings.',
          );
        }
      } else if (_isAppleMobile) {
        final granted = await _plugin
            .resolvePlatformSpecificImplementation<
              IOSFlutterLocalNotificationsPlugin
            >()
            ?.requestPermissions(alert: true, badge: true, sound: true);
        if (granted != true) {
          throw StateError(
            'Allow LoopChat notifications in iOS Settings to receive alerts.',
          );
        }
      } else if (defaultTargetPlatform == TargetPlatform.macOS) {
        final granted = await _plugin
            .resolvePlatformSpecificImplementation<
              MacOSFlutterLocalNotificationsPlugin
            >()
            ?.requestPermissions(alert: true, badge: true, sound: true);
        if (granted != true) {
          throw StateError(
            'Allow LoopChat notifications in System Settings to receive alerts.',
          );
        }
      }
    }
    final previous = controller.store.social.notifications;
    final previousPrompt = controller.store.social.notificationPromptDismissed;
    controller.store.social.notifications = enabled;
    controller.store.social.notificationPromptDismissed = true;
    try {
      await controller.store.save();
    } catch (_) {
      controller.store.social.notifications = previous;
      controller.store.social.notificationPromptDismissed = previousPrompt;
      rethrow;
    }
    controller.notifyListeners();
    if (_hasPushBridge && !enabled) {
      // Disabling must stop native work even while registration is in flight.
      _backgroundAccount = null;
      await _push.invokeMethod<void>('configure', {
        'enabled': false,
        'account': '',
      });
    }
    if (_hasPushBridge) await syncPush();
  }

  Future<void> syncPush() {
    if (_pushSync case final active?) {
      // Token rotation and preference changes can arrive while a signed
      // registration is waiting on the network. Coalesce, then apply the most
      // recent state instead of losing it behind the in-flight future.
      _pushAgain = true;
      return active;
    }
    return _pushSync = () async {
      do {
        _pushAgain = false;
        await _syncPush();
      } while (_pushAgain && !_disposed);
    }().whenComplete(() => _pushSync = null);
  }

  Future<void> _syncPush() async {
    if (_disposed || !_hasPushBridge) return;
    _lastRegistrationAttempt = DateTime.now();
    await _syncPreferences();
    if (!controller.store.social.notifications) {
      _backgroundAccount = null;
      _pushAccount = null;
      _pushToken = null;
      _pushRegisteredAt = null;
      try {
        await controller.registerPushToken(null);
      } catch (_) {
        /* Can disable while offline. */
      }
      closedAppStatus = 'Closed-app alerts disabled';
      return;
    }
    if (_isAndroid) {
      try {
        String url;
        if (_backgroundAccount != controller.identity.id) {
          final token = await _push.invokeMethod<String>('backgroundToken', {
            'account': controller.identity.id,
          });
          if (_disposed || !controller.store.social.notifications) return;
          if (token == null) {
            throw StateError('Background listener unavailable');
          }
          url = await controller.registerBackgroundToken(token);
        } else {
          url =
              '$defaultRelayUrl/v2/directory/alerts/${controller.identity.id}';
        }
        if (_disposed || !controller.store.social.notifications) return;
        await _push.invokeMethod<void>('backgroundConfigure', {
          'account': controller.identity.id,
          'url': url,
        });
        _backgroundAccount = controller.identity.id;
        closedAppStatus =
            'Background listener enabled · Android shows a connection notification';
      } catch (_) {
        closedAppStatus =
            'Closed-app alerts unavailable; open LoopChat to receive messages';
      }
    }
    if (_isAppleMobile) {
      final state = await _push.invokeMapMethod<String, dynamic>('status');
      closedAppStatus = state?['configured'] == true
          ? 'Waiting for Apple push registration. Messages sync when you reopen LoopChat.'
          : 'Apple push is not configured for this build. Messages sync when you reopen LoopChat.';
    }
    // The listener and Firebase are independent. A configured Firebase SDK
    // must register its actual token with the authenticated account directory.
    try {
      final token = await _push
          .invokeMethod<String>('token')
          .timeout(const Duration(seconds: 15));
      if (_disposed || !controller.store.social.notifications) return;
      if (token == null || token.isEmpty) {
        throw StateError('Device push token unavailable');
      }
      if (_pushAccount != controller.identity.id ||
          token != _pushToken ||
          _pushRegisteredAt == null ||
          DateTime.now().difference(_pushRegisteredAt!).inHours >= 24 ||
          (_isAppleMobile && _registeredPreferences != _preferenceSignature)) {
        final preferences = _isAppleMobile
            ? _preferences()
            : {'callAlerts': true};
        final preferenceSignature = _preferenceSignature;
        await controller.registerPushToken(
          token,
          platform: _isAppleMobile ? 'apple' : 'android',
          preferences: preferences,
        );
        if (_disposed || !controller.store.social.notifications) {
          try {
            await controller.registerPushToken(null);
          } catch (_) {}
          return;
        }
        _pushAccount = controller.identity.id;
        _pushToken = token;
        _pushRegisteredAt = DateTime.now();
        _registeredPreferences = preferenceSignature;
      }
      closedAppStatus = _backgroundAccount != null
          ? 'Push alerts registered · background receiving enabled'
          : 'Push alerts registered';
    } catch (_) {
      // Keep the working listener if Google services are absent/unreachable.
    }
    controller.notifyListeners();
  }

  Future<void> setPreviews(bool enabled) async {
    final previous = controller.store.social.notificationPreviews;
    controller.store.social.notificationPreviews = enabled;
    try {
      await controller.store.save();
    } catch (_) {
      controller.store.social.notificationPreviews = previous;
      rethrow;
    }
    controller.notifyListeners();
  }

  Future<void> testNotification() async {
    await setEnabled(true);
    await _plugin.show(
      id: 0,
      title: 'LoopChat',
      body: 'Message notifications are enabled.',
      notificationDetails: loopNotificationDetails(
        sound: controller.store.social.notificationSounds,
      ),
    );
  }

  Future<String> incomingCallStatus() async {
    if (!_isAndroid) {
      return defaultTargetPlatform == TargetPlatform.windows
          ? 'Incoming call popups appear while LoopChat is running, including in the tray.'
          : 'Incoming call alerts use your system notification permissions.';
    }
    try {
      final status = await _push.invokeMapMethod<String, dynamic>('callStatus');
      if (status?['notificationsAllowed'] == false ||
          status?['channelAllowed'] == false) {
        return 'Android has turned off call alerts for LoopChat. Enable its Incoming calls notifications to see call banners.';
      }
      if (status?['headsUpAllowed'] == false) {
        return 'Android has set Incoming calls to quiet notifications. Allow its pop-up call banners to see incoming calls over other apps.';
      }
      if (status?['fullScreenAllowed'] == false) {
        return 'Call banners are enabled. Android has not allowed full-screen call alerts on the lock screen.';
      }
      return 'Incoming call banners and lock-screen call alerts are enabled.';
    } catch (_) {
      return 'Couldn’t read Android’s call alert status. Try reopening these settings.';
    }
  }

  Future<void> show(ChatMessage message) async {
    if (!_messageAllowed(message)) return;
    if (foreground) {
      await playInAppMessageSound(message);
      return;
    }
    final ownSound =
        defaultTargetPlatform == TargetPlatform.windows && !_isAndroid;
    if (ownSound) {
      if (!_claimMessageAlert(message)) return;
      if (controller.store.social.notificationSounds) {
        await _background.invokeMethod<void>('messageSound');
      }
    }
    await initialize();
    if (!_messageAllowed(message) ||
        !ownSound && !_claimMessageAlert(message)) {
      return;
    }
    final chat = message.groupId ?? message.peerId;
    if (controller.store.social.mutedConversations.contains(chat)) return;
    final community = controller.communities.serverForChannel(chat);
    if (community != null &&
        (!community.can('history', chat) ||
            controller.communities.mutedServers.contains(community.id))) {
      return;
    }
    final previews = controller.store.social.notificationPreviews;
    final name =
        controller.store.groups[chat]?.name ??
        controller.store.friends[message.senderId]?.name ??
        'LoopChat';
    final mentioned = messageMentionsAccount(message, controller.identity.id);
    final replied = messageRepliesToAccount(
      message,
      controller.identity.id,
      replyOriginal(message, controller.store.messages),
    );
    final previewText = mentionPreview(
      PollEvent.parse(message.text)?.summary ?? message.text,
      user: (id) => id == controller.identity.id
          ? controller.store.profileName
          : controller.store.friends[id]?.name ??
                community?.members[id]?['name'] as String? ??
                'Member',
      role: (id) => community?.roles[id]?['name'] as String? ?? 'Role',
    );
    final body = previews
        ? previewText.substring(0, previewText.length.clamp(0, 180))
        : 'You have a new message. Open LoopChat to read it.';
    // Stable per-conversation ID updates the toast instead of flooding the tray.
    var id = 0;
    for (final unit in chat.codeUnits) {
      id = (id * 31 + unit) & 0x7fffffff;
    }
    await _plugin.show(
      id: id,
      title: previews ? name : 'LoopChat',
      body: mentioned
          ? 'You were mentioned · $body'
          : replied
          ? 'Someone replied to you · $body'
          : body,
      payload: jsonEncode({'account': controller.identity.id, 'chat': chat}),
      notificationDetails: loopNotificationDetails(
        sound: controller.store.social.notificationSounds && !ownSound,
        conversation: chat,
      ),
    );
  }

  bool _messageAllowed(ChatMessage message) {
    final chat = message.groupId ?? message.peerId;
    final community = controller.communities.serverForChannel(chat);
    return !_disposed &&
        message.deletedAt == null &&
        message.senderId != controller.identity.id &&
        conversationAlertsAllowed(controller.store, chat, message.senderId) &&
        !controller.communities.mutedChannels.contains(chat) &&
        (community == null ||
            community.can('history', chat) &&
                !controller.communities.mutedServers.contains(community.id));
  }

  bool _claimMessageAlert(ChatMessage message) {
    final key =
        '${message.communityServerId}:${message.groupId ?? message.peerId}:'
        '${message.senderId}:${message.id}';
    if (!_messageAlerts.add(key)) return false;
    if (_messageAlerts.length > 512) {
      _messageAlerts.remove(_messageAlerts.first);
    }
    return true;
  }

  void dispose() {
    _eventTimer?.cancel();
    _plugin.cancelAll().catchError((Object _) {});
    if (defaultTargetPlatform == TargetPlatform.windows && !_isAndroid) {
      _background.setMethodCallHandler(null);
      _background
          .invokeMethod<void>('configure', {'enabled': false})
          .catchError((Object _) {});
    }
    _disposed = true;
    controller.removeListener(_preferencesChanged);
    controller.calls.removeListener(_callsChanged);
    unawaited(_callAlerts.close());
    if (_hasPushBridge) {
      _push.setMethodCallHandler(null);
      _push
          .invokeMethod<void>('configure', {'enabled': false, 'account': ''})
          .catchError((Object _) {});
    }
  }
}
