import '../core/connection_config.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import '../platform/live_call_media.dart';

/// Native SFU smoke test: isolated identities, no account vault, device capture,
/// public participant names or persistent authorization tokens.
Future<void> runNativeCallCheck(String input, String output) async {
  final file = File(input).absolute, reportFile = File(output).absolute;
  final folder = file.parent;
  final marker = File('${folder.path}/ISOLATED_CALL_CHECK');
  if (!RegExp(
        r'^call-native-[a-f0-9]{32}$',
      ).hasMatch(folder.uri.pathSegments.where((s) => s.isNotEmpty).last) ||
      reportFile.parent.path != folder.path ||
      !await marker.exists() ||
      await marker.readAsString() != 'synthetic-only' ||
      await file.length() > 20000) {
    throw StateError('A marked isolated call fixture is required.');
  }
  runApp(
    const MaterialApp(
      home: Scaffold(
        body: Center(
          child: Text(
            'Isolated LiveKit connection check · microphone and camera off',
          ),
        ),
      ),
    ),
  );
  final a = LiveKitCallMedia(), b = LiveKitCallMedia();
  final report = <String, dynamic>{
    'userAccountAccessed': false,
    'microphoneAccessed': false,
    'cameraAccessed': false,
    'phase': 'starting',
  };
  Future<void> save() =>
      reportFile.writeAsString(jsonEncode(report), flush: true);
  Future<void> until(bool Function() test, {int seconds = 15}) async {
    final end = DateTime.now().add(Duration(seconds: seconds));
    while (!test()) {
      if (DateTime.now().isAfter(end)) {
        throw StateError('Native call observation timed out');
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  try {
    final credentials = jsonDecode(await file.readAsString()) as Map;
    if (!trustedCallOrigin(Uri.parse(credentials['url'] as String), callOrigin) ||
        credentials['tokens'] is! List ||
        credentials['tokens'].length != 2) {
      throw const FormatException('Invalid call fixture');
    }
    final tokens = List<String>.from(credentials['tokens']);
    if (tokens.any(
      (t) =>
          t.length > 8192 ||
          !RegExp(
            r'^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$',
          ).hasMatch(t),
    )) {
      throw const FormatException('Invalid temporary authorization');
    }
    final start = Stopwatch()..start();
    await a
        .connect(credentials['url'], tokens[0], lowPower: true)
        .timeout(const Duration(seconds: 20));
    await b
        .connect(credentials['url'], tokens[1], lowPower: true)
        .timeout(const Duration(seconds: 20));
    await until(
      () =>
          a.peers.length == 2 &&
          b.peers.length == 2 &&
          a.connected &&
          b.connected,
    );
    if (credentials['checkData'] == true) {
      final arrived = b.data.first.timeout(const Duration(seconds: 8));
      final clock = Stopwatch()..start();
      await a.publishExpression(const [76, 67, 50, 54]);
      final received = await arrived;
      if (received.bytes.join(',') != '76,67,50,54' ||
          received.identity == b.peers.firstWhere((p) => p.local).identity) {
        throw StateError('Call data did not reach the other client');
      }
      report['nativeDataDeliveryMs'] = clock.elapsedMilliseconds;
      final returned = a.data.first.timeout(const Duration(seconds: 8));
      await b.publishExpression(received.bytes);
      final echo = await returned;
      if (echo.bytes.join(',') != '76,67,50,54') {
        throw StateError('Call return data changed');
      }
      report['nativeDataRoundTripMs'] = clock.elapsedMilliseconds;
      report['bidirectionalCallData'] = true;
    }
    report.addAll({
      'phase': 'connected',
      'twoIndependentClients': true,
      'participantsA': a.peers.length,
      'participantsB': b.peers.length,
      'joinMs': start.elapsedMilliseconds,
    });
    await save();
    await until(() => !b.connected, seconds: 20);
    report['serverRevocationObserved'] = true;
    if (credentials['waitForRevocation'] == true) {
      // Permission writes queue asynchronous SFU work. Observe its committed
      // completion before testing the provider's old-token policy.
      final confirmation = File('${folder.path}/REVOCATION_CONFIRMED');
      final deadline = DateTime.now().add(const Duration(seconds: 15));
      while (!await confirmation.exists()) {
        if (DateTime.now().isAfter(deadline)) {
          throw StateError('Revocation completion was not confirmed');
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      report['revocationCompletionConfirmed'] = true;
    }
    final claims =
        jsonDecode(
              utf8.decode(
                base64Url.decode(base64Url.normalize(tokens[1].split('.')[1])),
              ),
            )
            as Map;
    final remaining =
        (claims['exp'] as int) - DateTime.now().millisecondsSinceEpoch ~/ 1000;
    report['tokenSecondsLeftAtReplay'] = remaining;
    if (remaining < 5) throw StateError('Replay token already near expiry');
    var replayStatus = 0;
    try {
      // Use the native signaling handshake directly: the SDK wraps some
      // HTTP authorization failures in a generic connection exception.
      // A timeout, expired JWT or signature-only /validate check cannot pass.
      final uri = Uri.parse(credentials['url'] as String).replace(
        path: '/rtc',
        queryParameters: {
          'protocol': '16',
          'sdk': 'flutter',
          'version': lk.LiveKitClient.version,
          'auto_subscribe': '0',
          'adaptive_stream': '1',
          'os': 'windows',
        },
      );
      final socket = await WebSocket.connect(
        uri.toString(),
        headers: {'Authorization': 'Bearer ${tokens[1]}'},
      ).timeout(const Duration(seconds: 6));
      replayStatus = 101;
      await socket.close();
    } on WebSocketException catch (error) {
      replayStatus = error.httpStatusCode ?? 0;
    } catch (error) {
      report['replayErrorType'] = error.runtimeType.toString();
    }
    report['replayStatus'] = replayStatus;
    final replayDenied = replayStatus == 401 || replayStatus == 403;
    report['revokedTokenReplayDenied'] = replayDenied;
    report['passed'] = replayDenied && a.connected;
  } catch (_) {
    report['passed'] = false;
    report['error'] =
        'Native call transport check failed; no credential diagnostics retained.';
  } finally {
    for (final media in [a, b]) {
      try {
        await media.disconnect();
      } catch (_) {}
      media.dispose();
    }
    report['phase'] = 'finished';
    await save();
  }
  exit(report['passed'] == true ? 0 : 1);
}
