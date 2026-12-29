import 'support/fonts.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/communities.dart';
import 'package:loopchat/core/expression_store.dart';
import 'package:loopchat/core/expressions.dart';
import 'package:loopchat/core/local_media_cache.dart';
import 'package:loopchat/core/server_expression.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/platform/server_expressions.dart';
import 'package:loopchat/ui/server_expression_library.dart';

final png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);
Map<String, dynamic> asset({String id = 'a', List<int>? bytes}) => {
  'id': id * 24,
  'owner': 'b' * 64,
  'name': 'Diamond smile',
  'kind': 'emoji',
  'mime': 'image/png',
  'bytes': (bytes ?? png).length,
  'sha256': sha256.convert(bytes ?? png).toString(),
  'keywords': ['minecraft', 'diamond'],
  'exportable': true,
  'state': 'ready',
  'createdAt': 1,
  'updatedAt': 1,
};
Map<String, dynamic> listing(List<Map<String, dynamic>> rows) => {
  'revision': 1,
  'used': 4096,
  'budget': 32 * 1024 * 1024,
  'canUpload': true,
  'canManage': true,
  'canSave': true,
  'policy': {'uploadRoles': [], 'useRoles': null, 'allowSave': true},
  'assets': rows,
  'more': false,
};
CommunityServer server() => CommunityServer.fromJson({
  'id': 's' * 24,
  'owner': 'b' * 64,
  'name': 'Minecraft Squad',
  'description': 'Our place',
  'revision': 1,
  'public': false,
  'rules': '',
  'rulesVersion': 1,
  'permissions': ['view', 'react', 'upload', 'manageServer'],
  'roles': {
    'everyone': {
      'id': 'everyone',
      'name': 'Everyone',
      'position': 0,
      'allow': ['view', 'react'],
      'deny': [],
    },
  },
  'categories': {},
  'channels': {},
  'members': {
    'b' * 64: {'roles': [], 'name': 'Alex', 'username': 'alex'},
  },
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    for (final entry in {
      'Segoe UI': uiFont,
      'MaterialIcons':
          iconsFont,
    }.entries) {
      final loader = FontLoader(entry.key)
        ..addFont(File(entry.value).readAsBytes().then(ByteData.sublistView));
      await loader.load();
    }
  });
  test(
    'Registry metadata rejects forged identifiers, formats and oversized media',
    () {
      expect(ServerExpression.fromJson(asset()).filename, 'loop-emoji.png');
      for (final patch in <Map<String, dynamic>>[
        {'id': 17},
        {'bytes': 8 * 1024 * 1024 + 1},
        {'kind': 'sound'},
        {'mime': 'application/javascript'},
        {'owner': 'x' * 64},
        {
          'keywords': ['x' * 33],
        },
        {'state': 'deleted'},
      ]) {
        expect(
          () => ServerExpression.fromJson({...asset(), ...patch}),
          throwsFormatException,
        );
      }
    },
  );
  test(
    'Download assembles exact chunks and verifies the final plaintext digest',
    () async {
      final bytes = Uint8List.fromList(List.generate(70000, (i) => i % 251)),
          raw = asset(bytes: bytes),
          item = ServerExpression.fromJson(raw);
      final seen = <int>[];
      final client = ServerExpressions((op, data) async {
        expect(op, 'expression-get');
        expect(data['purpose'], 'save');
        final i = data['index'] as int;
        seen.add(i);
        return {
          'index': i,
          'asset': raw,
          'data': base64Encode(
            bytes.sublist(
              i * 32768,
              (i + 1) * 32768 > bytes.length ? bytes.length : (i + 1) * 32768,
            ),
          ),
        };
      });
      expect(await client.download(item, save: true), bytes);
      expect(seen, [0, 1, 2]);
      final corrupt = ServerExpressions(
        (_, data) async => {
          'index': 0,
          'asset': asset(),
          'data': base64Encode(Uint8List(png.length)),
        },
      );
      await expectLater(
        corrupt.download(ServerExpression.fromJson(asset()), save: false),
        throwsFormatException,
      );
    },
  );
  test(
    'Revocation stops a partial download; cancellation makes no further requests',
    () async {
      final bytes = Uint8List(40000), raw = asset(bytes: bytes);
      var calls = 0, cancelled = false;
      final client = ServerExpressions((_, data) async {
        calls++;
        if (calls == 2) {
          throw StateError('Access revoked');
        }
        return {
          'index': 0,
          'asset': raw,
          'data': base64Encode(bytes.sublist(0, 32768)),
        };
      });
      await expectLater(
        client.download(ServerExpression.fromJson(raw), save: false),
        throwsStateError,
      );
      expect(calls, 2);
      calls = 0;
      await expectLater(
        client.download(
          ServerExpression.fromJson(raw),
          save: false,
          cancelled: () => cancelled,
          progress: (_) => cancelled = true,
        ),
        throwsStateError,
      );
      expect(calls, 1);
    },
  );
  test(
    'Library pagination rejects changes and repeated cursors instead of looping',
    () async {
      var calls = 0;
      final client = ServerExpressions((_, data) async {
        calls++;
        return {
          ...listing([asset()]),
          'more': true,
        };
      });
      await expectLater(client.list(), throwsFormatException);
      expect(calls, 2);
      calls = 0;
      final changing = ServerExpressions((_, data) async {
        calls++;
        return {
          ...listing([asset(id: calls == 1 ? 'a' : 'b')]),
          'revision': calls,
          'more': true,
        };
      });
      await expectLater(changing.list(), throwsStateError);
      expect(calls, 2);
    },
  );
  test('Failed upload cancels only its own unfinished reservation', () async {
    final root = await Directory.systemTemp.createTemp('loop-registry-test-');
    final library = ExpressionStore(
      MemoryChatStore(),
      LocalMediaCache(() async => root),
      changed: () {},
    );
    try {
      final item = await library.import(
        bytes: png,
        name: 'Smile',
        mime: 'image/png',
        kind: ExpressionKind.emoji,
      );
      String? uploadId;
      final ops = <String>[];
      final client = ServerExpressions((op, data) async {
        ops.add(op);
        if (op == 'expression-begin') {
          uploadId = data['asset'];
          return {'next': 0};
        }
        expect(data['asset'], uploadId);
        if (op == 'expression-put') {
          throw StateError('Disconnected');
        }
        return {'ok': true};
      });
      await expectLater(client.upload(library, item), throwsStateError);
      expect(ops, ['expression-begin', 'expression-put', 'expression-delete']);
      expect(library.catalog.entries.containsKey(item.id), true);
      await library.cache.verify(item.file);
    } finally {
      await library.close();
      if (!root.path.contains('loop-registry-test-')) {
        throw StateError('Invalid test root');
      }
      await root.delete(recursive: true);
    }
  });
  for (final sample in [
    (const Size(1100, 800), 1.0),
    (const Size(360, 800), 1.0),
    (const Size(320, 800), 2.0),
    (const Size(740, 360), 1.0),
    (const Size(740, 180), 1.0),
  ]) {
    testWidgets('Server library searches and permissions fit $sample', (
      tester,
    ) async {
      tester.view.physicalSize = sample.$1;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final client = ServerExpressions((op, data) async {
        if (op == 'expression-list') {
          return listing([asset()]);
        }
        if (op == 'expression-thumbnail') {
          return {'thumbnail': null};
        }
        throw StateError('Unexpected operation $op');
      });
      final library = ExpressionStore(
        MemoryChatStore(),
        LocalMediaCache(() async => throw StateError('No filesystem required')),
        changed: () {},
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            brightness: Brightness.dark,
            useMaterial3: true,
            fontFamily: 'Segoe UI',
          ),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(sample.$2)),
            child: child!,
          ),
          home: RepaintBoundary(
            key: const ValueKey('server-library-preview'),
            child: Scaffold(
              body: ServerExpressionLibrary(
                server: server(),
                remote: client,
                library: library,
                canSend: true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      if (sample.$1.height < 240) {
        await tester.scrollUntilVisible(
          find.text('Diamond smile'),
          100,
          scrollable: find
              .descendant(
                of: find.byType(ServerExpressionLibrary),
                matching: find.byType(Scrollable),
              )
              .first,
        );
      }
      expect(find.text('Diamond smile'), findsOneWidget);
      await tester.runAsync(() async {
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const ValueKey('server-library-preview')),
        );
        final image = await boundary.toImage(pixelRatio: 1);
        final rendered = await image.toByteData(format: ui.ImageByteFormat.png);
        image.dispose();
        final file = File(
          '../reports/v026-previews/server-expressions-${sample.$1.width.toInt()}-${sample.$2}.png',
        );
        await file.parent.create(recursive: true);
        await file.writeAsBytes(rendered!.buffer.asUint8List());
      });
      await tester.ensureVisible(find.byType(TextField).first);
      await tester.enterText(find.byType(TextField).first, 'nothing matches');
      await tester.pumpAndSettle();
      expect(find.text('Diamond smile'), findsNothing);
      await tester.enterText(find.byType(TextField).first, 'diamond');
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Permissions'));
      await tester.tap(find.text('Permissions'));
      await tester.pumpAndSettle();
      expect(find.text('Expression permissions'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await library.close();
    });
  }
}
