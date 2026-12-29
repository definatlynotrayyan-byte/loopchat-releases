import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/controller.dart';
import 'package:loopchat/core/color_effect.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/social.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/core/usage_agreement.dart';
import 'package:loopchat/ui/loopchat_app.dart';

void main() {
  testWidgets(
    'SIMULATED low-power landscape: large text, global keyboard switching and exact per-chat drafts',
    (tester) async {
      tester.view.physicalSize = const Size(667, 375);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 1.4;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final identity = DeviceIdentity.generate(), store = MemoryChatStore();
      store.agreementVersion = usageAgreementVersion;
      store.agreementAcceptedAt = 1;
      store.social.lowPower = true;
      store.social.notificationPromptDismissed = true;
      // An existing rainbow preference must not force the main chat gradient.
      store.themeEffect = const ColorEffect(mode: ColorMode.rainbow);
      final maya = 'a' * 64, sam = 'b' * 64;
      store.friends[maya] = Friend(maya, 'Maya', identity.certificate);
      store.friends[sam] = Friend(sam, 'Sam', identity.certificate);
      store.social.permissions[maya] = store.social.permissions[sam] =
          DmPermission.accepted;
      store.social.drafts[maya] = 'first line\nsecond line 😀';
      final controller = LoopController(store, identity);
      await tester.pumpWidget(
        LoopChatApp(controller: controller, initialConversation: maya),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final composer = find.byType(TextField).last;
      expect(
        tester.widget<TextField>(composer).controller!.text,
        'first line\nsecond line 😀',
      );
      expect(MediaQuery.disableAnimationsOf(tester.element(composer)), true);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('quickSwitcherSearch')),
        'Sam',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextField).last,
        'Sam’s separate draft',
      );
      await tester.pump(const Duration(milliseconds: 500));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('quickSwitcherSearch')),
        'Maya',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField).last).controller!.text,
        'first line\nsecond line 😀',
      );
      expect(store.social.drafts[sam], 'Sam’s separate draft');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(controller.shutdown);
      controller.dispose();
    },
  );
}
