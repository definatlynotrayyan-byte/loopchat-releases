import 'dart:convert';
import 'dart:io';
import '../platform/windows_update.dart';

/// Native update-handshake fixture. Only accepts a marked disposable install;
/// its child runs the existing synthetic renderer, never the user's account.
Future<void> runUpdateCheck(
  String target,
  String archive,
  String output,
) async {
  final install = Directory(target).absolute;
  final root = install.parent;
  final marker = File('${root.path}/ISOLATED_UPDATE_CHECK');
  if (install.uri.pathSegments.where((v) => v.isNotEmpty).last != 'app' ||
      !RegExp(
        r'^update-handoff-[a-f0-9]{32}$',
      ).hasMatch(root.uri.pathSegments.where((v) => v.isNotEmpty).last) ||
      !await marker.exists() ||
      await marker.readAsString() != 'synthetic-only' ||
      File(output).absolute.parent.path != root.path) {
    throw StateError('A marked isolated update fixture is required.');
  }
  final child = await Process.start('${install.path}/loopchat.exe', [
    '--design-check',
    '${root.path}/synthetic-history',
  ], workingDirectory: install.path);
  child.stdout.drain<void>();
  child.stderr.drain<void>();
  try {
    await prepareWindowsUpdate(
      archive,
      () async {
        await File(output).writeAsString(
          jsonEncode({
            'verifiedReadyHandshake': true,
            'userAccountAccessed': false,
            'parentExitsBeforeReplacement': true,
          }),
          flush: true,
        );
        child.kill();
        // Verifies that the real helper survives the Flutter parent's exit.
        exit(0);
      },
      installDirectory: install,
      supportDirectory: root,
      waitForProcessId: child.pid,
      noLaunch: true,
    );
  } catch (error) {
    await File(output).writeAsString(
      jsonEncode({'error': error.toString(), 'userAccountAccessed': false}),
    );
    child.kill();
    exit(1);
  }
}
