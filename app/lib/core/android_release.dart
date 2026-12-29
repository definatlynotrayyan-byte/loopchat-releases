import 'dart:convert';
import 'dart:typed_data';
import 'package:basic_utils/basic_utils.dart';

const releaseRepository = 'definatlynotrayyan-byte/loopchat-releases';
const androidUpdateFeed =
    'https://github.com/$releaseRepository/releases/latest/download/android-update.json';

bool safeReleaseUrl(Uri uri) =>
    uri.scheme == 'https' &&
    uri.host == 'github.com' &&
    uri.port == 443 &&
    uri.userInfo.isEmpty &&
    !uri.hasQuery &&
    !uri.hasFragment &&
    uri.path.startsWith('/$releaseRepository/releases/download/') &&
    !uri.pathSegments.any(
      (s) => s == '.' || s == '..' || s.contains('/') || s.contains('\\'),
    );

class AndroidArtifact {
  final String abi, file, sha256;
  final Uri url;
  final int bytes, versionCode;
  AndroidArtifact(
    this.abi,
    this.file,
    this.sha256,
    this.url,
    this.bytes,
    this.versionCode,
  );
  factory AndroidArtifact.fromJson(
    String abi,
    dynamic j,
    String version,
    int build,
  ) {
    final offset = {'armeabi-v7a': 1000, 'arm64-v8a': 2000}[abi];
    if (offset == null ||
        j is! Map ||
        j.length != 5 ||
        j['file'] != 'LoopChat-$version-$abi-release.apk' ||
        j['sha256'] is! String ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(j['sha256']) ||
        j['bytes'] is! int ||
        j['bytes'] < 1024 ||
        j['bytes'] > 64 * 1024 * 1024 ||
        j['versionCode'] != offset + build ||
        j['url'] is! String ||
        j['url'].length > 2048) {
      throw const FormatException('Invalid Android release');
    }
    final uri = Uri.parse(j['url']);
    if (!safeReleaseUrl(uri) ||
        uri.pathSegments.last != j['file'] ||
        uri.path !=
            '/$releaseRepository/releases/download/v$version/${j['file']}') {
      throw const FormatException('Untrusted update address');
    }
    return AndroidArtifact(
      abi,
      j['file'],
      j['sha256'],
      uri,
      j['bytes'],
      j['versionCode'],
    );
  }
}

class AndroidRelease {
  final String version;
  final int build;
  final Map<String, AndroidArtifact> artifacts;
  AndroidRelease._(this.version, this.build, this.artifacts);
  static AndroidRelease verify(
    Uint8List bytes,
    Uint8List signature,
    String publicXml,
  ) {
    verifyReleaseSignature(bytes, signature, publicXml);
    final j = jsonDecode(utf8.decode(bytes));
    if (j is! Map ||
        j.length != 4 ||
        j['product'] != 'LoopChatAndroid' ||
        j['version'] is! String ||
        !RegExp(
          r'^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$',
        ).hasMatch(j['version']) ||
        j['build'] is! int ||
        j['build'] < 1 ||
        j['build'] >= 1000 ||
        j['artifacts'] is! Map ||
        j['artifacts'].length != 2) {
      throw const FormatException('Invalid Android release manifest');
    }
    final artifacts = <String, AndroidArtifact>{};
    for (final abi in ['armeabi-v7a', 'arm64-v8a']) {
      artifacts[abi] = AndroidArtifact.fromJson(
        abi,
        j['artifacts'][abi],
        j['version'],
        j['build'],
      );
    }
    return AndroidRelease._(
      j['version'],
      j['build'],
      Map.unmodifiable(artifacts),
    );
  }
}

/// Shared publisher key; verification always precedes interpretation of metadata.
void verifyReleaseSignature(
  Uint8List bytes,
  Uint8List signature,
  String publicXml,
) {
  if (bytes.length > 16384 || signature.length != 384) {
    throw const FormatException('Invalid update signature');
  }
  final modulusText = RegExp(
    r'<Modulus>([A-Za-z0-9+/=]+)</Modulus>',
  ).firstMatch(publicXml)?.group(1);
  final exponentText = RegExp(
    r'<Exponent>([A-Za-z0-9+/=]+)</Exponent>',
  ).firstMatch(publicXml)?.group(1);
  if (modulusText == null || exponentText == null) {
    throw const FormatException('Invalid pinned update key');
  }
  BigInt integer(String encoded) => base64Decode(
    encoded,
  ).fold(BigInt.zero, (n, b) => (n << 8) | BigInt.from(b));
  final key = RSAPublicKey(integer(modulusText), integer(exponentText));
  if (!CryptoUtils.rsaVerify(key, bytes, signature)) {
    throw const FormatException('Update signature rejected');
  }
}
