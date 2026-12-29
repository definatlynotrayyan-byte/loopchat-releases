import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/platform/mailbox_hints.dart';
import 'package:loopchat/platform/online_directory.dart';

class HintDirectory extends OnlineDirectory {
  final registrations = <Map<String, dynamic>>[];
  HintDirectory(DeviceIdentity identity)
    : super(identity, 'wss://relay.example');
  @override
  Future<Map<String, dynamic>> call(
    String action,
    Map<String, dynamic> data,
  ) async {
    expect(action, 'background-token');
    registrations.add(data);
    return {'ok': true};
  }
}

void main() {
  test(
    'REAL sockets: signed RPC replies correlate independently of slow inbox work; timeout and close fall back safely',
    () async {
      final directory = HintDirectory(DeviceIdentity.generate());
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final sockets = <WebSocket>[];
      final received = <Map<String, dynamic>>[];
      var reply = true;
      server.listen((request) async {
        final socket = await WebSocketTransformer.upgrade(request);
        sockets.add(socket);
        socket.listen((raw) {
          final frame = Map<String, dynamic>.from(jsonDecode(raw));
          received.add(frame);
          if (reply) {
            socket.add(
              jsonEncode({
                'account': directory.identity.id,
                'kind': 'rpc-result',
                'id': frame['id'],
                'status': 200,
                'body': {'ok': true, 'request': frame['body']['value']},
                'nextNonce': randomId(),
              }),
            );
          }
        });
        socket.add(
          jsonEncode({
            'account': directory.identity.id,
            'rpc': 'signed-v1',
            'nextNonce': randomId(),
          }),
        );
      });
      final hold = Completer<void>();
      final hints = MailboxHints(
        directory,
        receiveMail: (row) async => true,
        synchronize: () => hold.future,
        rpcTimeout: const Duration(milliseconds: 120),
        connect: (uri, credential) =>
            WebSocket.connect('ws://127.0.0.1:${server.port}'),
      );
      Future<void> until(bool Function() ready) async {
        for (var i = 0; i < 200 && !ready(); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(ready(), isTrue);
      }

      try {
        hints.start();
        await until(
          () => directory.mailTransport != null && sockets.isNotEmpty,
        );
        await Future<void>.delayed(const Duration(milliseconds: 40));
        final answers = await Future.wait([
          for (var i = 0; i < 3; i++)
            directory.mailTransport!('mail-send', {'value': i}),
        ]);
        expect(answers.map((row) => row!.body['request']), [0, 1, 2]);
        expect(received.map((row) => row['id']).toSet(), hasLength(3));
        expect(hold.isCompleted, isFalse);
        reply = false;
        await expectLater(
          directory.mailTransport!('mail-ack', {'value': 4}),
          throwsA(isA<DirectoryStreamUnavailable>()),
        );
        expect(await directory.mailTransport!('mail-send', {}), isNull);
        await hints.close();
        expect(directory.mailTransport, isNull);
      } finally {
        if (!hold.isCompleted) hold.complete();
        await hints.close();
        for (final socket in sockets) {
          await socket.close();
        }
        await server.close(force: true);
        directory.close();
      }
    },
  );
  test(
    'REAL sockets: opt-in encrypted packets are account scoped and bounded; slow reconciliation does not stop arrival',
    () async {
      final identity = DeviceIdentity.generate(),
          directory = HintDirectory(DeviceIdentity.generate());
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
          sockets = <WebSocket>[];
      server.listen((request) async {
        sockets.add(await WebSocketTransformer.upgrade(request));
      });
      final received = <String>[];
      var syncs = 0;
      final hold = Completer<void>();
      final hints = MailboxHints(
        directory,
        connect: (uri, credential) =>
            WebSocket.connect('ws://127.0.0.1:${server.port}'),
        synchronize: () async {
          syncs++;
          await hold.future;
        },
        receiveMail: (row) async {
          received.add(row['id']);
          return true;
        },
      );
      Future<void> until(bool Function() ready) async {
        for (var i = 0; i < 200 && !ready(); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(ready(), isTrue);
      }

      try {
        hints.start();
        await until(() => syncs == 1 && sockets.isNotEmpty);
        expect(directory.registrations.single['delivery'], 'sealed-v1');
        sockets.last.add(
          jsonEncode({
            'account': identity.id,
            'kind': 'mail',
            'mail': {'id': 'wrong-account'},
          }),
        );
        for (final id in ['first', 'second', 'third']) {
          sockets.last.add(
            jsonEncode({
              'account': directory.identity.id,
              'kind': 'mail',
              'mail': {'id': id},
            }),
          );
        }
        await until(() => received.length == 3);
        expect(received, ['first', 'second', 'third']);
        expect(syncs, 1);
        expect(hold.isCompleted, isFalse);
      } finally {
        hold.complete();
        await hints.close();
        for (final socket in sockets) {
          await socket.close();
        }
        await server.close(force: true);
        directory.close();
      }
    },
  );
  test(
    'REAL loopback sockets: account-scoped hints coalesce, reconnect catches up and shutdown stops work',
    () async {
      final identity = DeviceIdentity.generate();
      final directory = HintDirectory(identity);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final sockets = <WebSocket>[];
      final connections = <String>[];
      server.listen((request) async {
        connections.add(request.headers.value('Authorization')!);
        sockets.add(await WebSocketTransformer.upgrade(request));
      });
      var syncs = 0;
      Completer<void>? hold;
      final hints = MailboxHints(
        directory,
        retryFloor: const Duration(milliseconds: 20),
        connect: (uri, credential) {
          expect(uri.path, '/v2/directory/events/${identity.id}');
          return WebSocket.connect(
            'ws://127.0.0.1:${server.port}',
            headers: {'Authorization': 'Bearer $credential'},
          );
        },
        synchronize: () async {
          syncs++;
          await hold?.future;
        },
      );
      Future<void> until(bool Function() done) async {
        for (var i = 0; i < 200 && !done(); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(done(), isTrue);
      }

      try {
        hints.start();
        await until(() => syncs == 1);
        expect(directory.registrations.single['channel'], 'foreground');
        expect(
          connections.single,
          'Bearer ${directory.registrations.single['token']}',
        );
        sockets.last.add('{invalid');
        sockets.last.add(jsonEncode({'account': 'b' * 64}));
        sockets.last.add('x' * 300);
        await Future<void>.delayed(const Duration(milliseconds: 80));
        expect(syncs, 1);
        hold = Completer<void>();
        for (var i = 0; i < 20; i++) {
          sockets.last.add(jsonEncode({'account': identity.id}));
        }
        await until(() => syncs == 2);
        // A real inbox request yields to the network. All hints arriving while
        // it is held require at most one follow-up, with no parallel fetches.
        await Future<void>.delayed(const Duration(milliseconds: 80));
        expect(syncs, 2);
        final release = hold;
        hold = null;
        release.complete();
        await until(() => syncs == 3);
        await sockets.last.close();
        await until(() => connections.length == 2 && syncs == 4);
        expect(directory.registrations, hasLength(2));
        await hints.close();
        await Future<void>.delayed(const Duration(milliseconds: 80));
        expect(connections, hasLength(2));
        expect(syncs, 4);
      } finally {
        if (hold != null && !hold.isCompleted) hold.complete();
        await hints.close();
        for (final socket in sockets) {
          await socket.close();
        }
        await server.close(force: true);
        directory.close();
      }
    },
  );
}
