import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';
import '../core/identity.dart';

// Compiled trust anchors for executable updater code and its publisher key.
// package.py refuses to ship a helper that differs from these exact bytes.
const trustedWindowsHelperSha256 =
    '994d63512de33935438eff0a13414c2533d08031b2e161f9e636e39ec145b656';
const trustedWindowsKeySha256 =
    'a56de5f59d6b0bdd3db7ef6be208beb8a855d80a8c85578e853c864570806db6';

Future<File> stageWindowsUpdateHelper(
  Directory install,
  Directory support,
) async {
  final helper = File('${install.path}/Apply-WindowsUpdate.ps1');
  final key = File('${install.path}/windows-update-public.xml');
  if (!await helper.exists() || !await key.exists()) {
    throw StateError(
      'This build has no bundled updater. Extract the entire Windows ZIP.',
    );
  }
  if (await helper.length() > 32768 || await key.length() > 4096) {
    throw StateError('The bundled updater failed its integrity check.');
  }
  final script = await helper.readAsBytes(),
      publicKey = await key.readAsBytes();
  if (sha256.convert(script).toString() != trustedWindowsHelperSha256 ||
      sha256.convert(publicKey).toString() != trustedWindowsKeySha256) {
    throw StateError('The bundled updater failed its integrity check.');
  }
  await support.create(recursive: true);
  // Explorer propagates an Internet Zone marker to extracted scripts. Execute
  // only code matching our compiled hash, from a fresh app-owned local copy.
  // RemoteSigned and machine/group execution policies remain enforced.
  final local = await support.createTemp('loopchat-update-code-');
  final staged = File('${local.path}/Apply-WindowsUpdate.ps1');
  await staged.writeAsBytes(script, flush: true);
  await File(
    '${local.path}/windows-update-public.xml',
  ).writeAsBytes(publicKey, flush: true);
  return staged;
}

/// Flutter/PowerShell 7 can pass a PSModulePath that loads incompatible cmdlets
/// in Windows PowerShell 5.1. Use that host's own built-in module directory.
Future<Process> launchWindowsUpdateHelper(
  List<String> arguments, {
  required String workingDirectory,
}) async {
  final windows = Platform.environment['SystemRoot'];
  if (windows == null || windows.isEmpty) {
    throw StateError('Windows system directory is unavailable.');
  }
  final host = '$windows\\System32\\WindowsPowerShell\\v1.0';
  final process = await Process.start(
    '$host\\powershell.exe',
    arguments,
    workingDirectory: workingDirectory,
    environment: {'PSModulePath': '$host\\Modules'},
    // Windows PowerShell needs valid standard handles even when hidden. A
    // fully detached process can exit before executing -File or writing status.
    mode: ProcessStartMode.normal,
  );
  unawaited(process.stdout.drain<void>().catchError((Object _) {}));
  final errorBytes = <int>[];
  final errors = process.stderr
      .listen((bytes) {
        if (errorBytes.length < 4096) {
          errorBytes.addAll(bytes.take(4096 - errorBytes.length));
        }
      })
      .asFuture<void>()
      .catchError((Object _) {});
  unawaited(
    () async {
      final code = await process.exitCode;
      await errors;
      final statusIndex = arguments.indexOf('-ReadyFile');
      if (code != 0 && statusIndex >= 0) {
        final status = File(arguments[statusIndex + 1]);
        if (!await status.exists()) {
          await status.writeAsString(
            jsonEncode({
              'status': 'error',
              'message':
                  'Windows updater could not start ($code). ${utf8.decode(errorBytes, allowMalformed: true)}',
            }),
          );
        }
      }
    }().catchError((Object _) {}),
  );
  return process;
}

/// The bundled helper checks the pinned signature and stages binaries before
/// allowing this app to close. App data and protected account keys are untouched.
Future<void> prepareWindowsUpdate(
  String archive,
  Future<void> Function() onReady, {
  Directory? installDirectory,
  Directory? supportDirectory,
  int? waitForProcessId,
  bool noLaunch = false,
}) async {
  if (!Platform.isWindows) {
    throw UnsupportedError('Use Android’s app update prompt.');
  }
  final install = installDirectory ?? File(Platform.resolvedExecutable).parent;
  final support = supportDirectory ?? await getApplicationSupportDirectory();
  final helper = await stageWindowsUpdateHelper(install, support);
  final status = File(
    '${support.path}${Platform.pathSeparator}loopchat-update-${randomId()}.json',
  );
  await launchWindowsUpdateHelper([
    '-NoProfile',
    '-NonInteractive',
    '-ExecutionPolicy',
    'RemoteSigned',
    '-WindowStyle',
    'Hidden',
    '-File',
    helper.path,
    '-Archive',
    archive,
    '-InstallDirectory',
    install.path,
    '-WaitForProcessId',
    '${waitForProcessId ?? pid}',
    '-ReadyFile',
    status.path,
    if (noLaunch) '-NoLaunch',
  ], workingDirectory: install.parent.path);
  final clock = Stopwatch()..start();
  while (clock.elapsed < const Duration(seconds: 45)) {
    if (await status.exists()) {
      Map<String, dynamic>? result;
      try {
        result =
            jsonDecode(await status.readAsString()) as Map<String, dynamic>;
      } on FormatException {
        /* The helper is writing its small status file. */
      }
      if (result?['status'] == 'error') {
        await status.delete();
        throw StateError(result!['message'] as String);
      }
      if (result?['status'] == 'ready') {
        await onReady();
        return;
      }
    }
    await Future<void>.delayed(const Duration(milliseconds: 150));
  }
  throw StateError(
    'The update could not be verified. LoopChat has stayed open.',
  );
}
