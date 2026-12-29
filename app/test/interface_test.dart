import 'package:loopchat/core/connection_config.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/controller.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/core/usage_agreement.dart';
import 'package:loopchat/ui/loopchat_app.dart';
import 'package:loopchat/core/profile.dart';
import 'package:loopchat/ui/profile_widgets.dart';
import 'package:loopchat/ui/ambient_surface.dart';
import 'package:loopchat/core/color_effect.dart';

void main() {
  late DeviceIdentity identity;
  setUpAll(() => identity = DeviceIdentity.generate());
  testWidgets(
    'SIMULATED notification prompt: declining persists across opening another conversation',
    (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = MemoryChatStore()
        ..agreementVersion = usageAgreementVersion
        ..agreementAcceptedAt = 1;
      final peer = 'b' * 64;
      store.friends[peer] = Friend(peer, 'Test friend', identity.certificate);
      final controller = LoopController(store, identity);
      await tester.pumpWidget(LoopChatApp(controller: controller));
      await tester.pumpAndSettle();
      expect(find.text('Enable notifications'), findsOneWidget);
      await tester.tap(find.text('Not now'));
      await tester.pumpAndSettle();
      expect(store.social.notificationPromptDismissed, true);
      expect(store.social.notifications, false);
      await tester.tap(find.text('Test friend'));
      await tester.pumpAndSettle();
      expect(find.text('Enable notifications'), findsNothing);
      await tester.tap(find.byTooltip('Conversation menu'));
      await tester.pumpAndSettle();
      expect(find.text('Reconnect and retry'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => controller.shutdown());
      controller.dispose();
    },
  );
  testWidgets(
    'SIMULATED theme: logo and navigation follow theme while handle stays independent',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = MemoryChatStore()
        ..agreementVersion = usageAgreementVersion
        ..agreementAcceptedAt = 1
        ..profile = UserProfile(handleColor: 0xffb7a1ff);
      final controller = LoopController(store, identity);
      await tester.pumpWidget(LoopChatApp(controller: controller));
      await tester.pumpAndSettle();
      await controller.setThemeAppearance(
        0xffff5522,
        const ColorEffect(
          mode: ColorMode.ambient,
          secondColor: 0xff9922ff,
          extraColors: [0xff22ff99],
        ),
      );
      await tester.pumpAndSettle();
      final logo = tester.widget<AmbientSurface>(
        find.byKey(const Key('themeLogo')),
      );
      expect(logo.color, 0xffff5522);
      expect(logo.effect.extraColors, [0xff22ff99]);
      expect(
        tester.widget<Icon>(find.byIcon(Icons.chat_bubble_outline).first).color,
        const Color(0xffff5522),
      );
      expect(
        tester
            .widget<Text>(find.byKey(const Key('selfProfileName')))
            .style!
            .color,
        const Color(0xffb7a1ff),
      );
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => controller.shutdown());
      controller.dispose();
    },
  );
  testWidgets(
    'SIMULATED regression: sidebar name has handle color and profile clips autoplay',
    (tester) async {
      final store = MemoryChatStore()
        ..agreementVersion = usageAgreementVersion
        ..agreementAcceptedAt = 1
        ..profile = UserProfile(
          handleColor: 0xffb7a1ff,
          backgroundColor: 0xff87baff,
        );
      final controller = LoopController(store, identity);
      await tester.pumpWidget(LoopChatApp(controller: controller));
      await tester.pumpAndSettle();
      final name = tester.widget<Text>(
        find.byKey(const Key('selfProfileName')),
      );
      expect(name.style!.color, const Color(0xffb7a1ff));
      final avatar = tester.widget<ProfileAvatar>(
        find.byType(ProfileAvatar).first,
      );
      expect(avatar.animateVideo, true);
      expect(avatar.profile.backgroundColor, 0xff87baff);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => controller.shutdown());
      controller.dispose();
    },
  );
  for (final size in [
    const Size(1280, 720),
    const Size(1024, 600),
    const Size(390, 844),
    const Size(360, 640),
    const Size(667, 375),
  ]) {
    testWidgets(
      'SIMULATED viewport: bounded native layout and editable profile ${size.width}x${size.height}',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final store = MemoryChatStore()
          ..agreementVersion = usageAgreementVersion
          ..agreementAcceptedAt = 1;
        final controller = LoopController(store, identity);
        await tester.pumpWidget(LoopChatApp(controller: controller));
        await tester.pumpAndSettle();
        final layoutError = tester.takeException();
        if (layoutError is FlutterError) {
          debugPrint(layoutError.toString(minLevel: DiagnosticLevel.info));
        }
        expect(layoutError, isNull);
        await tester.tap(find.text('View your profile'));
        await tester.pumpAndSettle();
        expect(find.text('Your profile'), findsOneWidget);
        await tester.enterText(
          find.byKey(const Key('profileName')),
          'Road trip user',
        );
        await tester.ensureVisible(find.text('Save profile'));
        await tester.tap(find.text('Save profile'));
        await tester.pumpAndSettle();
        expect(store.profileName, 'Road trip user');
        expect(tester.takeException(), isNull);
        await tester.tap(find.byTooltip('Settings').first);
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('Online connection'));
        await tester.tap(find.text('Online connection'));
        await tester.pumpAndSettle();
        expect(find.text('Create private invitation'), findsOneWidget);
        expect(find.text('Join invitation'), findsOneWidget);
        expect(find.widgetWithText(TextField, 'Relay address'),
            defaultRelayUrl.isEmpty ? findsOneWidget : findsNothing);
        await tester.enterText(
          find.widgetWithText(TextField, 'Paste your friend’s invitation'),
          'loopchat://relay?server=ws%3A%2F%2Funsafe.example'
          '&room=AAAAAAAAAAAAAAAAAAAAAAAA&key=BBBBBBBBBBBBBBBBBBBBBBBB',
        );
        await tester.ensureVisible(find.text('Join invitation'));
        await tester.tap(find.text('Join invitation'));
        await tester.pumpAndSettle();
        expect(store.relayInvites, isEmpty);
        expect(tester.takeException(), isNull);
        await tester.tap(find.byTooltip('Close dialog').last);
        await tester.pumpAndSettle();
        expect(find.text('Create private invitation'), findsNothing);
        await tester.tap(find.byTooltip('Close dialog').last);
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(() => controller.shutdown());
        controller.dispose();
      },
    );
  }
  testWidgets(
    'SIMULATION: offline conversation queues real pending text without pretending delivery',
    (tester) async {
      final store = MemoryChatStore()
        ..agreementVersion = usageAgreementVersion
        ..agreementAcceptedAt = 1;
      store.friends['b' * 64] = Friend(
        'b' * 64,
        'Test friend',
        identity.certificate,
      );
      final controller = LoopController(store, identity);
      await tester.pumpWidget(LoopChatApp(controller: controller));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Test friend'));
      await tester.pumpAndSettle();
      final composer = find.byType(TextField).last;
      await tester.enterText(composer, 'Ready when you are nearby');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      expect(store.messages, isEmpty, reason: 'Shift+Enter must not send');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(store.messages.single.text, 'Ready when you are nearby');
      expect(store.messages.single.delivery, Delivery.pending);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() => controller.shutdown());
      controller.dispose();
    },
  );
}
