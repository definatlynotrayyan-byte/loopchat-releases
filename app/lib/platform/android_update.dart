import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import '../core/android_release.dart';

abstract interface class AndroidUpdateBridge {
  Future<Map<String, dynamic>> info();
  Future<bool> install(String path);
}

class NativeAndroidUpdateBridge implements AndroidUpdateBridge {
  static const _channel = MethodChannel('dev.loopchat/updates');
  @override
  Future<Map<String, dynamic>> info() async =>
      Map<String, dynamic>.from((await _channel.invokeMapMethod('info'))!);
  @override
  Future<bool> install(String path) async =>
      await _channel.invokeMethod<bool>('install', {'path': path}) ?? false;
}

typedef UpdateBytes = Future<Uint8List> Function(Uri uri, int limit);
typedef UpdateDownload =
    Future<void> Function(
      Uri uri,
      File target,
      int bytes,
      void Function(int) progress,
    );

class AndroidUpdater extends ChangeNotifier {
  final AndroidUpdateBridge bridge;
  final UpdateBytes fetch;
  final UpdateDownload download;
  final Future<Directory> Function() directory;
  final Future<String> Function() pinnedKey;
  AndroidUpdater({
    AndroidUpdateBridge? bridge,
    UpdateBytes? fetch,
    UpdateDownload? download,
    Future<Directory> Function()? directory,
    Future<String> Function()? pinnedKey,
  }) : bridge = bridge ?? NativeAndroidUpdateBridge(),
       fetch = fetch ?? fetchBytes,
       download = download ?? downloadArtifact,
       directory =
           directory ??
           (() async => Directory(
             '${(await getTemporaryDirectory()).path}/loopchat-updates',
           )),
       pinnedKey =
           pinnedKey ??
           (() => rootBundle.loadString('assets/update-public.xml'));
  AndroidRelease? release;
  File? readyFile;
  String status =
      'Updates check automatically when LoopChat is open and online.';
  bool busy = false, installing = false, needsPermission = false;
  String? installedVersion;
  int? installedCode, _requestedInstallCode;
  String get installedLabel =>
      installedVersion ??
      (installedCode == null ? 'Checking…' : 'Build $installedCode');
  double? progress;
  DateTime? _attempted;
  Timer? _timer;
  bool _disposed = false;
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
    if (_requestedInstallCode != null) {
      unawaited(_verifyInstallReturn());
      return;
    }
    if (_attempted == null ||
        DateTime.now().difference(_attempted!) >= const Duration(minutes: 15)) {
      unawaited(check());
    }
  }

  void _rememberInstalled(Map<String, dynamic> info) {
    if (info['versionCode'] case final int code) installedCode = code;
    if (info['version'] case final String name when name.isNotEmpty) {
      installedVersion = name;
    }
  }

  Future<void> _verifyInstallReturn() async {
    if (_disposed || busy || installing) return;
    busy = true;
    _changed();
    try {
      final info = await bridge.info();
      if (_disposed) return;
      _rememberInstalled(info);
      if (installedCode != null && installedCode! >= _requestedInstallCode!) {
        release = null;
        readyFile = null;
        needsPermission = false;
        _requestedInstallCode = null;
        status = 'LoopChat $installedLabel is installed.';
      } else {
        status = needsPermission
            ? 'Allow updates from LoopChat, then tap Update again. Installed: $installedLabel.'
            : 'The update was not completed. Installed: $installedLabel. Tap Update to try again.';
      }
    } catch (_) {
      status =
          'Couldn’t confirm installation. Check now to see your installed version.';
    } finally {
      busy = false;
      _changed();
    }
  }

  Future<void> check({bool manual = false}) async {
    if (_disposed || busy || installing) return;
    _attempted = DateTime.now();
    busy = true;
    progress = null;
    status = 'Checking for updates…';
    _changed();
    try {
      final info = await bridge.info();
      _rememberInstalled(info);
      final currentCode = info['versionCode'];
      final abi = info['abi'];
      if (currentCode is! int || abi is! String) {
        throw const FormatException('Unsupported Android build');
      }
      final uri = Uri.parse(androidUpdateFeed);
      final raw = await fetch(uri, 16384);
      final signatureText = await fetch(
        Uri.parse('$androidUpdateFeed.sig'),
        1024,
      );
      final signature = base64Decode(utf8.decode(signatureText).trim());
      final next = AndroidRelease.verify(raw, signature, await pinnedKey());
      final artifact = next.artifacts[abi];
      if (artifact == null) {
        throw const FormatException('Unsupported Android build');
      }
      if (artifact.versionCode <= currentCode) {
        release = null;
        readyFile = null;
        _requestedInstallCode = null;
        needsPermission = false;
        status = 'LoopChat $installedLabel is up to date.';
        return;
      }
      final dir = await directory();
      if (_disposed) return;
      await dir.create(recursive: true);
      final target = File('${dir.path}/${artifact.file}');
      bool valid = false;
      if (await target.exists() && await target.length() == artifact.bytes) {
        valid =
            (await sha256.bind(target.openRead()).first).toString() ==
            artifact.sha256;
      }
      if (!valid) {
        status = 'Downloading LoopChat ${next.version}…';
        _changed();
        final part = File('${target.path}.part');
        try {
          await download(artifact.url, part, artifact.bytes, (received) {
            if (!_disposed) {
              progress = received / artifact.bytes;
              _changed();
            }
          });
          if (await part.length() != artifact.bytes ||
              (await sha256.bind(part.openRead()).first).toString() !=
                  artifact.sha256) {
            throw const FormatException('Update integrity check failed');
          }
          if (_disposed) return;
          if (await target.exists()) {
            await target.delete(); // Own bounded cache file only.
          }
          await part.rename(target.path);
        } finally {
          if (await part.exists()) await part.delete();
        }
      }
      if (_disposed) return;
      release = next;
      readyFile = target;
      status =
          'LoopChat ${next.version} is ready. Tap Update to keep your chats and account.';
      // Remove only superseded updater-owned APK cache files, never app data.
      await for (final file in dir.list(followLinks: false)) {
        if (file is File &&
            file.absolute.uri != target.absolute.uri &&
            RegExp(
              r'^LoopChat-[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}-(arm64-v8a|armeabi-v7a)-release\.apk(\.part)?$',
            ).hasMatch(file.uri.pathSegments.last)) {
          try {
            await file.delete();
          } on FileSystemException {
            /* Retry next check. */
          }
        }
      }
    } catch (_) {
      status = ready
          ? 'Your downloaded update is ready. Tap Update.'
          : manual
          ? 'Couldn’t check updates. Try again with internet.'
          : 'Offline or update service unavailable. We’ll check again when you return.';
    } finally {
      busy = false;
      progress = null;
      _changed();
    }
  }

  Future<void> install(Future<void> Function() saveData) async {
    if (_disposed || busy || installing || !ready) return;
    installing = true;
    _changed();
    try {
      // Recheck metadata/hash after download, including any changed cache file.
      final info = await bridge.info();
      _rememberInstalled(info);
      final artifact = release!.artifacts[info['abi']];
      if (artifact == null ||
          artifact.versionCode <= (info['versionCode'] as int) ||
          await readyFile!.length() != artifact.bytes ||
          (await sha256.bind(readyFile!.openRead()).first).toString() !=
              artifact.sha256) {
        readyFile = null;
        throw const FormatException('Update changed or is no longer newer');
      }
      await saveData();
      _requestedInstallCode = artifact.versionCode;
      needsPermission = !await bridge.install(readyFile!.path);
      status = needsPermission
          ? 'Allow updates from LoopChat in Android’s screen, then tap Update again.'
          : 'Finish the Update confirmation on Android. Your data stays on this device.';
    } catch (_) {
      status = 'Couldn’t install this update. Check again to retry.';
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

  static bool allowedDownloadHost(Uri uri) =>
      uri.scheme == 'https' &&
      uri.port == 443 &&
      uri.userInfo.isEmpty &&
      const {
        'github.com',
        'release-assets.githubusercontent.com',
        'objects.githubusercontent.com',
      }.contains(uri.host);
  static Future<void> _read(
    Uri uri,
    int limit,
    Future<void> Function(Stream<List<int>>) consume,
  ) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    final deadline = Timer(
      const Duration(minutes: 3),
      () => client.close(force: true),
    );
    try {
      for (var redirects = 0; redirects < 5; redirects++) {
        if (!allowedDownloadHost(uri)) {
          throw const HttpException('Untrusted update host');
        }
        final request = await client.getUrl(uri);
        request.followRedirects = false;
        final response = await request.close();
        if ([301, 302, 303, 307, 308].contains(response.statusCode)) {
          final location = response.headers.value(HttpHeaders.locationHeader);
          if (location == null) throw const HttpException('Missing redirect');
          uri = uri.resolve(location);
          await response
              .take(1)
              .drain<void>()
              .timeout(const Duration(seconds: 15));
          continue;
        }
        if (response.statusCode != 200 || response.contentLength > limit) {
          throw const HttpException('Update unavailable');
        }
        var size = 0;
        await consume(
          response.timeout(const Duration(seconds: 15)).map((chunk) {
            size += chunk.length;
            if (size > limit) throw const HttpException('Oversized update');
            return chunk;
          }),
        );
        return;
      }
      throw const HttpException('Too many redirects');
    } finally {
      deadline.cancel();
      client.close(force: true);
    }
  }

  static Future<Uint8List> fetchBytes(Uri uri, int limit) async {
    final bytes = BytesBuilder(copy: false);
    await _read(uri, limit, (stream) async {
      await for (final chunk in stream) {
        bytes.add(chunk);
      }
    });
    return bytes.takeBytes();
  }

  static Future<void> downloadArtifact(
    Uri uri,
    File file,
    int bytes,
    void Function(int) progress,
  ) async {
    final sink = file.openWrite();
    var received = 0;
    try {
      await _read(uri, bytes, (stream) async {
        await for (final chunk in stream) {
          sink.add(chunk);
          received += chunk.length;
          progress(received);
        }
        await sink.flush();
      });
    } finally {
      await sink.close();
    }
  }
}
