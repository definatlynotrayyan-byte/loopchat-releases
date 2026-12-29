import 'dart:convert';
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/controller.dart';
import 'package:loopchat/core/account.dart';
import 'package:loopchat/core/gifs.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/profile.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/platform/gif_catalog.dart';
import 'package:loopchat/platform/vault.dart';
import 'package:loopchat/ui/gif_picker.dart';
import 'package:loopchat/ui/profile_widgets.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

final gif = MediaAsset(
  'friends.gif',
  base64Decode('R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7'),
);
final bookmark = GifBookmark('123', 'Wave', 'https://klipy.com/gifs/wave');
Map<String, dynamic> result({
  String url = 'https://static.klipy.com/a.gif?delivery=keep',
}) => {
  ...bookmark.toJson(),
  'itemurl': bookmark.page,
  'media_formats': {
    'tinygif': {
      'url': url,
      'dims': [1, 1],
    },
  },
};

class TestPaths extends PathProviderPlatform {
  final String path;
  TestPaths(this.path);
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class FailingStore extends MemoryChatStore {
  bool fail = false;
  @override
  Future<void> save() async {
    if (fail) throw StateError('Simulated disk failure');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late DeviceIdentity identity;
  setUpAll(() => identity = DeviceIdentity.generate());
  test(
    'GIF library upgrades, deduplicates and keeps Favorites independently',
    () {
      final empty = GifLibrary.fromJson(null);
      final library = empty
          .add(gif)
          .add(gif)
          .toggle(gif)
          .toggleOnline(bookmark);
      expect(library.imported.length, 1);
      expect(library.favorites, {gif.id});
      final restored = GifLibrary.fromJson(
        jsonDecode(jsonEncode(library.toJson())),
      );
      expect(restored.imported[gif.id]!.bytes, gif.bytes);
      expect(restored.onlineFavorites['123']!.sameAs(bookmark), true);
      final unfavorite = restored.toggle(gif);
      expect(unfavorite.favorites, isEmpty);
      expect(unfavorite.imported.length, 1);
      expect(unfavorite.toggleOnline(bookmark).onlineFavorites, isEmpty);
      expect(() => library.favorites.add('bad'), throwsUnsupportedError);
    },
  );
  test(
    'Reject invalid bookmarks, corrupted GIFs, non-GIFs and dangling Favorites',
    () {
      for (final page in [
        'javascript:alert(1)',
        'http://klipy.com/gifs/a',
        'https://klipy.com.evil.test/gifs/a',
        'https://x@klipy.com/gifs/a',
        'https://localhost/gifs/a',
        'https://klipy.com:8080/a',
      ]) {
        expect(() => GifBookmark('123', 'x', page), throwsFormatException);
      }
      expect(
        () => GifBookmark('../a', 'x', bookmark.page),
        throwsFormatException,
      );
      expect(() => GifLibrary(favorites: {'absent'}), throwsFormatException);
      final corrupt = gif.toJson()..['hash'] = 'bad';
      expect(
        () => GifLibrary.fromJson({
          'imported': [corrupt],
          'favorites': [],
          'onlineFavorites': [],
        }),
        throwsFormatException,
      );
      final png = MediaAsset('photo.png', [137, 80, 78, 71, 13, 10, 26, 10]);
      expect(() => GifLibrary().add(png), throwsFormatException);
      expect(
        () => GifLibrary.fromJson({
          'imported': List.filled(33, gif.toJson()),
          'favorites': [],
          'onlineFavorites': [],
        }),
        throwsFormatException,
      );
    },
  );
  test(
    'Controller serializes Favorites changes and rolls back failed encrypted saves',
    () async {
      final store = FailingStore();
      final controller = LoopController(store, identity);
      await Future.wait([
        controller.importGif(gif),
        controller.favoriteGif(gif),
      ]);
      expect(store.gifs.favorites, {gif.id});
      store.fail = true;
      await expectLater(controller.favoriteGif(gif), throwsStateError);
      expect(store.gifs.favorites, {gif.id});
      store.fail = false;
      await controller.favoriteGif(gif);
      expect(store.gifs.favorites, isEmpty);
      await controller.shutdown();
      controller.dispose();
    },
  );
  test(
    'ACTUAL vault encryption and reopen preserve GIF Favorites; ciphertext contains no names',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'loopchat-gif-test-',
      );
      final oldPaths = PathProviderPlatform.instance;
      PathProviderPlatform.instance = TestPaths(directory.path);
      try {
        final credentials = AccountCredentials(identity, randomBytes(32));
        final vault = await EncryptedVault.openAccount(credentials);
        vault.gifs = GifLibrary()
            .add(gif, favorite: true)
            .toggleOnline(bookmark);
        vault.privateNote = 'isolated test note';
        vault.social.drafts['chat'] = 'private unfinished draft';
        vault.social.scrollPositions['chat'] = 420;
        vault.social.readReceipts = false;
        vault.social.doNotDisturb = true;
        await vault.save();
        final encrypted = await File(vault.storagePath).readAsBytes();
        expect(latin1.decode(encrypted), isNot(contains('friends.gif')));
        expect(latin1.decode(encrypted), isNot(contains('isolated test note')));
        expect(
          latin1.decode(encrypted),
          isNot(contains('private unfinished draft')),
        );
        final reopened = await EncryptedVault.openAccount(credentials);
        expect(reopened.gifs.favorites, {gif.id});
        expect(reopened.gifs.imported[gif.id]!.bytes, gif.bytes);
        expect(reopened.gifs.onlineFavorites['123']!.page, bookmark.page);
        expect(reopened.privateNote, 'isolated test note');
        expect(reopened.social.drafts['chat'], 'private unfinished draft');
        expect(reopened.social.scrollPositions['chat'], 420);
        expect(reopened.social.readReceipts, false);
        expect(reopened.social.doNotDisturb, true);
        encrypted[15] ^= 1;
        await File(vault.storagePath).writeAsBytes(encrypted);
        await expectLater(
          EncryptedVault.openAccount(credentials),
          throwsA(anything),
        );
      } finally {
        PathProviderPlatform.instance = oldPaths;
        await directory.delete(
          recursive: true,
        ); // Owned isolated test directory only.
      }
    },
  );
  test(
    'Catalog uses documented endpoints, high filtering, original URLs and ID bookmarks',
    () async {
      final requests = <Uri>[];
      final catalog = GifCatalog(
        proxy: 'https://relay.example.org',
        fetch: (uri, limit) async {
          requests.add(uri);
          return Uint8List.fromList(
            uri.host == 'static.klipy.com'
                ? gif.bytes
                : utf8.encode(
                    jsonEncode(
                      uri.path.endsWith('registershare')
                          ? {'result': true}
                          : {
                              'results': [result()],
                              'next': 'cursor',
                            },
                    ),
                  ),
          );
        },
      );
      final featured = await catalog.search('');
      expect(requests.last.path, '/gifs/v2/featured');
      expect(requests.last.queryParameters.containsKey('key'), isFalse);
      expect(requests.last.queryParameters['contentfilter'], 'high');
      await catalog.search('hi & hello', next: 'cursor');
      expect(requests.last.queryParameters['q'], 'hi & hello');
      expect(requests.last.queryParameters['pos'], 'cursor');
      expect(requests.last.queryParameters.containsKey('searchfilter'), false);
      final resolved = await catalog.resolve(bookmark);
      expect(requests.last.path, '/gifs/v2/posts');
      expect(requests.last.queryParameters['ids'], '123');
      expect(resolved.preview.query, 'delivery=keep');
      expect((await catalog.preview(featured.items.single)).bytes, gif.bytes);
      await catalog.registerShare(bookmark, 'hello');
      expect(requests.last.path, '/gifs/v2/registershare');
      expect(
        jsonEncode(bookmark.toJson()),
        isNot(contains('static.klipy.com')),
      );
    },
  );
  test(
    'Catalog rejects hostile URLs, oversized responses and hides keys in errors',
    () async {
      for (final url in [
        'http://static.klipy.com/a.gif',
        'https://127.0.0.1/a.gif',
        'https://static.klipy.com.evil.test/a.gif',
        'file:///tmp/a.gif',
      ]) {
        expect(
          () => CatalogGif.fromJson(result(url: url)),
          throwsFormatException,
        );
      }
      final catalog = GifCatalog(
        proxy: 'https://relay.example.org',
        fetch: (_, _) async {
          throw StateError('https://api.klipy.com?key=NEVER-LOG-THIS');
        },
      );
      try {
        await catalog.search('wave');
        fail('Must fail');
      } catch (error) {
        expect(error.toString(), isNot(contains('NEVER-LOG-THIS')));
      }
      final huge = GifCatalog(
        proxy: 'https://relay.example.org',
        fetch: (_, _) async => Uint8List(512 * 1024 + 1),
      );
      await expectLater(huge.search('wave'), throwsStateError);
      var called = false;
      final unconfigured = GifCatalog(
        proxy: '',
        fetch: (_, _) async {
          called = true;
          return Uint8List(0);
        },
      );
      await expectLater(unconfigured.search('wave'), throwsStateError);
      expect(called, false);
    },
  );
  test(
    'Preview requests coalesce, use a bounded queue and cache only transient bytes',
    () async {
      final gates = <Completer<Uint8List>>[];
      var active = 0, peak = 0, requested = 0;
      final catalog = GifCatalog(
        proxy: 'https://relay.example.org',
        fetch: (_, _) async {
          requested++;
          active++;
          if (active > peak) peak = active;
          final gate = Completer<Uint8List>();
          gates.add(gate);
          try {
            return await gate.future;
          } finally {
            active--;
          }
        },
      );
      final a = CatalogGif(
        bookmark,
        Uri.parse('https://static.klipy.com/a.gif'),
      );
      final duplicate = catalog.preview(a), sameRequest = catalog.preview(a);
      final others = [
        for (var i = 0; i < 5; i++)
          catalog.preview(
            CatalogGif(bookmark, Uri.parse('https://static.klipy.com/$i.gif')),
          ),
      ];
      await Future<void>.delayed(Duration.zero);
      expect(requested, 3);
      for (var i = 0; i < 6; i++) {
        gates[i].complete(Uint8List.fromList(gif.bytes));
        await Future<void>.delayed(Duration.zero);
      }
      final original = await duplicate;
      expect(await sameRequest, same(original));
      await Future.wait(others);
      expect(peak, 3);
      expect(requested, 6);
      expect(await catalog.preview(a), same(original));
      expect(requested, 6);
    },
  );
  test(
    'Provider rate limits stop repeat requests without exposing credentials',
    () async {
      var requests = 0;
      final catalog = GifCatalog(
        proxy: 'https://relay.example.org',
        fetch: (_, _) async {
          requests++;
          throw const GifRateLimitException(Duration(hours: 1));
        },
      );
      await expectLater(
        catalog.search('happy'),
        throwsA(isA<GifRateLimitException>()),
      );
      await expectLater(
        catalog.search('cats'),
        throwsA(isA<GifRateLimitException>()),
      );
      expect(requests, 1);
      expect(
        const GifRateLimitException().toString(),
        isNot(contains('private-fixture')),
      );
    },
  );

  testWidgets(
    'Online picker opens featured search and falls back to saved GIFs after network failure',
    (tester) async {
      final store = MemoryChatStore()..gifs = GifLibrary().add(gif).toggle(gif);
      final controller = LoopController(store, identity);
      final requests = <Uri>[];
      final catalog = GifCatalog(
        proxy: 'https://relay.example.org',
        fetch: (uri, _) async {
          requests.add(uri);
          if (uri.host == 'static.klipy.com') {
            return Uint8List.fromList(gif.bytes);
          }
          if (uri.queryParameters['q'] == 'offline') {
            throw const SocketException('fixture');
          }
          return Uint8List.fromList(
            utf8.encode(
              jsonEncode({
                'results': [result()],
                'next': '',
              }),
            ),
          );
        },
      );
      await tester.pumpWidget(
        MaterialApp(
          home: GifPicker(controller: controller, catalog: catalog),
        ),
      );
      await tester.pumpAndSettle();
      expect(requests.first.path, '/gifs/v2/featured');
      expect(find.byType(TextField), findsOneWidget);
      expect(find.text('Powered by KLIPY'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'offline');
      await tester.pump(const Duration(milliseconds: 550));
      await tester.pumpAndSettle();
      expect(
        find.text('Couldn’t load GIFs. Try again with internet.'),
        findsOneWidget,
      );
      await tester.tap(find.text('Favorites'));
      await tester.pumpAndSettle();
      expect(find.text('friends.gif'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(controller.shutdown);
      controller.dispose();
    },
  );
  testWidgets(
    'Reduced motion renders a real GIF frame without a looping Image stream',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: Center(
              child: SizedBox(
                width: 100,
                height: 100,
                child: InlineMedia(asset: gif),
              ),
            ),
          ),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 150)),
      );
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 150)),
      );
      await tester.pump();
      expect(find.byType(Image), findsNothing);
      final still = tester.widget<RawImage>(find.byType(RawImage)).image;
      expect(still, isNotNull);
      await tester.pump(const Duration(seconds: 2));
      expect(tester.widget<RawImage>(find.byType(RawImage)).image, same(still));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
  for (final size in [const Size(360, 640), const Size(667, 375)]) {
    testWidgets(
      'SIMULATED GIF picker: import, star, Favorites and send at $size',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final store = MemoryChatStore();
        final controller = LoopController(store, identity);
        GifSelection? selected;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () async {
                    selected = await showDialog<GifSelection>(
                      context: context,
                      builder: (_) => GifPicker(
                        controller: controller,
                        catalog: GifCatalog(proxy: ''),
                        importFile: () async => gif,
                      ),
                    );
                  },
                  child: const Text('Open GIFs'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open GIFs'));
        await tester.pumpAndSettle();
        expect(
          find.text('Online GIF search unavailable in this build'),
          findsOneWidget,
        );
        await tester.tap(find.text('Favorites'));
        await tester.pumpAndSettle();
        expect(find.text('Your favorite GIFs'), findsOneWidget);
        await tester.tap(find.text('My GIFs'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Import GIF'));
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 150));
        });
        await tester.pumpAndSettle();
        expect(store.gifs.imported.length, 1);
        await tester.ensureVisible(find.byTooltip('Add GIF to Favorites'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Add GIF to Favorites'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Favorites'));
        await tester.pumpAndSettle();
        expect(find.text('friends.gif'), findsOneWidget);
        await tester.ensureVisible(find.byTooltip('Send GIF'));
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Send GIF'));
        await tester.pumpAndSettle();
        expect(selected!.asset!.bytes, gif.bytes);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(() => controller.shutdown());
        controller.dispose();
      },
    );
  }
}
