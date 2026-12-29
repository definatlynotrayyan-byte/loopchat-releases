import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:basic_utils/basic_utils.dart';
import 'package:crypto/crypto.dart';

Uint8List randomBytes(int length) {
  final random = Random.secure();
  return Uint8List.fromList(List.generate(length, (_) => random.nextInt(256)));
}

String randomId() => base64Url.encode(randomBytes(18)).replaceAll('=', '');

Uint8List certificateDer(String pem) {
  if (pem.length > 8192 || !pem.startsWith('-----BEGIN CERTIFICATE-----')) {
    throw const FormatException('Invalid identity certificate');
  }
  final encoded = pem
      .replaceAll('-----BEGIN CERTIFICATE-----', '')
      .replaceAll('-----END CERTIFICATE-----', '')
      .replaceAll(RegExp(r'\s'), '');
  final der = base64.decode(encoded);
  if (der.length < 128 || der.length > 4096) {
    throw const FormatException('Certificate size');
  }
  return der;
}

String certificateId(String pem) =>
    sha256.convert(certificateDer(pem)).toString();

class DeviceIdentity {
  final String certificate;
  final String privateKey;
  // The certificate is immutable. History scans must not repeatedly decode
  // and hash it; retain the exact validated fingerprint, never a mutable alias.
  late final String _id = certificateId(certificate);
  String get id => _id;
  DeviceIdentity(this.certificate, this.privateKey);

  /// Called in a worker isolate; uses library primitives, no custom algorithm.
  static DeviceIdentity generate() {
    final pair = CryptoUtils.generateRSAKeyPair(keySize: 2048);
    final privateKey = pair.privateKey as RSAPrivateKey;
    final publicKey = pair.publicKey as RSAPublicKey;
    final attributes = {'CN': 'loopchat.local', 'O': 'LoopChat'};
    final csr = X509Utils.generateRsaCsrPem(attributes, privateKey, publicKey);
    final cert = X509Utils.generateSelfSignedCertificate(
      privateKey,
      csr,
      3650,
      sans: ['loopchat.local', 'localhost'],
      cA: true,
      extKeyUsage: [ExtendedKeyUsage.SERVER_AUTH, ExtendedKeyUsage.CLIENT_AUTH],
      serialNumber: BigInt.parse(
        randomBytes(16).map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
        radix: 16,
      ).toString(),
      notBefore: DateTime.now().toUtc().subtract(const Duration(days: 1)),
    );
    return DeviceIdentity(
      cert,
      CryptoUtils.encodeRSAPrivateKeyToPem(privateKey),
    );
  }

  SecurityContext contextFor(String remoteCertificate) {
    final context = SecurityContext(withTrustedRoots: false)
      ..minimumTlsProtocolVersion = TlsProtocolVersion.tls1_3;
    context.useCertificateChainBytes(utf8.encode(certificate));
    context.usePrivateKeyBytes(utf8.encode(privateKey));
    context.setTrustedCertificatesBytes(utf8.encode(remoteCertificate));
    return context;
  }

  Map<String, dynamic> toJson() => {
    'certificate': certificate,
    'privateKey': privateKey,
  };
  factory DeviceIdentity.fromJson(Map<String, dynamic> json) => DeviceIdentity(
    json['certificate'] as String,
    json['privateKey'] as String,
  );
}

/// Bind both certificate identities and fresh rendezvous nonces. Comparing this
/// code in person/out of band is mandatory for first-contact MITM protection.
String verificationCode(String a, String nonceA, String b, String nonceB) {
  final identities = ['$a:$nonceA', '$b:$nonceB']..sort();
  final digest = sha256
      .convert(
        utf8.encode('LoopChat verification v3\n${identities.join('\n')}'),
      )
      .toString()
      .substring(0, 12)
      .toUpperCase();
  return '${digest.substring(0, 4)} ${digest.substring(4, 8)} ${digest.substring(8, 12)}';
}
