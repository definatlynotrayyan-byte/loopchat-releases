import 'package:loopchat/core/message_mentions.dart';
import 'package:loopchat/core/profile.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/emoji_content.dart';
import 'package:loopchat/core/message_receipts.dart';
import 'package:loopchat/ui/message_receipt.dart';
import 'package:loopchat/ui/message_row.dart';

void main() {
  test(
    'Mentions use stable IDs and do not ping from quotes, code or forwards',
    () {
      final account = 'a' * 64, role = 'r' * 24;
      final m = MessageMentions.parse('<@$account> <@&$role> @everyone');
      expect(m.users, {account});
      expect(m.roles, {role});
      expect(m.everyone, isTrue);
      for (final text in [
        '`<@$account>`',
        '> <@$account>',
        '↪ Forwarded\n<@$account>',
      ]) {
        expect(MessageMentions.parse(text).isEmpty, isTrue);
      }
    },
  );
  test(
    'Pronouns are optional, survive encrypted-profile serialization and reject controls',
    () {
      expect(UserProfile.fromJson(UserProfile().toJson()).pronouns, '');
      expect(
        UserProfile.fromJson(
          UserProfile(pronouns: 'example / optional').toJson(),
        ).pronouns,
        'example / optional',
      );
      expect(
        () => UserProfile.fromJson({
          ...UserProfile().toJson(),
          'pronouns': 'x\ny',
        }),
        throwsFormatException,
      );
    },
  );

  test(
    'Emoji sizing uses the exact 21 grapheme boundary and excludes text',
    () {
      for (final emoji in ['😀', '👍🏽', '👨‍👩‍👧‍👦', '🇦🇪', '1️⃣', '❤️']) {
        for (final n in [1, 4, 20, 21]) {
          expect(enlargedEmojiCount(List.filled(n, emoji).join(' \n')), n);
        }
        for (final n in [22, 30]) {
          expect(enlargedEmojiCount(emoji * n), 0);
        }
        for (final text in [
          '$emoji hello',
          '$emoji 2',
          '$emoji!',
          '`$emoji`',
          'https://example.com/$emoji',
        ]) {
          expect(enlargedEmojiCount(text), 0);
        }
      }
      for (final text in ['', '  ', '123', '#', '*', 'A', '©', '↔']) {
        expect(enlargedEmojiCount(text), 0);
      }
    },
  );
  test('Group blue checks require all accounts on every component message', () {
    const read = ReceiptEntry('one', 'user-a', ReceiptState.seen, seenAt: 10);
    const delivered = ReceiptEntry('two', 'user-a', ReceiptState.delivered);
    const sent = ReceiptEntry('one', 'user-b', ReceiptState.sent);
    expect(
      MessageReceiptScope([read, delivered], ['one', 'two']).state,
      ReceiptState.delivered,
    );
    expect(MessageReceiptScope([read, sent], ['one']).state, ReceiptState.sent);
    expect(MessageReceiptScope([read], ['one']).state, ReceiptState.seen);
    expect(
      MessageReceiptScope(
        [read, const ReceiptEntry('two', 'user-b', ReceiptState.queued)],
        ['one', 'two'],
      ).state,
      ReceiptState.queued,
    );
  });
  for (final width in [320.0, 480.0, 900.0]) {
    testWidgets('Receipt and hovered actions never overlap at $width', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var opened = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChatMessageRow(
              avatar: const CircleAvatar(child: Text('A')),
              content: const Text(
                'Long message '
                'with more text, a reply, and content',
              ),
              name: 'ExampleUser with a very long display name',
              time: '12:30',
              nameColor: Colors.green,
              grouped: false,
              mine: true,
              openProfile: () {},
              reply: () {},
              react: () {},
              menu: () {},
              edit: () {},
              receipt: MessageReceipt(
                scope: MessageReceiptScope(
                  const [ReceiptEntry('one', 'user-a', ReceiptState.seen)],
                  ['one'],
                ),
                onDetails: () => opened++,
              ),
            ),
          ),
        ),
      );
      final pointer = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await pointer.addPointer(location: const Offset(180, 30));
      await tester.pump();
      final receipt = tester.getRect(
        find.byKey(const ValueKey('message-receipt-slot')),
      );
      for (final tooltip in [
        'Reply',
        'React',
        'Edit message',
        'Message actions',
      ]) {
        if (find.byTooltip(tooltip).evaluate().isNotEmpty) {
          expect(
            receipt.overlaps(tester.getRect(find.byTooltip(tooltip))),
            isFalse,
          );
        }
      }
      expect(tester.takeException(), isNull);
      if (width < 820) {
        await tester.tap(find.byType(MessageReceipt));
      } else {
        await tester.tap(find.byType(MessageReceipt));
        await tester.pump(const Duration(milliseconds: 60));
        await tester.tap(find.byType(MessageReceipt));
      }
      await tester.pumpAndSettle();
      expect(opened, 1);
      await pointer.removePointer();
    });
  }
}
