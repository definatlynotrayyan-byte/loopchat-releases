import 'package:flutter/material.dart';
import '../platform/app_version.dart';

class InstalledVersionLabel extends StatefulWidget {
  const InstalledVersionLabel({super.key});
  @override
  State<InstalledVersionLabel> createState() => _InstalledVersionLabelState();
}

class _InstalledVersionLabelState extends State<InstalledVersionLabel> {
  late final _version = installedAppVersion();
  @override
  Widget build(BuildContext context) => FutureBuilder<String>(
    future: _version,
    builder: (_, snapshot) => Text(
      snapshot.hasData
          ? 'LoopChat ${snapshot.data}'
          : snapshot.hasError
          ? 'LoopChat · Installed version unavailable'
          : 'LoopChat · Checking installed version…',
      key: const Key('installedVersionLabel'),
      style: const TextStyle(fontWeight: FontWeight.w700),
    ),
  );
}
