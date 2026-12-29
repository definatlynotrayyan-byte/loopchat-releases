import 'dart:convert';
import 'dart:typed_data';
import 'package:cryptography/cryptography.dart';
import 'package:crypto/crypto.dart' as hash;

/// Secret material is carried only inside the signed recipient-encrypted
/// message and local encrypted vault. The file server never receives it.
class FileAttachment {
  static const chunkSize = 65536;
  final String id, name, sha256, key, nonce;
  final int bytes;
  FileAttachment({
    required this.id,
    required this.name,
    required this.bytes,
    required this.sha256,
    required this.key,
    required this.nonce,
  });
  int get chunks => (bytes + chunkSize - 1) ~/ chunkSize;
  bool get audioCandidate =>
      !executable &&
      {
        'm4a',
        'aac',
        'ogg',
        'opus',
        'mp3',
        'wav',
      }.contains(name.split('.').last.toLowerCase());
  bool get voiceRecording =>
      audioCandidate && name.toLowerCase() == 'voice note.m4a';
  bool get videoCandidate =>
      !executable &&
      {
        'mp4',
        'm4v',
        'mov',
        'webm',
        'mkv',
        'avi',
        '3gp',
        '3g2',
      }.contains(name.split('.').last.toLowerCase());
  bool get mediaCandidate => audioCandidate || videoCandidate;
  bool get imageCandidate =>
      !executable &&
      {
        'png',
        'jpg',
        'jpeg',
        'jfif',
        'webp',
        'gif',
        'bmp',
      }.contains(name.split('.').last.toLowerCase());
  bool get executable => RegExp(
    r'\.(apk|exe|msi|bat|cmd|ps1|sh|com|scr|jar)$',
    caseSensitive: false,
  ).hasMatch(name);
  Map<String, dynamic> toJson() => {
    'v': 1,
    'id': id,
    'name': name,
    'bytes': bytes,
    'sha256': sha256,
    'key': key,
    'nonce': nonce,
  };
  String get fingerprint =>
      hash.sha256.convert(utf8.encode(jsonEncode(toJson()))).toString();
  factory FileAttachment.fromJson(dynamic input) {
    if (input is! Map ||
        input.length != 7 ||
        input['v'] != 1 ||
        input['id'] is! String ||
        !RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(input['id']) ||
        input['name'] is! String ||
        !safeAttachmentName(input['name']) ||
        input['bytes'] is! int ||
        input['bytes'] < 1 ||
        input['bytes'] > chunkSize * 0xffffffff ||
        input['sha256'] is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(input['sha256']) ||
        input['key'] is! String ||
        !RegExp(r'^[A-Za-z0-9+/]{43}=$').hasMatch(input['key']) ||
        input['nonce'] is! String ||
        !RegExp(r'^[A-Za-z0-9+/]{11}=$').hasMatch(input['nonce'])) {
      throw const FormatException('Invalid encrypted file manifest');
    }
    if (base64Decode(input['key']).length != 32 ||
        base64Decode(input['nonce']).length != 8) {
      throw const FormatException('Invalid attachment keys');
    }
    return FileAttachment(
      id: input['id'],
      name: input['name'],
      bytes: input['bytes'],
      sha256: input['sha256'],
      key: input['key'],
      nonce: input['nonce'],
    );
  }
  int chunkLength(int index) {
    if (index < 0 || index >= chunks) {
      throw const FormatException('Invalid file chunk');
    }
    return index == chunks - 1 ? bytes - index * chunkSize : chunkSize;
  }

  List<int> _nonce(int index) {
    chunkLength(index);
    final output = Uint8List(12)..setRange(0, 8, base64Decode(nonce));
    ByteData.sublistView(output).setUint32(8, index);
    return output;
  }

  List<int> _aad(int index) =>
      utf8.encode('LoopChat file v1:$id:$bytes:$index:${chunkLength(index)}');
  Future<List<int>> encrypt(int index, List<int> plaintext) async {
    if (plaintext.length != chunkLength(index)) {
      throw const FormatException('File chunk length mismatch');
    }
    final box = await AesGcm.with256bits().encrypt(
      plaintext,
      secretKey: SecretKey(base64Decode(key)),
      nonce: _nonce(index),
      aad: _aad(index),
    );
    return [...box.cipherText, ...box.mac.bytes];
  }

  Future<List<int>> decrypt(int index, List<int> encrypted) async {
    if (encrypted.length != chunkLength(index) + 16) {
      throw const FormatException('Encrypted chunk length mismatch');
    }
    return AesGcm.with256bits().decrypt(
      SecretBox(
        encrypted.sublist(0, encrypted.length - 16),
        nonce: _nonce(index),
        mac: Mac(encrypted.sublist(encrypted.length - 16)),
      ),
      secretKey: SecretKey(base64Decode(key)),
      aad: _aad(index),
    );
  }
}

bool safeAttachmentName(String name) =>
    name.isNotEmpty &&
    name.length <= 128 &&
    name != '.' &&
    name != '..' &&
    !RegExp(
      r'^(CON|PRN|AUX|NUL|CONIN\$|CONOUT\$|COM[1-9¹²³]|LPT[1-9¹²³]) *(?:\.|$)',
      caseSensitive: false,
    ).hasMatch(name) &&
    !name.endsWith('.') &&
    !name.endsWith(' ') &&
    !name.contains(
      RegExp(r'[<>:"/\\|?*\u0000-\u001f\u007f-\u009f\u061c\u200e\u200f\u2028-\u2029\u202a-\u202e\u2066-\u2069]'),
    );

String fileSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KiB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MiB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GiB';
}
