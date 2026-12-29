import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/controller.dart';
import 'package:loopchat/core/color_effect.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/social.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/core/usage_agreement.dart';
import 'package:loopchat/ui/ambient_surface.dart';
import 'package:loopchat/ui/loopchat_app.dart';

class ThemeSaveFailure extends MemoryChatStore {
  @override
  Future<void> save() async => throw StateError('Synthetic failed write');
}

void main() {
  late DeviceIdentity identity;
  setUpAll(() => identity = DeviceIdentity.generate());
  for (final mode in ColorMode.values) {
    testWidgets(
      'SIMULATED real theme Apply updates workspace and saved preference: ${mode.name}',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final store = MemoryChatStore()
          ..agreementVersion = usageAgreementVersion
          ..agreementAcceptedAt = 1;
        store.social.animations = false;
        store.social.notificationPromptDismissed = true;
        final controller = LoopController(store, identity);
        await tester.pumpWidget(LoopChatApp(controller: controller));
        await tester.pumpAndSettle();
        expect(store.social.ambientWorkspace, false);
        await tester.tap(find.byTooltip('Settings'));
        await tester.pumpAndSettle();
        // The picker must be visible immediately, without scrolling down.
        await tester.tap(find.byKey(const ValueKey('choose-Theme')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.text(switch (mode) {
            ColorMode.solid => 'Palette',
            ColorMode.ambient => 'Ambient',
            ColorMode.rainbow => 'Rainbow',
          }),
        );
        await tester.pumpAndSettle();
        if (mode != ColorMode.rainbow) {
          await tester.enterText(find.byKey(const Key('colorHex')), '2865DD');
          await tester.pump();
        }
        await tester.tap(find.byKey(const Key('applyColor')));
        await tester.pumpAndSettle();
        expect(store.social.ambientWorkspace, true);
        expect(store.themeEffect.mode, mode);
        expect(
          SocialState.fromJson(store.social.toJson()).ambientWorkspace,
          true,
        );
        final surface = tester.widget<AmbientSurface>(
          find.byKey(const Key('workspaceTheme')),
        );
        expect(surface.effect.mode, mode);
        expect(
          surface.color,
          workspaceThemeColor(store.themeColor, store.themeEffect),
        );
        expect(surface.color, isNot(0xff18191c));
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(controller.shutdown);
        controller.dispose();
      },
    );
  }
  test(
    'Failed theme save rolls back color, effect, light mode and background opt-in',
    () async {
      final store = ThemeSaveFailure();
      final controller = LoopController(store, identity);
      final actual = store;
      final before = (
        actual.themeColor,
        actual.themeEffect,
        actual.lightMode,
        actual.social.ambientWorkspace,
      );
      await expectLater(
        controller.setThemeAppearance(
          0xff2865dd,
          const ColorEffect(mode: ColorMode.ambient, lightBase: true),
        ),
        throwsStateError,
      );
      expect((
        actual.themeColor,
        actual.themeEffect,
        actual.lightMode,
        actual.social.ambientWorkspace,
      ), before);
      expect(store.social.ambientWorkspace, false);
      await controller.shutdown();
      controller.dispose();
    },
  );
}
