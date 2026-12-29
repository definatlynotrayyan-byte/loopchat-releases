import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Read installed package metadata, never a release name copied into UI text.
Future<String> installedAppVersion() async {
  if (defaultTargetPlatform == TargetPlatform.android) {
    final info = await const MethodChannel(
      'dev.loopchat/updates',
    ).invokeMapMethod<String, dynamic>('info');
    final name = info?['version'], code = info?['versionCode'];
    if (name is String && name.isNotEmpty && code is int && code > 0) {
      return '$name+${code % 1000}';
    }
  } else {
    final version = await const MethodChannel(
      'dev.loopchat/capabilities',
    ).invokeMethod<String>('appVersion');
    if (version != null && version.isNotEmpty) return version;
  }
  throw const FormatException('Installed version unavailable');
}
