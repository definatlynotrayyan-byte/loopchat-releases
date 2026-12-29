import 'dart:async';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/reliable_link.dart';

void main() {
  for (final loss in ['none', 'fragment', 'ack']) {
    test(
      'SIMULATED radio: MTU 20, $loss loss, bounded retry without duplicate delivery',
      () async {
        late ReliablePacketLink a, b;
        var dropped = false;
        a = ReliablePacketLink(
          'a',
          true,
          20,
          (frame) async {
            if (loss == 'fragment' &&
                !dropped &&
                frame[0] == 3 &&
                ByteData.sublistView(frame).getUint16(5) == 2) {
              dropped = true;
              return;
            }
            b.receive(frame);
          },
          () async {},
          ackTimeout: const Duration(milliseconds: 30),
        );
        b = ReliablePacketLink(
          'b',
          false,
          20,
          (frame) async {
            if (loss == 'ack' && !dropped && frame[0] == 4) {
              dropped = true;
              return;
            }
            a.receive(frame);
          },
          () async {},
          ackTimeout: const Duration(milliseconds: 30),
        );
        final received = <Uint8List>[];
        final sa = a.packets.listen((_) {}),
            sb = b.packets.listen(received.add);
        final packet = Uint8List.fromList(List.generate(150, (i) => i));
        await a.send(packet);
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(received.length, 1);
        expect(received.single, packet);
        await a.close();
        await b.close();
        await sa.cancel();
        await sb.cancel();
      },
    );
  }
  test(
    'SIMULATED radio: permanent loss reports failure instead of successful send',
    () async {
      var writes = 0;
      final link = ReliablePacketLink(
        'a',
        true,
        20,
        (_) async {
          writes++;
        },
        () async {},
        ackTimeout: const Duration(milliseconds: 10),
      );
      final subscription = link.packets.listen((_) {});
      await expectLater(
        link.send(Uint8List.fromList([1, 2, 3])),
        throwsA(isA<TimeoutException>()),
      );
      expect(writes, 3);
      await link.close();
      await subscription.cancel();
    },
  );
  test('SIMULATED radio: malformed notifications never reach TLS', () async {
    final link = ReliablePacketLink('a', true, 20, (_) async {}, () async {});
    final received = <Uint8List>[];
    final subscription = link.packets.listen(received.add);
    link.receive(Uint8List.fromList([3, 255]));
    link.receive(Uint8List.fromList([0, 1, 2, 3, 4, 5, 6, 7, 8, 9]));
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(received, isEmpty);
    await link.close();
    await subscription.cancel();
  });
}
