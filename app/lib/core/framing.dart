import 'dart:typed_data';

/// Length prefix framing for the decrypted TLS stream. Limit before allocation.
class RecordDecoder {
  static const maxLength = 64 * 1024;
  final List<int> _buffer = [];
  List<Uint8List> add(List<int> chunk) {
    if (chunk.length > maxLength + 4) {
      // TLS may coalesce multiple records; consume in bounded slices.
      final result = <Uint8List>[];
      for (var i = 0; i < chunk.length; i += 4096) {
        result.addAll(add(chunk.sublist(i, (i + 4096).clamp(0, chunk.length))));
      }
      return result;
    }
    _buffer.addAll(chunk);
    final result = <Uint8List>[];
    while (_buffer.length >= 4) {
      final n = ByteData.sublistView(
        Uint8List.fromList(_buffer.sublist(0, 4)),
      ).getUint32(0);
      if (n == 0 || n > maxLength) {
        throw const FormatException('Invalid record length');
      }
      if (_buffer.length < n + 4) break;
      result.add(Uint8List.fromList(_buffer.sublist(4, n + 4)));
      _buffer.removeRange(0, n + 4);
    }
    if (_buffer.length > maxLength + 4) {
      throw const FormatException('Record buffer quota exceeded');
    }
    return result;
  }

  static Uint8List encode(List<int> payload) {
    if (payload.isEmpty || payload.length > maxLength) {
      throw const FormatException('Record too large');
    }
    final result = Uint8List(payload.length + 4);
    ByteData.sublistView(result).setUint32(0, payload.length);
    result.setRange(4, result.length, payload);
    return result;
  }
}

/// BLE fragmentation. Header: version(1), sequence(4), index(2), count(2).
/// A single in-flight record per peer bounds memory even before authentication.
class FragmentAssembler {
  static const maxPacket = 65536;
  static const headerLength = 9;
  int? _sequence;
  int _next = 0;
  int _count = 0;
  DateTime? _started;
  final BytesBuilder _bytes = BytesBuilder(copy: true);

  Uint8List? add(Uint8List frame, {DateTime? now}) {
    final time = now ?? DateTime.now();
    if (_started != null && time.difference(_started!).inSeconds > 20) reset();
    if (frame.length <= headerLength || frame[0] != 3) {
      throw const FormatException('Invalid BLE frame');
    }
    final h = ByteData.sublistView(frame);
    final sequence = h.getUint32(1),
        index = h.getUint16(5),
        count = h.getUint16(7);
    if (count == 0 || count > 8192 || index >= count) {
      throw const FormatException('Invalid fragment count');
    }
    if (_sequence == null) {
      if (index != 0) throw const FormatException('Missing first fragment');
      _sequence = sequence;
      _count = count;
      _started = time;
    }
    if (_sequence != sequence || count != _count || index != _next) {
      reset();
      throw const FormatException('Out-of-order BLE fragment');
    }
    if (_bytes.length + frame.length - headerLength > maxPacket) {
      reset();
      throw const FormatException('BLE packet quota exceeded');
    }
    _bytes.add(frame.sublist(headerLength));
    _next++;
    if (_next != count) return null;
    final packet = _bytes.takeBytes();
    reset();
    return packet;
  }

  void reset() {
    _sequence = null;
    _next = 0;
    _count = 0;
    _started = null;
    _bytes.clear();
  }

  static List<Uint8List> split(Uint8List packet, int limit, int sequence) {
    if (packet.isEmpty || packet.length > maxPacket || limit <= headerLength) {
      throw const FormatException('Invalid packet or MTU');
    }
    final size = limit - headerLength;
    final count = (packet.length / size).ceil();
    if (count > 8192) throw const FormatException('Too many fragments');
    return List.generate(count, (index) {
      final start = index * size, end = (start + size).clamp(0, packet.length);
      final frame = Uint8List(headerLength + end - start);
      final h = ByteData.sublistView(frame);
      h.setUint8(0, 3);
      h.setUint32(1, sequence);
      h.setUint16(5, index);
      h.setUint16(7, count);
      frame.setRange(headerLength, frame.length, packet.sublist(start, end));
      return frame;
    });
  }
}
