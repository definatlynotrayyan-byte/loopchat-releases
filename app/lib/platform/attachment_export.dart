import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import '../core/file_attachment.dart';
import 'file_transfers.dart';
import '../core/local_media_cache.dart';

class AttachmentExport {
  static const channel = MethodChannel('dev.loopchat/documents');
  // iOS chooses a destination only after the verified document exists. This is
  // an intent token, never a writable path or a security-scoped provider URL.
  static const _appleDestination = 'loopchat:apple-document-export';
  static void checkAllowed(FileAttachment file) {
    if (file.voiceRecording) {
      throw StateError('Voice messages can only be played inside LoopChat.');
    }
  }

  static Future<String?> choose(FileAttachment file) async {
    checkAllowed(file);
    if (defaultTargetPlatform == TargetPlatform.iOS) return _appleDestination;
    if (Platform.isAndroid) {
      return channel.invokeMethod<String>('choose', {'name': file.name});
    }
    return (await getSaveLocation(suggestedName: file.name))?.path;
  }

  static Future<void> save(
    FileTransfers transfers,
    FileAttachment file,
    String destination,
  ) async {
    checkAllowed(file);
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      return _saveAppleDocument(
        file,
        destination,
        (output) => transfers.save(file, output),
      );
    }
    if (!Platform.isAndroid) return transfers.save(file, File(destination));
    await transfers.verify(file);
    await channel.invokeMethod<void>('begin', {'uri': destination});
    try {
      await for (final chunk in transfers.plaintext(file)) {
        await channel.invokeMethod<void>('chunk', {
          'bytes': Uint8List.fromList(chunk),
        });
      }
    } finally {
      await channel.invokeMethod<void>('finish');
    }
  }

  static Future<void> saveCached(
    LocalMediaCache cache,
    FileAttachment file,
    String destination,
  ) async {
    checkAllowed(file);
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      return _saveAppleDocument(
        file,
        destination,
        (output) => cache.save(file, output),
      );
    }
    if (!Platform.isAndroid) return cache.save(file, File(destination));
    await cache.verify(file);
    await channel.invokeMethod<void>('begin', {'uri': destination});
    try {
      await for (final chunk in cache.read(file)) {
        await channel.invokeMethod<void>('chunk', {
          'bytes': Uint8List.fromList(chunk),
        });
      }
    } finally {
      await channel.invokeMethod<void>('finish');
    }
  }

  static Future<void> _saveAppleDocument(
    FileAttachment file,
    String destination,
    Future<void> Function(File) writeVerified,
  ) async {
    if (destination != _appleDestination || !safeAttachmentName(file.name)) {
      throw const FormatException(
        'Choose where to save this attachment again.',
      );
    }
    final temporary = await Directory.systemTemp.createTemp('loopchat-export-');
    try {
      final output = File(
        '${temporary.path}${Platform.pathSeparator}${file.name}',
      );
      await writeVerified(output);
      // UIKit copies to the user-selected Files provider. Both cancellation
      // and success leave the encrypted original intact and erase staging.
      await channel.invokeMethod<bool>('export', {'path': output.path});
    } finally {
      await temporary.delete(recursive: true);
    }
  }
}
