import 'dart:io';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

/// First normal launch creates a per-user shortcut. An intentionally deleted
/// icon is not recreated every time the app opens. Updates keep the same target.
class WindowsDesktopShortcut {
  static const channel = MethodChannel('dev.loopchat/sharing');
  final Future<Directory> Function() support;
  final String executable;
  WindowsDesktopShortcut({
    Future<Directory> Function()? support,
    String? executable,
  }) : support = support ?? getApplicationSupportDirectory,
       executable = executable ?? Platform.resolvedExecutable;

  Future<void> ensure({bool requested = false}) async {
    if (!Platform.isWindows) return;
    final directory = await support();
    final marker = File(
      '${directory.path}${Platform.pathSeparator}desktop-shortcut-v1',
    );
    final marked = await marker.exists();
    if (!requested && marked && await marker.readAsString() == executable) {
      return;
    }
    // A newly extracted update can live in a different folder. Repair an
    // existing icon once, while preserving an intentionally deleted icon.
    final saved = await channel.invokeMethod<bool>(
      !requested && marked ? 'repairDesktopShortcut' : 'ensureDesktopShortcut',
    );
    if (saved != true) {
      throw StateError(
        'Windows could not create the LoopChat desktop shortcut.',
      );
    }
    await directory.create(recursive: true);
    await marker.writeAsString(executable, flush: true);
  }
}
