import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/controller.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/models.dart';
import 'package:loopchat/core/relay_invite.dart';
import 'package:loopchat/core/session.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/core/usage_agreement.dart';
import 'package:loopchat/platform/ble_transport.dart';
import 'package:loopchat/platform/lan_transport.dart';
import 'package:loopchat/platform/relay_transport.dart';
import 'package:loopchat/platform/socket_link.dart';

Future<void> until(bool Function() condition) async {
  final end = DateTime.now().add(const Duration(seconds: 10));
  while (!condition()) {
    if (DateTime.now().isAfter(end)) {
      throw TimeoutException('Network condition did not become true');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

class DeniedBluetooth extends BleTransport {
  int requests = 0;
  @override
  Future<void> initialize({bool requestEnable = false}) async {
    requests++;
    throw StateError('Simulated permission denial');
  }
}

Future<(SocketPacketLink, SocketPacketLink)> tcpPair() async {
  final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final accepted = server.first;
  final a = await Socket.connect(InternetAddress.loopbackIPv4, server.port);
  final b = await accepted;
  await server.close();
  return (
    SocketPacketLink(a, 'lan:test-a', true),
    SocketPacketLink(b, 'lan:test-b', false),
  );
}

Future<void> approve(PeerSession a, PeerSession b) async {
  await Future.wait([a.start(requestFriend: true), b.start()]);
  await until(() => b.stage == FriendStage.incoming);
  await b.accept();
  await until(() => a.stage == FriendStage.verifying);
  expect(a.code, b.code);
  await a.confirmCode(true);
  await b.confirmCode(true);
  await until(
    () => a.stage == FriendStage.trusted && b.stage == FriendStage.trusted,
  );
}

void main() {
  late DeviceIdentity alice, bob;
  setUpAll(() {
    alice = DeviceIdentity.generate();
    bob = DeviceIdentity.generate();
  });
  test(
    'REAL LOCAL LAN / SIMULATED denial: Bluetooth is requested once, Wi-Fi still works',
    () async {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
      );
      if (!interfaces.any((i) => i.addresses.any(isLocalAddress))) {
        markTestSkipped('No private local interface available');
        return;
      }
      final store = MemoryChatStore()
        ..agreementVersion = usageAgreementVersion
        ..agreementAcceptedAt = 1;
      final radio = DeniedBluetooth();
      final controller = LoopController(store, alice, transport: radio);
      addTearDown(() async {
        await controller.shutdown();
        controller.dispose();
      });
      await controller.enableNearby();
      expect(radio.requests, 1);
      expect(controller.lan.enabled, true);
      expect(controller.status, contains('Local Wi-Fi ready'));
    },
  );
  test(
    'REAL LOCAL WEBSOCKET: cancellation before pairing has no unhandled error',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = Completer<WebSocket>();
      final subscription = server.listen((request) async {
        final socket = await WebSocketTransformer.upgrade(request);
        socket.listen((_) {});
        accepted.complete(socket);
      });
      final link = WebSocketPacketLink(
        await WebSocket.connect('ws://127.0.0.1:${server.port}'),
        'relay:cancel',
        true,
      );
      final peer = await accepted.future;
      addTearDown(() async {
        await peer.close();
        await subscription.cancel();
        await server.close(force: true);
      });
      await link.close();
      await expectLater(link.paired.future, throwsStateError);
      await link.ended.future;
      await expectLater(link.send(Uint8List.fromList([1])), throwsStateError);
    },
  );
  test(
    'REAL LOCAL WSS: relay transport pairs, verifies identities and removes route',
    () async {
      final tls = SecurityContext()
        ..useCertificateChainBytes(utf8.encode(alice.certificate))
        ..usePrivateKeyBytes(utf8.encode(alice.privateKey));
      final server = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        tls,
      );
      final sockets = <WebSocket>[];
      final headers = <String?>[];
      final subscription = server.listen((request) async {
        headers.add(request.headers.value(HttpHeaders.authorizationHeader));
        final socket = await WebSocketTransformer.upgrade(request);
        sockets.add(socket);
        socket.listen(
          (dynamic packet) {
            for (final peer in sockets.where((p) => p != socket)) {
              peer.add(packet);
            }
          },
          onDone: () {
            for (final peer in sockets.where((p) => p != socket)) {
              unawaited(peer.close());
            }
          },
        );
        if (sockets.length == 2) {
          for (final peer in sockets) {
            peer.add('paired');
          }
        }
      });
      final clients = <HttpClient>[];
      Future<WebSocket> dial(RelayInvite invite) {
        // Only the generated local server certificate is allowed in this test.
        // Production has no certificate bypass; system WSS verification is used.
        final client = HttpClient()
          ..badCertificateCallback = (cert, host, port) =>
              certificateId(cert.pem) == alice.id;
        clients.add(client);
        return WebSocket.connect(
          'wss://127.0.0.1:${server.port}${invite.socketUri.path}',
          headers: {HttpHeaders.authorizationHeader: 'Bearer ${invite.key}'},
          customClient: client,
        );
      }

      final transportA = RelayTransport(dial: dial),
          transportB = RelayTransport(dial: dial);
      final invite = RelayInvite.create('wss://relay.example');
      final incomingA = transportA.incoming.first,
          incomingB = transportB.incoming.first;
      transportA.start(invite);
      transportB.start(RelayInvite.parse(invite.invitation));
      final links = await Future.wait([
        incomingA,
        incomingB,
      ]).timeout(const Duration(seconds: 8));
      final sa = MemoryChatStore(), sb = MemoryChatStore();
      final a = PeerSession(links[0], alice, sa),
          b = PeerSession(links[1], bob, sb);
      addTearDown(() async {
        await a.close();
        await b.close();
        await transportA.dispose();
        await transportB.dispose();
        for (final socket in sockets) {
          await socket.close();
        }
        for (final client in clients) {
          client.close(force: true);
        }
        await subscription.cancel();
        await server.close(force: true);
      });
      expect(headers, ['Bearer ${invite.key}', 'Bearer ${invite.key}']);
      await approve(a, b);
      final message = ChatMessage(
        id: randomId(),
        peerId: bob.id,
        senderId: alice.id,
        text: 'actual secure WebSocket relay carrier',
        timestamp: 300,
      );
      sa.messages.add(message);
      await a.sendMessage(message);
      await until(() => message.delivery == Delivery.delivered);
      await transportA.stop(invite.id);
      await transportB.stop(invite.id);
      await until(
        () => a.stage == FriendStage.closed && b.stage == FriendStage.closed,
      );
      expect(sa.friends.keys, [bob.id]);
    },
  );
  test(
    'REAL LOCAL TCP: encrypted ordered delivery, disconnect and pinned reconnect',
    () async {
      final sa = MemoryChatStore(), sb = MemoryChatStore();
      var (la, lb) = await tcpPair();
      var a = PeerSession(la, alice, sa), b = PeerSession(lb, bob, sb);
      addTearDown(() async {
        await a.close();
        await b.close();
      });
      await approve(a, b);
      for (var i = 0; i < 5; i++) {
        final message = ChatMessage(
          id: randomId(),
          peerId: bob.id,
          senderId: alice.id,
          text: 'offline Wi-Fi message $i 🚗',
          timestamp: 1000 + i,
        );
        sa.messages.add(message);
        await a.sendMessage(message);
      }
      await until(
        () => sa.messages.every((m) => m.delivery == Delivery.delivered),
      );
      expect(sb.messages.map((m) => m.timestamp), [
        1000,
        1001,
        1002,
        1003,
        1004,
      ]);
      await la.close();
      await until(
        () => a.stage == FriendStage.closed && b.stage == FriendStage.closed,
      );
      (la, lb) = await tcpPair();
      a = PeerSession(la, alice, sa, expectedIdentity: bob.id);
      b = PeerSession(lb, bob, sb, expectedIdentity: alice.id);
      await Future.wait([a.start(), b.start()]);
      await until(
        () => a.stage == FriendStage.trusted && b.stage == FriendStage.trusted,
      );
    },
  );
  test(
    'REAL LOCAL TCP: malformed oversized frame closes carrier; no false send',
    () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = server.first;
      final attacker = await Socket.connect(
        InternetAddress.loopbackIPv4,
        server.port,
      );
      final link = SocketPacketLink(await accepted, 'lan:malformed', false);
      await server.close();
      addTearDown(() async {
        attacker.destroy();
        await link.close();
      });
      final rejected = expectLater(
        link.packets,
        emitsError(isA<FormatException>()),
      );
      attacker.add([255, 255, 255, 255]);
      await attacker.flush();
      await rejected;
      await until(() => link.closed);
      await expectLater(link.send(Uint8List.fromList([1])), throwsStateError);
    },
  );
  test('Local discovery accepts only private/link-local IPv4 sources', () {
    for (final address in [
      '10.1.2.3',
      '172.16.1.1',
      '172.31.2.3',
      '192.168.1.2',
      '169.254.1.2',
    ]) {
      expect(isLocalAddress(InternetAddress(address)), true);
    }
    for (final address in [
      '8.8.8.8',
      '127.0.0.1',
      '172.32.1.1',
      '239.255.76.3',
      '::1',
    ]) {
      expect(isLocalAddress(InternetAddress(address)), false);
    }
  });
  test(
    'REAL LOCAL MULTICAST/TCP: automatic LAN discovery and encrypted friend message',
    () async {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
      );
      if (!interfaces.any((i) => i.addresses.any(isLocalAddress))) {
        markTestSkipped('No private local interface available');
        return;
      }
      // Isolate the synthetic peer pair from an actually running LoopChat.
      // Taking the first production-port advertisement can connect the test
      // to the user's real app instead of the intended second fixture.
      final reservation = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        0,
      );
      final port = reservation.port;
      reservation.close();
      final lanA = LanTransport(discoverySocketPort: port),
          lanB = LanTransport(discoverySocketPort: port);
      addTearDown(() async {
        await lanA.dispose();
        await lanB.dispose();
      });
      final found = lanA.peers.first.timeout(const Duration(seconds: 12));
      await Future.wait([lanA.start(), lanB.start()]);
      final peer = await found;
      final incoming = lanB.incoming.first.timeout(const Duration(seconds: 8));
      final linkA = await lanA.connect(peer.id), linkB = await incoming;
      final sa = MemoryChatStore(), sb = MemoryChatStore();
      final a = PeerSession(linkA, alice, sa), b = PeerSession(linkB, bob, sb);
      addTearDown(() async {
        await a.close();
        await b.close();
      });
      await approve(a, b);
      final message = ChatMessage(
        id: randomId(),
        peerId: bob.id,
        senderId: alice.id,
        text: 'automatic local Wi-Fi with no internet transport',
        timestamp: 100,
      );
      sa.messages.add(message);
      await a.sendMessage(message);
      await until(() => message.delivery == Delivery.delivered);
      expect(sb.messages.single.text, message.text);
    },
  );
  test(
    'Invitation round-trip preserves secret; rejects insecure and malformed addresses',
    () {
      final invite = RelayInvite.create('wss://relay.example');
      final guest = RelayInvite.parse(invite.invitation);
      expect(guest.room, invite.room);
      expect(guest.key, invite.key);
      expect(guest.host, false);
      expect(guest.id, invite.id);
      expect(guest.socketUri.path, endsWith('/guest'));
      for (final url in [
        'ws://relay.example',
        'https://relay.example',
        Uri(scheme: 'wss', userInfo: 'test:fixture', host: 'relay.example').toString(),
        'wss://relay.example/?token=x',
        'wss://relay.example/other',
      ]) {
        expect(() => RelayInvite.create(url), throwsFormatException);
      }
      expect(
        () => RelayInvite.parse('loopchat://relay?room=no'),
        throwsFormatException,
      );
      expect(
        () => RelayInvite.parse('${invite.invitation}&room=${invite.room}'),
        throwsFormatException,
      );
    },
  );
  test(
    'REAL LOCAL WEBSOCKET relay: inner TLS ciphertext and authenticated delivery',
    () async {
      // Local test relay uses ws://127.0.0.1 only. Production invitations require wss://.
      // This tests real network I/O, not a hosted Cloudflare deployment.
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final relaySockets = <WebSocket>[], captured = <int>[];
      final subscription = server.listen((request) async {
        final ws = await WebSocketTransformer.upgrade(request);
        relaySockets.add(ws);
        ws.listen(
          (dynamic bytes) {
            if (bytes is List<int>) {
              captured.addAll(bytes);
              for (final peer in relaySockets.where((p) => p != ws)) {
                peer.add(bytes);
              }
            }
          },
          onDone: () {
            for (final peer in relaySockets.where((p) => p != ws)) {
              unawaited(peer.close());
            }
          },
        );
        if (relaySockets.length == 2) {
          for (final peer in relaySockets) {
            peer.add('paired');
          }
        }
      });
      final la = WebSocketPacketLink(
        await WebSocket.connect('ws://127.0.0.1:${server.port}/host'),
        'relay:test',
        true,
      );
      final lb = WebSocketPacketLink(
        await WebSocket.connect('ws://127.0.0.1:${server.port}/guest'),
        'relay:test',
        false,
      );
      final sa = MemoryChatStore(), sb = MemoryChatStore();
      final a = PeerSession(la, alice, sa), b = PeerSession(lb, bob, sb);
      addTearDown(() async {
        await a.close();
        await b.close();
        for (final ws in relaySockets) {
          await ws.close();
        }
        await subscription.cancel();
        await server.close(force: true);
      });
      await Future.wait([la.paired.future, lb.paired.future]);
      await approve(a, b);
      final message = ChatMessage(
        id: randomId(),
        peerId: bob.id,
        senderId: alice.id,
        text: 'private message the relay cannot read 🛡️',
        timestamp: 200,
      );
      sa.messages.add(message);
      await a.sendMessage(message);
      await until(() => message.delivery == Delivery.delivered);
      expect(sb.messages.single.text, message.text);
      expect(
        utf8.decode(captured, allowMalformed: true),
        isNot(contains(message.text)),
      );
      await la.close();
      await until(
        () => a.stage == FriendStage.closed && b.stage == FriendStage.closed,
      );
    },
  );
}
