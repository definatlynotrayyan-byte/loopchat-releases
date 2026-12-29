import 'dart:convert';
import 'dart:typed_data';
import 'android_release.dart';

class WindowsRelease {
  final String version, file, sha256;
  final int build, bytes;
  WindowsRelease._(
    this.version,
    this.build,
    this.file,
    this.bytes,
    this.sha256,
  );

  Uri get url => Uri.parse(
    'https://github.com/$releaseRepository/releases/download/v$version/$file',
  );

  static WindowsRelease verify(Uint8List raw, Uint8List signature, String key) {
    if (raw.length > 4096) throw const FormatException('Oversized update');
    verifyReleaseSignature(raw, signature, key);
    final j = jsonDecode(utf8.decode(raw));
    if (j is! Map ||
        j.length != 6 ||
        j['product'] != 'LoopChat' ||
        j['version'] is! String ||
        !RegExp(
          r'^\d{1,3}\.\d{1,3}\.\d{1,3}(-dev\.\d{1,4})?$',
        ).hasMatch(j['version']) ||
        j['file'] != 'LoopChat-${j['version']}-windows-x64.zip' ||
        j['build'] is! int ||
        j['build'] < 1 ||
        j['build'] >= 1000 ||
        j['bytes'] is! int ||
        j['bytes'] < 1024 ||
        j['bytes'] > 128 * 1024 * 1024 ||
        j['sha256'] is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(j['sha256'])) {
      throw const FormatException('Invalid Windows release manifest');
    }
    return WindowsRelease._(
      j['version'],
      j['build'],
      j['file'],
      j['bytes'],
      j['sha256'],
    );
  }

  bool newerThan(String installed) {
    final current = RegExp(
      r'^(\d{1,3})\.(\d{1,3})\.(\d{1,3})(?:-dev\.\d{1,4})?\+(\d+)$',
    ).firstMatch(installed);
    if (current == null) {
      throw const FormatException('Unknown installed version');
    }
    final next = version.split('-').first.split('.').map(int.parse).toList();
    for (var i = 0; i < 3; i++) {
      final compare = next[i].compareTo(int.parse(current.group(i + 1)!));
      if (compare != 0) {
        return compare > 0 && build > int.parse(current.group(4)!);
      }
    }
    return build > int.parse(current.group(4)!);
  }
}
