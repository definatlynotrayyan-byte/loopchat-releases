import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/platform/windows_update.dart';

void main() {
  final root = Directory.current.parent;
  final previousPath =
      Platform.environment['LOOPCHAT_UPDATE_PREVIOUS'] ??
      '${root.path}/dist/.loopchat-previous-4a75aa9d372d4e7cba1ba9357f472585';
  final archivePath =
      Platform.environment['LOOPCHAT_UPDATE_ARCHIVE'] ??
      '${root.path}/dist/LoopChat-0.25.5-windows-x64.zip';
  test(
    'REAL Windows child process: signed helper launches through Dart with spaces',
    () async {
      if (!Platform.isWindows) return;
      final check = await Directory(
        '${root.path}/.tools',
      ).createTemp('update launch test ');
      final previous = Directory(previousPath);
      final install = Directory('${check.path}/app');
      if (!await install.exists()) {
        final copied = await Process.run(
          'powershell.exe',
          [
            '-NoProfile',
            '-NonInteractive',
            '-Command',
            r'Copy-Item -LiteralPath $env:LOOP_COPY_SOURCE -Destination $env:LOOP_COPY_DEST -Recurse',
          ],
          environment: {
            'LOOP_COPY_SOURCE': previous.path,
            'LOOP_COPY_DEST': install.path,
          },
        );
        expect(copied.exitCode, 0, reason: copied.stderr.toString());
      }
      final status = File('${check.path}/status.json');
      if (await status.exists()) await status.delete();
      await launchWindowsUpdateHelper([
        '-NoProfile',
        '-NonInteractive',
        '-ExecutionPolicy',
        'RemoteSigned',
        '-WindowStyle',
        'Hidden',
        '-File',
        '${install.path}/Apply-WindowsUpdate.ps1',
        '-Archive',
        archivePath,
        '-InstallDirectory',
        install.path,
        '-ReadyFile',
        status.path,
        '-NoLaunch',
      ], workingDirectory: check.path);
      final clock = Stopwatch()..start();
      while (clock.elapsed < const Duration(seconds: 40)) {
        if (await status.exists()) {
          final data = jsonDecode(await status.readAsString());
          expect(data['status'], 'complete', reason: data.toString());
          return;
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      fail('Detached helper wrote no status');
    },
    timeout: const Timeout(Duration(seconds: 50)),
    skip:
        !Platform.isWindows ||
            !Directory(previousPath).existsSync() ||
            !File(archivePath).existsSync()
        ? 'Requires Windows and explicit older-install/signed-release fixtures.'
        : false,
  );
}
