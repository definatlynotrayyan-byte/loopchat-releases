import 'dart:convert';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'models.dart';
import 'profile.dart';
import 'social.dart' show checkedDate;

/// Each fragment is independently signed/encrypted by MailboxCrypto. Partial
/// bytes live only in the encrypted vault; nothing is displayed until the
/// complete asset passes the existing MIME, size and SHA-256 checks.
class MediaMail {
  static const chunkSize = 16384;
  static int parts(MediaAsset asset) =>
      (asset.bytes.length + chunkSize - 1) ~/ chunkSize;
  static String packetId(
    String sender,
    String message,
    String asset,
    int index,
  ) => base64UrlEncode(
    sha256
        .convert(
          utf8.encode('LoopChat media v1:$sender:$message:$asset:$index'),
        )
        .bytes
        .take(18)
        .toList(),
  ).replaceAll('=', '');

  static Map<String, dynamic> packet(
    String sender,
    ChatMessage message,
    int index,
    Map<String, dynamic> record,
  ) {
    final asset = message.media!, hash = asset.id;
    final id = packetId(sender, message.id, hash, index);
    if (index == 0) {
      return {
        'id': id,
        'type': 'media-start',
        'message': message.id,
        'record': record,
        'asset': {
          'hash': hash,
          'name': asset.name,
          'mime': asset.mime,
          'length': asset.bytes.length,
        },
      };
    }
    final start = (index - 1) * chunkSize;
    return {
      'id': id,
      'type': 'media-part',
      'message': message.id,
      'asset': hash,
      'index': index - 1,
      'data': base64Encode(
        asset.bytes.sublist(
          start,
          (start + chunkSize).clamp(0, asset.bytes.length),
        ),
      ),
    };
  }

  static Map<String, dynamic>? receive(
    Map<String, Map<String, dynamic>> inbox,
    String actor,
    Map<String, dynamic> packet,
    void Function(Map<String, dynamic>, String) validateHeader,
  ) {
    final message = packet['message'];
    if (message is! String ||
        !RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(message)) {
      throw const FormatException('Invalid attachment message');
    }
    final key = '$actor:$message';
    if (packet['type'] == 'media-start') {
      if (packet.length != 8 ||
          packet['asset'] is! Map ||
          packet['record'] is! Map) {
        throw const FormatException('Invalid attachment header');
      }
      final asset = Map<String, dynamic>.from(packet['asset']);
      final record = Map<String, dynamic>.from(packet['record']);
      _asset(asset);
      if (record['id'] != message ||
          record['type'] != 'message' ||
          record.containsKey('media') ||
          record.containsKey('gif') ||
          record.keys.any(
            (key) => !{
              'id',
              'type',
              'text',
              'time',
              'reply',
              'group',
              'groupInfo',
              'groupAuthority',
            }.contains(key),
          ) ||
          packet['id'] != packetId(actor, message, asset['hash'], 0)) {
        throw const FormatException('Attachment header mismatch');
      }
      validateHeader(record, asset['hash']);
      final existing = inbox[key];
      if (existing != null) {
        if (jsonEncode(existing['asset']) != jsonEncode(asset) ||
            jsonEncode(existing['record']) != jsonEncode(record)) {
          throw const FormatException('Conflicting attachment header');
        }
        return null;
      }
      if (inbox.length >= 8) {
        throw const FormatException('Incoming attachment quota reached');
      }
      inbox[key] = {
        'asset': asset,
        'record': record,
        'started': DateTime.now().millisecondsSinceEpoch,
        'parts': List<String?>.filled(
          (asset['length'] + chunkSize - 1) ~/ chunkSize,
          null,
        ),
      };
      return null;
    }
    final existing = inbox[key], index = packet['index'], data = packet['data'];
    if (packet['type'] != 'media-part' ||
        packet.length != 9 ||
        existing == null ||
        index is! int ||
        data is! String ||
        data.length > 21848 ||
        !RegExp(r'^[A-Za-z0-9+/]+={0,2}$').hasMatch(data)) {
      throw const FormatException('Invalid attachment fragment');
    }
    final asset = Map<String, dynamic>.from(existing['asset']);
    final chunks = List<String?>.from(existing['parts']);
    if (index < 0 ||
        index >= chunks.length ||
        packet['asset'] != asset['hash'] ||
        packet['id'] != packetId(actor, message, asset['hash'], index + 1)) {
      throw const FormatException('Attachment fragment mismatch');
    }
    final bytes = base64Decode(data);
    final expected = index == chunks.length - 1
        ? asset['length'] - index * chunkSize
        : chunkSize;
    if (bytes.length != expected ||
        (chunks[index] != null && chunks[index] != data)) {
      throw const FormatException('Attachment fragment integrity failure');
    }
    chunks[index] = data;
    inbox[key] = {...existing, 'parts': chunks};
    if (chunks.any((part) => part == null)) return null;
    final output = BytesBuilder(copy: false);
    for (final part in chunks) {
      output.add(base64Decode(part!));
    }
    final complete = MediaAsset(asset['name'], output.takeBytes());
    if (complete.id != asset['hash'] || complete.mime != asset['mime']) {
      throw const FormatException('Attachment content integrity failure');
    }
    inbox.remove(key);
    return {
      ...Map<String, dynamic>.from(existing['record']),
      'media': complete.toJson(),
    };
  }

  static void _asset(Map<String, dynamic> asset) {
    if (asset.length != 4 ||
        asset['hash'] is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(asset['hash']) ||
        asset['length'] is! int ||
        asset['length'] < 1 ||
        asset['length'] > MediaAsset.maxBytes ||
        asset['name'] is! String ||
        asset['name'].isEmpty ||
        asset['name'].length > 120 ||
        RegExp(r'[\\/\x00-\x1f]').hasMatch(asset['name']) ||
        ![
          'image/png',
          'image/jpeg',
          'image/gif',
          'image/webp',
          'video/mp4',
        ].contains(asset['mime'])) {
      throw const FormatException('Invalid attachment metadata');
    }
  }

  static Map<String, Map<String, dynamic>> restore(dynamic value) {
    final map = value == null
        ? <String, dynamic>{}
        : Map<String, dynamic>.from(value as Map);
    if (map.length > 8 || jsonEncode(map).length > 24 * 1024 * 1024) {
      throw const FormatException('Incoming attachment quota reached');
    }
    final result = <String, Map<String, dynamic>>{};
    for (final entry in map.entries) {
      if (!RegExp(r'^[a-f0-9]{64}:[A-Za-z0-9_-]{24}$').hasMatch(entry.key) ||
          entry.value is! Map) {
        throw const FormatException('Invalid attachment journal');
      }
      final row = Map<String, dynamic>.from(entry.value);
      final asset = Map<String, dynamic>.from(row['asset'] as Map);
      _asset(asset);
      final chunks = row['parts'];
      if (!(row.length == 3 || row.length == 4) ||
          (row.containsKey('started') && checkedDate(row['started']) == null) ||
          row['record'] is! Map ||
          chunks is! List ||
          chunks.length != (asset['length'] + chunkSize - 1) ~/ chunkSize ||
          chunks.any(
            (part) => part != null && (part is! String || part.length > 21848),
          )) {
        throw const FormatException('Invalid attachment journal');
      }
      result[entry.key] = row;
    }
    return result;
  }
}
