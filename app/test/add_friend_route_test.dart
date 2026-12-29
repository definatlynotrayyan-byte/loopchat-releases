import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/controller.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/core/usage_agreement.dart';
import 'package:loopchat/ui/loopchat_app.dart';
import 'package:loopchat/platform/online_directory.dart';

class RouteTestController extends LoopController {
  RouteTestController(super.store, super.identity);
  int nearbyStarts = 0;
  String? requestedUsername;
  String? receivedDecision;
  @override
  Future<void> refreshOnlineFriends() async {}
  @override
  Future<void> decideOnlineFriend(
    OnlineFriendRequest request,
    String decision,
  ) async {
    receivedDecision = decision;
    onlineRequests = [];
    notifyListeners();
  }

  @override
  Future<String> addFriendByUsername(
    String username, {
    String? expectedIdentity,
  }) async {
    requestedUsername = username;
    return 'Friend request sent';
  }

  @override
  Future<void> enableNearby() async {
    nearbyStarts++;
  }
}

void main() {
  late DeviceIdentity identity;
  setUpAll(() => identity = DeviceIdentity.generate());
  for (final width in [360.0, 1024.0]) {
    testWidgets(
      'SIMULATED UI: receiver accepts username request with one button ($width)',
      (tester) async {
        tester.view.physicalSize = Size(width, 640);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final store = MemoryChatStore()
          ..agreementVersion = usageAgreementVersion
          ..agreementAcceptedAt = 1;
        final controller = RouteTestController(store, identity);
        controller.onlineRequests = [
          OnlineFriendRequest(
            'r' * 24,
            'my_friend',
            'a' * 64,
            'pending',
            true,
            null,
          ),
        ];
        await tester.pumpWidget(LoopChatApp(controller: controller));
        await tester.pumpAndSettle();
        await tester.tap(
          width < 900
              ? find.widgetWithText(TextButton, 'Requests')
              : find.byTooltip('Requests'),
        );
        await tester.pumpAndSettle();
        final accept = find.byKey(Key('acceptOnline:${'r' * 24}'));
        await tester.ensureVisible(accept);
        await tester.pumpAndSettle();
        expect(find.text('Decline'), findsOneWidget);
        expect(find.text('Block'), findsOneWidget);
        expect(find.text('Codes match'), findsNothing);
        await tester.tap(accept);
        await tester.pumpAndSettle();
        expect(controller.receivedDecision, 'accept');
        expect(controller.nearbyStarts, 0);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(controller.shutdown);
        controller.dispose();
      },
    );
    testWidgets(
      'SIMULATED UI: online Add Friend never starts Bluetooth ($width)',
      (tester) async {
        tester.view.physicalSize = Size(width, 640);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final store = MemoryChatStore()
          ..agreementVersion = usageAgreementVersion
          ..agreementAcceptedAt = 1;
        final controller = RouteTestController(store, identity);
        await tester.pumpWidget(LoopChatApp(controller: controller));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Add Friend').first);
        await tester.pumpAndSettle();
        expect(controller.nearbyStarts, 0);
        await tester.enterText(
          find.byKey(const Key('addFriendUsername')),
          'my_friend',
        );
        await tester.tap(find.byKey(const Key('addFriendOnline')));
        await tester.pumpAndSettle();
        expect(controller.requestedUsername, 'my_friend');
        expect(find.text('Friend request sent'), findsOneWidget);
        expect(find.text('Create private invitation'), findsNothing);
        expect(find.text('Join invitation'), findsNothing);
        expect(controller.nearbyStarts, 0);
        expect(tester.takeException(), isNull);
        await tester.tap(find.byTooltip('Close dialog').last);
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Add Friend').first);
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.byKey(const Key('addFriendNearby')));
        await tester.tap(find.byKey(const Key('addFriendNearby')));
        await tester.pumpAndSettle();
        expect(controller.nearbyStarts, 1);
        expect(find.byKey(const Key('nearbyHandleSearch')), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(controller.shutdown);
        controller.dispose();
      },
    );
  }
}
