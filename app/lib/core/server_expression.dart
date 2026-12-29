import 'expressions.dart';

/// A live server asset reference. It deliberately contains no cached file key;
/// each use/save must recheck the authoritative registry's current permissions.
class ServerExpression {
  final Map<String, dynamic> data;
  ServerExpression._(this.data);
  factory ServerExpression.fromJson(dynamic value) {
    final token = RegExp(r'^[A-Za-z0-9_-]{24}$');
    bool text(dynamic v, int n) =>
        v is String &&
        v.trim().isNotEmpty &&
        v.length <= n &&
        !RegExp(r'[\x00-\x1f\x7f]').hasMatch(v);
    if (value is! Map ||
        value.length > 14 ||
        value['id'] is! String ||
        !token.hasMatch(value['id'] ?? '') ||
        value['owner'] is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(value['owner']) ||
        !text(value['name'], 48) ||
        !ExpressionKind.values.any((k) => k.name == value['kind']) ||
        !const {
          'image/png',
          'image/jpeg',
          'image/gif',
          'image/webp',
          'video/mp4',
          'video/webm',
          'audio/mp4',
          'audio/mpeg',
          'audio/ogg',
          'audio/wav',
        }.contains(value['mime']) ||
        value['bytes'] is! int ||
        value['bytes'] < 1 ||
        value['bytes'] > 8 * 1024 * 1024 ||
        value['sha256'] is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(value['sha256']) ||
        value['exportable'] is! bool ||
        !['ready', 'uploading'].contains(value['state']) ||
        value['keywords'] is! List ||
        value['keywords'].length > 16 ||
        value['keywords'].any((v) => !text(v, 32)) ||
        value['createdAt'] is! int ||
        value['createdAt'] < 0 ||
        value['updatedAt'] is! int ||
        value['updatedAt'] < 0) {
      throw const FormatException('Invalid server expression');
    }
    final item = ServerExpression._(Map<String, dynamic>.unmodifiable(value));
    if (item.kind == ExpressionKind.gif && item.mime != 'image/gif' ||
        item.kind == ExpressionKind.clip && !item.mime.startsWith('video/') ||
        item.kind == ExpressionKind.sound && !item.mime.startsWith('audio/') ||
        [ExpressionKind.emoji, ExpressionKind.sticker].contains(item.kind) &&
            !item.mime.startsWith('image/')) {
      throw const FormatException('Invalid server expression format');
    }
    return item;
  }
  String get id => data['id'];
  String get name => data['name'];
  String get mime => data['mime'];
  String get sha256 => data['sha256'];
  int get bytes => data['bytes'];
  ExpressionKind get kind => ExpressionKind.values.byName(data['kind']);
  bool get ready => data['state'] == 'ready';
  bool get exportable => data['exportable'];
  List<String> get keywords => List<String>.from(data['keywords']);
  String get filename =>
      'loop-${kind.name}.${const {'image/png': 'png', 'image/jpeg': 'jpg', 'image/gif': 'gif', 'image/webp': 'webp', 'video/mp4': 'mp4', 'video/webm': 'webm', 'audio/mp4': 'm4a', 'audio/mpeg': 'mp3', 'audio/ogg': 'ogg', 'audio/wav': 'wav'}[mime]}';
}
