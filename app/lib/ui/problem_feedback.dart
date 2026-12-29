import 'dart:async';
import 'package:flutter/material.dart';

String friendlyProblem(String message) {
  var value = message
      .replaceFirst(
        RegExp(r'^(Bad state:|StateError:|FormatException:|Exception:)\s*'),
        '',
      )
      .trim();
  if (value.isEmpty ||
      RegExp(
        r'^(RangeError|NoSuchMethodError|FileSystemException|PlatformException)',
      ).hasMatch(value)) {
    return 'Oops, that didn’t work. Please try again.';
  }
  return value[0].toUpperCase() + value.substring(1);
}

/// General action failures use a small top notice. Form validation belongs on
/// its field and must never call this helper.
void showProblemNotice(BuildContext context, String message) {
  final overlay = Overlay.of(context, rootOverlay: true);
  late final OverlayEntry entry;
  Timer? timer;
  void dismiss() {
    if (entry.mounted) entry.remove();
    timer?.cancel();
  }

  final colors = Theme.of(context).colorScheme;
  entry = OverlayEntry(
    builder: (context) => Positioned(
      top: MediaQuery.paddingOf(context).top + 12,
      left: 16,
      right: 16,
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Material(
            elevation: 4,
            borderRadius: BorderRadius.circular(10),
            color: colors.errorContainer,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 6, 4, 6),
              child: Row(
                children: [
                  Icon(
                    Icons.error_outline,
                    color: colors.onErrorContainer,
                    size: 20,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      friendlyProblem(message),
                      maxLines: 3,
                      style: TextStyle(color: colors.onErrorContainer),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Dismiss',
                    onPressed: dismiss,
                    icon: Icon(
                      Icons.close,
                      size: 18,
                      color: colors.onErrorContainer,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
  overlay.insert(entry);
  timer = Timer(const Duration(seconds: 5), dismiss);
}
