import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import '../controller.dart';
import '../core/identity.dart';
import '../core/models.dart';
import '../core/profile.dart';
import '../core/social.dart';
import '../core/store.dart';
import '../core/usage_agreement.dart';
import 'loopchat_app.dart';

/// Isolated native visual/performance fixture. Never opens the user's vault,
/// directory, radio, protected identity or conversations.
Future<void> runDesignCheck(String output) async {
  final identity = DeviceIdentity.generate(), store = MemoryChatStore();
  store.profileName = 'Alex';
  store.profile.handle = 'alex';
  store.agreementVersion = usageAgreementVersion;
  store.agreementAcceptedAt = 1;
  store.social.notificationPromptDismissed = true;
  final peers = ['Maya', 'Alex', 'Sam', 'Nora', 'Omar'];
  for (var i = 0; i < peers.length; i++) {
    final id = '${i + 1}' * 64;
    store.friends[id] = Friend(
      id,
      peers[i],
      identity.certificate,
      profile: UserProfile(handle: peers[i].toLowerCase()),
    );
    store.social.permissions[id] = DmPermission.accepted;
  }
  final peer = store.friends.keys.first;
  final start = DateTime(2026, 10, 12, 18).millisecondsSinceEpoch;
  for (var i = 0; i < 1000; i++) {
    final mine = i % 6 >= 3;
    const last = [
      'Hey, are we still meeting tomorrow?',
      'Yep! Around seven?',
      'Perfect. I’ll bring the camera 📷',
      'See you there.',
      'I might be offline later—send the location whenever.',
      'Cool, it’ll be here when you get back.',
    ];
    store.messages.add(
      ChatMessage(
        id: randomId(),
        peerId: peer,
        senderId: mine ? identity.id : peer,
        text: i >= 994 ? last[i - 994] : 'Synthetic history $i',
        timestamp: start + i * 1000,
        timelineOrder: i + 1,
        delivery: Delivery.delivered,
        seenAt: mine ? start + i * 1000 + 150 : null,
        reactions: i == 998
            ? {
                '👍': {identity.id, peer},
              }
            : null,
      ),
    );
  }
  store.social.readOrder[peer] = 1000;
  store.social.drafts[peer] = 'Sounds good—';
  final group = ChatGroup(randomId(), identity.id, 'Weekend plans', [
    identity.id,
    ...store.friends.keys,
  ]);
  store.groups[group.id] = group;
  final controller = LoopController(store, identity);
  final boundaryKey = GlobalKey();
  final timings = <ui.FrameTiming>[];
  void measure(List<ui.FrameTiming> frames) => timings.addAll(frames);
  WidgetsBinding.instance.addTimingsCallback(measure);
  runApp(
    RepaintBoundary(
      key: boundaryKey,
      child: LoopChatApp(controller: controller, initialConversation: peer),
    ),
  );
  await Future<void>.delayed(const Duration(seconds: 3));
  final startupTimings = List<ui.FrameTiming>.of(timings);
  timings.clear();
  // Measure meaningful updates after warm-up; startup is recorded separately.
  for (var i = 0; i < 8; i++) {
    store.messages.add(
      ChatMessage(
        id: randomId(),
        peerId: peer,
        senderId: peer,
        text: i == 7
            ? 'One more thing: no need to keep the app open.'
            : 'Synthetic arrival ${i + 1}',
        timestamp: start + 1000000 + i * 1000,
        timelineOrder: 1001 + i,
      ),
    );
    controller.notifyListeners();
    await Future<void>.delayed(const Duration(milliseconds: 180));
  }
  await Future<void>.delayed(const Duration(milliseconds: 500));
  final directory = Directory(output).absolute;
  await directory.create(recursive: true);
  final boundary =
      boundaryKey.currentContext!.findRenderObject() as RenderRepaintBoundary;
  final image = await boundary.toImage(pixelRatio: 1);
  final png = await image.toByteData(format: ui.ImageByteFormat.png);
  await File(
    '${directory.path}/native-desktop.png',
  ).writeAsBytes(png!.buffer.asUint8List());
  image.dispose();
  WidgetsBinding.instance.removeTimingsCallback(measure);
  double percentile(List<double> values, double fraction) {
    values.sort();
    return values.isEmpty
        ? 0
        : values[((values.length - 1) * fraction).round()];
  }

  await File('${directory.path}/native-performance.json').writeAsString(
    const JsonEncoder.withIndent('  ').convert({
      'kind':
          'Native Windows release renderer with isolated synthetic 1000-message history; not tablet or Bluetooth testing',
      'frames': timings.length,
      'startupFrames': startupTimings.length,
      'buildMilliseconds': timings
          .map((t) => t.buildDuration.inMicroseconds / 1000)
          .toList(),
      'rasterMilliseconds': timings
          .map((t) => t.rasterDuration.inMicroseconds / 1000)
          .toList(),
      'buildP95Ms': percentile(
        timings.map((t) => t.buildDuration.inMicroseconds / 1000).toList(),
        .95,
      ),
      'rasterP95Ms': percentile(
        timings.map((t) => t.rasterDuration.inMicroseconds / 1000).toList(),
        .95,
      ),
      'residentMemoryBytes': ProcessInfo.currentRss,
      'userAccountAccessed': false,
    }),
  );
  // Leave the fixture open for native visual inspection.
}
