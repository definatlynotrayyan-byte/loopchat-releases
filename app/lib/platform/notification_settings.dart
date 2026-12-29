import 'package:flutter_local_notifications/flutter_local_notifications.dart';

// Permission prompts belong to the user's Enable notifications action, never
// to startup, restoring an account or merely opening a profile.
const loopNotificationSettings = InitializationSettings(
  android: AndroidInitializationSettings('loopchat_notification'),
  iOS: DarwinInitializationSettings(
    requestAlertPermission: false,
    requestBadgePermission: false,
    requestSoundPermission: false,
  ),
  macOS: DarwinInitializationSettings(
    requestAlertPermission: false,
    requestBadgePermission: false,
    requestSoundPermission: false,
  ),
  linux: LinuxInitializationSettings(defaultActionName: 'Open LoopChat'),
  windows: WindowsInitializationSettings(
    appName: 'LoopChat',
    appUserModelId: 'dev.loopchat.loopchat',
    guid: 'b8f62c97-83b6-47fa-925c-8f6dc8687c24',
  ),
);

NotificationDetails loopNotificationDetails({
  required bool sound,
  String? conversation,
}) => NotificationDetails(
  android: AndroidNotificationDetails(
    sound ? 'loopchat_messages_v02612' : 'loopchat_messages_quiet_v02612',
    'Messages',
    channelDescription: 'New messages from your LoopChat contacts',
    importance: Importance.high,
    priority: Priority.high,
    category: AndroidNotificationCategory.message,
    visibility: NotificationVisibility.private,
    playSound: sound,
    sound: sound
        ? const RawResourceAndroidNotificationSound('loopchat_mention')
        : null,
  ),
  iOS: DarwinNotificationDetails(
    presentSound: sound,
    threadIdentifier: conversation,
  ),
  macOS: DarwinNotificationDetails(
    presentSound: sound,
    threadIdentifier: conversation,
  ),
  linux: LinuxNotificationDetails(
    category: LinuxNotificationCategory.imReceived,
    suppressSound: !sound,
    sound: sound ? ThemeLinuxSound('message-new-instant') : null,
    defaultActionName: 'Open LoopChat',
  ),
  windows: WindowsNotificationDetails(
    audio: sound ? null : WindowsNotificationAudio.silent(),
  ),
);
