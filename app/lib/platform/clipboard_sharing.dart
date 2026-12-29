import 'dart:io';
import 'package:flutter/services.dart';

class ClipboardAttachments {
  final Uint8List? png;
  final List<String> paths;
  ClipboardAttachments({this.png, this.paths = const []});
  bool get isEmpty => png == null && paths.isEmpty;
}

class ClipboardSharing {
  static const channel = MethodChannel('dev.loopchat/sharing');
  static Future<ClipboardAttachments> readAttachments() async {
    if (!Platform.isWindows &&
        !Platform.isLinux &&
        !Platform.isMacOS &&
        !Platform.isIOS) {
      return ClipboardAttachments();
    }
    final value =
        await channel.invokeMapMethod<String, dynamic>('readAttachments') ?? {};
    final png = value['png'];
    final files = value['files'];
    if (png != null && (png is! Uint8List || png.length > 64 * 1024 * 1024)) {
      throw const FormatException('Invalid clipboard image');
    }
    if (files != null &&
        (files is! List ||
            files.length > 32 ||
            files.any((p) => p is! String || p.length > 32767))) {
      throw const FormatException('Invalid clipboard files');
    }
    return ClipboardAttachments(
      png: png,
      paths: files == null ? [] : List<String>.from(files),
    );
  }

  /// Normal text selection replacement, without losing the rest of a draft.
  static TextEditingValue pasteText(TextEditingValue value, String text) {
    final selection = value.selection;
    final start = selection.isValid ? selection.start : value.text.length;
    final end = selection.isValid ? selection.end : value.text.length;
    final output = value.text.replaceRange(start, end, text);
    if (output.length > 4096) {
      throw StateError('Message text is limited to 4096 characters.');
    }
    return TextEditingValue(
      text: output,
      selection: TextSelection.collapsed(offset: start + text.length),
    );
  }
}
