import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/controller.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/session.dart';
import 'package:loopchat/core/store.dart';
import 'support/memory_link.dart';
import 'directory_session_test.dart' show until;

void main() {
  late DeviceIdentity ai, bi;
  setUpAll(() {
    ai = DeviceIdentity.generate();
    bi = DeviceIdentity.generate();
  });
  test(
    'REAL TLS / SIMULATED devices: Delivered is not Seen; opening chat sends an authenticated read receipt',
    () async {
      final (la, lb) = MemoryLink.pair();
      final sa = MemoryChatStore(), sb = MemoryChatStore();
      final a = PeerSession(
        la,
        ai,
        sa,
        expectedIdentity: bi.id,
        directoryApproved: true,
      );
      final b = PeerSession(
        lb,
        bi,
        sb,
        expectedIdentity: ai.id,
        directoryApproved: true,
      );
      final controller = LoopController(sb, bi)..sessions.add(b);
      addTearDown(() async {
        await a.close();
        await controller.shutdown();
        controller.dispose();
      });
      await Future.wait([a.start(requestFriend: true), b.start()]);
      await until(
        () => a.stage == FriendStage.trusted && b.stage == FriendStage.trusted,
      );
      final message = ChatMessage(
        id: randomId(),
        peerId: bi.id,
        senderId: ai.id,
        text: 'read this',
        timestamp: 100,
      );
      sa.messages.add(message);
      await a.sendMessage(message);
      await until(() => message.delivery == Delivery.delivered);
      expect(message.seenAt, isNull);
      await controller.markRead(ai.id);
      await until(
        () => message.seenAt != null && !sb.messages.single.readReceiptPending,
      );
      expect(message.seenAt, sb.messages.single.seenAt);
      expect(message.timestamp, 100);
      await b.channel.send({
        'type': 'seen',
        'messages': [
          {'id': randomId(), 'time': 100},
        ],
      });
      await until(() => a.stage == FriendStage.closed);
      expect(sa.messages, hasLength(1));
    },
  );
}
