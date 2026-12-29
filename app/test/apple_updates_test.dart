import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/platform/apple_updates.dart';
import 'package:loopchat/ui/apple_updates_dialog.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dev.loopchat/sharing');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  var distribution = 'development';
  var sideStoreInstalled = true, sideStoreOpens = 0;
  final opened = <String>[];
  setUp(() {
    distribution = 'development';
    sideStoreInstalled = true;
    sideStoreOpens = 0;
    opened.clear();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'appleUpdateInfo') {
        return {'version': '0.26.8+46', 'distribution': distribution};
      }
      if (call.method == 'openLink') {
        opened.add((call.arguments as Map)['url'] as String);
      }
      if (call.method == 'openSideStoreSource') {
        expect(call.arguments, isNull);
        if (!sideStoreInstalled) {
          throw PlatformException(code: 'sidestore_missing');
        }
        sideStoreOpens++;
      }
      return null;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'Apple store and beta installations route to their own official update channel',
    () async {
      const updater = AppleUpdates(
        appStoreId: '1234567890',
        testFlightCode: 'AbCd1234',
      );
      distribution = 'app-store';
      final store = await updater.inspect();
      expect(store.version, '0.26.8+46');
      expect(
        store.destination.toString(),
        'https://apps.apple.com/app/id1234567890',
      );
      distribution = 'testflight';
      final beta = await updater.inspect();
      expect(
        beta.destination.toString(),
        'https://testflight.apple.com/join/AbCd1234',
      );
      expect(beta.action, 'Open TestFlight');
    },
  );

  test(
    'Unpublished, wrong-channel and invalid Apple listings never claim up-to-date or open arbitrary downloads',
    () async {
      const updater = AppleUpdates(
        appStoreId: '1234567890',
        testFlightCode: 'AbCd1234',
      );
      expect((await updater.inspect()).destination, isNull);
      expect((await updater.inspect()).explanation, contains('not published'));
      distribution = 'testflight';
      expect(
        (await const AppleUpdates(
          appStoreId: '1234567890',
        ).inspect()).destination,
        isNull,
      );
      for (final value in [
        'https://example.com/file.apk',
        '../update',
        '123?redirect=example',
        '',
      ]) {
        distribution = 'app-store';
        expect(
          (await AppleUpdates(appStoreId: value).inspect()).destination,
          isNull,
        );
        distribution = 'testflight';
        expect(
          (await AppleUpdates(testFlightCode: value).inspect()).destination,
          isNull,
        );
      }
      expect(opened, isEmpty);
    },
  );

  test(
    'iOS TestFlight without a receipt uses the explicitly configured beta channel',
    () async {
      final beta = await const AppleUpdates(
        testFlightCode: 'AbCd1234',
        distribution: 'testflight',
      ).inspect();
      expect(
        beta.destination.toString(),
        'https://testflight.apple.com/join/AbCd1234',
      );
      distribution = 'app-store';
      final store = await const AppleUpdates(
        appStoreId: '1234567890',
        testFlightCode: 'AbCd1234',
        distribution: 'testflight',
      ).inspect();
      expect(
        store.destination.toString(),
        'https://apps.apple.com/app/id1234567890',
      );
    },
  );
  testWidgets(
    'Apple update action fits iPhone width and opens the verified listing',
    (tester) async {
      tester.view.physicalSize = const Size(375, 667);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      distribution = 'app-store';
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: AppleUpdatesDialog(
              updater: AppleUpdates(appStoreId: '1234567890'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Installed: 0.26.8+46'), findsOneWidget);
      await tester.tap(find.text('Check in App Store'));
      await tester.pumpAndSettle();
      expect(opened, ['https://apps.apple.com/app/id1234567890']);
      expect(tester.takeException(), isNull);
    },
  );
  test(
    'SideStore uses the fixed LoopChat source, rejects forged links and leaves real Apple receipts in charge',
    () async {
      const updater = AppleUpdates(
        distribution: 'sidestore',
        supportsSideStore: true,
      );
      final status = await updater.inspect();
      expect(status.channel, AppleUpdateChannel.sideStore);
      expect(status.destination!.scheme, 'sidestore');
      expect(status.destination!.queryParameters, {
        'url': AppleUpdates.sideStoreSource,
      });
      await updater.open(status);
      expect(sideStoreOpens, 1);
      expect(opened, isEmpty);
      await expectLater(
        updater.open(
          AppleUpdateStatus(
            AppleUpdateChannel.sideStore,
            '0.26.11+53',
            Uri.parse(
              'sidestore://source?url=https://example.com/untrusted.json',
            ),
          ),
        ),
        throwsFormatException,
      );
      expect(sideStoreOpens, 1);
      expect(
        (await const AppleUpdates(
          distribution: 'sidestore',
          supportsSideStore: false,
        ).inspect()).destination,
        isNull,
      );
      distribution = 'app-store';
      expect(
        (await const AppleUpdates(
          distribution: 'sidestore',
          supportsSideStore: true,
          appStoreId: '1234567890',
        ).inspect()).channel,
        AppleUpdateChannel.appStore,
      );
    },
  );
  testWidgets(
    'A missing SideStore explains the one-time setup and offers the official guide',
    (tester) async {
      sideStoreInstalled = false;
      tester.view.physicalSize = const Size(375, 667);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: AppleUpdatesDialog(
              updater: AppleUpdates(
                distribution: 'sidestore',
                supportsSideStore: true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open SideStore updates'));
      await tester.pumpAndSettle();
      expect(
        find.text('Install SideStore on this iPhone once, then try again.'),
        findsOneWidget,
      );
      await tester.tap(find.text('SideStore setup'));
      await tester.pumpAndSettle();
      expect(opened, ['https://docs.sidestore.io/docs/installation/install']);
      expect(sideStoreOpens, 0);
      expect(tester.takeException(), isNull);
    },
  );
}
