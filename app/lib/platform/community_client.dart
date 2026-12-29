import '../core/message_mentions.dart';
import '../core/alert_policy.dart';
import 'dart:async';
import 'dart:convert';
import 'package:crypto/crypto.dart' as hashes;
import '../core/communities.dart';
import '../core/chat_controls.dart';
import '../core/social.dart';
import '../core/reaction_visual.dart';
import '../core/identity.dart';
import '../core/mailbox_crypto.dart';
import '../core/models.dart';
import '../core/store.dart';
import 'online_directory.dart';
import 'file_transfers.dart';
import '../core/file_attachment.dart';
import '../core/gifs.dart';
import '../core/server_layout.dart';
import '../core/word_rules.dart';

/// Uses the existing signed directory session, encrypted vault and JWS/JWE
/// implementation. Community authorization is enforced by the backend; it is
/// distinct from the owner-signed roster used by existing private group DMs.
class CommunityClient {
  final ChatStore store;
  final DeviceIdentity identity;
  final OnlineDirectory? Function() service;
  final void Function() changed;
  final void Function(ChatMessage) received;
  final void Function(Object) report;
  final FileTransfers Function()? transfers;
  FileTransfers? _ownedTransfers;
  Future<void>? _uploading;
  String? _uploadingId;
  Future<void>? _syncing, _outgoing;
  bool _outgoingAgain = false;
  Future<void> _committing = Future.value();
  final _rosters = <String, ({Map<String, dynamic> value, DateTime at})>{};
  final _wordRules = <String, ({int version, List<WordRule> rules})>{};

  Future<void> _checkWords(
    CommunityServer s,
    String channel,
    String text, {
    String? attempt,
  }) async {
    final version = s.data['wordRuleVersion'] as int? ?? 0;
    if ((s.data['wordRuleCount'] as int? ?? 0) == 0) return;
    var cached = _wordRules[s.id];
    WordRule? match;
    if (cached == null || cached.version != version) {
      final rules = <WordRule>[];
      var cacheBytes = 0;
      String? after;
      do {
        final page = await call('word-list', {'server': s.id, 'after': ?after});
        if (page['version'] != version) {
          _forceMetadata = true;
          throw OnlineServiceException(
            409,
            'Banned-word rules changed. Refresh and try again.',
          );
        }
        final raw = page['rules'];
        if (raw is! List || raw.length > 100) {
          throw const FormatException('Invalid word-rule page');
        }
        final pageRules = raw.map((r) => WordRule.fromJson(r as Map)).toList();
        match = matchWordRule(text, [?match, ...pageRules]);
        cacheBytes += pageRules.fold<int>(
          0,
          (n, r) => n + r.word.length * 2 + 128,
        );
        if (cacheBytes <= 65536) {
          rules.addAll(pageRules);
        } else {
          rules.clear();
        }
        if (page['more'] != true) break;
        final next = page['after'];
        if (next is! String || next == after) {
          throw const FormatException('Invalid banned-word cursor');
        }
        after = next;
      } while (true);
      if (cacheBytes <= 65536) {
        cached = (version: version, rules: rules);
        if (_wordRules.length >= 8) _wordRules.remove(_wordRules.keys.first);
        _wordRules[s.id] = cached;
      } else {
        _wordRules.remove(s.id);
      }
    } else {
      match = matchWordRule(text, cached.rules);
    }
    if (match == null) return;
    final result = await call('word-violation', {
      'server': s.id,
      'channel': channel,
      'rule': match.id,
      'version': version,
      'event': attempt ?? randomId(),
    });
    if (result['server'] is Map || result['removed'] is String) {
      await _apply(result);
    }
    _forceMetadata = true;
    final action = result['action'];
    throw OnlineServiceException(422, switch (action) {
      'timeout' =>
        'That message matches a banned word. You have a ${match.minutes}-minute timeout in this server.',
      'kick' =>
        'That message matches a banned word. You were kicked from this server.',
      'ban' =>
        'That message matches a banned word. You were banned from this server.',
      _ =>
        'Oops! That message contains a word this server blocks. Edit it and try again.',
    });
  }

  bool _again = false, _closed = false, _enabled = false, _foreground = true;
  String? _viewing;
  bool _forceMetadata = false;
  List<CommunityServer>? _views;
  Map<String, dynamic> get state => store.social.communities;
  Map<String, dynamic> map(String key) =>
      state.putIfAbsent(key, () => <String, dynamic>{}) as Map<String, dynamic>;
  CommunityClient(
    this.store,
    this.identity, {
    required this.service,
    required this.changed,
    required this.received,
    required this.report,
    this.transfers,
  });
  List<CommunityServer> get servers =>
      _views ??= (state['servers'] as Map? ?? const {}).values
          .map((s) => CommunityServer.fromJson(Map<String, dynamic>.from(s)))
          .toList();
  bool get active => _enabled || servers.isNotEmpty;
  ServerLayout get layout => ServerLayout.fromJson(
    (state['settings'] as Map?)?['layout'],
  ).synchronize(servers.map((server) => server.id));
  Future<void> saveLayout(ServerLayout layout) async {
    final settings = map('settings'), previous = settings['layout'];
    settings['layout'] = layout.toJson();
    try {
      await store.save();
    } catch (_) {
      if (previous == null) {
        settings.remove('layout');
      } else {
        settings['layout'] = previous;
      }
      rethrow;
    }
    changed();
  }

  String? get viewingChannel => _foreground ? _viewing : null;
  Set<String> get mutedServers =>
      Set<String>.from((state['settings'] as Map?)?['muted'] ?? []);
  Set<String> get mutedChannels => {
    for (final s in servers.where((s) => mutedServers.contains(s.id)))
      ...s.channels.keys,
  };
  Future<void> setMuted(String serverId, bool muted) async {
    final before = _copy(), ids = mutedServers;
    if (muted) {
      ids.add(serverId);
    } else {
      ids.remove(serverId);
    }
    map('settings')['muted'] = ids.toList();
    try {
      await store.save();
      changed();
    } catch (_) {
      _restore(before);
      rethrow;
    }
  }

  CommunityServer? serverForChannel(String channel) =>
      servers.where((s) => s.channels.containsKey(channel)).firstOrNull;
  String conversationKey(String channel) =>
      'community:${serverForChannel(channel)?.id ?? 'unknown'}:$channel';
  bool _inChannel(
    ChatMessage message,
    CommunityServer server,
    String channel,
  ) =>
      message.groupId == channel &&
      (message.communityServerId == server.id ||
          message.communityServerId == null &&
              !store.groups.containsKey(channel));
  int _readBefore(String channel) =>
      store.social.readOrder[conversationKey(channel)] ??
      (store.groups.containsKey(channel)
          ? 0
          : store.social.readOrder[channel] ?? 0);
  String draft(String channel) =>
      store.social.drafts[conversationKey(channel)] ??
      (store.groups.containsKey(channel)
          ? ''
          : store.social.drafts[channel] ?? '');
  Future<void> saveDraft(String channel, String text) async {
    if (serverForChannel(channel) == null || text.length > 4096) {
      throw const FormatException('Invalid community draft');
    }
    final previous = Map<String, String>.of(store.social.drafts);
    final key = conversationKey(channel);
    if (!store.groups.containsKey(channel)) store.social.drafts.remove(channel);
    if (text.isEmpty) {
      store.social.drafts.remove(key);
    } else {
      if (!store.social.drafts.containsKey(key) &&
          store.social.drafts.length >= 100) {
        store.social.drafts.addAll(previous);
        throw StateError('Draft limit reached');
      }
      store.social.drafts[key] = text;
    }
    try {
      await store.save();
    } catch (_) {
      store.social.drafts
        ..clear()
        ..addAll(previous);
      rethrow;
    }
  }

  CommunityServer server(String id) => servers.firstWhere(
    (s) => s.id == id,
    orElse: () =>
        throw StateError('Community unavailable. Refresh your servers.'),
  );
  Future<Map<String, dynamic>> call(String op, Map<String, dynamic> data) {
    if (_closed) throw StateError('Account is closing');
    final directory = service();
    if (directory == null) {
      throw StateError('Connect to the internet before managing communities.');
    }
    return directory.call('community', {'op': op, ...data});
  }

  Future<void> open() async {
    _enabled = true;
    await sync(force: true);
  }

  Map<String, dynamic> _copy() =>
      Map<String, dynamic>.from(jsonDecode(jsonEncode(state)));

  // Network requests run independently. Commits share one queue so a failed
  // inbox save cannot roll back a newer outbox acceptance (or the reverse).
  Future<T> _commit<T>(Future<T> Function() action) {
    final next = _committing.then((_) => action());
    _committing = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  void _restore(Map<String, dynamic> before) {
    state
      ..clear()
      ..addAll(before);
    _views = null;
  }

  Future<void> _apply(Map<String, dynamic> result, {bool? muted}) async {
    if (_closed) return;
    final before = _copy();
    try {
      if (result['server'] != null) {
        final s = CommunityServer.fromJson(
          Map<String, dynamic>.from(result['server']),
        );
        map('servers')[s.id] = s.data;
        if (muted != null) {
          final ids = mutedServers;
          if (muted) {
            ids.add(s.id);
          } else {
            ids.remove(s.id);
          }
          map('settings')['muted'] = ids.toList();
        }
      }
      if (result['removed'] is String) map('servers').remove(result['removed']);
      _views = null;
      await store.save();
      changed();
    } catch (_) {
      _restore(before);
      rethrow;
    }
  }

  Future<String> create(
    String name, {
    String description = '',
    bool public = false,
    String template = 'friends',
  }) async {
    _enabled = true;
    final id = randomId();
    await _apply(
      await call('create', {
        'id': id,
        'name': name,
        'description': description,
        'public': public,
        'template': template,
      }),
    );
    return id;
  }

  Future<Map<String, dynamic>> previewInvite(String invite) =>
      call('invite-preview', {'invite': invite});
  Future<void> join({
    String? invite,
    String? server,
    int? rulesVersion,
    bool notify = false,
  }) async {
    _enabled = true;
    final result = await call('join', {
      'invite': ?invite,
      'server': ?server,
      'rulesVersion': ?rulesVersion,
    });
    await _apply(result, muted: !notify);
  }

  Future<Map<String, dynamic>> command(
    String id,
    String op, [
    Map<String, dynamic> values = const {},
  ]) async {
    final result = await call(op, {
      'server': id,
      'revision': server(id).revision,
      ...values,
    });
    await _apply(result);
    return result;
  }

  Future<void> sendText(
    String serverId,
    String channel,
    String text, {
    String? reply,
    bool clearDraft = false,
    FileAttachment? file,
    GifBookmark? gif,
  }) async {
    final s = server(serverId);
    if (!s.can('send', channel) || !s.can('history', channel)) {
      throw StateError('You cannot send to this channel.');
    }
    if (gif != null) {
      GifBookmark.fromJson(gif.toJson());
      if (file != null) {
        throw StateError('Send a GIF or a file, one at a time.');
      }
      if (text.trim().isEmpty) text = gif.page;
    }
    if (text.trim().isEmpty && file == null ||
        text.length > 4096 ||
        text.contains('\u0000')) {
      throw StateError('Write a message of up to 4,096 characters.');
    }
    final safety = s.data['safety'] as Map? ?? const {};
    await _checkWords(s, channel, text);
    if (!s.can('manageMessage', channel)) {
      final mentions = RegExp(
        r'@(?:everyone|here|[A-Za-z0-9_]{1,32})',
      ).allMatches(text).length;
      final links = RegExp(
        r'https?://',
        caseSensitive: false,
      ).allMatches(text).length;
      if (mentions > (safety['mentions'] as int? ?? 10) ||
          links > (safety['links'] as int? ?? 8)) {
        throw StateError(
          'This message exceeds the server mention or link limit.',
        );
      }
      if (RegExp(r'@(everyone|here)\b').hasMatch(text) &&
          !s.can('mentionEveryone', channel)) {
        throw StateError('You do not have permission to mention everyone.');
      }
    }
    if (file != null) {
      FileAttachment.fromJson(file.toJson());
      if (!supportsMedia ||
          !s.can('upload', channel) ||
          file.voiceRecording && !s.can('voiceMessage', channel)) {
        throw StateError('You cannot upload this attachment in this channel.');
      }
    }
    if (map('pending').length >= 200 || store.messages.length >= 10000) {
      throw StateError('Local message storage is full.');
    }
    final message = ChatMessage(
      id: randomId(),
      peerId: identity.id,
      senderId: identity.id,
      text: text,
      timestamp: DateTime.now().millisecondsSinceEpoch,
      groupId: channel,
      communityServerId: serverId,
      replyTo: reply,
      file: file,
      gif: gif,
    );
    message.timelineOrder =
        store.messages.fold<int>(
          0,
          (n, m) => m.timelineOrder > n ? m.timelineOrder : n,
        ) +
        1;
    final draftKey = conversationKey(channel);
    final previousDraft = store.social.drafts[draftKey];
    final legacyDraft = store.groups.containsKey(channel)
        ? null
        : store.social.drafts[channel];
    if (clearDraft) {
      store.social.drafts.remove(draftKey);
      if (!store.groups.containsKey(channel)) {
        store.social.drafts.remove(channel);
      }
    }
    store.messages.add(message);
    final commandName = RegExp(
      r'^/([a-z][a-z0-9_-]{0,23})(?:\s|$)',
    ).firstMatch(text)?.group(1);
    final commands = (s.data['commands'] as List? ?? const [])
        .where((v) => v['channel'] == channel && v['command'] == commandName)
        .toList();
    map('pending')[message.id] = {
      'server': serverId,
      'channel': channel,
      if (commands.length == 1)
        'command': {'member': commands.single['member'], 'name': commandName},
    };
    try {
      await store.save();
    } catch (_) {
      store.messages.remove(message);
      map('pending').remove(message.id);
      if (clearDraft && previousDraft != null) {
        store.social.drafts.putIfAbsent(draftKey, () => previousDraft);
      }
      if (clearDraft && legacyDraft != null) {
        store.social.drafts.putIfAbsent(channel, () => legacyDraft);
      }
      rethrow;
    }
    changed();
    unawaited(sendPending().catchError(report));
    unawaited(sync().catchError(report));
  }

  Future<void> retryMessage(ChatMessage message) async {
    final s = serverForChannel(message.groupId ?? '');
    if (message.senderId != identity.id ||
        message.deletedAt != null ||
        s == null ||
        message.communityServerId != s.id ||
        !s.can('send', message.groupId) ||
        !s.can('history', message.groupId)) {
      throw StateError(
        'You no longer have permission to send in this channel.',
      );
    }
    if (message.mailboxUploaded) return;
    final before = _copy(), prior = message.delivery;
    message.delivery = Delivery.pending;
    map('failures').remove(message.id);
    map('pending')[message.id] = {'server': s.id, 'channel': message.groupId};
    try {
      await store.save();
    } catch (_) {
      message.delivery = prior;
      _restore(before);
      rethrow;
    }
    changed();
    unawaited(sync(force: true).catchError(report));
  }

  Future<void> _markAccepted(
    ChatMessage message,
    Map<String, dynamic> row,
    Map<String, dynamic> accepted,
  ) => _commit(() async {
    if (accepted['sequence'] is! int ||
        accepted['sequence'] < 1 ||
        accepted['receivedAt'] is! int ||
        accepted['receivedAt'] < 1) {
      throw const FormatException('Invalid message acceptance');
    }
    final previous = (
      message.mailboxUploaded,
      message.delivery,
      message.serverSequence,
      message.serverReceivedAt,
    );
    message.mailboxUploaded = true;
    if (message.delivery != Delivery.delivered &&
        message.delivery != Delivery.declined) {
      message.delivery = Delivery.sent;
    }
    message.serverSequence = accepted['sequence'];
    message.serverReceivedAt = accepted['receivedAt'];
    map('pending').remove(message.id);
    try {
      await store.save();
    } catch (_) {
      message.mailboxUploaded = previous.$1;
      message.delivery = previous.$2;
      message.serverSequence = previous.$3;
      message.serverReceivedAt = previous.$4;
      map('pending')[message.id] = row;
      rethrow;
    }
    changed();
  });

  // null means the lookup itself failed: retain the queue instead of inventing
  // either a successful send or a permanent rejection.
  Future<bool?> _reconcileAccepted(
    ChatMessage message,
    Map<String, dynamic> row,
  ) async {
    if (row['envelopes'] is! Map ||
        !(state['features'] as List? ?? const []).contains('acceptance-v1')) {
      return false;
    }
    final envelopes =
        (row['envelopes'] as Map).entries.map((e) => [e.key, e.value]).toList()
          ..sort((a, b) => (a.first as String).compareTo(b.first as String));
    final basePayload = message.file == null
        ? envelopes
        : {
            'attachment': message.file!.id,
            'voice': message.file!.voiceRecording,
            'envelopes': envelopes,
          };
    final commandPayload = row['command'] == null
        ? basePayload
        : {'command': row['command'], 'payload': basePayload};
    final payload = row['mentions'] == null
        ? commandPayload
        : {'mentions': row['mentions'], 'payload': commandPayload};
    Map<String, dynamic> proof;
    try {
      proof = await call('send-status', {
        'server': row['server'],
        'channel': row['channel'],
        'id': message.id,
        'hash': hashes.sha256
            .convert(utf8.encode(jsonEncode(payload)))
            .toString(),
      });
    } catch (error) {
      report(error);
      return null;
    }
    if (proof['accepted'] == false) return false;
    if (proof['accepted'] != true) {
      report(const FormatException('Invalid message acceptance lookup'));
      return null;
    }
    await _markAccepted(message, row, proof);
    return true;
  }

  Future<void> _failPending(
    ChatMessage message,
    Map<String, dynamic> row,
    String reason,
  ) => _commit(() async {
    if (message.mailboxUploaded) return;
    final previous = message.delivery, prior = map('failures')[message.id];
    message.delivery = Delivery.failed;
    map('failures')[message.id] = reason;
    map('pending').remove(message.id);
    try {
      await store.save();
    } catch (_) {
      message.delivery = previous;
      map('pending')[message.id] = row;
      if (prior == null) {
        map('failures').remove(message.id);
      } else {
        map('failures')[message.id] = prior;
      }
      rethrow;
    }
    changed();
  });

  bool get supportsControls =>
      (state['features'] as List? ?? const []).contains('controls-v1');
  bool get supportsMedia =>
      (state['features'] as List? ?? const []).contains('media-v1');
  FileTransfers _files() =>
      transfers?.call() ?? (_ownedTransfers ??= FileTransfers(service()!));
  Map<String, Object> _fileScope(ChatMessage message) => {
    'server': message.communityServerId!,
    'channel': message.groupId!,
    'voice': message.file!.voiceRecording,
  };
  Future<void> _pumpUploads() =>
      _uploading ??= _uploadFiles().whenComplete(() => _uploading = null);
  Future<void> _uploadFiles() async {
    await _cancelUploads();
    for (final entry in map('pending').entries.toList()) {
      if (_closed || service() == null) return;
      final row = Map<String, dynamic>.from(entry.value);
      final m = store.messages
          .where(
            (m) =>
                m.id == entry.key &&
                m.communityServerId == row['server'] &&
                m.senderId == identity.id,
          )
          .firstOrNull;
      if (m == null ||
          m.file == null ||
          m.fileUploaded ||
          m.filePaused ||
          m.delivery == Delivery.failed ||
          m.delivery == Delivery.declined ||
          m.deletedAt != null ||
          (row['retryAt'] as int? ?? 0) >
              DateTime.now().millisecondsSinceEpoch) {
        continue;
      }
      try {
        final s = server(m.communityServerId!);
        if (!supportsMedia ||
            !s.can('send', m.groupId) ||
            !s.can('upload', m.groupId) ||
            m.file!.voiceRecording && !s.can('voiceMessage', m.groupId)) {
          throw OnlineServiceException(403, 'Attachment permission changed');
        }
        final roster = await call('channel', {
          'server': s.id,
          'channel': m.groupId,
        });
        final recipients = Map<String, dynamic>.from(roster['recipients']);
        if (utf8.encode(jsonEncode(recipients)).length > 1000000 ||
            !recipients.containsKey(identity.id)) {
          throw const FormatException('Invalid attachment roster');
        }
        _uploadingId = m.file!.id;
        await _files().upload(
          m.file!,
          recipients.keys.where((id) => id != identity.id).toList()..sort(),
          community: _fileScope(m),
        );
        if (_closed) return;
        if (m.delivery == Delivery.declined ||
            !map('pending').containsKey(m.id)) {
          continue;
        }
        m.fileUploaded = true;
        try {
          await store.save();
        } catch (_) {
          m.fileUploaded = false;
          rethrow;
        }
        changed();
        unawaited(sendPending().catchError(report));
        unawaited(sync().catchError(report));
      } on TransferPaused {
        // A paused upload must not prevent ordinary messages from synchronizing.
      } on OnlineServiceException catch (error) {
        if ([400, 403, 404, 410, 413, 426, 507].contains(error.status)) {
          await _failPending(m, row, error.message);
        } else {
          row['retryAt'] = DateTime.now().millisecondsSinceEpoch + 5000;
          map('pending')[entry.key] = row;
          await store.save();
        }
        changed();
      } finally {
        _uploadingId = null;
      }
    }
  }

  void resumeUpload(ChatMessage message) {
    if (message.file != null) _files().resume(message.file!.id);
    unawaited(sendPending().catchError(report));
    unawaited(sync().catchError(report));
  }

  Future<void> cancelUpload(ChatMessage message) async {
    final file = message.file;
    if (file == null ||
        message.senderId != identity.id ||
        message.mailboxUploaded) {
      throw StateError('Only your unfinished upload can be cancelled.');
    }
    final before = _copy(), prior = (message.delivery, message.filePaused);
    message.filePaused = true;
    if (_uploadingId == file.id) _files().pause(file.id);
    message.delivery = Delivery.declined;
    map('pending').remove(message.id);
    map('cancellations')[file.id] = true;
    try {
      await store.save();
    } catch (_) {
      message.delivery = prior.$1;
      message.filePaused = prior.$2;
      _restore(before);
      rethrow;
    }
    changed();
    unawaited(sendPending().catchError(report));
    unawaited(sync().catchError(report));
  }

  Future<void> _cancelUploads() async {
    for (final id in map('cancellations').keys.toList()) {
      if (_closed || service() == null) return;
      if (_uploadingId == id) continue;
      try {
        await service()!.call('file-cancel', {'id': id});
      } on OnlineServiceException catch (error) {
        if (![403, 404, 409, 410].contains(error.status)) continue;
      }
      final value = map('cancellations').remove(id);
      try {
        await store.save();
      } catch (_) {
        map('cancellations')[id] = value;
        rethrow;
      }
    }
  }

  bool changePending(ChatMessage message) => map('controls').values.any(
    (row) =>
        (row as Map)['mutation']['message'] == message.id &&
        row['channel'] == message.groupId,
  );
  bool changeFailed(ChatMessage message) => map('failedControls').values.any(
    (row) =>
        (row as Map)['mutation']['message'] == message.id &&
        row['channel'] == message.groupId,
  );

  void _allowChange(CommunityServer s, ChatMessage message, MutationKind kind) {
    if (message.communityServerId != s.id ||
        !message.mailboxUploaded && message.senderId == identity.id ||
        !s.can('view', message.groupId) ||
        !s.can('history', message.groupId)) {
      throw StateError('Refresh this channel before changing the message.');
    }
    final allowed = switch (kind) {
      MutationKind.edit =>
        message.senderId == identity.id && s.can('send', message.groupId),
      MutationKind.delete =>
        message.senderId == identity.id ||
            s.can('manageMessage', message.groupId),
      MutationKind.reaction => s.can('react', message.groupId),
      MutationKind.pin => s.can('pin', message.groupId),
    };
    if (!allowed || message.deletedAt != null) {
      throw StateError('You cannot change this message.');
    }
  }

  Future<void> changeMessage(
    ChatMessage message,
    MutationKind kind, {
    String? text,
    String? emoji,
    ReactionVisual? visual,
    bool? active,
  }) async {
    if (!supportsControls) {
      throw StateError('Connect to enable message actions in this community.');
    }
    final s = server(message.communityServerId ?? '');
    _allowChange(s, message, kind);
    if (kind == MutationKind.edit) {
      await _checkWords(s, message.groupId!, text ?? '');
    }
    if (map('controls').length + map('failedControls').length >= 200) {
      throw StateError('Queued message changes are full.');
    }
    if (changePending(message)) {
      throw StateError('A change to this message is already queued.');
    }
    final event = ChatMutation(
      id: randomId(),
      peerId: identity.id,
      messageId: message.id,
      messageSenderId: message.senderId,
      groupId: message.groupId,
      kind: kind,
      timestamp: DateTime.now().millisecondsSinceEpoch,
      text: text,
      emoji: emoji,
      visual: visual ?? message.reactionVisuals[emoji],
      active: active,
    );
    map('controls')[event.id] = {
      'server': s.id,
      'channel': message.groupId,
      'mutation': event.toJson(includePeer: false),
    };
    try {
      await store.save();
    } catch (_) {
      map('controls').remove(event.id);
      rethrow;
    }
    changed();
    unawaited(sendPending().catchError(report));
    unawaited(sync().catchError(report));
  }

  Future<void> retryChanges(ChatMessage message) async {
    final before = _copy(), s = server(message.communityServerId ?? '');
    for (final entry in map('failedControls').entries.toList()) {
      final row = entry.value as Map;
      final event = ChatMutation.fromJson(
        Map<String, dynamic>.from(row['mutation']),
        routedPeer: identity.id,
      );
      if (event.messageId != message.id || event.groupId != message.groupId) {
        continue;
      }
      _allowChange(s, message, event.kind);
      map('controls')[entry.key] = Map<String, dynamic>.from(row)
        ..remove('retryAt');
      map('failedControls').remove(entry.key);
    }
    try {
      await store.save();
    } catch (_) {
      _restore(before);
      rethrow;
    }
    changed();
    unawaited(sync(force: true).catchError(report));
  }

  Future<Map<String, int>> _flushControls() async {
    final heads = <String, int>{};
    for (final entry in map('controls').entries.toList()) {
      if (_closed) return heads;
      final row = Map<String, dynamic>.from(entry.value);
      if ((row['retryAt'] as int? ?? 0) >
          DateTime.now().millisecondsSinceEpoch) {
        continue;
      }
      final event = ChatMutation.fromJson(
        Map<String, dynamic>.from(row['mutation']),
        routedPeer: identity.id,
      );
      try {
        final s = servers.where((s) => s.id == row['server']).firstOrNull;
        if (s == null) {
          throw OnlineServiceException(403, 'Community access changed');
        }
        final target = store.messages
            .where(
              (m) =>
                  m.id == event.messageId &&
                  m.senderId == event.messageSenderId &&
                  m.communityServerId == s.id &&
                  m.groupId == row['channel'],
            )
            .firstOrNull;
        if (target == null) {
          throw OnlineServiceException(404, 'Message unavailable');
        }
        try {
          _allowChange(s, target, event.kind);
        } on StateError {
          throw OnlineServiceException(403, 'Message access changed');
        }
        if (event.kind == MutationKind.edit) {
          await _checkWords(
            s,
            row['channel'] as String,
            event.text ?? '',
            attempt: event.id,
          );
        }
        if (row['envelopes'] == null) {
          final channel = await call('channel', {
            'server': s.id,
            'channel': row['channel'],
            'target': event.messageId,
            'action': event.kind.name,
          });
          final recipients = channel['recipients'];
          if (recipients is! Map ||
              utf8.encode(jsonEncode(recipients)).length > 1000000 ||
              !recipients.containsKey(identity.id)) {
            throw const FormatException('Invalid encrypted control roster');
          }
          final envelopes = <String, String>{};
          for (final recipient in recipients.entries) {
            final certificate = recipient.value['certificate'];
            if (certificate is! String ||
                certificateId(certificate) != recipient.key) {
              throw const FormatException(
                'Control recipient identity mismatch',
              );
            }
            envelopes[recipient.key] =
                await MailboxCrypto.seal(identity, certificate, {
                  'kind': 'community-control',
                  'id': event.id,
                  'server': s.id,
                  'channel': row['channel'],
                  'control': event.toJson(includePeer: false),
                });
          }
          row['envelopes'] = envelopes;
          row['revision'] = channel['revision'];
          final previous = map('controls')[entry.key];
          map('controls')[entry.key] = row;
          try {
            await store.save();
          } catch (_) {
            map('controls')[entry.key] = previous;
            rethrow;
          }
        }
        final accepted = await call('send', {
          'server': row['server'],
          'channel': row['channel'],
          'id': event.id,
          'revision': row['revision'],
          'envelopes': row['envelopes'],
          'action': event.kind.name,
          'target': event.messageId,
          if (event.kind == MutationKind.edit &&
              s.data['wordRuleVersion'] != null)
            'wordVersion': s.data['wordRuleVersion'],
        });
        if (_closed) return heads;
        if (accepted['sequence'] is! int || accepted['sequence'] < 1) {
          throw const FormatException('Invalid control acceptance');
        }
        heads[row['channel']] = accepted['sequence'];
        map('controls').remove(entry.key);
        try {
          await store.save();
        } catch (_) {
          map('controls')[entry.key] = row;
          rethrow;
        }
        changed();
      } on OnlineServiceException catch (e) {
        final prior = _copy();
        if ([400, 403, 404, 410, 413, 422, 426, 507].contains(e.status)) {
          map('controls').remove(entry.key);
          map('failedControls')[entry.key] = row;
        } else {
          if (e.status == 409) {
            row.remove('envelopes');
            row.remove('revision');
            _forceMetadata = true;
          }
          row['retryAt'] = DateTime.now().millisecondsSinceEpoch + 2000;
          map('controls')[entry.key] = row;
        }
        try {
          await store.save();
        } catch (_) {
          _restore(prior);
          rethrow;
        }
        changed();
      }
    }
    return heads;
  }

  void setForeground(bool foreground) {
    _foreground = foreground;
    if (foreground && _viewing != null) {
      unawaited(markRead(_viewing!).catchError(report));
    }
  }

  void viewing(String? channel) {
    if (_viewing == channel) return;
    _viewing = channel;
    if (channel != null && _foreground) {
      unawaited(markRead(channel).catchError(report));
    }
  }

  Future<void> markRead(String channel) async {
    final s = serverForChannel(channel);
    if (s == null || !s.can('history', channel) || !_foreground) return;
    final key = conversationKey(channel);
    final before = _copy(), prior = store.social.readOrder[key];
    final readBefore = _readBefore(channel);
    final messages = store.messages
        .where((m) => _inChannel(m, s, channel))
        .toList();
    final latest = messages.fold<int>(
      readBefore,
      (n, m) => m.timelineOrder > n ? m.timelineOrder : n,
    );
    if (latest <= readBefore) return;
    store.social.readOrder[key] = latest;
    if (store.social.readReceipts) {
      for (final m in messages.where(
        (m) =>
            m.senderId != identity.id &&
            m.deletedAt == null &&
            m.timelineOrder > readBefore,
      )) {
        map('acks')['$channel:${m.id}'] = {
          'server': s.id,
          'channel': channel,
          'id': m.id,
          'read': true,
        };
      }
    }
    try {
      await store.save();
    } catch (_) {
      _restore(before);
      if (prior == null) {
        store.social.readOrder.remove(key);
      } else {
        store.social.readOrder[key] = prior;
      }
      rethrow;
    }
    changed();
    unawaited(sendPending().catchError(report));
    unawaited(sync().catchError(report));
  }

  int unread(String channel) {
    final s = serverForChannel(channel);
    if (s == null || !s.can('view', channel) || !s.can('history', channel)) {
      return 0;
    }
    final c = s.channels[channel];
    if (c?['parent'] != null && !(c['members'] as List).contains(identity.id)) {
      return 0;
    }
    return store.messages
        .where(
          (m) =>
              _inChannel(m, s, channel) &&
              m.deletedAt == null &&
              m.senderId != identity.id &&
              m.timelineOrder > _readBefore(channel),
        )
        .length;
  }

  /// One history pass for all server badges and forum lists. Rebuilding each
  /// channel badge must not rescan the entire message database separately.
  Map<String, int> mentionCounts() {
    final result = <String, int>{}, seen = <String>{};
    final originals = {
      for (final m in store.messages)
        (m.communityServerId, m.groupId ?? m.peerId, m.id): m,
    };
    for (final m in store.messages) {
      if (m.communityServerId == null ||
          m.deletedAt != null ||
          m.senderId == identity.id ||
          !messageNeedsAttention(
            m,
            identity.id,
            original:
                originals[(
                  m.communityServerId,
                  m.groupId ?? m.peerId,
                  m.replyTo,
                )],
          ) ||
          !seen.add('${m.communityServerId}:${m.id}')) {
        continue;
      }
      final s = servers.where((s) => s.id == m.communityServerId).firstOrNull;
      if (s == null ||
          !s.can('history', m.groupId) ||
          m.timelineOrder <= _readBefore(m.groupId!)) {
        continue;
      }
      result[s.id] = (result[s.id] ?? 0) + 1;
    }
    return result;
  }

  Map<String, Map<String, ({int messages, int unread, int latest})>>
  activityIndex() {
    final result =
        <String, Map<String, ({int messages, int unread, int latest})>>{};
    final owners = <String, List<CommunityServer>>{};
    final followed = <String, bool>{}, read = <String, int>{};
    for (final server in servers) {
      final rows = result[server.id] = {};
      for (final channel in server.channels.values) {
        final id = channel['id'] as String;
        owners.putIfAbsent(id, () => []).add(server);
        if (!server.can('view', id) || !server.can('history', id)) continue;
        rows[id] = (
          messages: 0,
          unread: 0,
          latest: channel['createdAt'] as int? ?? 0,
        );
        followed['${server.id}:$id'] =
            channel['parent'] == null ||
            (channel['members'] as List).contains(identity.id);
        read['${server.id}:$id'] = _readBefore(id);
      }
    }
    for (final message in store.messages) {
      final channel = message.groupId;
      if (channel == null ||
          message.deletedAt != null ||
          message.delivery == Delivery.declined) {
        continue;
      }
      final candidates = owners[channel];
      if (candidates == null) continue;
      final server = message.communityServerId != null
          ? candidates
                .where((s) => s.id == message.communityServerId)
                .firstOrNull
          : !store.groups.containsKey(channel) && candidates.length == 1
          ? candidates.single
          : null;
      if (server == null) continue;
      final previous = result[server.id]![channel];
      if (previous == null) continue;
      final scope = '${server.id}:$channel';
      result[server.id]![channel] = (
        messages: previous.messages + 1,
        unread:
            previous.unread +
            (followed[scope] == true &&
                    message.senderId != identity.id &&
                    message.timelineOrder > read[scope]!
                ? 1
                : 0),
        latest: message.timestamp > previous.latest
            ? message.timestamp
            : previous.latest,
      );
    }
    return result;
  }

  Future<void> sync({bool force = false}) {
    // A timeout expiring does not itself change server metadata. Ask for a
    // fresh permission projection once so cached denies cannot last forever.
    final now = DateTime.now().millisecondsSinceEpoch;
    if (servers.any(
      (s) =>
          (s.members[identity.id]?['timeoutUntil'] as int? ?? 0) > 0 &&
          (s.members[identity.id]?['timeoutUntil'] as int) <= now &&
          !s.can('send'),
    )) {
      _forceMetadata = true;
    }
    if (_closed || !active || service() == null) return Future.value();
    if (force) _forceMetadata = true;
    _again = true;
    final refresh = _syncing ??= _drain().whenComplete(() => _syncing = null);
    return refresh.then((_) => sendPending());
  }

  Future<void> _drain() async {
    while (_again && !_closed) {
      _again = false;
      await _sync();
    }
  }

  Future<void> _sync() async {
    // One compact change-vector request replaces per-channel idle polling.
    final update = await call('sync', {
      'version': _forceMetadata ? -1 : state['version'] ?? -1,
    });
    if (_closed) return;
    final before = {
      for (final key in ['servers', 'version', 'features']) key: state[key],
    };
    try {
      if (update['features'] != null) {
        if (update['features'] is! List ||
            update['features'].length > 16 ||
            update['features'].any(
              (value) => value is! String || value.length > 32,
            )) {
          throw const FormatException('Invalid community features');
        }
        state['features'] = List<String>.from(update['features']);
      }
      if (update['servers'] != null) {
        final list = update['servers'];
        if (list is! List || list.length > 100) {
          throw const FormatException('Invalid community list');
        }
        final snapshots = <String, dynamic>{};
        for (final item in list) {
          final s = CommunityServer.fromJson(Map<String, dynamic>.from(item));
          snapshots[s.id] = s.data;
        }
        state['servers'] = snapshots;
        state['version'] = update['version'];
        _views = null;
      }
      if (jsonEncode(before) !=
          jsonEncode({for (final key in before.keys) key: state[key]})) {
        await store.save();
      }
    } catch (_) {
      for (final key in before.keys) {
        if (before[key] == null) {
          state.remove(key);
        } else {
          state[key] = before[key];
        }
      }
      _views = null;
      rethrow;
    }
    _forceMetadata = false;
    changed();
    if (state['messageScopes'] != 2) {
      final prior = jsonDecode(jsonEncode(map('cursors'))) as Map;
      for (final s in servers) {
        for (final channel in s.channels.keys) {
          if (store.messages.any(
            (m) => m.communityServerId == null && m.groupId == channel,
          )) {
            map('cursors').remove(channel);
          }
        }
      }
      state['messageScopes'] = 2;
      try {
        await store.save();
      } catch (_) {
        state['cursors'] = prior;
        state.remove('messageScopes');
        rethrow;
      }
    }
    unawaited(_pumpUploads().catchError(report));
    // Receive and acknowledge before draining outgoing work. A slow or blocked
    // send must not hide messages that are already waiting in the durable inbox.
    await _pullHeads(
      Map<String, dynamic>.from(update['heads'] as Map? ?? const {}),
    );
    await _acknowledge();
    unawaited(sendPending().catchError(report));
    final controlHeads = await _flushControls();
    final heads = Map<String, dynamic>.from(
      update['heads'] as Map? ?? const {},
    );
    for (final entry in controlHeads.entries) {
      if (heads[entry.key] is! int || heads[entry.key] < entry.value) {
        heads[entry.key] = entry.value;
      }
    }
    await _pullHeads(heads);
    await _acknowledge();
    if (update['receiptVersion'] != state['receiptVersion']) {
      await _receipts(update['receiptVersion']);
    }
  }

  /// Sending is independent of history, receipts, uploads and metadata polling.
  Future<void> sendPending() {
    if (_closed || !active || service() == null) return Future.value();
    _outgoingAgain = true;
    return _outgoing ??= _drainOutgoing().whenComplete(() => _outgoing = null);
  }

  Future<void> _drainOutgoing() async {
    while (_outgoingAgain && !_closed) {
      _outgoingAgain = false;
      await _sendPendingBatch();
    }
  }

  Future<void> _sendPendingBatch() async {
    for (final entry in map('pending').entries.toList()) {
      if (_closed) return;
      final row = Map<String, dynamic>.from(entry.value);
      final message = store.messages
          .where(
            (m) =>
                m.id == entry.key &&
                m.senderId == identity.id &&
                (m.communityServerId == row['server'] ||
                    m.communityServerId == null &&
                        !store.groups.containsKey(row['channel'])) &&
                m.groupId == row['channel'],
          )
          .firstOrNull;
      if (message == null) {
        map('pending').remove(entry.key);
        continue;
      }
      if (message.delivery == Delivery.failed ||
          message.delivery == Delivery.declined) {
        map('pending').remove(entry.key);
        await store.save();
        continue;
      }
      try {
        message.mailboxSubmitting = true;
        changed();
        final s = servers.where((s) => s.id == row['server']).firstOrNull;
        if (s == null ||
            !s.can('send', row['channel']) ||
            !s.can('history', row['channel']) ||
            message.file != null &&
                (!s.can('upload', row['channel']) ||
                    message.file!.voiceRecording &&
                        !s.can('voiceMessage', row['channel']))) {
          final reconciled = await _reconcileAccepted(message, row);
          if (reconciled != false) continue;
          await _failPending(
            message,
            row,
            'Channel access changed. Your unsent message was kept.',
          );
          continue;
        }
        if (message.file != null &&
            (!message.fileUploaded || message.filePaused)) {
          continue;
        }
        if ((row['retryAt'] as int? ?? 0) >
            DateTime.now().millisecondsSinceEpoch) {
          continue;
        }
        if ((s.data['wordRuleCount'] as int? ?? 0) > 0) {
          if (row['envelopes'] != null) {
            final reconciled = await _reconcileAccepted(message, row);
            if (reconciled != false) continue;
          }
          await _checkWords(
            s,
            row['channel'] as String,
            message.text,
            attempt: message.id,
          );
        }
        if (row['envelopes'] == null) {
          final rosterKey = '${s.id}:${row['channel']}';
          final cached = _rosters[rosterKey];
          final channel =
              cached != null &&
                  cached.value['revision'] == s.revision &&
                  DateTime.now().difference(cached.at) <
                      const Duration(seconds: 5)
              ? cached.value
              : await call('channel', {
                  'server': s.id,
                  'channel': row['channel'],
                });
          _rosters[rosterKey] = (value: channel, at: DateTime.now());
          if (_rosters.length > 32) _rosters.remove(_rosters.keys.first);
          if (_closed) return;
          final recipients = channel['recipients'];
          if (recipients is! Map ||
              utf8.encode(jsonEncode(recipients)).length > 1000000 ||
              !recipients.containsKey(identity.id)) {
            throw const FormatException('Invalid encrypted channel roster');
          }
          row.remove('mentions');
          final mentions = MessageMentions.parse(message.text);
          if (!mentions.isEmpty &&
              (state['features'] as List? ?? []).contains('mentions-v1')) {
            row['mentions'] = mentions.toJson();
          }
          final envelopes = <String, String>{};
          if (message.file != null) {
            final ready = await service()!.call('file-open', {
              'id': message.file!.id,
              'bytes': message.file!.bytes,
              'community': _fileScope(message),
              'recipients':
                  recipients.keys
                      .where((id) => id != identity.id)
                      .cast<String>()
                      .toList()
                    ..sort(),
            });
            if (ready['complete'] != true) {
              message.fileUploaded = false;
              await store.save();
              _again = true;
              continue;
            }
          }
          for (final recipient in recipients.entries) {
            final certificate = recipient.value['certificate'];
            if (certificate is! String ||
                certificateId(certificate) != recipient.key) {
              throw const FormatException('Channel identity mismatch');
            }
            envelopes[recipient.key] =
                await MailboxCrypto.seal(identity, certificate, {
                  'kind': message.file == null
                      ? 'community-text'
                      : 'community-file',
                  'id': message.id,
                  'server': s.id,
                  'channel': row['channel'],
                  'text': message.text,
                  if (row['mentions'] != null) 'mentions': row['mentions'],
                  'time': message.timestamp,
                  if (message.replyTo != null) 'reply': message.replyTo,
                  if (message.file != null) 'file': message.file!.toJson(),
                  if (message.gif != null) 'gif': message.gif!.toJson(),
                });
          }
          row['envelopes'] = envelopes;
          row['revision'] = channel['revision'];
          await _commit(() async {
            final prior = map('pending')[entry.key];
            if (prior == null) return;
            map('pending')[entry.key] = row;
            try {
              await store.save();
            } catch (_) {
              map('pending')[entry.key] = prior;
              rethrow;
            }
          });
        }
        if (message.mailboxUploaded || !map('pending').containsKey(entry.key)) {
          continue;
        }
        final accepted = await call('send', {
          'server': row['server'],
          'channel': row['channel'],
          'id': message.id,
          'revision': row['revision'],
          'envelopes': row['envelopes'],
          if (row['command'] != null) 'command': row['command'],
          if (s.data['wordRuleVersion'] != null)
            'wordVersion': s.data['wordRuleVersion'],
          if (row['mentions'] != null) 'mentions': row['mentions'],
          if (message.file != null) ...{
            'attachment': message.file!.id,
            'voice': message.file!.voiceRecording,
          },
        });
        if (_closed) return;
        if (accepted['changedMetadata'] == true) {
          _forceMetadata = true;
          _again = true;
        }
        await _markAccepted(message, row, accepted);
      } on OnlineServiceException catch (error) {
        // A lost acceptance can be retried with identical ciphertext. Only a
        // proven membership conflict permits regenerating recipient envelopes.
        if (error.status == 409) {
          _rosters.remove('${row['server']}:${row['channel']}');
          row.remove('envelopes');
          row.remove('revision');
          final conflicts = (row['conflicts'] as int? ?? 0) + 1;
          row['conflicts'] = conflicts;
          map('pending')[entry.key] = row;
          await store.save();
          _forceMetadata = true;
          if (conflicts <= 2) unawaited(sync(force: true).catchError(report));
        }
        if ([400, 403, 404, 410, 413, 422, 426, 507].contains(error.status)) {
          final reconciled = await _reconcileAccepted(message, row);
          if (reconciled != false) continue;
          await _failPending(
            message,
            row,
            error.status == 422
                ? error.toString()
                : 'This message could not be sent. Retry after checking channel access or storage.',
          );
        } else if (error.status != 409) {
          // A rejected outgoing item must not block incoming messages/receipts.
          row['retryAt'] =
              DateTime.now().millisecondsSinceEpoch +
              (error.status == 429 ? 5000 : 2000);
          map('pending')[entry.key] = row;
          await store.save();
        }
      } finally {
        message.mailboxSubmitting = false;
        changed();
      }
    }
  }

  Future<void> _pullHeads(Map<String, dynamic> heads) async {
    for (final entry in heads.entries) {
      if (_closed) return;
      final channel = entry.key, s = serverForChannel(channel);
      if (s == null || !s.can('history', channel) || entry.value is! int) {
        continue;
      }
      var more = entry.value > (map('cursors')[channel] ?? 0), batches = 0;
      while (more && batches++ < 4 && !_closed) {
        more = await _pull(s, channel);
      }
      if (more) _again = true;
    }
  }

  Future<bool> _pull(CommunityServer s, String channel) async {
    final response = await call('messages', {
      'server': s.id,
      'channel': channel,
      'after': map('cursors')[channel] ?? 0,
    });
    if (_closed) return false;
    final raw = response['messages'];
    if (raw is! List || raw.length > 32 || response['cursor'] is! int) {
      throw const FormatException('Invalid community batch');
    }
    return _commit(() async {
      final prior = _copy(), added = <ChatMessage>[];
      final rebound = <ChatMessage>[];
      final mutated = <int, ChatMessage>{};
      final recovered = <ChatMessage, (bool, Delivery, int?, int?)>{};
      try {
        for (final row in raw) {
          if (store.blocked.contains(row['from']) &&
              row['action'] != 'delete') {
            continue;
          }
          Map<String, dynamic> content;
          try {
            if (certificateId(row['certificate']) != row['from']) {
              throw const FormatException('Channel author mismatch');
            }
            content = await MailboxCrypto.open(
              identity,
              row['certificate'],
              row['envelope'],
            );
            if (content['id'] != row['id'] ||
                content['from'] != row['from'] ||
                content['server'] != s.id ||
                content['channel'] != channel) {
              throw const FormatException('Invalid community message scope');
            }
            if (content['kind'] == 'community-control') {
              if (row['sequence'] is! int ||
                  row['sequence'] < 1 ||
                  row['sequence'] > 9999999999999) {
                throw const FormatException('Invalid control sequence');
              }
              final event = ChatMutation.fromJson(
                Map<String, dynamic>.from(content['control']),
                routedPeer: identity.id,
              );
              final controls = _AcceptedCommunityControls(
                store,
                identity.id,
                s.id,
                channel,
                row['id'],
                row['from'],
                row['target'],
                row['targetAuthor'],
                row['action'],
                row['sequence'],
              );
              controls.validate(event, row['from']);
              for (final target in controls.targets(event, row['from'])) {
                if (!added.contains(target)) {
                  final index = store.messages.indexOf(target);
                  mutated.putIfAbsent(
                    index,
                    () => ChatMessage.fromJson(target.toJson()),
                  );
                }
              }
              controls.apply(event, row['from']);
              map('acks')['$channel:${row['id']}'] = {
                'server': s.id,
                'channel': channel,
                'id': row['id'],
                'read': false,
              };
              continue;
            }
            final isFile = content['kind'] == 'community-file';
            if (content['gif'] != null) {
              if (isFile) {
                throw const FormatException('Conflicting message media');
              }
              GifBookmark.fromJson(content['gif']);
            }
            if (isFile) {
              final file = FileAttachment.fromJson(content['file']);
              if (row['attachment'] != file.id ||
                  row['voice'] != file.voiceRecording) {
                throw const FormatException(
                  'Attachment does not match its authorization',
                );
              }
            }
            if ((!isFile &&
                    (content['kind'] != 'community-text' ||
                        content['file'] != null ||
                        row['attachment'] != null)) ||
                row['action'] != null ||
                content['text'] is! String ||
                !isFile && content['text'].isEmpty ||
                content['text'].length > 4096 ||
                content['time'] is! int ||
                content['time'] < 0 ||
                content['time'] > 4102444800000 ||
                content['reply'] != null &&
                    !RegExp(
                      r'^[A-Za-z0-9_-]{24}$',
                    ).hasMatch(content['reply'])) {
              throw const FormatException('Invalid community message');
            }
          } catch (error) {
            report(error);
            continue;
          }
          final existing = store.messages
              .where(
                (m) =>
                    m.id == row['id'] &&
                    m.senderId == row['from'] &&
                    m.groupId == channel &&
                    (m.communityServerId == s.id ||
                        m.communityServerId == null &&
                            !store.groups.containsKey(channel) &&
                            m.text == content['text'] &&
                            m.timestamp == content['time']),
              )
              .firstOrNull;
          if (existing != null && existing.communityServerId == null) {
            existing.communityServerId = s.id;
            rebound.add(existing);
          }
          if (existing == null) {
            if (store.messages.length >= 10000) {
              throw StateError('Local message storage is full.');
            }
            if (jsonEncode(content['mentions']) !=
                jsonEncode(row['mentions'])) {
              throw const FormatException('Mention routing mismatch');
            }
            final mentioned = row['mentionRecipients'] ?? <String>[];
            if (mentioned is! List ||
                mentioned.length > 4096 ||
                mentioned.any(
                  (id) =>
                      id is! String || !RegExp(r'^[a-f0-9]{64}$').hasMatch(id),
                )) {
              throw const FormatException('Invalid mention routing');
            }
            final m = ChatMessage(
              mentions: Set<String>.from(mentioned),
              id: row['id'],
              peerId: row['from'],
              senderId: row['from'],
              text: content['text'],
              timestamp: content['time'],
              receivedAt: row['receivedAt'],
              groupId: channel,
              communityServerId: s.id,
              replyTo: content['reply'],
              file: content['kind'] == 'community-file'
                  ? FileAttachment.fromJson(content['file'])
                  : null,
              fileUploaded: content['kind'] == 'community-file',
              gif: content['gif'] == null
                  ? null
                  : GifBookmark.fromJson(content['gif']),
              delivery: row['from'] == identity.id
                  ? Delivery.sent
                  : Delivery.delivered,
              mailboxUploaded: row['from'] == identity.id,
              serverReceivedAt: row['receivedAt'],
              serverSequence: row['sequence'],
            );
            m.timelineOrder =
                store.messages.fold<int>(
                  0,
                  (n, m) => m.timelineOrder > n ? m.timelineOrder : n,
                ) +
                1;
            store.messages.add(m);
            added.add(m);
          } else if (existing.senderId == identity.id &&
              !existing.mailboxUploaded &&
              existing.text == content['text'] &&
              existing.timestamp == content['time']) {
            recovered[existing] = (
              existing.mailboxUploaded,
              existing.delivery,
              existing.serverSequence,
              existing.serverReceivedAt,
            );
            existing.mailboxUploaded = true;
            existing.delivery = Delivery.sent;
            existing.serverSequence = row['sequence'];
            existing.serverReceivedAt = row['receivedAt'];
            map('pending').remove(existing.id);
            map('failures').remove(existing.id);
          }
          map('names')[row['from']] = row['name'];
          map('acks')['$channel:${row['id']}'] = {
            'server': s.id,
            'channel': channel,
            'id': row['id'],
            'read':
                (map('acks')['$channel:${row['id']}'] as Map?)?['read'] ==
                    true ||
                _viewing == channel && _foreground && store.social.readReceipts,
          };
        }
        map('cursors')[channel] = response['cursor'];
        await store.save();
      } catch (_) {
        store.messages.removeWhere(added.contains);
        for (final entry in mutated.entries) {
          store.messages[entry.key] = entry.value;
        }
        for (final m in rebound) {
          m.communityServerId = null;
        }
        for (final entry in recovered.entries) {
          entry.key.mailboxUploaded = entry.value.$1;
          entry.key.delivery = entry.value.$2;
          entry.key.serverSequence = entry.value.$3;
          entry.key.serverReceivedAt = entry.value.$4;
        }
        _restore(prior);
        rethrow;
      }
      changed();
      for (final m in added.where(
        (m) => m.senderId != identity.id && m.deletedAt == null,
      )) {
        final thread = s.channels[channel];
        if (thread?['parent'] == null ||
            _viewing == channel ||
            (thread!['members'] as List).contains(identity.id)) {
          received(m);
        }
      }
      return response['more'] == true;
    });
  }

  Future<void> _acknowledge() async {
    final groups = <String, List<MapEntry<String, dynamic>>>{};
    for (final entry in map('acks').entries.toList()) {
      final row = entry.value as Map;
      final key =
          '${row['server']}:${row['channel']}:${row['read'] == true && store.social.readReceipts}';
      (groups[key] ??= []).add(entry);
    }
    for (final group in groups.values) {
      for (var start = 0; start < group.length; start += 32) {
        if (_closed) return;
        final batch = group.sublist(
          start,
          start + 32 < group.length ? start + 32 : group.length,
        );
        final row = batch.first.value as Map;
        try {
          await call('ack', {
            'server': row['server'],
            'channel': row['channel'],
            'ids': batch.map((e) => (e.value as Map)['id']).toList(),
            'read': row['read'] == true && store.social.readReceipts,
          });
        } on OnlineServiceException catch (e) {
          if (e.status != 403 && e.status != 404) rethrow;
        }
        if (_closed) return;
        final removed = <String, dynamic>{};
        for (final entry in batch) {
          // A visible conversation may have upgraded Delivered to Read while
          // the request was in flight; that new acknowledgement must survive.
          if (identical(map('acks')[entry.key], entry.value)) {
            removed[entry.key] = map('acks').remove(entry.key);
          }
        }
        try {
          await store.save();
        } catch (_) {
          for (final entry in removed.entries) {
            map('acks').putIfAbsent(entry.key, () => entry.value);
          }
          rethrow;
        }
      }
    }
  }

  Future<void> _receipts(dynamic version) async {
    var more = true, batches = 0;
    while (more && batches++ < 4 && !_closed) {
      final response = await call('receipt-updates', {
        'after': state['receiptCursor'] ?? 0,
      });
      if (_closed) return;
      final updates = response['receipts'];
      if (updates is! List ||
          updates.length > 32 ||
          response['cursor'] is! int) {
        throw const FormatException('Invalid receipt update batch');
      }
      await _commit(() async {
        final before = _copy(), previous = <ChatMessage, (Delivery, int?)>{};
        try {
          for (final raw in updates) {
            final r = Map<String, dynamic>.from(raw), channel = r['channel'];
            if (serverForChannel(channel)?.can('history', channel) != true) {
              continue;
            }
            final s = serverForChannel(channel)!;
            if (r['server'] != s.id) continue;
            final m = store.messages
                .where(
                  (m) =>
                      m.id == r['id'] &&
                      m.groupId == channel &&
                      _inChannel(m, s, channel) &&
                      m.senderId == identity.id,
                )
                .firstOrNull;
            if (m == null) continue;
            final others = (r['recipients'] as List)
                    .where((id) => id != identity.id)
                    .toList(),
                delivered = r['delivered'] as Map,
                read = r['read'] as Map;
            previous[m] = (m.delivery, m.seenAt);
            map('receipts')[m.id] = r;
            if (others.isNotEmpty && others.every(delivered.containsKey)) {
              m.delivery = Delivery.delivered;
            }
            if (others.isNotEmpty && others.every(read.containsKey)) {
              m.seenAt = others
                  .where(read.containsKey)
                  .map((id) => read[id] as int)
                  .reduce((a, b) => a > b ? a : b);
            } else {
              m.seenAt = null;
            }
          }
          state['receiptCursor'] = response['cursor'];
          more = response['more'] == true;
          if (!more) state['receiptVersion'] = version;
          await store.save();
          changed();
        } catch (_) {
          for (final e in previous.entries) {
            e.key.delivery = e.value.$1;
            e.key.seenAt = e.value.$2;
          }
          _restore(before);
          rethrow;
        }
      });
    }
    if (more) _again = true;
  }

  Future<void> close() async {
    _closed = true;
    if (_uploadingId != null) _files().pause(_uploadingId!);
    _ownedTransfers?.close();
    try {
      await _syncing;
      await _outgoing;
    } catch (_) {}
    try {
      await _uploading;
    } catch (_) {}
  }
}

/// Applied only after the sender signature and accepted backend metadata agree.
/// Private-message friendship rules remain in ChatControls' normal validator.
class _AcceptedCommunityControls extends ChatControls {
  final String server,
      channel,
      eventId,
      actorId,
      targetId,
      targetAuthor,
      action;
  final int sequence;
  _AcceptedCommunityControls(
    super.store,
    super.localId,
    this.server,
    this.channel,
    this.eventId,
    this.actorId,
    this.targetId,
    this.targetAuthor,
    this.action,
    this.sequence,
  );
  @override
  void validate(ChatMutation event, String actor) {
    if (event.peerId != localId ||
        actor != actorId ||
        event.id != eventId ||
        event.groupId != channel ||
        event.messageId != targetId ||
        event.messageSenderId != targetAuthor ||
        event.kind.name != action) {
      throw const FormatException(
        'Community action does not match its authorization',
      );
    }
  }

  @override
  List<ChatMessage> targets(ChatMutation event, String actor) => store.messages
      .where(
        (m) =>
            m.communityServerId == server &&
            m.groupId == channel &&
            m.id == targetId &&
            m.senderId == targetAuthor,
      )
      .take(1)
      .toList();
  @override
  String versionOf(ChatMutation event) =>
      '${sequence.toString().padLeft(13, '0')}:${event.id}';
}
