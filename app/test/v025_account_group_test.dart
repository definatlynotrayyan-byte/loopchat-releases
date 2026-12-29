import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/controller.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/core/usage_agreement.dart';
import 'package:loopchat/ui/account_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Normal signup automatically enables encrypted recovery after explicit agreement',
    (tester) async {
      bool? recovery;
      var creates = 0;
      await tester.pumpWidget(
        AccountScreen(
          onSubmit: (_, _) async {},
          onCreate: (_, _, enabled) async {
            recovery = enabled;
            creates++;
          },
        ),
      );
      await tester.enterText(find.byKey(const Key('accountUsername')), 'alice');
      await tester.enterText(
        find.byKey(const Key('accountPassword')),
        'password123',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Confirm password'),
        'password123',
      );
      FocusManager.instance.primaryFocus?.unfocus();
      tester.testTextInput.hide();
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('signupAgreement')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('signupAgreement')));
      await tester.pump();
      await tester.ensureVisible(
        find.widgetWithText(FilledButton, 'Create account'),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Create account'));
      await tester.pumpAndSettle();
      expect(creates, 1);
      expect(recovery, true);
      expect(find.text('Save an encrypted online backup'), findsNothing);
    },
  );
  testWidgets(
    'Fresh-device Log in is separate from account creation and cannot create an identity by mistake',
    (tester) async {
      var creates = 0, logins = 0;
      await tester.pumpWidget(
        AccountScreen(
          onSubmit: (_, _) async {
            creates++;
          },
          onLogin: (_, _) async {
            logins++;
            throw StateError('No account saved on this device');
          },
        ),
      );
      await tester.tap(find.text('Log in'));
      await tester.pump();
      expect(find.text('Confirm password'), findsNothing);
      await tester.enterText(find.byKey(const Key('accountUsername')), 'alice');
      await tester.enterText(
        find.byKey(const Key('accountPassword')),
        'password123',
      );
      await tester.ensureVisible(find.widgetWithText(FilledButton, 'Log in'));
      await tester.tap(find.widgetWithText(FilledButton, 'Log in'));
      await tester.pump();
      expect(logins, 1);
      expect(creates, 0);
      expect(find.text('No account saved on this device'), findsOneWidget);
    },
  );
  test(
    'Owner can add an absent friend to an existing group; ID/history preserved and durable invitations fan out',
    () async {
      final owner = DeviceIdentity.generate(),
          member = DeviceIdentity.generate(),
          added = DeviceIdentity.generate(),
          store = MemoryChatStore();
      for (final who in [member, added]) {
        store.friends[who.id] = Friend(who.id, 'Friend', who.certificate);
      }
      store.agreementVersion = usageAgreementVersion;
      store.agreementAcceptedAt = 1;
      final group = ChatGroup(randomId(), owner.id, 'Existing group', [
        owner.id,
        member.id,
      ]);
      store.groups[group.id] = group;
      final c = LoopController(store, owner);
      try {
        await c.addGroupMembers(group.id, [added.id]);
        expect(group.members, [owner.id, member.id, added.id]);
        expect(store.groups.length, 1);
        expect(
          store.messages
              .where((m) => m.groupId == group.id)
              .map((m) => m.peerId)
              .toSet(),
          {member.id, added.id},
        );
        await expectLater(
          c.addGroupMembers(group.id, ['f' * 64]),
          throwsStateError,
        );
        expect(group.members.length, 3);
        group.members.add('e' * 64);
        final notOwner = LoopController(store, member);
        await expectLater(
          notOwner.addGroupMembers(group.id, [added.id]),
          throwsStateError,
        );
        await notOwner.shutdown();
        notOwner.dispose();
      } finally {
        await c.shutdown();
        c.dispose();
      }
    },
  );
}
