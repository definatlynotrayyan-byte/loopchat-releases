import 'profile.dart';

/// A bookmark, never a downloaded copy of a provider's catalog media.
class GifBookmark {
  final String id, title, page;
  GifBookmark(this.id, this.title, this.page) {
    final uri = Uri.tryParse(page);
    if (!RegExp(r'^[0-9]{1,32}$').hasMatch(id) ||
        title.isEmpty ||
        title.length > 180 ||
        page.length > 2048 ||
        uri == null ||
        uri.scheme != 'https' ||
        uri.host != 'klipy.com' ||
        uri.userInfo.isNotEmpty ||
        uri.port != 443 ||
        uri.path.isEmpty) {
      throw const FormatException('Invalid GIF bookmark');
    }
  }
  Map<String, dynamic> toJson() => {'id': id, 'title': title, 'page': page};
  factory GifBookmark.fromJson(dynamic value) {
    if (value is! Map ||
        value.length != 3 ||
        value['id'] is! String ||
        value['title'] is! String ||
        value['page'] is! String) {
      throw const FormatException('Invalid GIF bookmark');
    }
    return GifBookmark(value['id'], value['title'], value['page']);
  }
  bool sameAs(GifBookmark? other) =>
      other != null &&
      id == other.id &&
      title == other.title &&
      page == other.page;
}

/// Private library persisted only inside the authenticated encrypted vault.
class GifLibrary {
  static const maxItems = 32, maxBytes = 16 * 1024 * 1024;
  final Map<String, MediaAsset> imported;
  final Set<String> favorites;
  final Map<String, GifBookmark> onlineFavorites;
  GifLibrary({
    Map<String, MediaAsset>? imported,
    Set<String>? favorites,
    Map<String, GifBookmark>? onlineFavorites,
  }) : imported = Map.unmodifiable(imported ?? {}),
       favorites = Set.unmodifiable(favorites ?? {}),
       onlineFavorites = Map.unmodifiable(onlineFavorites ?? {}) {
    if (this.imported.length > maxItems ||
        this.imported.values.fold(0, (n, a) => n + a.bytes.length) > maxBytes ||
        this.imported.entries.any(
          (e) => e.value.mime != 'image/gif' || e.key != e.value.id,
        ) ||
        this.favorites.any((id) => !this.imported.containsKey(id)) ||
        this.onlineFavorites.length > 100 ||
        this.onlineFavorites.entries.any((e) => e.key != e.value.id)) {
      throw const FormatException('GIF library limit reached');
    }
  }
  GifLibrary add(MediaAsset asset, {bool favorite = false}) => GifLibrary(
    imported: {...imported, asset.id: asset},
    favorites: {...favorites, if (favorite) asset.id},
    onlineFavorites: onlineFavorites,
  );
  GifLibrary toggle(MediaAsset asset) => GifLibrary(
    imported: {...imported, asset.id: asset},
    favorites: favorites.contains(asset.id)
        ? (Set<String>.of(favorites)..remove(asset.id))
        : {...favorites, asset.id},
    onlineFavorites: onlineFavorites,
  );
  GifLibrary toggleOnline(GifBookmark bookmark) => GifLibrary(
    imported: imported,
    favorites: favorites,
    onlineFavorites: onlineFavorites.containsKey(bookmark.id)
        ? (Map<String, GifBookmark>.of(onlineFavorites)..remove(bookmark.id))
        : {...onlineFavorites, bookmark.id: bookmark},
  );
  Map<String, dynamic> toJson() => {
    'imported': imported.values.map((a) => a.toJson()).toList(),
    'favorites': favorites.toList(),
    'onlineFavorites': onlineFavorites.values.map((b) => b.toJson()).toList(),
  };
  factory GifLibrary.fromJson(dynamic value) {
    if (value == null) {
      return GifLibrary(); // Existing accounts upgrade in place.
    }
    if (value is! Map ||
        value.length != 3 ||
        value['imported'] is! List ||
        value['favorites'] is! List ||
        value['onlineFavorites'] is! List ||
        value['imported'].length > maxItems ||
        value['favorites'].length > maxItems ||
        value['onlineFavorites'].length > 100) {
      throw const FormatException('Invalid GIF library');
    }
    final assets = <String, MediaAsset>{};
    var bytes = 0;
    for (final item in value['imported']) {
      final asset = MediaAsset.fromJson(Map<String, dynamic>.from(item));
      bytes += asset.bytes.length;
      if (bytes > maxBytes || assets.containsKey(asset.id)) {
        throw const FormatException('Invalid GIF library');
      }
      assets[asset.id] = asset;
    }
    final bookmarks = <String, GifBookmark>{};
    for (final item in value['onlineFavorites']) {
      final bookmark = GifBookmark.fromJson(item);
      if (bookmarks.containsKey(bookmark.id)) {
        throw const FormatException('Duplicate GIF bookmark');
      }
      bookmarks[bookmark.id] = bookmark;
    }
    return GifLibrary(
      imported: assets,
      favorites: Set<String>.from(value['favorites']),
      onlineFavorites: bookmarks,
    );
  }
}
