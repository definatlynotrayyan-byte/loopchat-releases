import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/account.dart';
import 'package:loopchat/ui/account_sign_in_panel.dart';

void main() {
  testWidgets(
    'Forgotten password uses the signed-in change action and validates confirmation inline',
    (tester) async {
      var enables = 0;
      final changes = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: AccountSignInPanel(
                username: 'alice',
                status: 'Saved on this device',
                state: AccountSyncState.needsPassword,
                enable: (_) async {
                  enables++;
                },
                setPassword: (value) async {
                  changes.add(value);
                },
              ),
            ),
          ),
        ),
      );
      await tester.ensureVisible(
        find.byKey(const Key('setNewAccountPassword')),
      );
      await tester.tap(find.byKey(const Key('setNewAccountPassword')));
      await tester.pump();
      await tester.enterText(
        find.byKey(const Key('signInSetupPassword')),
        'a new account password',
      );
      await tester.enterText(
        find.byKey(const Key('signInSetupConfirm')),
        'does not match',
      );
      await tester.ensureVisible(find.byKey(const Key('saveAccountSignIn')));
      await tester.tap(find.byKey(const Key('saveAccountSignIn')));
      await tester.pump();
      expect(find.text('Oops, the passwords do not match.'), findsOneWidget);
      expect(changes, isEmpty);
      await tester.enterText(
        find.byKey(const Key('signInSetupConfirm')),
        'a new account password',
      );
      await tester.ensureVisible(find.byKey(const Key('saveAccountSignIn')));
      await tester.tap(find.byKey(const Key('saveAccountSignIn')));
      await tester.pumpAndSettle();
      expect(changes, ['a new account password']);
      expect(enables, 0);
      expect(find.text('a new account password'), findsNothing);
    },
  );

  testWidgets(
    'Legacy sign-in setup remains visible on phone widths until completed',
    (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var opens = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AccountSignInNotice(
              state: AccountSyncState.needsPassword,
              onOpen: () {
                opens++;
              },
            ),
          ),
        ),
      );
      expect(find.textContaining('Finish setting up sign-in'), findsOneWidget);
      await tester.tap(find.text('Account & sign-in'));
      expect(opens, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AccountSignInNotice(
              state: AccountSyncState.saved,
              onOpen: () {},
            ),
          ),
        ),
      );
      expect(find.text('Account & sign-in'), findsNothing);
    },
  );
}
