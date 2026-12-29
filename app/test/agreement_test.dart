import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/controller.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/core/usage_agreement.dart';
import 'package:loopchat/platform/ble_transport.dart';
import 'package:loopchat/ui/loopchat_app.dart';

class NeverStartRadio extends BleTransport {
  int starts = 0;
  @override
  Future<void> initialize({bool requestEnable = false}) async {
    starts++;
    throw StateError('A simulated radio must not start before acceptance');
  }
}

class FailingAgreementStore extends MemoryChatStore {
  @override
  Future<void> save() async => throw StateError('Disk unavailable');
}

void main() {
  late DeviceIdentity identity;
  setUpAll(() => identity = DeviceIdentity.generate());

  test(
    'Consent gates radio actions; version changes require fresh acceptance',
    () async {
      final store = MemoryChatStore();
      final radio = NeverStartRadio();
      final controller = LoopController(store, identity, transport: radio);
      await controller.resume();
      await expectLater(controller.enableNearby(), throwsStateError);
      await expectLater(controller.scan(), throwsStateError);
      await expectLater(controller.setDiscoverable(true), throwsStateError);
      await expectLater(controller.connect('untrusted'), throwsStateError);
      expect(radio.starts, 0);
      await controller.acceptAgreement();
      expect(store.agreementVersion, usageAgreementVersion);
      expect(store.agreementAcceptedAt, greaterThan(0));
      expect(controller.hasAcceptedAgreement, isTrue);
      expect(
        radio.starts,
        0,
      ); // Acceptance alone does not request or start Bluetooth.
      store.agreementVersion = 'older version';
      expect(controller.hasAcceptedAgreement, isFalse);
      await controller.shutdown();
      controller.dispose();
    },
  );

  test('Failed acceptance persistence cannot unlock nearby features', () async {
    final store = FailingAgreementStore();
    final controller = LoopController(store, identity);
    await expectLater(controller.acceptAgreement(), throwsStateError);
    expect(controller.hasAcceptedAgreement, isFalse);
    expect(store.agreementVersion, isNull);
    expect(store.agreementAcceptedAt, isNull);
    await controller.shutdown();
    controller.dispose();
  });

  for (final size in [
    const Size(1280, 720),
    const Size(1024, 600),
    const Size(390, 844),
    const Size(360, 640),
    const Size(667, 375),
  ]) {
    testWidgets(
      'SIMULATED agreement viewport $size: decline gates and checked acceptance opens app',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final store = MemoryChatStore();
        final controller = LoopController(store, identity);
        await tester.pumpWidget(LoopChatApp(controller: controller));
        await tester.pumpAndSettle();
        expect(find.text('Before you connect'), findsOneWidget);
        expect(find.text('View your profile'), findsNothing);
        await tester.scrollUntilVisible(
          find.byKey(const Key('agreementAccept')),
          400,
          scrollable: find
              .descendant(
                of: find.byKey(const Key('agreementScroll')),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<FilledButton>(find.byKey(const Key('agreementAccept')))
              .onPressed,
          isNull,
        );
        await tester.ensureVisible(find.byKey(const Key('agreementDecline')));
        await tester.tap(find.byKey(const Key('agreementDecline')));
        await tester.pumpAndSettle();
        expect(controller.hasAcceptedAgreement, isFalse);
        expect(find.text('Before you connect'), findsOneWidget);
        await tester.ensureVisible(find.byKey(const Key('agreementConfirm')));
        await tester.tap(find.byKey(const Key('agreementConfirm')));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.byKey(const Key('agreementAccept')));
        await tester.tap(find.byKey(const Key('agreementAccept')));
        await tester.pumpAndSettle();
        expect(controller.hasAcceptedAgreement, isTrue);
        expect(find.text('View your profile'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(() => controller.shutdown());
        controller.dispose();
      },
    );
  }
}
