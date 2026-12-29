import 'package:flutter_secure_storage/flutter_secure_storage.dart';

// Use the local macOS login Keychain without requiring a paid sharing
// provisioning profile. iOS, Android, Windows and Linux keep their defaults.
// No cloud Keychain synchronisation or plaintext fallback is enabled.
const loopSecureStorage = FlutterSecureStorage(
  mOptions: MacOsOptions(usesDataProtectionKeychain: false),
);
