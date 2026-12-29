import 'package:flutter/services.dart';

class StorageCapacity {
  static const channel = MethodChannel('dev.loopchat/sharing');
  static Future<void> require(int bytes) async {
    try {
      final available = await channel.invokeMethod<int>('availableStorage');
      // Keep space for the encrypted file, directory metadata and normal chats.
      if (available != null &&
          available < bytes + bytes ~/ 20 + 16 * 1024 * 1024) {
        throw StateError(
          'Not enough local storage to prepare this attachment.',
        );
      }
    } on MissingPluginException {
      /* Additional platforms may lack this probe. */
    }
  }
}
