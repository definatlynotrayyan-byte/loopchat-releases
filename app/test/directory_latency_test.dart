import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/platform/online_directory.dart';

class TestHeaders extends Fake implements HttpHeaders {
  final Map<String, String> values;
  TestHeaders([this.values = const {}]);
  @override
  ContentType? contentType;
  @override
  String? value(String name) => values[name.toLowerCase()];
}

class TestResponse extends Fake implements HttpClientResponse {
  @override
  final int statusCode;
  final Map<String, dynamic> body;
  @override
  final HttpHeaders headers;
  TestResponse(this.body, {this.statusCode = 200, String? next})
    : headers = TestHeaders({'x-loopchat-nonce': ?next});
  @override
  Stream<List<int>> timeout(
    Duration timeLimit, {
    void Function(EventSink<List<int>>)? onTimeout,
  }) => Stream.value(utf8.encode(jsonEncode(body)));
}

class TestRequest extends Fake implements HttpClientRequest {
  final Future<TestResponse> Function(Map<String, dynamic>) respond;
  final bytes = <int>[];
  TestRequest(this.respond);
  @override
  final HttpHeaders headers = TestHeaders();
  @override
  bool followRedirects = true;
  @override
  void add(List<int> data) => bytes.addAll(data);
  @override
  Future<HttpClientResponse> close() {
    expect(followRedirects, isFalse);
    return respond(Map<String, dynamic>.from(jsonDecode(utf8.decode(bytes))));
  }
}

class TestClient extends Fake implements HttpClient {
  final Future<TestResponse> Function(String, Map<String, dynamic>) respond;
  TestClient(this.respond);
  @override
  Future<HttpClientRequest> postUrl(Uri uri) async {
    expect(uri.scheme, 'https');
    expect(uri.host, 'relay.example');
    return TestRequest((body) => respond(uri.path.split('/').last, body));
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late DeviceIdentity identity;
  setUpAll(() => identity = DeviceIdentity.generate());

  test(
    'REAL RSA / SIMULATED live transport: mail keeps signed proofs; lost response retries the same immutable payload over HTTPS',
    () async {
      var challenges = 0, httpActions = 0, liveActions = 0, drop = false;
      final payload = {
        'id': randomId(),
        'envelope': 'immutable-recipient-ciphertext',
        'peer': 'b' * 64,
        'alert': false,
      };
      final seen = <Map<String, dynamic>>[];
      final service = OnlineDirectory(
        identity,
        'wss://relay.example',
        client: TestClient((action, body) async {
          if (action == 'challenge') {
            challenges++;
            return TestResponse({'nonce': randomId()});
          }
          httpActions++;
          final data = verifyDirectoryProof(body, action, identity.id);
          if (action == 'mail-send') seen.add(data);
          return TestResponse({'ok': true}, next: randomId());
        }),
      );
      service.mailTransport = (action, proof) async {
        liveActions++;
        expect(action, 'mail-send');
        seen.add(verifyDirectoryProof(proof, action, identity.id));
        if (drop) throw DirectoryStreamUnavailable();
        return DirectoryStreamReply(200, {'ok': true}, randomId());
      };
      try {
        await service.call('mail-send', payload);
        expect(challenges, 1);
        expect(liveActions, 1);
        expect(httpActions, 0);
        drop = true;
        await service.call('mail-send', payload);
        expect(challenges, 2);
        expect(liveActions, 2);
        expect(httpActions, 1);
        expect(seen, [payload, payload, payload]);
        await service.call('unregister', {});
        expect(liveActions, 2);
        expect(httpActions, 2);
      } finally {
        service.close();
      }
    },
  );

  test(
    'Live authentication/permission errors are honest and never silently retried as successful sends',
    () async {
      var httpMutations = 0;
      final service = OnlineDirectory(
        identity,
        'wss://relay.example',
        client: TestClient((action, body) async {
          if (action == 'challenge') return TestResponse({'nonce': randomId()});
          httpMutations++;
          return TestResponse({'ok': true});
        }),
      );
      service.mailTransport = (action, proof) async =>
          const DirectoryStreamReply(403, {
            'error': 'Friendship required',
          }, null);
      try {
        await expectLater(
          service.call('mail-send', {}),
          throwsA(
            isA<OnlineServiceException>().having(
              (error) => error.status,
              'status',
              403,
            ),
          ),
        );
        expect(httpMutations, 0);
      } finally {
        service.close();
      }
    },
  );

  for (final modern in [false, true]) {
    test(
      'REAL RSA / SIMULATED HTTPS: ${modern ? 'one-use prefetched challenges remove a round trip' : 'legacy servers remain compatible'}',
      () async {
        var challenges = 0, actions = 0;
        final issued = <String>{};
        String issue() {
          final nonce = randomId();
          issued.add(nonce);
          return nonce;
        }

        final used = <String>{};
        final service = OnlineDirectory(
          identity,
          'wss://relay.example',
          client: TestClient((action, body) async {
            if (action == 'challenge') {
              challenges++;
              return TestResponse({'nonce': issue()});
            }
            expect(issued.remove(body['nonce']), isTrue);
            expect(used.add(body['nonce']), isTrue);
            expect(verifyDirectoryProof(body, action, identity.id), {
              'value': 7,
            });
            actions++;
            return TestResponse({'ok': true}, next: modern ? issue() : null);
          }),
        );
        try {
          for (var i = 0; i < 4; i++) {
            await service.call('sync', {'value': 7});
          }
          expect(actions, 4);
          expect(challenges, modern ? 1 : 4);
          await Future.wait([
            for (var i = 0; i < 4; i++) service.call('sync', {'value': 7}),
          ]);
          expect(actions, 8);
          expect(used, hasLength(8));
        } finally {
          service.close();
        }
      },
    );
  }

  test(
    'REAL RSA / SIMULATED restart: stale cached challenge retries once, other failures never retry a mutation',
    () async {
      var challenges = 0, attempts = 0, committed = 0;
      var rejectCached = false, unavailable = false;
      final service = OnlineDirectory(
        identity,
        'wss://relay.example',
        client: TestClient((action, body) async {
          if (action == 'challenge') {
            challenges++;
            return TestResponse({'nonce': randomId()});
          }
          verifyDirectoryProof(body, action, identity.id);
          attempts++;
          if (unavailable) {
            return TestResponse({'error': 'Offline'}, statusCode: 503);
          }
          if (rejectCached) {
            rejectCached = false;
            return TestResponse({
              'error': 'Authentication expired',
            }, statusCode: 401);
          }
          committed++;
          return TestResponse({'ok': true}, next: randomId());
        }),
      );
      try {
        await service.call('sync', {});
        rejectCached = true;
        await service.call('request', {});
        expect(challenges, 2);
        expect(attempts, 3);
        expect(committed, 2);
        unavailable = true;
        await expectLater(
          service.call('request', {}),
          throwsA(
            isA<OnlineServiceException>().having(
              (e) => e.status,
              'status',
              503,
            ),
          ),
        );
        expect(attempts, 4);
        expect(committed, 2);
      } finally {
        service.close();
      }
    },
  );

  test(
    'Prefetched challenges expire before the server window; malformed headers are ignored and close prevents reuse',
    () async {
      var now = DateTime(2026), challenges = 0, malformed = false;
      final service = OnlineDirectory(
        identity,
        'wss://relay.example',
        clock: () => now,
        client: TestClient((action, body) async {
          if (action == 'challenge') {
            challenges++;
            return TestResponse({'nonce': randomId()});
          }
          return TestResponse({
            'ok': true,
          }, next: malformed ? 'invalid' : randomId());
        }),
      );
      await service.call('sync', {});
      now = now.add(const Duration(seconds: 61));
      malformed = true;
      await service.call('sync', {});
      await service.call('sync', {});
      expect(challenges, 3);
      service.close();
      await expectLater(service.call('sync', {}), throwsStateError);
    },
  );
}
