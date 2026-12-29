import 'package:flutter/services.dart';
import '../core/message_links.dart';

class ExternalLinks {
  static const channel = MethodChannel('dev.loopchat/sharing');
  static Future<void> open(String address) async {
    final destination = safeWebUri(address);
    if (destination == null) {
      throw const FormatException('This link cannot be opened safely.');
    }
    await channel.invokeMethod<void>('openLink', {
      'url': destination.toString(),
    });
  }
}
