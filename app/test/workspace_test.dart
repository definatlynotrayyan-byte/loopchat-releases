import 'package:flutter/material.dart';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/controller.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/social.dart';
import 'package:loopchat/core/profile.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/core/usage_agreement.dart';
import 'package:loopchat/ui/loopchat_app.dart';
import 'package:loopchat/ui/profile_widgets.dart';

void main() {
  late DeviceIdentity identity;
  setUpAll(() => identity = DeviceIdentity.generate());
  for (final size in [
    const Size(1280, 720),
    const Size(1024, 600),
    const Size(360, 640),
    const Size(667, 375),
  ]) {
    testWidgets(
      'SIMULATED workspace: folders, requests, profiles and small viewport ${size.width}x${size.height}',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final store = MemoryChatStore()
          ..agreementVersion = usageAgreementVersion
          ..agreementAcceptedAt = 1;
        final friendId = 'b' * 64;
        store.friends[friendId] = Friend(
          friendId,
          'ExampleUser',
          identity.certificate,
        )..joinedAt = 1780000000000;
        store.social.permissions[friendId] = DmPermission.pending;
        store.messages.add(
          ChatMessage(
            id: randomId(),
            peerId: friendId,
            senderId: friendId,
            text: 'Can we chat?',
            timestamp: 1780000000000,
          ),
        );
        final group = ChatGroup(randomId(), identity.id, 'Weekend crew', [
          identity.id,
          friendId,
        ]);
        store.groups[group.id] = group;
        store.messages.add(
          ChatMessage(
            id: randomId(),
            peerId: friendId,
            senderId: friendId,
            text: 'A shared GIF',
            groupId: group.id,
            timestamp: 1780000000000,
            media: MediaAsset(
              'shared.gif',
              base64Decode(
                'R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7',
              ),
            ),
          ),
        );
        final controller = LoopController(store, identity);
        await tester.pumpWidget(LoopChatApp(controller: controller));
        await tester.pumpAndSettle();
        Future<void> section(String name) async {
          final target = size.width >= 820
              ? find.byTooltip(name == 'DMs' ? 'Direct messages' : name)
              : find.widgetWithText(TextButton, name).first;
          await tester.tap(target);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        }

        await section('Requests');
        await tester.ensureVisible(find.text('Accept message request'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Accept message request'));
        await tester.pumpAndSettle();
        expect(store.social.permissions[friendId], DmPermission.accepted);
        expect(find.text('Can we chat?'), findsWidgets);
        expect(tester.takeException(), isNull);
        if (size.width < 820) {
          await tester.tap(find.byTooltip('Back to conversations'));
          await tester.pumpAndSettle();
        }
        await section('DMs');
        await tester.tap(find.byTooltip('Create folder'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byKey(const Key('folderName')), 'Weekends');
        await tester.ensureVisible(
          find.widgetWithText(CheckboxListTile, 'Weekend crew'),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(CheckboxListTile, 'Weekend crew'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('Save folder'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Save folder'));
        await tester.pumpAndSettle();
        expect(store.social.folders.values.single.groups, {group.id});
        await tester.ensureVisible(find.text('Weekends'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Weekends'));
        await tester.pumpAndSettle();
        expect(find.text('Weekend crew'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('Weekend crew'));
        await tester.pumpAndSettle();
        store.social.permissions[friendId] = DmPermission.pending;
        controller.notifyListeners();
        await tester.pumpAndSettle();
        expect(
          tester.widget<InlineMedia>(find.byType(InlineMedia)).autoplay,
          true,
          reason:
              'A pending DM must not stop media in an approved shared group',
        );
        expect(find.byTooltip('Send message'), findsOneWidget);
        expect(tester.takeException(), isNull);
        if (size.width < 820) {
          await tester.tap(find.byTooltip('Back to conversations'));
          await tester.pumpAndSettle();
        }
        await section('Friends');
        await tester.tap(find.text('ExampleUser').last);
        await tester.pumpAndSettle();
        expect(find.text('Shared groups'), findsOneWidget);
        expect(find.text('Mutual friends'), findsOneWidget);
        await tester.ensureVisible(find.text('Message user'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Message user'));
        await tester.pumpAndSettle();
        expect(find.byTooltip('Send message'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(controller.shutdown);
        controller.dispose();
      },
    );
  }
}
