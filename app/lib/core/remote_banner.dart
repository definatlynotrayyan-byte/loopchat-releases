import 'file_attachment.dart';

/// A small secret manifest; originals are never embedded in the account vault.
/// This must be sent only in recipient-encrypted profiles, never public metadata.
class RemoteBanner {
  static const maxBytes = 20 * 1024 * 1024;
  final String owner, mime;
  final FileAttachment file;
  const RemoteBanner(this.owner, this.mime, this.file);
  Map<String, dynamic> toJson() => {
    'v': 1,
    'owner': owner,
    'mime': mime,
    'file': file.toJson(),
  };
  factory RemoteBanner.fromJson(dynamic value) {
    if (value is! Map ||
        value.length != 4 ||
        value['v'] != 1 ||
        value['owner'] is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(value['owner']) ||
        ![
          'image/jpeg',
          'image/png',
          'image/webp',
          'image/gif',
        ].contains(value['mime'])) {
      throw const FormatException('Invalid remote banner');
    }
    final file = FileAttachment.fromJson(value['file']);
    if (file.bytes > maxBytes) {
      throw const FormatException('Banner exceeds 20 MiB');
    }
    return RemoteBanner(value['owner'], value['mime'], file);
  }
}
