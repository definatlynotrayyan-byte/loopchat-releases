import 'dart:convert';
import 'dart:io';

String get uiFont {
  if (Platform.isWindows) return 'C:/Windows/Fonts/segoeui.ttf';
  if (Platform.isMacOS) return '/System/Library/Fonts/Supplemental/Arial.ttf';
  return '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf';
}

String get iconsFont {
  final config = File('.dart_tool/package_config.json').absolute;
  final packages = jsonDecode(config.readAsStringSync())['packages'] as List;
  final flutter = packages.singleWhere((p) => p['name'] == 'flutter');
  final sdk = Directory.fromUri(config.uri.resolve(flutter['rootUri'] as String)).uri;
  return sdk.resolve('../../bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf').toFilePath();
}
