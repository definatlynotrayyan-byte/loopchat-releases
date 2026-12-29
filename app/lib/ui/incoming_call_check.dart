import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import '../platform/call_audio_input.dart';

Future<void> runIncomingCallPopupCheck(String output) async {
  const channel = MethodChannel('dev.loopchat/background');
  final afterClose =
      Platform.environment['LOOPCHAT_INCOMING_POPUP_CASE'] == 'after-close';
  final response = Completer<Map>();
  final report = <String, dynamic>{
    'kind': 'Isolated native call popup; no accounts, network or capture',
    'accountAccessed': false,
    'microphoneAccessed': false,
    'passed': false,
    'scenario': afterClose ? 'incoming-after-close' : 'ringing-before-close',
  };
  const account =
      'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
  const chat =
      'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
  const call = 'abcdefghijklmnopqrstuvwx';
  runApp(
    const MaterialApp(
      home: Scaffold(
        body: Center(
          child: Text(
            'Close this test window to check the background call popup.\n'
            'Then press Answer or Decline on the popup.\n'
            'Local fixture · microphone, camera, accounts and network off',
            textAlign: TextAlign.center,
          ),
        ),
      ),
    ),
  );
  channel.setMethodCallHandler((event) async {
    if (event.method == 'callAction' &&
        event.arguments is Map &&
        !response.isCompleted) {
      response.complete(event.arguments as Map);
    }
  });
  try {
    // Ring in the visible main window, then exercise the real close-to-tray
    // path. A popup shown only before closing cannot pass this diagnostic.
    await WidgetsBinding.instance.endOfFrame;
    await channel.invokeMethod<void>('configure', {'enabled': true});
    await const MethodChannel(
      'dev.loopchat/capabilities',
    ).invokeMethod<void>('activate');
    final activateBy = DateTime.now().add(const Duration(seconds: 20));
    while (DateTime.now().isBefore(activateBy)) {
      final state = await channel.invokeMapMethod<String, dynamic>('inspect');
      if (state?['foreground'] == true) break;
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    Future<void> ring() => channel.invokeMethod<void>('ringCall', {
      'sound': false,
      'popup': afterClose,
      'account': account,
      'chat': chat,
      'call': call,
      'caller': 'Local test call',
      'durationMs': 60000,
    });
    if (!afterClose) await ring();
    final initial = await channel.invokeMapMethod<String, dynamic>('inspect');
    report['initialForegroundWithoutPopup'] =
        initial?['foreground'] == true &&
        initial?['visible'] == true &&
        initial?['callPopup'] == false;
    if (report['initialForegroundWithoutPopup'] != true) {
      throw StateError('Fixture did not start in the foreground');
    }
    await File(output).writeAsString(
      jsonEncode({...report, 'phase': 'awaiting-close'}),
      flush: true,
    );
    final deadline = DateTime.now().add(const Duration(seconds: 55));
    Map<String, dynamic>? state;
    while (DateTime.now().isBefore(deadline)) {
      state = await channel.invokeMapMethod<String, dynamic>('inspect');
      if (state?['visible'] == false) break;
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    report['mainWindowHidden'] = state?['visible'] == false;
    if (afterClose && report['mainWindowHidden'] == true) {
      await ring();
      state = await channel.invokeMapMethod<String, dynamic>('inspect');
    }
    report['nativePopupVisible'] = state?['callPopup'] == true;
    await Future<void>.delayed(const Duration(milliseconds: 500));
    final later = await channel.invokeMapMethod<String, dynamic>('inspect');
    report['nativePopupStable'] =
        later?['callPopup'] == true || response.isCompleted;
    await File(output).writeAsString(
      jsonEncode({...report, 'phase': 'hidden-popup'}),
      flush: true,
    );
    final action = await response.future.timeout(
      deadline.difference(DateTime.now()),
    );
    report['button'] = action['callAction'];
    report['accountBoundAction'] =
        action['account'] == account &&
        action['chat'] == chat &&
        action['call'] == call;
    report['passed'] =
        report['initialForegroundWithoutPopup'] == true &&
        report['mainWindowHidden'] == true &&
        report['nativePopupVisible'] == true &&
        report['nativePopupStable'] == true &&
        report['accountBoundAction'] == true &&
        ['answer', 'decline'].contains(action['callAction']);
  } catch (error) {
    report['errorType'] = error.runtimeType.toString();
  } finally {
    await channel.invokeMethod<void>('cancelCall');
    await File(output).writeAsString(
      const JsonEncoder.withIndent('  ').convert(report),
      flush: true,
    );
    exit(report['passed'] == true ? 0 : 1);
  }
}

/// Invoked only after the owner's approval for a local five-second check.
/// Creates a native input track without a room, recording, file or network send.
Future<void> runMicrophoneCaptureCheck(String output) async {
  lk.LocalAudioTrack? track;
  final report = <String, dynamic>{
    'kind': 'Five-second local native microphone capture',
    'accountAccessed': false,
    'audioSaved': false,
    'audioSent': false,
    'passed': false,
  };
  runApp(
    const MaterialApp(
      home: Scaffold(
        body: Center(
          child: Text(
            'Checking local microphone for five seconds · no recording or network',
          ),
        ),
      ),
    ),
  );
  try {
    final inputs = (await lk.Hardware.instance.enumerateDevices())
        .where((d) => d.kind == 'audioinput')
        .toList();
    report['inputCount'] = inputs.length;
    final input = await resolveCallInput(() async => inputs, null);
    if (input != null) await lk.Hardware.instance.selectAudioInput(input);
    track = await lk.LocalAudioTrack.create(
      lk.AudioCaptureOptions(deviceId: input?.deviceId),
    );
    await track.start();
    report['initialNativeEnabled'] = track.mediaStreamTrack.enabled;
    await track.enable();
    await Future<void>.delayed(const Duration(seconds: 5));
    report['captureActive'] = track.isActive;
    report['nativeTrackEnabled'] = track.mediaStreamTrack.enabled;
    report['passed'] = track.isActive && track.mediaStreamTrack.enabled;
  } catch (error) {
    report['errorType'] = error.runtimeType.toString();
  } finally {
    await track?.dispose();
    report['captureReleased'] = true;
    await File(output).writeAsString(
      const JsonEncoder.withIndent('  ').convert(report),
      flush: true,
    );
    exit(report['passed'] == true ? 0 : 1);
  }
}
