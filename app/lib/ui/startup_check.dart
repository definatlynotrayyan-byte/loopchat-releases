import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Exercises the actual --background runner path without enabling an OS
/// startup entry, opening a real account or requiring a computer reboot.
Future<void> runStartupCheck(String output) async {
  const channel = MethodChannel('dev.loopchat/background');
  runApp(
    const MaterialApp(
      home: Scaffold(body: Text('Isolated startup receiving check')),
    ),
  );
  final report = <String, dynamic>{
    'userAccountAccessed': false,
    'startupEntryChanged': false,
  };
  try {
    await Future<void>.delayed(const Duration(seconds: 2));
    final initial = await channel.invokeMapMethod<String, dynamic>('inspect');
    report['initial'] = initial;
    if (initial?['tray'] != true || initial?['visible'] != false) {
      throw StateError('Background launch was not hidden in the tray');
    }
    await channel.invokeMethod<void>('configure', {'enabled': true});
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final active = await channel.invokeMapMethod<String, dynamic>('inspect');
    if (active?['enabled'] != true || active?['visible'] != false) {
      throw StateError('Receiver configuration exposed the window');
    }
    await channel.invokeMethod<void>('configure', {'enabled': false});
    final disabled = await channel.invokeMapMethod<String, dynamic>('inspect');
    report['disabled'] = disabled;
    if (disabled?['visible'] != true || disabled?['tray'] != false) {
      throw StateError(
        'Disabled background receiving left an inaccessible window',
      );
    }
    report['passed'] = true;
  } catch (error) {
    report['passed'] = false;
    report['error'] = error.toString();
  }
  await File(output).writeAsString(
    const JsonEncoder.withIndent('  ').convert(report),
    flush: true,
  );
  exit(report['passed'] == true ? 0 : 1);
}
