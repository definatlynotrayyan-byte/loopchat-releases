import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Native runner lifecycle check. Uses no account/vault/radio/network data.
Future<void> runBackgroundCheck(String output) async {
  const background = MethodChannel('dev.loopchat/background');
  final report = File(output).absolute;
  await report.parent.create(recursive: true);
  final evidence = <String, dynamic>{
    'kind':
        'Actual Windows runner close-to-tray, engine liveness and graceful quit; no remote delivery test',
    'userAccountAccessed': false,
    'backgroundClosePassed': false,
    'gracefulQuitPassed': false,
  };
  Future<void> save() async {
    await report.writeAsString(jsonEncode(evidence), flush: true);
  }

  background.setMethodCallHandler((call) async {
    if (call.method == 'quit') {
      evidence['gracefulQuitPassed'] = true;
      await save();
    }
  });
  runApp(
    const MaterialApp(
      home: Scaffold(
        body: Center(
          child: Text(
            'Native background check\nClose this test window once. It should keep running and return.\nClose it again to verify saving before quit.',
            textAlign: TextAlign.center,
          ),
        ),
      ),
    ),
  );
  await background.invokeMethod<void>('configure', {'enabled': true});
  await save();
  for (var i = 0; i < 90; i++) {
    await Future<void>.delayed(const Duration(seconds: 1));
    final state = await background.invokeMapMethod<String, dynamic>('inspect');
    if (state?['tray'] == true && state?['visible'] == false) {
      evidence['backgroundClosePassed'] = true;
      evidence['nativeState'] = state;
      evidence['engineAliveAfterClose'] = true;
      await save();
      await background.invokeMethod<void>('configure', {'enabled': false});
      await const MethodChannel(
        'dev.loopchat/capabilities',
      ).invokeMethod<void>('activate');
      return;
    }
  }
  evidence['error'] = 'No close-to-tray observation during the check';
  await save();
  exit(1);
}
