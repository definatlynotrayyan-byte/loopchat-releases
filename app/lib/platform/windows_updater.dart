import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import '../core/android_release.dart';
import '../core/windows_release.dart';
import 'android_update.dart';
import 'windows_update.dart';

/// Downloads the signed Windows payload and BOTH sidecars as one operation.
/// The existing helper independently verifies them before replacing binaries.
class WindowsUpdater extends ChangeNotifier {
  final UpdateBytes fetch;
  final UpdateDownload download;
  final Future<Directory> Function() directory;
  final Future<String> Function() pinnedKey, currentVersion;
  final Future<void> Function(String, Future<void> Function()) apply;
  WindowsUpdater({
    UpdateBytes? fetch,
    UpdateDownload? download,
    Future<Directory> Function()? directory,
    Future<String> Function()? pinnedKey,
    Future<String> Function()? currentVersion,
    Future<void> Function(String, Future<void> Function())? apply,
  }) : fetch = fetch ?? AndroidUpdater.fetchBytes,
       download = download ?? AndroidUpdater.downloadArtifact,
       directory =
           directory ??
           (() async => Directory(
             '${(await getTemporaryDirectory()).path}/loopchat-windows-updates',
           )),
       pinnedKey =
           pinnedKey ??
           (() => rootBundle.loadString('assets/update-public.xml')),
       currentVersion =
           currentVersion ??
           (() async => (await const MethodChannel(
             'dev.loopchat/capabilities',
           ).invokeMethod<String>('appVersion'))!),
       apply = apply ?? ((path, save) => prepareWindowsUpdate(path, save));

  WindowsRelease? release;
  File? readyFile;
  bool busy = false, installing = false, _disposed = false;
  double? progress;
  String status = 'Checks automatically while LoopChat is open and online.';
  Timer? _timer;
  DateTime? _attempted;
  bool get ready => readyFile != null && release != null;
  void _changed() {
    if (!_disposed) notifyListeners();
  }

  void start() {
    unawaited(check());
    _timer ??= Timer.periodic(
      const Duration(hours: 6),
      (_) => unawaited(check()),
    );
  }

  void resumed() {
    if (_attempted == null ||
        DateTime.now().difference(_attempted!) >= const Duration(minutes: 15)) {
      unawaited(check());
    }
  }

  Future<void> check() async {
    if (_disposed || busy || installing) return;
    busy = true;
    _attempted = DateTime.now();
    status = 'Checking for updates…';
    _changed();
    try {
      final key = await pinnedKey();
      // The existing signed stable index identifies the release for both OSes.
      final raw = await fetch(Uri.parse(androidUpdateFeed), 16384);
      final signature = await fetch(Uri.parse('$androidUpdateFeed.sig'), 1024);
      final index = AndroidRelease.verify(
        raw,
        base64Decode(utf8.decode(signature).trim()),
        key,
      );
      final base = Uri.parse(
        'https://github.com/$releaseRepository/releases/download/v${index.version}/LoopChat-${index.version}-windows-x64.zip',
      );
      final manifest = await fetch(Uri.parse('$base.update.json'), 4096);
      final sig = await fetch(Uri.parse('$base.update.json.sig'), 1024);
      final next = WindowsRelease.verify(
        manifest,
        base64Decode(utf8.decode(sig).trim()),
        key,
      );
      if (next.version != index.version || next.build != index.build) {
        throw const FormatException('Release indexes do not match');
      }
      if (!next.newerThan(await currentVersion())) {
        release = null;
        readyFile = null;
        status = 'No newer stable update is available.';
        return;
      }
      final dir = await directory();
      if (_disposed) return;
      await dir.create(recursive: true);
      final target = File('${dir.path}/${next.file}');
      if (!await _valid(target, next)) {
        status = 'Downloading LoopChat ${next.version}…';
        _changed();
        final part = File('${target.path}.part');
        final clock = Stopwatch()..start();
        try {
          await download(next.url, part, next.bytes, (received) {
            if (clock.elapsedMilliseconds >= 100 || received == next.bytes) {
              progress = received / next.bytes;
              clock.reset();
              _changed();
            }
          });
          if (!await _valid(part, next)) {
            throw const FormatException('Download integrity check failed');
          }
          if (_disposed) return;
          if (await target.exists()) await target.delete();
          await part.rename(target.path);
        } finally {
          if (await part.exists()) await part.delete();
        }
      }
      if (_disposed) return;
      await File(
        '${target.path}.update.json',
      ).writeAsBytes(manifest, flush: true);
      await File(
        '${target.path}.update.json.sig',
      ).writeAsBytes(sig, flush: true);
      release = next;
      readyFile = target;
      status =
          'LoopChat ${next.version} is ready. Update restarts the app and keeps your account and chats.';
      // Only obsolete files owned by this updater's private cache are removed.
      await for (final file in dir.list(followLinks: false)) {
        final name = file.uri.pathSegments.last;
        if (file is File &&
            !name.startsWith(next.file) &&
            RegExp(
              r'^LoopChat-\d{1,3}\.\d{1,3}\.\d{1,3}-windows-x64\.zip(\.part|\.update\.json(\.sig)?)?$',
            ).hasMatch(name)) {
          try {
            await file.delete();
          } on FileSystemException {
            /* Retry later. */
          }
        }
      }
    } catch (error) {
      status = error is FormatException
          ? 'The update failed its security checks. Your current app is unchanged.'
          : 'Couldn’t download updates. Check your internet and try again.';
    } finally {
      busy = false;
      progress = null;
      _changed();
    }
  }

  static Future<bool> _valid(File file, WindowsRelease next) async =>
      await file.exists() &&
      await file.length() == next.bytes &&
      (await sha256.bind(file.openRead()).first).toString() == next.sha256;

  Future<void> install(Future<void> Function() saveAndExit) async {
    if (_disposed || busy || installing || !ready) return;
    installing = true;
    _changed();
    try {
      final raw = await File('${readyFile!.path}.update.json').readAsBytes();
      final sig = base64Decode(
        (await File(
          '${readyFile!.path}.update.json.sig',
        ).readAsString()).trim(),
      );
      final next = WindowsRelease.verify(raw, sig, await pinnedKey());
      if (next.file != release!.file ||
          !next.newerThan(await currentVersion()) ||
          !await _valid(readyFile!, next)) {
        throw const FormatException('Update changed after download');
      }
      status = 'Verifying and preparing the update…';
      _changed();
      await apply(readyFile!.path, saveAndExit);
    } catch (error) {
      status = 'Couldn’t install the update: $error';
    } finally {
      installing = false;
      _changed();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    super.dispose();
  }
}
