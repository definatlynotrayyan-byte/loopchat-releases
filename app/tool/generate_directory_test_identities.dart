import 'dart:convert';
import 'dart:io';
import 'package:loopchat/core/identity.dart';

// Synthetic test keys only; output stays in excluded developer tooling.
void main(List<String> args) {
  File(args.single).writeAsStringSync(
    jsonEncode(List.generate(3, (_) => DeviceIdentity.generate().toJson())),
  );
}
