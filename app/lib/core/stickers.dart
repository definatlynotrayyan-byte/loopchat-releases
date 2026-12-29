import 'profile.dart';

class StickerPack {
  final String name, category;
  final List<MediaAsset> stickers;
  StickerPack(this.name, this.category, this.stickers);
  Map<String, dynamic> toJson() => {
    'v': 1,
    'name': name,
    'category': category,
    'stickers': stickers.map((a) => a.toJson()).toList(),
  };
  factory StickerPack.fromJson(dynamic input) {
    if (input is! Map ||
        input.length != 4 ||
        input['v'] != 1 ||
        input['name'] is! String ||
        input['name'].trim().isEmpty ||
        input['name'].length > 32 ||
        !{
          'Memes',
          'Reactions',
          'Gaming',
          'Animals',
          'Custom',
        }.contains(input['category']) ||
        input['stickers'] is! List ||
        input['stickers'].isEmpty ||
        input['stickers'].length > 24) {
      throw const FormatException('Invalid sticker pack');
    }
    final assets = <MediaAsset>[];
    var bytes = 0;
    for (final raw in input['stickers']) {
      final asset = MediaAsset.fromJson(Map<String, dynamic>.from(raw));
      if (asset.isVideo) {
        throw const FormatException(
          'Sticker packs contain images, not executable or video files.',
        );
      }
      bytes += asset.bytes.length;
      if (bytes > 8 * 1024 * 1024) {
        throw const FormatException(
          'Sticker pack exceeds the safe decode budget.',
        );
      }
      assets.add(asset);
    }
    if (assets.map((a) => a.id).toSet().length != assets.length) {
      throw const FormatException('Duplicate stickers');
    }
    return StickerPack(input['name'], input['category'], assets);
  }
}

class StickerLibrary {
  final Map<String, StickerPack> packs = {};
  final Set<String> favorites = {};
  final List<String> recent = [];
  Map<String, dynamic> toJson() => {
    'packs': packs.map((name, pack) => MapEntry(name, pack.toJson())),
    'favorites': favorites.toList(),
    'recent': recent,
  };
  factory StickerLibrary.fromJson(dynamic input) {
    final library = StickerLibrary.empty();
    if (input == null) return library;
    if (input is! Map || input['packs'] is! Map || input['packs'].length > 16) {
      throw const FormatException('Invalid sticker library');
    }
    for (final entry in (input['packs'] as Map).entries) {
      final pack = StickerPack.fromJson(entry.value);
      if (entry.key != pack.name) {
        throw const FormatException('Sticker pack name mismatch');
      }
      library.add(pack);
    }
    final all = library.packs.values
        .expand((p) => p.stickers)
        .map((s) => s.id)
        .toSet();
    if (input['favorites'] is! List ||
        input['favorites'].length > 128 ||
        input['recent'] is! List ||
        input['recent'].length > 32) {
      throw const FormatException('Invalid sticker preferences');
    }
    library.favorites.addAll(
      List<String>.from(input['favorites']).where(all.contains),
    );
    library.recent.addAll(
      List<String>.from(input['recent']).where(all.contains),
    );
    return library;
  }
  StickerLibrary.empty();
  void add(StickerPack pack) {
    StickerPack.fromJson(pack.toJson());
    if (!packs.containsKey(pack.name) && packs.length >= 16) {
      throw StateError('Organize your stickers into up to 16 packs.');
    }
    final total =
        packs.values
            .where((p) => p.name != pack.name)
            .expand((p) => p.stickers)
            .fold<int>(0, (n, a) => n + a.bytes.length) +
        pack.stickers.fold<int>(0, (n, a) => n + a.bytes.length);
    if (total > 8 * 1024 * 1024) {
      throw StateError(
        'Local sticker cache is full. Remove a pack before importing more.',
      );
    }
    packs[pack.name] = pack;
  }
}
