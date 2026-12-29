import 'dart:convert';
import 'file_attachment.dart';

enum ExpressionKind { emoji, gif, sticker, clip, sound }

/// Only metadata and encryption manifests enter the account vault. Media bytes
/// live in the encrypted file cache, so a large collection does not bloat every
/// message save or require decoding every GIF to search the library.
class SavedExpression {
  final String name, mime;
  final ExpressionKind kind;
  final FileAttachment file;
  final FileAttachment? thumbnail;
  final List<String> keywords;
  final String? originServer, originName, originAsset, pack;
  final bool favorite;
  final int createdAt, lastUsed;
  String get id => file.id;
  int get bytes => file.bytes + (thumbnail?.bytes ?? 0);
  SavedExpression({
    required this.name,
    required this.mime,
    required this.kind,
    required this.file,
    this.thumbnail,
    Iterable<String> keywords = const [],
    this.originServer,
    this.originName,
    this.originAsset,
    this.pack,
    this.favorite = false,
    required this.createdAt,
    this.lastUsed = 0,
  }) : keywords = List.unmodifiable(keywords);
  Map<String, dynamic> toJson() => {
    'name': name,
    'mime': mime,
    'kind': kind.name,
    'file': file.toJson(),
    if (thumbnail != null) 'thumbnail': thumbnail!.toJson(),
    'keywords': keywords,
    'favorite': favorite,
    'createdAt': createdAt,
    'lastUsed': lastUsed,
    if (originServer != null) 'originServer': originServer,
    if (originName != null) 'originName': originName,
    if (originAsset != null) 'originAsset': originAsset,
    if (pack != null) 'pack': pack,
  };
  factory SavedExpression.fromJson(dynamic value) {
    final ids = RegExp(r'^[A-Za-z0-9_-]{24}$');
    if (value is! Map ||
        value.length > 13 ||
        value['pack'] != null &&
            (value['pack'] is! String ||
                value['pack'].trim().isEmpty ||
                value['pack'].length > 48 ||
                RegExp(r'[\x00-\x1f]').hasMatch(value['pack'])) ||
        value['name'] is! String ||
        value['name'].trim().isEmpty ||
        value['name'].length > 48 ||
        RegExp(r'[\x00-\x1f]').hasMatch(value['name']) ||
        value['mime'] is! String ||
        !const {
          'image/png',
          'image/jpeg',
          'image/webp',
          'image/gif',
          'video/mp4',
          'video/webm',
          'audio/mpeg',
          'audio/mp4',
          'audio/ogg',
          'audio/wav',
        }.contains(value['mime']) ||
        !ExpressionKind.values.any((v) => v.name == value['kind']) ||
        value['keywords'] is! List ||
        value['keywords'].length > 16 ||
        value['keywords'].any(
          (v) =>
              v is! String ||
              v.isEmpty ||
              v.length > 32 ||
              RegExp(r'[\x00-\x1f]').hasMatch(v),
        ) ||
        value['favorite'] is! bool ||
        value['createdAt'] is! int ||
        value['createdAt'] < 0 ||
        value['lastUsed'] is! int ||
        value['lastUsed'] < 0 ||
        value['originServer'] != null &&
            (value['originServer'] is! String ||
                !ids.hasMatch(value['originServer'])) ||
        value['originAsset'] != null &&
            (value['originAsset'] is! String ||
                !ids.hasMatch(value['originAsset'])) ||
        value['originName'] != null &&
            (value['originName'] is! String ||
                value['originName'].length > 80 ||
                RegExp(r'[\x00-\x1f]').hasMatch(value['originName']))) {
      throw const FormatException('Invalid saved expression');
    }
    final file = FileAttachment.fromJson(value['file']);
    final thumb = value['thumbnail'] == null
        ? null
        : FileAttachment.fromJson(value['thumbnail']);
    final kind = ExpressionKind.values.byName(value['kind']);
    final mime = value['mime'] as String;
    if (file.executable ||
        file.bytes > 8 * 1024 * 1024 ||
        thumb != null &&
            (thumb.bytes > 64 * 1024 ||
                !thumb.name.endsWith('.png') ||
                thumb.id == file.id) ||
        kind == ExpressionKind.gif && mime != 'image/gif' ||
        kind == ExpressionKind.clip && !mime.startsWith('video/') ||
        kind == ExpressionKind.sound && !mime.startsWith('audio/') ||
        [ExpressionKind.emoji, ExpressionKind.sticker].contains(kind) &&
            !mime.startsWith('image/')) {
      throw const FormatException('Invalid expression media');
    }
    return SavedExpression(
      name: value['name'],
      mime: mime,
      kind: kind,
      file: file,
      thumbnail: thumb,
      keywords: List<String>.from(value['keywords']),
      favorite: value['favorite'],
      createdAt: value['createdAt'],
      lastUsed: value['lastUsed'],
      originServer: value['originServer'],
      originName: value['originName'],
      originAsset: value['originAsset'],
      pack: value['pack'],
    );
  }
  SavedExpression edited({
    String? name,
    List<String>? keywords,
    bool? favorite,
    int? lastUsed,
    String? pack,
  }) => SavedExpression.fromJson({
    ...toJson(),
    'name': ?name,
    'keywords': ?keywords,
    'favorite': ?favorite,
    'lastUsed': ?lastUsed,
    'pack': ?pack,
  });
}

class ExpressionCatalog {
  static const defaultBudget = 128 * 1024 * 1024;
  final int budget;
  final Map<String, SavedExpression> entries;
  int get usedBytes => entries.values.fold(0, (n, item) => n + item.bytes);
  ExpressionCatalog({
    this.budget = defaultBudget,
    Map<String, SavedExpression> entries = const {},
  }) : entries = Map.unmodifiable(entries) {
    if (budget < 16 * 1024 * 1024 ||
        budget > 512 * 1024 * 1024 ||
        usedBytes > budget ||
        this.entries.entries.any((e) => e.key != e.value.id) ||
        utf8.encode(jsonEncode(toJson())).length > 8 * 1024 * 1024) {
      throw const FormatException('Saved-expression storage budget reached');
    }
  }
  Map<String, dynamic> toJson() => {
    'v': 1,
    'budget': budget,
    'entries': entries.map((id, item) => MapEntry(id, item.toJson())),
  };
  factory ExpressionCatalog.fromJson(dynamic data) {
    if (data == null) return ExpressionCatalog();
    if (data is! Map ||
        data.length != 3 ||
        data['v'] != 1 ||
        data['budget'] is! int ||
        data['entries'] is! Map) {
      throw const FormatException('Invalid expression library');
    }
    final entries = <String, SavedExpression>{};
    for (final item in (data['entries'] as Map).entries) {
      final entry = SavedExpression.fromJson(item.value);
      if (item.key != entry.id) {
        throw const FormatException('Expression ID mismatch');
      }
      entries[entry.id] = entry;
    }
    return ExpressionCatalog(budget: data['budget'], entries: entries);
  }
  ExpressionCatalog put(SavedExpression entry) {
    SavedExpression.fromJson(entry.toJson());
    return ExpressionCatalog(
      budget: budget,
      entries: {...entries, entry.id: entry},
    );
  }

  ExpressionCatalog remove(String id) =>
      ExpressionCatalog(budget: budget, entries: Map.of(entries)..remove(id));
  ExpressionCatalog withBudget(int value) =>
      ExpressionCatalog(budget: value, entries: entries);
  List<SavedExpression> search(
    String query, {
    bool favorites = false,
    bool recent = false,
    ExpressionKind? kind,
    String? origin,
    String? pack,
  }) {
    final terms = query
        .toLowerCase()
        .trim()
        .split(RegExp(r'\s+'))
        .where((v) => v.isNotEmpty)
        .toList();
    final found = entries.values.where((item) {
      if (favorites && !item.favorite ||
          recent && item.lastUsed == 0 ||
          kind != null && item.kind != kind ||
          origin != null && item.originServer != origin ||
          pack != null && item.pack != pack) {
        return false;
      }
      final index =
          '${item.name} ${item.keywords.join(' ')} ${item.originName ?? ''} ${item.pack ?? ''}'
              .toLowerCase();
      return terms.every(index.contains);
    }).toList();
    found.sort(
      (a, b) => recent
          ? b.lastUsed.compareTo(a.lastUsed)
          : a.name.toLowerCase().compareTo(b.name.toLowerCase()),
    );
    return found;
  }
}
