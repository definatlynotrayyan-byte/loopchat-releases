import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'identity.dart';

const callReactionEmoji = ['😂', '😭', '💀', '❤️', '🔥', '👏', '🎉'];
const callExpressionTopic = 'loopchat.expressions.v1';
const callExpressionLimit = 192 * 1024;

class CallExpression {
  final String id, sender, kind, value, mime;
  final Uint8List? bytes;
  const CallExpression({
    required this.id,
    required this.sender,
    required this.kind,
    required this.value,
    this.mime = '',
    this.bytes,
  });
}

List<Uint8List> callExpressionPackets(
  String call, {
  String? emoji,
  Uint8List? bytes,
  String mime = '',
  bool sound = false,
}) {
  if ((emoji == null) == (bytes == null) ||
      emoji != null && !callReactionEmoji.contains(emoji) ||
      bytes != null && (bytes.isEmpty || bytes.length > callExpressionLimit)) {
    throw const FormatException('Invalid call expression');
  }
  final data = bytes ?? Uint8List(0), id = randomId();
  final count = math.max(1, (data.length + 8191) ~/ 8192),
      digest = sha256.convert(data).toString();
  return [
    for (var i = 0; i < count; i++)
      Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'v': 1,
            'call': call,
            'id': id,
            'kind': emoji != null
                ? 'emoji'
                : sound
                ? 'sound'
                : 'custom',
            'value': emoji ?? '',
            'mime': mime,
            'total': data.length,
            'sha': digest,
            'index': i,
            'count': count,
            'data': base64Encode(
              data.sublist(i * 8192, math.min(data.length, (i + 1) * 8192)),
            ),
          }),
        ),
      ),
  ];
}

class _IncomingExpression {
  final Map<String, dynamic> header;
  final int created;
  final BytesBuilder data = BytesBuilder(copy: false);
  int next = 0;
  _IncomingExpression(this.header, this.created);
}

/// Caps come from the SFU participant's server-issued, immutable metadata,
/// never from the payload. No disk writes or decoders run before this gate.
class CallExpressionAssembler {
  final Map<String, _IncomingExpression> _incoming = {};
  final Map<String, int> _seen = {}, _last = {};
  String? _room;
  void clear() {
    _incoming.clear();
    _seen.clear();
    _last.clear();
    _room = null;
  }

  CallExpression? accept({
    required String call,
    required String sender,
    required String metadata,
    required List<int> packet,
    required int now,
  }) {
    if (call != _room) {
      clear();
      _room = call;
    }
    _incoming.removeWhere((_, value) => now - value.created > 5000);
    _seen.removeWhere((_, value) => now - value > 60000);
    if (packet.length > 12288 ||
        metadata.length > 512 ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(sender)) {
      return null;
    }
    try {
      final caps = jsonDecode(metadata),
          value = jsonDecode(utf8.decode(packet));
      if (caps is! Map ||
          caps.length != 4 ||
          caps['v'] != 1 ||
          caps['call'] != call ||
          caps['react'] is! bool ||
          caps['sound'] is! bool ||
          value is! Map ||
          value.length != 11 ||
          value['v'] != 1 ||
          value['call'] != call ||
          value['id'] is! String ||
          !RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(value['id']) ||
          !['emoji', 'custom', 'sound'].contains(value['kind']) ||
          value['value'] is! String ||
          value['mime'] is! String ||
          value['sha'] is! String ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(value['sha']) ||
          value['total'] is! int ||
          value['total'] < 0 ||
          value['total'] > callExpressionLimit ||
          value['count'] is! int ||
          value['count'] != math.max(1, (value['total'] + 8191) ~/ 8192) ||
          value['index'] is! int ||
          value['index'] < 0 ||
          value['index'] >= value['count'] ||
          value['data'] is! String ||
          value['data'].length > 10924) {
        return null;
      }
      final sound = value['kind'] == 'sound', emoji = value['kind'] == 'emoji';
      if ((sound ? caps['sound'] : caps['react']) != true ||
          emoji &&
              (!callReactionEmoji.contains(value['value']) ||
                  value['total'] != 0 ||
                  value['mime'] != '') ||
          !emoji &&
              (value['value'] != '' ||
                  value['total'] < 1 ||
                  !(sound
                          ? [
                              'audio/wav',
                              'audio/mpeg',
                              'audio/mp4',
                              'audio/ogg',
                            ]
                          : [
                              'image/png',
                              'image/jpeg',
                              'image/webp',
                              'image/gif',
                            ])
                      .contains(value['mime']))) {
        return null;
      }
      final id = '$sender:${value['id']}',
          category = '$sender:${sound ? 'sound' : 'react'}';
      final part = base64Decode(value['data']);
      if (part.length != math.min(8192, value['total'] - value['index'] * 8192)) {
        return null;
      }
      if (value['index'] == 0) {
        if (_seen.containsKey(id) ||
            _seen.length >= 512 ||
            _incoming.length >= 8 ||
            now - (_last[category] ?? -100000) < (sound ? 5000 : 800)) {
          return null;
        }
        _last[category] = now;
        _seen[id] = now;
        _incoming.removeWhere((key, _) => key.startsWith('$sender:'));
        _incoming[id] = _IncomingExpression(
          Map<String, dynamic>.from(value),
          now,
        );
      }
      final pending = _incoming[id];
      if (pending == null ||
          pending.next != value['index'] ||
          [
            'kind',
            'mime',
            'total',
            'count',
            'sha',
            'value',
          ].any((key) => pending.header[key] != value[key])) {
        return null;
      }
      pending.next++;
      pending.data.add(part);
      if (pending.next != value['count']) return null;
      _incoming.remove(id);
      final result = pending.data.takeBytes();
      if (result.length != value['total'] ||
          sha256.convert(result).toString() != value['sha']) {
        return null;
      }
      return CallExpression(
        id: value['id'],
        sender: sender,
        kind: value['kind'],
        value: value['value'],
        mime: value['mime'],
        bytes: emoji ? null : result,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Two tiny original PCM sounds; no network assets or continuously running audio.
Uint8List builtInCallSound({bool pop = false}) {
  const rate = 8000;
  final samples = pop ? 1000 : 2400;
  final result = Uint8List(44 + samples * 2),
      data = ByteData.sublistView(result);
  result.setRange(0, 4, ascii.encode('RIFF'));
  data.setUint32(4, result.length - 8, Endian.little);
  result.setRange(8, 16, ascii.encode('WAVEfmt '));
  data.setUint32(16, 16, Endian.little);
  data.setUint16(20, 1, Endian.little);
  data.setUint16(22, 1, Endian.little);
  data.setUint32(24, rate, Endian.little);
  data.setUint32(28, rate * 2, Endian.little);
  data.setUint16(32, 2, Endian.little);
  data.setUint16(34, 16, Endian.little);
  result.setRange(36, 40, ascii.encode('data'));
  data.setUint32(40, samples * 2, Endian.little);
  for (var i = 0; i < samples; i++) {
    final frequency = pop
        ? 600 - i * .35
        : i < 1200
        ? 659.25
        : 880.0;
    data.setInt16(
      44 + i * 2,
      (math.sin(2 * math.pi * frequency * i / rate) * 5000 * (1 - i / samples))
          .round(),
      Endian.little,
    );
  }
  return result;
}
