import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/identity.dart';
import 'package:loopchat/core/store.dart';
import 'package:loopchat/core/word_rules.dart';
import 'package:loopchat/platform/community_client.dart';
import 'package:loopchat/platform/online_directory.dart';
import 'package:loopchat/ui/banned_words_dialog.dart';

WordRule rule(String word, {String action = 'block', int minutes = 5}) =>
    WordRule.fromJson({
      'id': 'r' * 24,
      'word': word,
      'action': action,
      if (action == 'timeout') 'minutes': minutes,
    });

class _WordsDirectory extends OnlineDirectory {
  final Map<String, dynamic> projection;
  final calls = <Map<String, dynamic>>[];
  _WordsDirectory(DeviceIdentity identity, this.projection)
    : super(identity, 'wss://test.example');
  @override
  Future<Map<String, dynamic>> call(
    String action,
    Map<String, dynamic> data,
  ) async {
    calls.add(data);
    if (data['op'] == 'sync') {
      return {
        'version': 7,
        'features': <String>[],
        'servers': [projection],
        'heads': <String, dynamic>{},
      };
    }
    if (data['op'] == 'word-list') {
      return {
        'rules': [
          {
            'id': 'r' * 24,
            'word': 'forbidden',
            'action': 'timeout',
            'minutes': 3,
          },
        ],
        'version': 1,
        'more': false,
      };
    }
    if (data['op'] == 'word-violation') {
      return {
        'action': 'timeout',
        'until': DateTime.now().millisecondsSinceEpoch + 180000,
        'server': projection,
      };
    }
    throw StateError('Unexpected request ${data['op']}');
  }
}

Map<String, dynamic> serverView(String actor) => {
  'id': 's' * 24,
  'owner': 'a' * 64,
  'revision': 1,
  'name': 'Server',
  'description': '',
  'rules': '',
  'rulesVersion': 1,
  'public': false,
  'wordRuleCount': 1,
  'wordRuleVersion': 1,
  'permissions': ['view', 'history', 'send'],
  'members': {
    for (final id in ['a' * 64, actor])
      id: {
        'roles': <String>[],
        'name': 'Member',
        'username': 'member',
        'nickname': '',
      },
  },
  'roles': {
    'everyone': {
      'id': 'everyone',
      'name': 'Everyone',
      'position': 0,
      'allow': ['view', 'history', 'send'],
      'deny': <String>[],
      'color': 0xff69dbbd,
    },
  },
  'categories': <String, dynamic>{},
  'channels': {
    'c' * 24: {
      'id': 'c' * 24,
      'name': 'general',
      'type': 'text',
      'topic': '',
      'slowMode': 0,
      'overrides': <String, dynamic>{},
      'permissions': ['view', 'history', 'send'],
    },
  },
};

void main() {
  test(
    'Literal matching ignores case/whitespace and zero width but respects Unicode word boundaries',
    () {
      expect(matchWordRule('BAD\n phrase!', [rule('bad phrase')]), isNotNull);
      expect(matchWordRule('for\u200Bbidden', [rule('forbidden')]), isNotNull);
      expect(matchWordRule('class assignment', [rule('ass')]), isNull);
      expect(matchWordRule('كلمة أخرى', [rule('كلمة')]), isNotNull);
      expect(matchWordRule('كلمات', [rule('كلمة')]), isNull);
      expect(matchWordRule('a.b', [rule('a.b')]), isNotNull);
      expect(matchWordRule('axb', [rule('a.b')]), isNull);
    },
  );
  test(
    'Overlapping rules choose the strongest consequence and longest timeout',
    () {
      expect(
        matchWordRule('bad word', [
          rule('bad'),
          rule('word', action: 'kick'),
          rule('bad word', action: 'ban'),
        ])!.action,
        'ban',
      );
      expect(
        matchWordRule('bad word', [
          rule('bad', action: 'timeout', minutes: 2),
          rule('word', action: 'timeout', minutes: 8),
        ])!.minutes,
        8,
      );
    },
  );
  test(
    'A violating send sends only a rule reference and never queues message text',
    () async {
      final fixture =
          jsonDecode(
                await File(
                  '../.tools/directory-test-identities.json',
                ).readAsString(),
              )
              as List;
      final identity = DeviceIdentity.fromJson(
        Map<String, dynamic>.from(fixture[1]),
      );
      final store = MemoryChatStore(), view = serverView(identity.id);
      store.social.communities['servers'] = {'s' * 24: view};
      final directory = _WordsDirectory(identity, view);
      final client = CommunityClient(
        store,
        identity,
        service: () => directory,
        changed: () {},
        received: (_) {},
        report: (_) {},
      );
      await expectLater(
        client.sendText('s' * 24, 'c' * 24, 'forbidden secret text'),
        throwsA(isA<OnlineServiceException>()),
      );
      expect(store.messages, isEmpty);
      expect(directory.calls.map((e) => e['op']), [
        'word-list',
        'word-violation',
      ]);
      expect(jsonEncode(directory.calls), isNot(contains('secret text')));
      expect(directory.calls.last.containsKey('member'), false);
    },
  );
  test(
    'Timeout expiry refreshes cached permissions without requiring another metadata change',
    () async {
      final fixture =
          jsonDecode(
                await File(
                  '../.tools/directory-test-identities.json',
                ).readAsString(),
              )
              as List;
      final identity = DeviceIdentity.fromJson(
        Map<String, dynamic>.from(fixture[1]),
      );
      final store = MemoryChatStore(),
          expired = serverView(identity.id),
          active = serverView(identity.id);
      final until = DateTime.now().millisecondsSinceEpoch - 1000;
      expired['members'][identity.id]['timeoutUntil'] = until;
      active['members'][identity.id]['timeoutUntil'] = until;
      expired['permissions'] = ['view', 'history'];
      expired['channels']['c' * 24]['permissions'] = ['view', 'history'];
      store.social.communities['servers'] = {'s' * 24: expired};
      store.social.communities['version'] = 7;
      final directory = _WordsDirectory(identity, active);
      final client = CommunityClient(
        store,
        identity,
        service: () => directory,
        changed: () {},
        received: (_) {},
        report: (_) {},
      );
      await client.sync();
      expect(directory.calls.first['version'], -1);
      expect(client.servers.first.can('send', 'c' * 24), true);
      await client.sync();
      expect(directory.calls.lastWhere((c) => c['op'] == 'sync')['version'], 7);
    },
  );
  testWidgets(
    'Rule editor validates beside the field and saves the chosen timeout',
    (tester) async {
      final calls = <Map<String, dynamic>>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: BannedWordsDialog(
              remote: (op, data) async {
                if (op == 'word-list') return {'rules': [], 'more': false};
                calls.add(data);
                return {};
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Add banned word'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save rule'));
      await tester.pumpAndSettle();
      expect(find.text('Oops! Add the word or phrase first.'), findsOneWidget);
      await tester.enterText(find.byType(TextFormField).at(0), 'test phrase');
      await tester.enterText(find.byType(TextFormField).at(1), '12');
      await tester.tap(find.text('Save rule'));
      await tester.pumpAndSettle();
      expect(calls.single['word'], 'test phrase');
      expect(calls.single['minutes'], 12);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('Banned words scroll on a narrow screen with enlarged text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        builder: (ctx, child) => MediaQuery(
          data: MediaQuery.of(ctx).copyWith(textScaler: TextScaler.linear(2)),
          child: child!,
        ),
        home: Scaffold(
          body: BannedWordsDialog(
            remote: (op, data) async => {'rules': [], 'more': false},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'Manual timeout has a real duration and an explicit remove action',
    (tester) async {
      int? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async =>
                  result = await showServerTimeoutDialog(context),
              child: const Text('Open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), '0');
      await tester.tap(find.text('Apply timeout'));
      await tester.pumpAndSettle();
      expect(find.text('Choose 1–40,320 minutes.'), findsOneWidget);
      await tester.tap(find.text('Remove timeout'));
      await tester.pumpAndSettle();
      expect(result, 0);
    },
  );
}
