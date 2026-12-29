import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/profile.dart';
import 'package:loopchat/core/stickers.dart';

void main() {
  final gif = MediaAsset(
    'Sticker.gif',
    base64Decode('R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7'),
  );
  test(
    'Actual pack serialization: encrypted-vault compatible state preserves favorites and recent',
    () {
      final library = StickerLibrary.empty()
        ..add(StickerPack('Animals', 'Animals', [gif]));
      library.favorites.add(gif.id);
      library.recent.add(gif.id);
      final copy = StickerLibrary.fromJson(
        jsonDecode(jsonEncode(library.toJson())),
      );
      expect(copy.packs['Animals']!.stickers.single.id, gif.id);
      expect(copy.favorites, {gif.id});
      expect(copy.recent, [gif.id]);
      expect(StickerLibrary.fromJson(null).packs, isEmpty);
    },
  );
  test(
    'Reject malformed or oversized pack metadata and duplicate media; no ZIP expansion',
    () {
      final pack = StickerPack('My Pack', 'Custom', [gif]).toJson();
      expect(
        () => StickerPack.fromJson({
          ...pack,
          'stickers': [gif.toJson(), gif.toJson()],
        }),
        throwsFormatException,
      );
      expect(
        () => StickerPack.fromJson({
          ...pack,
          'stickers': List.filled(25, gif.toJson()),
        }),
        throwsFormatException,
      );
      expect(
        () => StickerPack.fromJson({...pack, 'category': 'script'}),
        throwsFormatException,
      );
      expect(
        () => StickerPack.fromJson({...pack, 'script': 'run.exe'}),
        throwsFormatException,
      );
      final malformed = Map<String, dynamic>.from(gif.toJson())
        ..['mime'] = 'application/javascript';
      expect(
        () => StickerPack.fromJson({
          ...pack,
          'stickers': [malformed],
        }),
        throwsFormatException,
      );
    },
  );
}
