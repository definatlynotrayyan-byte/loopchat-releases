import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/controller.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/social.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/core/usage_agreement.dart';
import 'package:loopchat/ui/loopchat_app.dart';
import 'package:loopchat/ui/workspace_split.dart';

class _CountBuild extends StatelessWidget {
  final VoidCallback built;
  const _CountBuild(this.built);
  @override
  Widget build(BuildContext context) {
    built();
    return const ColoredBox(color: Colors.black);
  }
}

void main() {
  testWidgets(
    'Sidebar dragging relayouts stable children without rebuilding history',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var historyBuilds = 0, sidebarBuilds = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: WorkspaceSplit(
              wide: true,
              availableWidth: 1280,
              navigation: const SizedBox(width: 72),
              sidebar: _CountBuild(() => sidebarBuilds++),
              content: _CountBuild(() => historyBuilds++),
            ),
          ),
        ),
      );
      final before = tester.getTopLeft(find.byType(_CountBuild).last).dx;
      await tester.drag(
        find.byKey(const Key('conversation-sidebar-resize')),
        const Offset(80, 0),
      );
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.byType(_CountBuild).last).dx,
        greaterThan(before),
      );
      expect(historyBuilds, 1);
      expect(sidebarBuilds, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Red badges, group long-press mute and DM right-click mute use the saved chat preference',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final identity = DeviceIdentity.generate(), peer = 'b' * 64;
      final store = MemoryChatStore()
        ..agreementVersion = usageAgreementVersion
        ..agreementAcceptedAt = 1;
      store.friends[peer] = Friend(peer, 'Sample friend', identity.certificate);
      store.social.permissions[peer] = DmPermission.accepted;
      final group = ChatGroup(randomId(), identity.id, 'Sample group', [
        identity.id,
        peer,
      ]);
      store.groups[group.id] = group;
      store.messages.addAll([
        ChatMessage(
          id: randomId(),
          peerId: peer,
          senderId: peer,
          text: 'New DM',
          timestamp: 100,
          timelineOrder: 1,
        ),
        ChatMessage(
          id: randomId(),
          peerId: peer,
          senderId: peer,
          groupId: group.id,
          text: '<@${identity.id}>',
          timestamp: 101,
          timelineOrder: 2,
        ),
      ]);
      final controller = LoopController(store, identity);
      await tester.pumpWidget(LoopChatApp(controller: controller));
      await tester.pumpAndSettle();
      expect(
        tester
            .widgetList<Badge>(find.byType(Badge))
            .where((b) => b.backgroundColor == const Color(0xffed4245))
            .length,
        greaterThanOrEqualTo(2),
      );
      await tester.longPress(find.text('Sample group').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mute this chat'));
      await tester.pumpAndSettle();
      expect(store.social.mutedConversations, contains(group.id));
      await tester.tap(
        find.text('Sample friend').first,
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mute this chat'));
      await tester.pumpAndSettle();
      expect(store.social.mutedConversations, contains(peer));
      await tester.longPress(find.text('Sample group').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Unmute this chat'));
      await tester.pumpAndSettle();
      expect(store.social.mutedConversations, isNot(contains(group.id)));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await tester.runAsync(controller.shutdown);
      controller.dispose();
    },
  );
}
