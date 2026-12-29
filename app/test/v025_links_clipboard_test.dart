import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/message_links.dart';
import 'package:loopchat/platform/clipboard_sharing.dart';
import 'package:loopchat/ui/message_text.dart';

void main() {
  test(
    'Real parser: only web schemes, actual domains, balanced punctuation and spoiler boundaries',
    () {
      expect(safeWebUri('javascript:alert(1)'), isNull);
      expect(safeWebUri('file:///C:/private'), isNull);
      expect(safeWebUri('https://trusted.com@attacker.example/'), isNull);
      expect(safeWebUri('https://x.test/\u202ey'), isNull);
      final links = MessageLink.parse(
        'Go https://example.com/path(foo). Then https://youtu.be/test!',
      );
      expect(links.map((l) => l.destination.toString()), [
        'https://example.com/path(foo)',
        'https://youtu.be/test',
      ]);
      expect(messageSegments('Before ||secret|| after').map((s) => s.spoiler), [
        false,
        true,
        false,
      ]);
      final pasted = ClipboardSharing.pasteText(
        const TextEditingValue(
          text: 'my draft',
          selection: TextSelection.collapsed(offset: 3),
        ),
        'long ',
      );
      expect(pasted.text, 'my long draft');
      expect(pasted.selection.baseOffset, 8);
    },
  );
  testWidgets(
    'Links require confirmation; spoiler never opens/fetches a site',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: MessageText(
              'Hello ||https://private.example/video|| https://public.example/',
            ),
          ),
        ),
      );
      expect(find.text('https://private.example/video'), findsNothing);
      await tester.tap(find.text('Reveal spoiler'));
      await tester.pumpAndSettle();
      expect(find.text('https://private.example/video'), findsOneWidget);
      await tester.tap(find.text('https://public.example/'));
      await tester.pumpAndSettle();
      expect(find.text('Open public.example?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Hide spoiler'));
      await tester.pumpAndSettle();
      expect(find.text('https://private.example/video'), findsNothing);
    },
  );
}
