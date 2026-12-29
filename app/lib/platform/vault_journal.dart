import 'dart:convert';
import 'dart:io';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import '../core/identity.dart';

// Snapshots must not retain mutable social-state maps while a write is pending.
// Media bytes are immutable, so they can be shared without copying large GIFs.
dynamic freezeVaultValue(dynamic value) {
  if (value is Uint8List) return value;
  if (value is Map) {
    return value.map((key, item) => MapEntry(key, freezeVaultValue(item)));
  }
  if (value is List) return value.map(freezeVaultValue).toList();
  return value;
}

dynamic _jsonValue(dynamic value) {
  if (value is Uint8List) return base64Encode(value);
  if (value is Map) {
    return value.map((key, item) => MapEntry(key, _jsonValue(item)));
  }
  if (value is List) return value.map(_jsonValue).toList();
  return value;
}

Future<Uint8List> _encrypt(Map<String, dynamic> input) async {
  final bytes = utf8.encode(jsonEncode(_jsonValue(input['data'])));
  if (bytes.length > 64 * 1024 * 1024) {
    throw StateError('Local vault exceeds size limit');
  }
  final box = await AesGcm.with256bits().encrypt(
    bytes,
    secretKey: SecretKey(input['key'] as List<int>),
    aad: utf8.encode(input['aad'] as String),
  );
  return box.concatenation();
}

bool _same(dynamic a, dynamic b) {
  if (identical(a, b)) return true;
  if (a is Map && b is Map) {
    return a.length == b.length &&
        a.keys.every((key) => b.containsKey(key) && _same(a[key], b[key]));
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_same(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}

/// An encrypted checkpoint plus small, atomic, authenticated snapshot deltas.
/// Only the serialized SnapshotWriter calls write/checkpoint. A save completes
/// after its ciphertext is flushed and renamed; transport may then use it.
/// Checkpoints keep the original v3 backup format and key/AAD unchanged.
class _CheckpointRequired implements Exception {}

class VaultJournal {
  final File file;
  final SecretKey key;
  final String identity;
  final Directory directory;
  Map<String, dynamic>? _previous;
  String? _generation;
  int _sequence = 0, _sinceCheckpoint = 0, _journalBytes = 0, _baseBytes = 0;
  VaultJournal(this.file, this.key, this.identity)
    : directory = Directory('${file.path}.journal');

  String _aad(String generation, int sequence) =>
      'LoopChat vault delta v1:$identity:$generation:$sequence';

  Future<Map<String, dynamic>> _read(File source, String aad) async {
    final bytes = await source.readAsBytes();
    if (bytes.length < 28 || bytes.length > 64 * 1024 * 1024 + 28) {
      throw const FormatException('Invalid encrypted vault size');
    }
    final plain = await AesGcm.with256bits().decrypt(
      SecretBox.fromConcatenation(bytes, nonceLength: 12, macLength: 16),
      secretKey: key,
      aad: utf8.encode(aad),
    );
    return Map<String, dynamic>.from(jsonDecode(utf8.decode(plain)) as Map);
  }

  Future<Map<String, dynamic>> read() async {
    var state = await _read(file, 'LoopChat vault v3');
    _baseBytes = await file.length();
    _generation = state.remove('journalGeneration') as String?;
    _sequence = state.remove('journalSequence') as int? ?? 0;
    if (_generation != null) {
      if (!RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(_generation!) ||
          _sequence < 0) {
        throw const FormatException('Invalid encrypted journal checkpoint');
      }
      final pattern = RegExp('^${_generation!}-([0-9]{12})\\.enc\$');
      final records = <(int, File)>[];
      if (await directory.exists()) {
        await for (final entry in directory.list(followLinks: false)) {
          if (entry is! File) continue;
          final name = entry.uri.pathSegments.last;
          final match = pattern.firstMatch(name);
          if (match == null) continue; // Other backup generation or .tmp.
          final sequence = int.parse(match[1]!);
          if (sequence > _sequence) records.add((sequence, entry));
        }
      }
      records.sort((a, b) => a.$1.compareTo(b.$1));
      if (records.length > 256) {
        throw const FormatException('Encrypted journal exceeds recovery limit');
      }
      for (final (sequence, source) in records) {
        if (sequence != _sequence + 1) {
          throw const FormatException('Encrypted journal is incomplete');
        }
        final delta = await _read(source, _aad(_generation!, sequence));
        if (delta['v'] != 1 || delta['base'] != _sequence) {
          throw const FormatException('Invalid encrypted journal sequence');
        }
        final next = Map<String, dynamic>.from(state);
        final changes = Map<String, dynamic>.from(delta['changes'] as Map);
        if (changes.containsKey('messages') ||
            changes.containsKey('journalGeneration') ||
            changes.containsKey('journalSequence')) {
          throw const FormatException('Invalid encrypted journal fields');
        }
        next.addAll(changes);
        final oldMessages = state['messages'] as List;
        final length = delta['length'] as int;
        if (length < 0 || length > 10000) {
          throw const FormatException('Invalid journal message count');
        }
        final messages = List<dynamic>.generate(
          length,
          (i) => i < oldMessages.length ? oldMessages[i] : null,
        );
        for (final edit in delta['edits'] as List) {
          final index = edit[0] as int;
          if (index < 0 || index >= length || edit[1] is! Map) {
            throw const FormatException('Invalid journal message edit');
          }
          messages[index] = edit[1];
        }
        if (messages.any((message) => message == null)) {
          throw const FormatException('Missing journal messages');
        }
        next['messages'] = messages;
        state = next;
        _sequence = sequence;
        _sinceCheckpoint++;
        _journalBytes += await source.length();
      }
    }
    _previous = Map<String, dynamic>.from(freezeVaultValue(state) as Map);
    return state;
  }

  Future<int> _commit(
    File target,
    Map<String, dynamic> data,
    String aad, {
    int? maxBytes,
  }) async {
    final bytes = await compute(_encrypt, {
      'data': data,
      'key': await key.extractBytes(),
      'aad': aad,
    });
    if (maxBytes != null && bytes.length > maxBytes) {
      throw _CheckpointRequired();
    }
    final temporary = File('${target.path}.tmp');
    await temporary.writeAsBytes(bytes, flush: true);
    await temporary.rename(target.path);
    return bytes.length;
  }

  Future<void> write(
    Map<String, dynamic> snapshot, {
    bool checkpoint = false,
  }) async {
    if (_generation != null &&
        _sinceCheckpoint == 0 &&
        _same(_previous, snapshot)) {
      return;
    }
    if (_generation == null ||
        checkpoint ||
        _sinceCheckpoint >= 256 ||
        _journalBytes >= 4 * 1024 * 1024) {
      final generation = _generation ?? randomId();
      _baseBytes = await _commit(file, {
        ...snapshot,
        'journalGeneration': generation,
        'journalSequence': _sequence,
      }, 'LoopChat vault v3');
      _generation = generation;
      _previous = snapshot;
      _sinceCheckpoint = 0;
      _journalBytes = 0;
      // The checkpoint is committed first. Interrupted cleanup is harmless:
      // recovery skips records at/below its authenticated sequence number.
      try {
        await discardCommittedRecords();
      } on FileSystemException {
        /* Already committed. */
      }
      return;
    }
    final previous = _previous!;
    final changes = <String, dynamic>{};
    for (final entry in snapshot.entries) {
      if (entry.key != 'messages' && !_same(previous[entry.key], entry.value)) {
        changes[entry.key] = entry.value;
      }
    }
    final before = previous['messages'] as List,
        after = snapshot['messages'] as List;
    final edits = <List<dynamic>>[];
    for (var i = 0; i < after.length; i++) {
      if (i >= before.length || !_same(before[i], after[i])) {
        edits.add([i, after[i]]);
      }
    }
    if (changes.isEmpty && edits.isEmpty && before.length == after.length) {
      return;
    }
    final sequence = _sequence + 1;
    await directory.create();
    late int written;
    try {
      written = await _commit(
        File(
          '${directory.path}${Platform.pathSeparator}$_generation-${sequence.toString().padLeft(12, '0')}.enc',
        ),
        {
          'v': 1,
          'base': _sequence,
          'changes': changes,
          'length': after.length,
          'edits': edits,
        },
        _aad(_generation!, sequence),
        maxBytes: 64 * 1024 * 1024 - _baseBytes - _journalBytes,
      );
    } on _CheckpointRequired {
      // Conservatively bound checkpoint + deltas by the existing vault limit.
      // Rewriting a full snapshot can reclaim superseded records before refusing
      // a legitimate edit near the cap. No oversized delta has been committed.
      return write(snapshot, checkpoint: true);
    }
    _sequence = sequence;
    _sinceCheckpoint++;
    _journalBytes += written;
    _previous = snapshot;
  }

  Future<void> discardCommittedRecords() async {
    if (!await directory.exists()) return;
    final pattern = RegExp('^${_generation!}-([0-9]{12})\\.enc(?:\\.tmp)?\$');
    await for (final entry in directory.list(followLinks: false)) {
      if (entry is! File) continue;
      final match = pattern.firstMatch(entry.uri.pathSegments.last);
      if (match != null && int.parse(match[1]!) <= _sequence) {
        // A cleanup error must not turn a committed save into a failed send.
        try {
          await entry.delete();
        } on FileSystemException {
          /* Retry at next checkpoint. */
        }
      }
    }
  }

  Future<void> erase() async {
    if (!await directory.exists()) return;
    // Delete only files in this account's fixed journal folder, never links.
    await for (final entry in directory.list(followLinks: false)) {
      if (entry is File &&
          RegExp(
            r'^[A-Za-z0-9_-]{24}-[0-9]{12}\.enc(?:\.tmp)?$',
          ).hasMatch(entry.uri.pathSegments.last)) {
        await entry.delete();
      }
    }
    await directory.delete();
  }
}
