import 'support/fonts.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/expression_store.dart';
import 'package:loopchat/core/expressions.dart';
import 'package:loopchat/core/file_attachment.dart';
import 'package:loopchat/core/local_media_cache.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/ui/expression_inspection.dart';
import 'package:loopchat/ui/expression_picker.dart';
import 'package:loopchat/ui/file_image_preview.dart';

// The catalog and full media use real encrypted files. Thumbnail delivery is
// simulated here because widget fake time cannot drain a native file handle.
// Real thumbnail read/close/delete serialization is exercised by the core probe.
class _UiLibrary extends ExpressionStore {
  final Uint8List png;
  _UiLibrary(super.store, super.cache, this.png) : super(changed: () {});
  @override
  Future<Uint8List> preview(String id) async => png;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late ExpressionStore library;
  final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
  );
  setUpAll(() async {
    for (final font in {
      'Segoe UI': uiFont,
      'MaterialIcons':
          iconsFont,
    }.entries) {
      final loader = FontLoader(font.key)
        ..addFont(File(font.value).readAsBytes().then(ByteData.sublistView));
      await loader.load();
    }
  });
  setUp(() async {
    root = await Directory.systemTemp.createTemp('loop-expression-test-');
    library = _UiLibrary(
      MemoryChatStore(),
      LocalMediaCache(() async => root),
      png,
    );
  });
  tearDown(() async {
    await library.close();
    if (!root.path.contains('loop-expression-test-')) {
      throw StateError('Unexpected test directory');
    }
    await root.delete(recursive: true);
  });
  test(
    'Sound packs persist through catalog restart and metadata-only search',
    () async {
      final item = await library.import(
        bytes: Uint8List.fromList(List.filled(44, 0)),
        name: 'Chime',
        mime: 'audio/wav',
        kind: ExpressionKind.sound,
      );
      await library.edit(item.id, pack: 'Squad sounds');
      final catalog = ExpressionCatalog.fromJson(library.catalog.toJson());
      expect(
        catalog
            .search('', kind: ExpressionKind.sound, pack: 'Squad sounds')
            .single
            .id,
        item.id,
      );
      expect(catalog.search('squad').single.name, 'Chime');
      expect(catalog.search('', pack: 'Other sounds'), isEmpty);
      expect(
        () => catalog.put(catalog.entries[item.id]!.edited(pack: 'x' * 49)),
        throwsFormatException,
      );
    },
  );
  testWidgets(
    'Inspection validates image contents and creates a small real thumbnail',
    (tester) async {
      final inspected = await tester.runAsync(
        () => inspectExpression(png, 'fake.exe', ExpressionKind.emoji),
      );
      expect(inspected!.mime, 'image/png');
      expect(inspected.thumbnail, isNotEmpty);
      final verified = await tester.runAsync(
        () => inspectExpression(
          inspected.thumbnail!,
          'preview.png',
          ExpressionKind.sticker,
        ),
      );
      expect(verified!.mime, 'image/png');
      await expectLater(
        inspectExpression(
          Uint8List.fromList([77, 90, 0, 0]),
          'not-a-picture.gif',
          ExpressionKind.gif,
        ),
        throwsFormatException,
      );
      await expectLater(
        inspectExpression(png, 'not-gif.gif', ExpressionKind.gif),
        throwsFormatException,
      );
    },
  );
  for (final scenario in [
    (const Size(960, 720), 1.0),
    (const Size(360, 800), 1.0),
    (const Size(320, 800), 2.0),
  ]) {
    testWidgets('Offline library renders and searches at $scenario', (
      tester,
    ) async {
      tester.view.physicalSize = scenario.$1;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.runAsync(() async {
        final inspected = await inspectExpression(
          png,
          'Star.png',
          ExpressionKind.emoji,
        );
        await library.import(
          bytes: png,
          name: 'Star',
          mime: inspected.mime,
          kind: inspected.kind,
          thumbnail: inspected.thumbnail,
          favorite: true,
          keywords: ['night'],
        );
      });
      final capture = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            brightness: Brightness.dark,
            useMaterial3: true,
            fontFamily: 'Segoe UI',
          ),
          builder: (_, child) => MediaQuery(
            data: MediaQueryData(
              size: scenario.$1,
              textScaler: TextScaler.linear(scenario.$2),
              disableAnimations: true,
            ),
            child: child!,
          ),
          home: RepaintBoundary(
            key: capture,
            child: Scaffold(
              body: ExpressionPicker(library: library, canSend: true),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Star'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.enterText(find.byType(TextField).first, 'missing');
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.text('No saved expressions match.'), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, 'night');
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.text('Star'), findsOneWidget);
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        final boundary =
            capture.currentContext!.findRenderObject() as RenderRepaintBoundary;
        final image = await boundary.toImage();
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        image.dispose();
        final folder = await Directory(
          '../reports/v026-previews',
        ).create(recursive: true);
        await File(
          '${folder.path}/expressions-${scenario.$1.width.toInt()}-${scenario.$2}.png',
        ).writeAsBytes(bytes!.buffer.asUint8List());
      });
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    });
  }
  testWidgets(
    'Missing thumbnail is contained; saved media remains selectable',
    (tester) async {
      final item = await tester.runAsync(
        () => library.import(
          bytes: png,
          name: 'Keep me',
          mime: 'image/png',
          kind: ExpressionKind.sticker,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ExpressionPicker(library: library, canSend: false),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(item!.name), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets('Local image preview decrypts without a directory service', (
    tester,
  ) async {
    final item = await tester.runAsync(
      () => library.import(
        bytes: png,
        name: 'Offline',
        mime: 'image/png',
        kind: ExpressionKind.emoji,
      ),
    );
    final decrypted = await tester.runAsync(
      () => library.cache.bytes(item!.file),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FileImagePreview(
            file: item!.file,
            load: (FileAttachment file, active) => Future.value(decrypted!),
          ),
        ),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 250)),
    );
    await tester.pumpAndSettle();
    expect(find.byType(RawImage), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
