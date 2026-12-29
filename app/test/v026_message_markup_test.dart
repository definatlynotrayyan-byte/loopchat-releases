import 'support/fonts.dart';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/message_markup.dart';
import 'package:loopchat/platform/external_links.dart';
import 'package:loopchat/ui/link_preview_card.dart';
import 'package:loopchat/ui/loopchat_app.dart';
import 'package:loopchat/ui/message_text.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('Formatting nests safely; identifiers, escapes and Unicode survive', () {
    final markup = MessageMarkup.parse(
      '***hello*** __under ~~both~~__ foo_bar_baz \\*literal\\* 😎',
    );
    final runs = markup.blocks.single.runs;
    expect(runs.first.text, 'hello');
    expect(runs.first.format, MessageRun.bold | MessageRun.italic);
    expect(
      runs.firstWhere((r) => r.text == 'both').format,
      MessageRun.underline | MessageRun.strike,
    );
    expect(
      runs.map((r) => r.text).join(),
      'hello under both foo_bar_baz *literal* 😎',
    );
  });
  test(
    'Code, quotes and spoilers retain boundaries and exclude hidden previews',
    () {
      final markup = MessageMarkup.parse(
        '> **quoted**\n> another line\n'
        '```js\nhttps://code.example/ ||literal||\n```\n'
        '`https://inline.example/` ||https://secret.example/|| https://public.example/',
      );
      expect(markup.blocks.map((b) => b.kind), [
        MessageBlockKind.quote,
        MessageBlockKind.code,
        MessageBlockKind.paragraph,
      ]);
      expect(markup.blocks[1].language, 'js');
      expect(
        markup.blocks[1].runs.single.text,
        'https://code.example/ ||literal||',
      );
      expect(markup.previewLinks.map((l) => l.domain), ['public.example']);
      expect(
        markup.blocks.last.runs.any(
          (r) => r.spoiler && r.text.contains('secret'),
        ),
        true,
      );
    },
  );
  test('Markup characters inside web destinations never rewrite the URL', () {
    const url = 'https://example.test/a*b*c?q=x_y_z';
    expect(MessageMarkup.parse(url).blocks.single.runs.single.text, url);
    final bold = MessageMarkup.parse('**$url**');
    expect(bold.blocks.single.runs.single.format, MessageRun.bold);
    expect(bold.previewLinks.single.destination.toString(), url);
  });
  test(
    'Malformed markup and HTML remain text; no parser instructions execute',
    () {
      const input = '<script>alert(1)</script> **unfinished and `unclosed';
      expect(
        MessageMarkup.parse(input).blocks.single.runs.map((r) => r.text).join(),
        input,
      );
      expect(
        MessageMarkup.parse('```dart\nprint("still code");').blocks.single.kind,
        MessageBlockKind.code,
      );
      expect(
        MessageMarkup.parse(
          '```\na\n```\n```\nb\n```',
        ).blocks.where((b) => b.kind == MessageBlockKind.code).length,
        2,
      );
    },
  );
  test('Style-work limits cannot expose a later concealed spoiler', () {
    final markup = MessageMarkup.parse(
      '${'**x** ' * 600}||https://private.example/||',
    );
    final runs = markup.blocks.expand((b) => b.runs);
    expect(
      runs
          .where((r) => !r.spoiler)
          .any((r) => r.text.contains('private.example')),
      false,
    );
    expect(markup.previewLinks, isEmpty);
    expect(runs.last.spoiler, true);
  });
  setUpAll(() async {
    for (final font in {
      'Segoe UI': uiFont,
      'MaterialIcons':
          iconsFont,
    }.entries) {
      if (!await File(font.value).exists()) continue;
      await (FontLoader(font.key)..addFont(
            Future.value(
              ByteData.sublistView(await File(font.value).readAsBytes()),
            ),
          ))
          .load();
    }
  });
  for (final sample in [
    (const Size(960, 720), 1.0),
    (const Size(360, 800), 1.0),
    (const Size(320, 800), 2.0),
  ]) {
    testWidgets('Actual rich message renderer at $sample; code stays inert', (
      tester,
    ) async {
      final (size, scale) = sample;
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final boundary = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: loopTheme(false),
            builder: (ctx, child) => MediaQuery(
              data: MediaQuery.of(
                ctx,
              ).copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: const Scaffold(
              body: SingleChildScrollView(
                padding: EdgeInsets.all(16),
                child: MessageText(
                  '**bold** *italic* __underline__ ~~strike~~ and `inline code`\n'
                  '> A quote with **emphasis**\n'
                  '```dart\nfinal answer = 42;\nhttps://code.example/must-not-open\n```\n'
                  '```\na second block\n```\n'
                  '||https://hidden.example/|| https://public.example/',
                  style: TextStyle(fontSize: 16),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        tester.widget<Text>(find.text('bold')).style!.fontWeight,
        FontWeight.w700,
      );
      expect(
        tester.widget<Text>(find.text('italic')).style!.fontStyle,
        FontStyle.italic,
      );
      expect(find.byType(LinkPreviewCard), findsOneWidget);
      expect(find.text('https://hidden.example/'), findsNothing);
      expect(find.byKey(const ValueKey('messageCodeBlock:2')), findsOneWidget);
      await tester.runAsync(() async {
        final render =
            boundary.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final image = await render.toImage();
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        final folder = Directory('../reports/v026-previews');
        await folder.create(recursive: true);
        await File(
          '${folder.path}/rich-text-${size.width.toInt()}-scale$scale.png',
        ).writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
      });
    });
  }
  testWidgets(
    'Edited spoilers hide again; edited links cannot change an approved destination',
    (tester) async {
      final opened = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(ExternalLinks.channel, (call) async {
            if (call.method == 'openLink') {
              opened.add(call.arguments['url'] as String);
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(ExternalLinks.channel, null),
      );
      final text = ValueNotifier('||first secret|| https://original.example/');
      addTearDown(text.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ValueListenableBuilder(
              valueListenable: text,
              builder: (ctx, value, child) => MessageText(value),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Reveal spoiler'));
      await tester.pumpAndSettle();
      expect(find.text('first secret'), findsOneWidget);
      text.value = '||second secret|| https://original.example/';
      await tester.pumpAndSettle();
      expect(find.text('second secret'), findsNothing);
      await tester.tap(find.text('https://original.example/'));
      await tester.pumpAndSettle();
      text.value = '||second secret|| https://changed.example/';
      await tester.pumpAndSettle();
      expect(find.text('Open original.example?'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Open link'));
      await tester.pumpAndSettle();
      expect(opened, isEmpty);
      await tester.tap(find.text('https://changed.example/'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Open link'));
      await tester.pumpAndSettle();
      expect(opened, ['https://changed.example/']);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
