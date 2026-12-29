import 'platform/member_contacts.dart';
import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'core/identity.dart';
import 'core/communities.dart';
import 'core/models.dart';
import 'core/session.dart';
import 'core/store.dart';
import 'core/transport.dart';
import 'core/usage_agreement.dart';
import 'platform/ble_transport.dart';
import 'platform/lan_transport.dart';
import 'platform/relay_transport.dart';
import 'core/relay_invite.dart';
import 'core/profile.dart';
import 'core/social.dart';
import 'core/color_effect.dart';
import 'core/gifs.dart';
import 'core/connection_config.dart';
import 'core/account.dart';
import 'platform/online_directory.dart';
import 'platform/mailbox_engine.dart';
import 'platform/mailbox_hints.dart';
import 'core/file_attachment.dart';
import 'platform/file_transfers.dart';
import 'platform/storage_capacity.dart';
import 'platform/attachment_export.dart';
import 'core/polls.dart';
import 'core/stickers.dart';
import 'platform/group_directory.dart';
import 'platform/profile_sync.dart';
import 'core/retryable_cleanup.dart';
import 'platform/community_client.dart';
import 'platform/banner_storage.dart';
import 'core/remote_banner.dart';
import 'platform/live_calls.dart';
import 'core/expression_store.dart';
import 'core/expressions.dart';
import 'core/reaction_visual.dart';
import 'core/local_media_cache.dart';
import 'core/server_expression.dart';

class LoopController extends ChangeNotifier {
  final ChatStore store;
  final DeviceIdentity identity;
  final BleTransport radio;
  final LanTransport lan = LanTransport();
  final RelayTransport relay = RelayTransport();
  final Map<String, NearbyPeer> nearby = {};
  final List<PeerSession> sessions = [];
  final Map<String, String> _knownRadioIdentities = {};
  final Set<String> _connecting = {};
  final Map<String, DateTime> _attempted = {};
  final List<StreamSubscription<dynamic>> _subscriptions = [];
  final _received = StreamController<ChatMessage>.broadcast();
  late final localMedia = LocalMediaCache(FileTransfers.defaultRoot);
  late final expressions = ExpressionStore(
    store,
    LocalMediaCache(() async {
      final root = await FileTransfers.defaultRoot();
      return Directory(
        '${root.parent.path}${Platform.pathSeparator}saved-expressions${Platform.pathSeparator}${identity.id}',
      );
    }),
    changed: notifyListeners,
  );

  Future<void> sendExpression(
    String destination,
    SavedExpression item, {
    String? replyTo,
    String? server,
  }) async {
    final file = await expressions.prepare(item.id, localMedia);
    try {
      if (server != null) {
        await communities.sendText(
          server,
          destination,
          item.name,
          file: file,
          reply: replyTo,
        );
      } else {
        await send(destination, item.name, file: file, replyTo: replyTo);
      }
    } catch (_) {
      if (!store.messages.any((message) => message.file?.id == file.id)) {
        await localMedia.remove(file);
      }
      rethrow;
    }
    // A recent-use bookkeeping failure must never report a queued send as failed.
    unawaited(
      expressions
          .used(item.id)
          .catchError((Object error) => report(error.toString())),
    );
  }

  Future<void> sendServerExpression(
    String server,
    String channel,
    ServerExpression asset,
    Uint8List bytes, {
    String? replyTo,
  }) async {
    final file = await localMedia.importBytes(bytes, asset.filename);
    try {
      if (file.bytes != asset.bytes || file.sha256 != asset.sha256) {
        throw const FormatException('Server expression failed verification');
      }
      await communities.sendText(
        server,
        channel,
        asset.name,
        file: file,
        reply: replyTo,
      );
    } catch (_) {
      if (!store.messages.any((message) => message.file?.id == file.id)) {
        await localMedia.remove(file);
      }
      rethrow;
    }
  }

  late final communities = CommunityClient(
    store,
    identity,
    service: () => _directoryRegistered ? _directory : null,
    changed: notifyListeners,
    received: _received.add,
    report: report,
    transfers: _fileService,
  );
  late final calls = LiveCalls(
    store,
    identity.id,
    historyChanged: notifyListeners,
    request: (data) {
      if ((_stopping && data['op'] != 'leave') ||
          !_directoryRegistered ||
          _directory == null ||
          !hasAcceptedAgreement) {
        throw StateError('Connect to LoopChat before joining a call.');
      }
      return _directory!.call('media', data);
    },
  );
  Stream<ChatMessage> get receivedMessages => _received.stream;
  Timer? _reconnect;
  Timer? _scanStatus;
  String status = 'Connections idle';
  bool discoverable = false;
  bool scanning = false;
  bool get lightMode => store.lightMode;
  Future<void> Function()? onLogout;
  Future<void> Function()? onDeleteAccount;
  Future<void> Function(String password)? onEnableAccountBackup;
  Future<void> Function(String password)? onSetAccountPassword;
  Future<void> Function()? onBackupNow;
  Future<void> Function()? onAgreementAccepted;
  String backupStatus = 'Checking account recovery…';
  AccountSyncState accountSyncState = AccountSyncState.checking;
  String accountUsername = '';
  String? displayNameWarning;
  OnlineDirectory? _directory;
  Timer? _directoryTimer;
  Future<void>? _directoryRefresh;
  MailboxEngine? _mailbox;
  MailboxHints? _mailboxHints;
  ProfileSync? _profileSync;
  Future<void>? _memberRefresh;
  MemberContacts? _memberContacts;
  final Set<Future<void>> _memberOperations = {};
  int _memberChecked = 0;
  FileTransfers? _files;
  GroupDirectory? _groupDirectory;
  Future<void>? _groupRefresh;
  int _lastGroupRefresh = 0;
  Future<void>? _filePump;
  final Map<String, FileTransferProgress> fileProgress = {};
  bool _directoryRegistered = false;
  bool internetReachable = false;
  String onlineStatus = 'Connect to the internet to add friends by username';
  List<OnlineFriendRequest> onlineRequests = [];
  String get onlineUsername => store.social.onlineUsername.isEmpty
      ? accountUsername
      : store.social.onlineUsername;
  bool get onlineNameRegistered => _directoryRegistered;
  bool get _hasNearbyFriends => store.friends.keys
      .where((id) => !store.friends[id]!.groupContact)
      .any(
        (id) => !store.relayInvites.any(
          (i) => i.directoryApproved && i.expectedIdentity == id,
        ),
      );
  String? notice;
  int _backoff = 5;
  bool _stopping = false;
  @override
  void notifyListeners() {
    if (!_stopping) super.notifyListeners();
  }

  LoopController(
    this.store,
    this.identity, {
    BleTransport? transport,
    OnlineDirectory? onlineService,
  }) : radio = transport ?? BleTransport(),
       _directory = onlineService {
    _subscriptions.add(
      radio.status.listen((value) {
        status = value;
        notifyListeners();
      }),
    );
    for (final transportStatus in [lan.status, relay.status]) {
      _subscriptions.add(
        transportStatus.listen((value) {
          status = value;
          notifyListeners();
        }),
      );
    }
    for (final incoming in [lan.incoming, relay.incoming]) {
      _subscriptions.add(
        incoming.listen((link) {
          if (!hasAcceptedAgreement) {
            unawaited(link.close());
            return;
          }
          unawaited(
            _attach(
              link,
              requestFriend: link.id.startsWith('relay:') && link.initiator,
              expected:
                  store.relayInvites
                      .where((i) => 'relay:${i.id}' == link.id)
                      .firstOrNull
                      ?.expectedIdentity ??
                  _knownRadioIdentities[link.id],
              directoryApproved:
                  store.relayInvites
                      .where((i) => 'relay:${i.id}' == link.id)
                      .firstOrNull
                      ?.directoryApproved ??
                  false,
            ).catchError(report),
          );
        }),
      );
    }
    _subscriptions.add(lan.peers.listen(_onPeer));
    _subscriptions.add(
      radio.incoming.listen((link) {
        if (!hasAcceptedAgreement) {
          unawaited(link.close());
          return;
        }
        unawaited(_attach(link).catchError(report));
      }),
    );
    _subscriptions.add(radio.peers.listen(_onPeer));
  }

  void _onPeer(NearbyPeer peer) {
    if (_stopping || !hasAcceptedAgreement) return;
    nearby[peer.id] = peer;
    notifyListeners();
    if (store.autoReconnect &&
        store.friends.isNotEmpty &&
        !_connecting.contains(peer.id)) {
      if (sessions.any(
        (s) =>
            s.channel.link.id == peer.id &&
            ![FriendStage.closed, FriendStage.declined].contains(s.stage),
      )) {
        return;
      }
      final expected = _knownRadioIdentities[peer.id];
      // After restart, prove identity cryptographically; never trust a name or address.
      if (expected != null ||
          sessions.every((s) => s.stage != FriendStage.trusted)) {
        final last = _attempted[peer.id];
        if (last == null || DateTime.now().difference(last).inSeconds >= 30) {
          unawaited(connect(peer.id, requestFriend: false).catchError(report));
        }
      }
    }
  }

  Future<void> resume() async {
    if (!hasAcceptedAgreement) return;
    if ((defaultRelayUrl.isNotEmpty || _directory != null) &&
        onlineUsername.isNotEmpty) {
      unawaited(refreshOnlineFriends());
      _directoryTimer ??= Timer.periodic(
        const Duration(seconds: 15),
        (_) => unawaited(refreshOnlineFriends()),
      );
    }
    for (final invite in store.relayInvites) {
      relay.start(invite);
    }
    if (_hasNearbyFriends && store.autoReconnect) {
      try {
        await setDiscoverable(true);
        await scan();
      } catch (error) {
        report(error);
      }
    }
  }

  bool get hasAcceptedAgreement =>
      store.agreementVersion == usageAgreementVersion &&
      store.agreementAcceptedAt != null;

  Future<void> acceptAgreement() async {
    final oldVersion = store.agreementVersion;
    final oldTime = store.agreementAcceptedAt;
    store.agreementVersion = usageAgreementVersion;
    store.agreementAcceptedAt = DateTime.now().millisecondsSinceEpoch;
    try {
      await store.save();
    } catch (_) {
      store.agreementVersion = oldVersion;
      store.agreementAcceptedAt = oldTime;
      rethrow;
    }
    notifyListeners();
    await resume();
    unawaited(onAgreementAccepted?.call() ?? Future<void>.value());
  }

  void _requireAgreement() {
    if (!hasAcceptedAgreement) {
      throw StateError('Read and accept the usage agreement first');
    }
  }

  Future<void> enableNearby() async {
    _requireAgreement();
    String? bluetoothError;
    try {
      await radio.initialize(requestEnable: true);
      await radio.setDiscoverable(true);
    } catch (error) {
      bluetoothError = error.toString();
    }
    await scan(bluetooth: bluetoothError == null);
    discoverable = lan.enabled || radio.capabilities.peripheral;
    if (bluetoothError != null) {
      status = lan.enabled
          ? 'Local Wi-Fi ready. Bluetooth unavailable: $bluetoothError'
          : bluetoothError;
    }
    notifyListeners();
  }

  void report(Object error) {
    if (_stopping) return;
    notice = error.toString();
    status = notice!;
    notifyListeners();
  }

  void clearNotice() {
    notice = null;
  }

  void setLightMode(bool value) {
    store.lightMode = value;
    store.themeEffect = store.themeEffect.copyWith(lightBase: value);
    unawaited(store.save().catchError(report));
    notifyListeners();
  }

  Future<void> scan({bool bluetooth = true}) async {
    _requireAgreement();
    nearby.clear();
    scanning = true;
    status = 'Looking for nearby LoopChat devices…';
    notifyListeners();
    try {
      Object? wifiError, bluetoothError;
      try {
        await lan.start();
        lan.discover();
      } catch (error) {
        wifiError = error;
      }
      if (bluetooth) {
        try {
          await radio.discover();
        } catch (error) {
          bluetoothError = error;
        }
      } else {
        bluetoothError = StateError(
          'Bluetooth unavailable or permission denied',
        );
      }
      if (wifiError != null && bluetoothError != null) {
        throw StateError('Local Wi-Fi: $wifiError. Bluetooth: $bluetoothError');
      }
      discoverable = lan.enabled || discoverable;
      _scanStatus?.cancel();
      _scanStatus = Timer(const Duration(seconds: 30), () {
        scanning = false;
        status = 'Discovery finished';
        notifyListeners();
      });
    } catch (_) {
      scanning = false;
      rethrow;
    }
  }

  Future<void> setDiscoverable(bool value) async {
    if (value) _requireAgreement();
    Object? wifiError, bluetoothError;
    try {
      value ? await lan.start() : await lan.stop();
    } catch (error) {
      wifiError = error;
    }
    try {
      await radio.setDiscoverable(value);
    } catch (error) {
      bluetoothError = error;
    }
    discoverable = value && (lan.enabled || radio.capabilities.peripheral);
    notifyListeners();
    if (value && wifiError != null && bluetoothError != null) {
      throw StateError('$wifiError; $bluetoothError');
    }
  }

  Future<void> connect(String id, {bool requestFriend = true}) async {
    _requireAgreement();
    if (_connecting.contains(id)) return;
    _connecting.add(id);
    _attempted[id] = DateTime.now();
    try {
      final link = id.startsWith('lan:')
          ? await lan.connect(id)
          : await radio.connect(id);
      await _attach(
        link,
        requestFriend: requestFriend,
        expected: _knownRadioIdentities[id],
      );
    } finally {
      _connecting.remove(id);
    }
  }

  Future<void> _attach(
    PacketLink link, {
    bool requestFriend = false,
    String? expected,
    bool directoryApproved = false,
  }) async {
    if (_stopping) {
      await link.close();
      return;
    }
    if (sessions
            .where(
              (s) => ![
                FriendStage.closed,
                FriendStage.declined,
                FriendStage.blocked,
              ].contains(s.stage),
            )
            .length >=
        8) {
      await link.close();
      throw StateError('Connection limit reached');
    }
    final session = PeerSession(
      link,
      identity,
      store,
      expectedIdentity: expected,
      directoryApproved: directoryApproved,
    );
    sessions.add(session);
    _subscriptions.add(session.receivedMessages.listen(_received.add));
    if (sessions.length > 30) {
      sessions.removeWhere(
        (s) => s.stage == FriendStage.closed || s.stage == FriendStage.declined,
      );
    }
    _subscriptions.add(
      session.changes.listen((_) {
        if (session.stage == FriendStage.trusted) {
          _knownRadioIdentities[link.id] = session.remoteId;
          _backoff = 5;
        }
        if (session.stage == FriendStage.closed &&
            !link.id.startsWith('relay:')) {
          _scheduleReconnect();
        }
        notifyListeners();
      }),
    );
    notifyListeners();
    try {
      await session.start(requestFriend: requestFriend);
      if (session.stage == FriendStage.trusted) {
        for (final group in store.groups.values.where(
          (g) =>
              g.ownerId == identity.id && g.members.contains(session.remoteId),
        )) {
          await session.sendGroup(group);
        }
      }
    } catch (error) {
      report(error);
    }
    notifyListeners();
  }

  void _scheduleReconnect() {
    if (!store.autoReconnect ||
        !_hasNearbyFriends ||
        _reconnect?.isActive == true) {
      return;
    }
    _reconnect = Timer(Duration(seconds: _backoff), () async {
      _backoff = (_backoff * 2).clamp(5, 60);
      try {
        await scan();
      } catch (error) {
        report(error);
      }
      if (sessions.every((s) => s.stage != FriendStage.trusted)) {
        _scheduleReconnect();
      }
    });
  }

  PeerSession? sessionFor(String id) => sessions
      .where((s) => s.remoteId == id && s.stage == FriendStage.trusted)
      .firstOrNull;

  Future<void> retryConversation(String id) async {
    _requireAgreement();
    final members = store.groups[id]?.members ?? [id];
    final peers = members
        .where((peer) => peer != identity.id && !store.blocked.contains(peer))
        .toSet();
    for (final message in store.messages.where(
      (message) =>
          message.senderId == identity.id &&
          peers.contains(message.peerId) &&
          message.deletedAt == null &&
          message.delivery == Delivery.failed,
    )) {
      message
        ..delivery = Delivery.retrying
        ..sendAttempts = 0;
    }
    await store.save();
    for (final session
        in sessions.where((s) => peers.contains(s.remoteId)).toList()) {
      if (session.stage == FriendStage.trusted) await session.close();
    }
    final routes = store.relayInvites
        .where(
          (invite) =>
              peers.contains(invite.expectedIdentity) ||
              peers.contains(_knownRadioIdentities['relay:${invite.id}']),
        )
        .toList();
    for (final route in routes) {
      relay.start(route);
      await relay.reconnect(route.id);
    }
    if (routes.isEmpty) relay.retryNow();
    _scheduleReconnect();
    notifyListeners();
  }

  List<PeerSession> get requests => sessions
      .where(
        (s) =>
            [
              FriendStage.incoming,
              FriendStage.requested,
              FriendStage.verifying,
            ].contains(s.stage) &&
            !s.directoryApproved,
      )
      .toList();
  Future<void> send(
    String destination,
    String text, {
    String? replyTo,
    MediaAsset? media,
    GifBookmark? gif,
    FileAttachment? file,
    bool clearDraft = false,
    void Function(ChatMessage)? onQueued,
  }) async {
    _requireAgreement();
    if (file != null) {
      FileAttachment.fromJson(file.toJson());
      if (media != null || gif != null) {
        throw const FormatException('Choose one attachment');
      }
    }
    if (gif != null) {
      GifBookmark.fromJson(gif.toJson());
      if (media != null) throw const FormatException('Choose one GIF source');
    }
    text = text.trim();
    if (text.isEmpty || text.length > 4096) {
      throw StateError('Messages must contain 1–4096 characters');
    }
    final group = store.groups[destination];
    if (group != null && group.deleted) {
      throw StateError('This group was deleted. History is read-only.');
    }
    if (group != null &&
        group.ownerId == identity.id &&
        !group.members.contains(identity.id) &&
        _directoryRegistered &&
        _directory != null) {
      await (_groupDirectory ??= GroupDirectory(
        store,
        identity,
        _directory!,
      )).ensureOwned(only: group.id);
    }
    final recipients = group == null
        ? [destination]
        : group.members.where((m) => m != identity.id).toList();
    if (group == null && !store.friends.containsKey(destination)) {
      throw StateError('Choose a verified friend');
    }
    if (group == null &&
        store.friends[destination]?.groupContact == true &&
        store.social.memberContacts[destination] != true) {
      throw StateError(
        'Open this member’s profile to start a private message.',
      );
    }
    if (store.blocked.contains(destination)) {
      throw StateError('This user is blocked');
    }
    if (group != null && group.members.every((m) => m == identity.id)) {
      throw StateError('Add another member before sending to this group.');
    }
    if (group != null && !group.members.contains(identity.id)) {
      throw StateError('You are no longer a group member');
    }
    if (store.messages.length + recipients.length > 10000) {
      throw StateError('Local message limit reached');
    }
    final id = randomId(), time = DateTime.now().millisecondsSinceEpoch;
    final order = normalizeTimeline(store.messages) + 1;
    final previousPermission = store.social.permissions[destination];
    final previousDraft = store.social.drafts[destination];
    if (clearDraft) store.social.drafts.remove(destination);
    if (group == null) {
      store.social.permissions[destination] = DmPermission.accepted;
    }
    final messages = recipients
        .map(
          (peer) => ChatMessage(
            id: id,
            peerId: peer,
            senderId: identity.id,
            text: text,
            timestamp: time,
            timelineOrder: order,
            replyTo: replyTo,
            groupId: group?.id,
            media: media,
            gif: gif,
            file: file,
          ),
        )
        .toList();
    store.messages.addAll(messages);
    try {
      await store.save();
    } catch (_) {
      store.messages.removeWhere((m) => messages.contains(m));
      if (clearDraft &&
          previousDraft != null &&
          !store.social.drafts.containsKey(destination)) {
        store.social.drafts[destination] = previousDraft;
      }
      if (group == null) {
        if (previousPermission == null) {
          store.social.permissions.remove(destination);
        } else {
          store.social.permissions[destination] = previousPermission;
        }
      }
      rethrow;
    }
    // Consuming a composer draft and adding the outbox rows share one durable
    // snapshot. Confirm that boundary before starting transport/crypto work.
    try {
      onQueued?.call(messages.first);
    } catch (error) {
      report(error);
    }
    notifyListeners();
    Timer.run(() {
      if (_stopping) return;
      unawaited(_deliver(messages).catchError(report));
      unawaited(syncMailbox().catchError(report));
    });
  }

  bool canForward(ChatMessage source) {
    if (source.deletedAt != null ||
        source.file?.voiceRecording == true ||
        PollEvent.parse(source.originalText ?? source.text) != null) {
      return false;
    }
    if (source.communityServerId != null) {
      final s = communities.servers
          .where((s) => s.id == source.communityServerId)
          .firstOrNull;
      return s != null && communityForwardAllowed(s.data, source.groupId);
    }
    final group = source.groupId == null ? null : store.groups[source.groupId];
    return source.groupId == null ||
        group != null && !group.deleted && group.members.contains(identity.id);
  }

  Future<void> forwardMessage(ChatMessage source, String destination) async {
    _requireAgreement();
    if (!store.messages.contains(source) ||
        source.deletedAt != null ||
        store.blocked.contains(source.senderId) ||
        source.file?.voiceRecording == true ||
        PollEvent.parse(source.originalText ?? source.text) != null) {
      throw StateError('This message cannot be forwarded.');
    }
    if (source.communityServerId != null) {
      final fresh = await communities.call('get', {
        'server': source.communityServerId,
      });
      final server = fresh['server'];
      if (server is! Map || !communityForwardAllowed(server, source.groupId)) {
        throw StateError('Private server messages cannot be forwarded.');
      }
    } else if (source.groupId != null) {
      final group = store.groups[source.groupId];
      if (group == null ||
          group.deleted ||
          !group.members.contains(identity.id)) {
        throw StateError('Group access is unavailable.');
      }
    }
    final channelTarget = destination.startsWith('channel:')
        ? destination.split(':')
        : null;
    if (channelTarget != null) {
      if (channelTarget.length != 3 ||
          !communities.server(channelTarget[1]).can('send', channelTarget[2])) {
        throw StateError('Choose a current writable channel.');
      }
    } else if (!canDirectMessage(destination) ||
        store.blocked.contains(destination)) {
      throw StateError('Choose a conversation you can message.');
    }
    final text = source.text.startsWith('↪ Forwarded\n')
        ? source.text
        : '↪ Forwarded\n${source.text}';
    if (text.length > 4096) {
      throw StateError('This message is too long to forward.');
    }
    FileAttachment? file;
    if (source.file != null) {
      await downloadFile(source.file!);
      file = await localMedia.rekey(
        source.file!,
        localMedia,
        maxBytes: source.file!.bytes,
      );
    } else if (source.media != null && channelTarget != null) {
      file = await localMedia.importBytes(
        source.media!.bytes,
        source.media!.name,
      );
    }
    try {
      if (source.deletedAt != null) {
        throw StateError('This message was removed.');
      }
      if (channelTarget != null) {
        await communities.sendText(
          channelTarget[1],
          channelTarget[2],
          text,
          file: file,
          gif: source.gif,
        );
      } else {
        await send(
          destination,
          text,
          media: file == null ? source.media : null,
          gif: source.gif,
          file: file,
        );
      }
    } catch (_) {
      if (file != null && !store.messages.any((m) => m.file?.id == file!.id)) {
        await localMedia.remove(file);
      }
      rethrow;
    }
  }

  Future<void> _deliver(List<ChatMessage> messages) async {
    if (messages.any((m) => sessionFor(m.peerId) == null)) relay.retryNow();
    for (final message in messages) {
      if (message.file != null) continue;
      final session = sessionFor(message.peerId);
      if (session != null) {
        try {
          await session.sendMessage(message);
        } catch (error) {
          report(error);
        }
      } else {
        unawaited(notifyWaiting(message.peerId));
      }
    }
  }

  Future<void> createPoll(
    String destination,
    String question,
    List<String> options, {
    bool multiple = false,
    int? closesAt,
    String? server,
  }) async {
    await _sendPollEvent(
      destination,
      server,
      PollEvent.encode('Poll: $question', {
        'v': 1,
        'kind': 'poll',
        'poll': randomId(),
        'question': question,
        'options': options,
        'multiple': multiple,
        'closes': closesAt,
      }),
    );
  }

  Future<void> _changeStickers(void Function(StickerLibrary) change) async {
    final previous = StickerLibrary.fromJson(store.stickers.toJson());
    change(store.stickers);
    try {
      await store.save();
    } catch (_) {
      store.stickers = previous;
      rethrow;
    }
    notifyListeners();
  }

  Future<void> addSticker(String name, MediaAsset asset) =>
      _changeStickers((library) {
        final previous = library.packs[name];
        if (previous?.stickers.any((s) => s.id == asset.id) == true) return;
        library.add(
          StickerPack(name, previous?.category ?? 'Custom', [
            ...?previous?.stickers,
            asset,
          ]),
        );
      });
  Future<void> favoriteSticker(String id) => _changeStickers((library) {
    if (library.favorites.contains(id)) {
      library.favorites.remove(id);
    } else {
      library.favorites.add(id);
    }
  });
  Future<void> rememberSticker(String id) => _changeStickers((library) {
    library.recent
      ..remove(id)
      ..insert(0, id);
    if (library.recent.length > 32) {
      library.recent.removeRange(32, library.recent.length);
    }
  });
  Future<void> removeStickerPack(String name) => _changeStickers((library) {
    library.packs.remove(name);
    final ids = library.packs.values
        .expand((p) => p.stickers)
        .map((s) => s.id)
        .toSet();
    library.favorites.removeWhere((id) => !ids.contains(id));
    library.recent.removeWhere((id) => !ids.contains(id));
  });
  Future<void> installStickerPack(StickerPack pack) =>
      _changeStickers((library) => library.add(pack));
  Future<void> shareStickerPack(String conversation, String name) async {
    final pack = store.stickers.packs[name];
    if (pack == null) throw StateError('Sticker pack is unavailable.');
    final temporary = await Directory.systemTemp.createTemp(
      'loopchat-sticker-share-',
    );
    try {
      final source = await File(
        '${temporary.path}${Platform.pathSeparator}Pack.loopstickers.json',
      ).writeAsString(jsonEncode(pack.toJson()));
      final attachment = await FileTransfers.stage(source);
      await send(conversation, 'Sticker pack: ${pack.name}', file: attachment);
    } finally {
      if (!temporary.absolute.path.startsWith(
        '${Directory.systemTemp.absolute.path}${Platform.pathSeparator}loopchat-sticker-share-',
      )) {
        throw StateError('Unsafe sticker cleanup');
      }
      await temporary.delete(recursive: true);
    }
  }

  Future<StickerPack> previewStickerPack(FileAttachment file) async {
    if (file.bytes > 12 * 1024 * 1024 ||
        !file.name.endsWith('.loopstickers.json')) {
      throw const FormatException('Invalid sticker pack file');
    }
    await _fileService().download(file);
    final output = <int>[];
    await for (final bytes in _fileService().plaintext(file)) {
      if (output.length + bytes.length > 12 * 1024 * 1024) {
        throw const FormatException('Sticker pack too large');
      }
      output.addAll(bytes);
    }
    return StickerPack.fromJson(jsonDecode(utf8.decode(output)));
  }

  Set<String> pollMembers(ChatMessage message) {
    if (message.communityServerId != null) {
      final server = communities.servers
          .where((s) => s.id == message.communityServerId)
          .firstOrNull;
      if (server == null ||
          !server.can('view', message.groupId) ||
          !server.can('history', message.groupId)) {
        return {};
      }
      return server.members.keys.toSet();
    }
    if (message.groupId != null) {
      final group = store.groups[message.groupId];
      return group == null || group.deleted ? {} : group.members.toSet();
    }
    return store.friends.containsKey(message.peerId) &&
            !store.blocked.contains(message.peerId)
        ? {identity.id, message.peerId}
        : {};
  }

  Future<void> _sendPollEvent(
    String destination,
    String? server,
    String text,
  ) async {
    if (server != null) {
      await communities.sendText(server, destination, text);
    } else {
      await send(destination, text);
    }
  }

  Future<void> votePoll(ChatMessage message, List<int> choices) async {
    final event = PollEvent.parse(message.originalText ?? message.text),
        members = pollMembers(message);
    if (event?.kind != 'poll' || !members.contains(identity.id)) {
      throw StateError('Only current conversation members can vote.');
    }
    final results = PollResults.project(message, store.messages, members);
    final closes = event!.data['closes'] as int?;
    if (results.closedByCreator ||
        closes != null && DateTime.now().millisecondsSinceEpoch >= closes) {
      throw StateError('This poll is closed.');
    }
    if (choices.any(
          (v) => v < 0 || v >= (event.data['options'] as List).length,
        ) ||
        choices.toSet().length != choices.length ||
        event.data['multiple'] == false && choices.length > 1) {
      throw const FormatException('Invalid poll choices');
    }
    await _sendPollEvent(
      message.groupId ?? message.peerId,
      message.communityServerId,
      PollEvent.encode('Voted in: ${event.data['question']}', {
        'v': 1,
        'kind': 'vote',
        'poll': event.poll,
        'counter': (results.counters[identity.id] ?? 0) + 1,
        'choices': choices,
      }),
    );
  }

  Future<void> closePoll(ChatMessage message) async {
    final event = PollEvent.parse(message.originalText ?? message.text);
    if (event?.kind != 'poll' || message.senderId != identity.id) {
      throw StateError('Only the poll creator can close it.');
    }
    await _sendPollEvent(
      message.groupId ?? message.peerId,
      message.communityServerId,
      PollEvent.encode('Closed poll: ${event!.data['question']}', {
        'v': 1,
        'kind': 'close',
        'poll': event.poll,
      }),
    );
  }

  List<ChatMessage> _logicalMessages(ChatMessage message) => store.messages
      .where(
        (candidate) =>
            candidate.id == message.id &&
            candidate.senderId == message.senderId &&
            candidate.groupId == message.groupId,
      )
      .toList();

  Set<String> _controlRecipients(ChatMessage message) {
    final group = message.groupId == null
        ? null
        : store.groups[message.groupId];
    return group == null
        ? {message.peerId}
        : group.members.where((member) => member != identity.id).toSet();
  }

  Future<void> _queueControls(
    ChatMessage message,
    MutationKind kind, {
    String? text,
    String? emoji,
    ReactionVisual? visual,
    bool? active,
  }) async {
    if (store.social.pendingMutations.length +
            _controlRecipients(message).length >
        500) {
      throw StateError('Chat control queue is full. Reconnect and retry.');
    }
    final previousVersions = <ChatMessage, Map<String, String>>{
      for (final copy in _logicalMessages(message))
        copy: Map.of(copy.mutationVersions),
    };
    final key = kind == MutationKind.reaction
        ? 'reaction:${identity.id}:$emoji'
        : kind.name;
    final latest = previousVersions.values
        .expand((versions) => versions.values)
        .fold<int>(0, (latest, version) {
          final time = int.parse(version.split(':').first);
          return time > latest ? time : latest;
        });
    final now = DateTime.now().millisecondsSinceEpoch;
    final time = now > latest ? now : latest + 1;
    final eventId = randomId();
    final recipients = _controlRecipients(message);
    final events = recipients
        .map(
          (peer) => ChatMutation(
            id: peer == recipients.first ? eventId : randomId(),
            peerId: peer,
            messageId: message.id,
            messageSenderId: message.senderId,
            groupId: message.groupId,
            kind: kind,
            timestamp: time,
            text: text,
            emoji: emoji,
            visual: visual,
            active: active,
          ),
        )
        .toList();
    for (final copy in previousVersions.keys) {
      if (copy.mutationVersions.length >= 300 &&
          !copy.mutationVersions.containsKey(key)) {
        throw StateError('Message control limit reached');
      }
    }
    for (final copy in previousVersions.keys) {
      copy.mutationVersions[key] =
          '${time.toString().padLeft(13, '0')}:$eventId';
    }
    store.social.pendingMutations.addAll(events);
    try {
      await store.save();
    } catch (_) {
      for (final entry in previousVersions.entries) {
        entry.key.mutationVersions
          ..clear()
          ..addAll(entry.value);
      }
      store.social.pendingMutations.removeWhere(
        (saved) => events.any((event) => event.id == saved.id),
      );
      rethrow;
    }
    notifyListeners();
    for (final event in events) {
      final session = sessionFor(event.peerId);
      if (session != null) {
        unawaited(session.sendMutation(event).catchError(report));
      } else {
        relay.retryNow();
        unawaited(notifyWaiting(event.peerId));
      }
    }
    unawaited(syncMailbox().catchError(report));
  }

  Future<void> editMessage(ChatMessage message, String text) async {
    if (PollEvent.parse(message.originalText ?? message.text) != null) {
      throw StateError(
        'Poll events cannot be edited; vote again or close the poll.',
      );
    }
    text = text.trim();
    if (message.senderId != identity.id ||
        message.deletedAt != null ||
        text.isEmpty ||
        text.length > 4096) {
      throw StateError('Only your undeleted messages can be edited.');
    }
    final copies = _logicalMessages(message);
    final old = copies
        .map((copy) => (copy.text, copy.editedAt, copy.originalText))
        .toList();
    final editedAt = DateTime.now().millisecondsSinceEpoch;
    for (final copy in copies) {
      copy
        ..originalText ??= copy.text
        ..text = text
        ..editedAt = editedAt;
    }
    try {
      await _queueControls(message, MutationKind.edit, text: text);
    } catch (_) {
      for (var i = 0; i < copies.length; i++) {
        copies[i]
          ..text = old[i].$1
          ..editedAt = old[i].$2
          ..originalText = old[i].$3;
      }
      rethrow;
    }
  }

  Future<void> deleteMessageLocally(ChatMessage message) async {
    final copies = _logicalMessages(message);
    if (copies.isEmpty) return;
    final key = '${message.senderId}:${message.id}';
    final snapshots = <int, ChatMessage>{
      for (final copy in copies)
        store.messages.indexOf(copy): ChatMessage.fromJson(copy.toJson()),
    };
    store.social.hiddenMessages.add(key);
    for (final copy in copies) {
      copy.reactions.clear();
      copy.reactionVisuals.clear();
      copy
        ..text = ''
        ..originalText = null
        ..media = null
        ..gif = null
        ..file = null
        ..fileUploaded = false
        ..filePaused = false
        ..deletedAt = DateTime.now().millisecondsSinceEpoch;
    }
    try {
      await store.save();
    } catch (_) {
      store.social.hiddenMessages.remove(key);
      for (final entry in snapshots.entries) {
        store.messages[entry.key] = entry.value;
      }
      rethrow;
    }
    notifyListeners();
  }

  Future<void> deleteMessageForEveryone(ChatMessage message) async {
    final pollEvent = PollEvent.parse(message.originalText ?? message.text);
    if (pollEvent != null && pollEvent.kind != 'poll') {
      throw StateError('Use a new vote to change or withdraw your choices.');
    }
    if (message.senderId != identity.id || message.deletedAt != null) {
      throw StateError(
        'Only your undeleted messages can be removed for everyone.',
      );
    }
    final copies = _logicalMessages(message);
    final snapshots = copies
        .map(
          (copy) =>
              ChatMessage.fromJson(Map<String, dynamic>.from(copy.toJson())),
        )
        .toList();
    final deletedAt = DateTime.now().millisecondsSinceEpoch;
    for (final copy in copies) {
      copy.reactions.clear();
      copy.reactionVisuals.clear();
      copy
        ..text = ''
        ..originalText = null
        ..media = null
        ..gif = null
        ..file = null
        ..fileUploaded = false
        ..filePaused = false
        ..deletedAt = deletedAt
        ..mailboxEnvelope = null;
    }
    try {
      await _queueControls(message, MutationKind.delete);
    } catch (_) {
      for (var i = 0; i < copies.length; i++) {
        store.messages[store.messages.indexOf(copies[i])] = snapshots[i];
      }
      rethrow;
    }
  }

  Future<void> toggleReaction(
    ChatMessage message,
    String emoji, {
    ReactionVisual? visual,
  }) async {
    visual ??= message.reactionVisuals[emoji];
    if (ReactionVisual.customKey(emoji) && visual?.key != emoji) {
      throw const FormatException("Missing custom reaction");
    }
    if (emoji.isEmpty ||
        emoji.length > 32 ||
        (!ReactionVisual.customKey(emoji) && emoji.runes.length > 12)) {
      throw const FormatException('Invalid emoji');
    }
    final copies = _logicalMessages(message);
    if (message.deletedAt != null || copies.isEmpty) {
      throw StateError('This message is no longer available.');
    }
    final active = !copies.any(
      (copy) => copy.reactions[emoji]?.contains(identity.id) == true,
    );
    if (active &&
        copies.any(
          (copy) =>
              !copy.reactions.containsKey(emoji) && copy.reactions.length >= 16,
        )) {
      throw StateError('This message already has 16 distinct reactions.');
    }
    final priorVisuals = {
      for (final copy in copies) copy: Map.of(copy.reactionVisuals),
    };
    for (final copy in copies) {
      final actors = copy.reactions.putIfAbsent(emoji, () => {});
      if (visual != null && active) copy.reactionVisuals[emoji] = visual;
      active ? actors.add(identity.id) : actors.remove(identity.id);
      if (actors.isEmpty) {
        copy.reactions.remove(emoji);
        copy.reactionVisuals.remove(emoji);
      }
    }
    try {
      await _queueControls(
        message,
        MutationKind.reaction,
        emoji: emoji,
        visual: visual,
        active: active,
      );
    } catch (_) {
      for (final copy in copies) {
        final actors = copy.reactions.putIfAbsent(emoji, () => {});
        active ? actors.remove(identity.id) : actors.add(identity.id);
        copy.reactionVisuals
          ..clear()
          ..addAll(priorVisuals[copy]!);
        if (actors.isEmpty) copy.reactions.remove(emoji);
      }
      rethrow;
    }
    if (visual == null) await rememberEmoji(emoji).catchError(report);
  }

  Future<void> togglePin(ChatMessage message) async {
    final group = message.groupId == null
        ? null
        : store.groups[message.groupId];
    if (group != null &&
        group.ownerId != identity.id &&
        !group.admins.contains(identity.id)) {
      throw StateError('Only the group owner can pin messages.');
    }
    final copies = _logicalMessages(message);
    final previousPins = copies
        .map((copy) => (copy.pinnedAt, copy.pinnedBy))
        .toList();
    final active = copies.every((copy) => copy.pinnedAt == null);
    final time = DateTime.now().millisecondsSinceEpoch;
    for (final copy in copies) {
      copy
        ..pinnedAt = active ? time : null
        ..pinnedBy = active ? identity.id : null;
    }
    try {
      await _queueControls(message, MutationKind.pin, active: active);
    } catch (_) {
      for (var index = 0; index < copies.length; index++) {
        copies[index]
          ..pinnedAt = previousPins[index].$1
          ..pinnedBy = previousPins[index].$2;
      }
      rethrow;
    }
  }

  Future<void> typing(String conversation, bool active) async {
    final group = store.groups[conversation];
    await Future.wait(
      sessions
          .where(
            (session) =>
                session.stage == FriendStage.trusted &&
                (group != null
                    ? group.members.contains(session.remoteId)
                    : session.remoteId == conversation),
          )
          .map((session) => session.sendTyping(active, groupId: group?.id)),
    );
  }

  Future<void> retryMessage(ChatMessage message) async {
    if (message.senderId != identity.id ||
        message.deletedAt != null ||
        message.delivery == Delivery.delivered) {
      return;
    }
    for (final copy in _logicalMessages(message)) {
      copy
        ..delivery = copy.mailboxUploaded ? Delivery.sent : Delivery.retrying
        ..sendAttempts = 0;
      // Resume the persisted media cursor and exact ciphertext. Restarting
      // fragments changes the envelope nonce for an existing packet ID.
    }
    await store.save();
    notifyListeners();
    unawaited(_deliver(_logicalMessages(message)));
    unawaited(syncMailbox().catchError(report));
  }

  List<ChatMessage> searchMessages(String query, {String? conversation}) {
    final needle = query.trim().toLowerCase();
    if (needle.isEmpty) return const [];
    return store.messages
        .where(
          (message) =>
              message.deletedAt == null &&
              (message.text.toLowerCase().contains(needle) ||
                  (message.media?.name.toLowerCase().contains(needle) ??
                      false) ||
                  (message.gif?.title.toLowerCase().contains(needle) ??
                      false) ||
                  (message.gif?.page.toLowerCase().contains(needle) ??
                      false)) &&
              (conversation == null ||
                  message.groupId == conversation ||
                  (message.groupId == null && message.peerId == conversation)),
        )
        .take(200)
        .toList()
      ..sort((a, b) => b.timelineOrder.compareTo(a.timelineOrder));
  }

  Future<void> saveDraft(String conversation, String text) async {
    if (conversation.length > 64 || text.length > 4096) {
      throw const FormatException('Invalid draft');
    }
    if (text.isEmpty) {
      store.social.drafts.remove(conversation);
    } else {
      if (!store.social.drafts.containsKey(conversation) &&
          store.social.drafts.length >= 100) {
        throw StateError('Draft limit reached');
      }
      store.social.drafts[conversation] = text;
    }
    await store.save();
  }

  Future<void> saveScrollPosition(
    String conversation,
    double offset, {
    String? anchor,
  }) async {
    if (conversation.length > 64 || !offset.isFinite || offset < 0) return;
    if (anchor != null &&
        !RegExp(r'^[a-f0-9]{64}:[A-Za-z0-9_-]{24}$').hasMatch(anchor)) {
      throw const FormatException('Invalid reading anchor');
    }
    store.social.scrollPositions[conversation] = offset
        .clamp(0, 1000000000)
        .toDouble();
    if (anchor == null) {
      store.social.scrollAnchors.remove(conversation);
    } else {
      store.social.scrollAnchors[conversation] = anchor;
    }
    if (store.social.scrollPositions.length > 100) {
      final removed = store.social.scrollPositions.keys.first;
      store.social.scrollPositions.remove(removed);
      store.social.scrollAnchors.remove(removed);
    }
    await store.save();
  }

  Future<void> rememberEmoji(String emoji) async {
    if (emoji.isEmpty || emoji.length > 32 || emoji.runes.length > 12) {
      throw const FormatException('Invalid emoji');
    }
    store.social.recentEmojis
      ..remove(emoji)
      ..insert(0, emoji);
    store.social.emojiUsage[emoji] = ((store.social.emojiUsage[emoji] ?? 0) + 1)
        .clamp(1, 1000000);
    if (store.social.recentEmojis.length > 32) {
      store.social.recentEmojis.removeRange(
        32,
        store.social.recentEmojis.length,
      );
    }
    if (store.social.emojiUsage.length > 128) {
      final leastUsed = store.social.emojiUsage.entries.toList()
        ..sort((a, b) => a.value.compareTo(b.value));
      for (final entry in leastUsed.take(
        store.social.emojiUsage.length - 128,
      )) {
        store.social.emojiUsage.remove(entry.key);
      }
    }
    await store.save();
    notifyListeners();
  }

  Future<void> setConversationMuted(String id, bool muted) async {
    final wasMuted = store.social.mutedConversations.contains(id);
    muted
        ? store.social.mutedConversations.add(id)
        : store.social.mutedConversations.remove(id);
    try {
      await store.save();
    } catch (_) {
      wasMuted
          ? store.social.mutedConversations.add(id)
          : store.social.mutedConversations.remove(id);
      rethrow;
    }
    notifyListeners();
  }

  Future<void> setMessagingPrivacy({
    bool? readReceipts,
    bool? doNotDisturb,
    bool? notificationSounds,
  }) async {
    final oldReadReceipts = store.social.readReceipts;
    final oldDoNotDisturb = store.social.doNotDisturb;
    final oldNotificationSounds = store.social.notificationSounds;
    if (readReceipts != null) store.social.readReceipts = readReceipts;
    if (doNotDisturb != null) store.social.doNotDisturb = doNotDisturb;
    if (notificationSounds != null) {
      store.social.notificationSounds = notificationSounds;
    }
    try {
      await store.save();
    } catch (_) {
      store.social.readReceipts = oldReadReceipts;
      store.social.doNotDisturb = oldDoNotDisturb;
      store.social.notificationSounds = oldNotificationSounds;
      rethrow;
    }
    notifyListeners();
  }

  Future<void> syncMailbox() async {
    if (_stopping ||
        !_directoryRegistered ||
        _directory == null ||
        !hasAcceptedAgreement) {
      return;
    }
    // Independent of private/group-DM synchronization. An absent or slow
    // community cannot hold normal messages behind its metadata requests.
    if (communities.active) unawaited(communities.sync().catchError(report));
    unawaited(calls.refresh());
    unawaited(
      refreshMemberContacts()
          .then((_) => refreshProfiles())
          .catchError((Object _) {}),
    );
    _ensureMailbox();
    try {
      _groupDirectory ??= GroupDirectory(store, identity, _directory!);
      // Private text must not wait behind unrelated group metadata requests.
      // New group messages still require the owner's signed roster first.
      if (store.messages.any(
        (m) =>
            m.senderId == identity.id &&
            m.groupId != null &&
            !m.mailboxUploaded &&
            ![Delivery.delivered, Delivery.declined].contains(m.delivery),
      )) {
        await _groupDirectory!.ensureOwned();
      }
      await Future.wait([_mailbox!.sendPending(), _mailbox!.sync()]);
      unawaited(_refreshGroupMetadata().catchError(report));
      unawaited(refreshProfiles().catchError((Object _) {}));
      unawaited(_pumpFileUploads());
      if (!internetReachable) {
        internetReachable = true;
        notifyListeners();
      }
    } catch (error) {
      if (internetReachable &&
          (error is SocketException ||
              error is TimeoutException ||
              error is OnlineServiceException && error.status >= 500)) {
        internetReachable = false;
        notifyListeners();
      }
      rethrow;
    }
  }

  void _ensureMailbox() {
    _mailbox ??= MailboxEngine(
      store,
      identity,
      _directory!,
      authorizeGroup: (id, {force = false}) =>
          (_groupDirectory ??= GroupDirectory(
            store,
            identity,
            _directory!,
          )).load(id, force: force),
      received: _received.add,
      changed: notifyListeners,
      resolveContact: () => refreshMemberContacts(force: true),
      live: (peer) => sessionFor(peer) != null,
      eligible: (peer) =>
          store.friends[peer]?.groupContact == true ||
          onlineRequests.any(
            (request) => request.invite != null && request.identity == peer,
          ) ||
          store.relayInvites.any(
            (route) =>
                route.directoryApproved && route.expectedIdentity == peer,
          ),
    );
  }

  Future<void> _refreshGroupMetadata() {
    if (_stopping || _groupDirectory == null) return Future.value();
    if (_groupRefresh != null) return _groupRefresh!;
    final now = DateTime.now().millisecondsSinceEpoch,
        elapsed = now - _lastGroupRefresh;
    if (elapsed >= 0 && elapsed < 15000) return Future.value();
    _lastGroupRefresh = now;
    return _groupRefresh = (() async {
      await _groupDirectory!.ensureOwned();
      await _groupDirectory!.refreshKnown();
    })().whenComplete(() => _groupRefresh = null);
  }

  FileTransfers _fileService() {
    if (_directory == null) {
      throw StateError('Connect to the internet to transfer files.');
    }
    return _files ??= FileTransfers(
      _directory!,
      changed: (id, progress) {
        fileProgress[id] = progress;
        notifyListeners();
      },
    );
  }

  bool canDirectMessage(String id) =>
      store.friends[id]?.groupContact != true ||
      store.social.memberContacts[id] == true;

  Future<void> refreshMemberContacts({bool force = false}) {
    if (_stopping || !_directoryRegistered || _directory == null) {
      return Future.value();
    }
    if (_memberRefresh != null) return _memberRefresh!;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!force && now - _memberChecked < 15000) return Future.value();
    return _memberRefresh =
        (_memberContacts ??= MemberContacts(
              store,
              identity,
              _directory!,
              notifyListeners,
            ))
            .sync()
            .then((_) => _memberChecked = now)
            .then<void>((_) {})
            .whenComplete(() => _memberRefresh = null);
  }

  Future<void> openMemberContact(
    String id, {
    String? server,
    String? group,
    bool message = false,
  }) {
    if (_stopping) return Future.error(StateError('LoopChat is closing.'));
    final job = _openMemberContact(
      id,
      server: server,
      group: group,
      message: message,
    );
    _memberOperations.add(job);
    return job.whenComplete(() => _memberOperations.remove(job));
  }

  Future<void> _openMemberContact(
    String id, {
    String? server,
    String? group,
    bool message = false,
  }) async {
    _requireAgreement();
    if (id == identity.id || store.blocked.contains(id)) {
      throw StateError('This user is unavailable.');
    }
    final known = store.friends[id];
    if (known != null &&
        (!known.groupContact || store.social.memberContacts.containsKey(id)) &&
        (!message || canDirectMessage(id))) {
      unawaited(refreshProfiles(peer: id).catchError((Object _) {}));
      return;
    }
    if (!_directoryRegistered) await refreshOnlineFriends();
    if (_stopping || !_directoryRegistered || _directory == null) {
      throw StateError(onlineStatus);
    }
    group ??= server == null
        ? store.groups.values
              .where(
                (g) =>
                    !g.deleted &&
                    g.members.contains(id) &&
                    g.members.contains(identity.id),
              )
              .firstOrNull
              ?.id
        : null;
    server ??= group == null
        ? communities.servers
              .where(
                (s) =>
                    s.members.containsKey(id) &&
                    s.members.containsKey(identity.id),
              )
              .firstOrNull
              ?.id
        : null;
    if (group == null && server == null) {
      if (store.friends.containsKey(id) &&
          (!store.friends[id]!.groupContact ||
              store.social.memberContacts.containsKey(id))) {
        if (message && !canDirectMessage(id)) {
          throw StateError(
            'Open a shared group or server to start this conversation.',
          );
        }
        return;
      }
      throw StateError('This member is no longer in a shared group or server.');
    }
    await (_memberContacts ??= MemberContacts(
      store,
      identity,
      _directory!,
      notifyListeners,
    )).open(id, group: group, server: server, message: message);
    unawaited(refreshProfiles(peer: id).catchError((Object _) {}));
  }

  Future<void> refreshProfiles({String? peer}) async {
    if (_stopping || !_directoryRegistered || _directory == null) return;
    await (_profileSync ??= ProfileSync(
      store,
      identity,
      _directory!,
      changed: notifyListeners,
    )).sync(peer: peer);
  }

  Future<void> _pumpFileUploads() =>
      _filePump ??= _uploadFiles().whenComplete(() => _filePump = null);
  Future<void> _uploadFiles() async {
    final logical = <String, List<ChatMessage>>{};
    for (final m in store.messages.where(
      (m) =>
          m.senderId == identity.id &&
          m.file != null &&
          m.communityServerId == null &&
          !m.fileUploaded &&
          !m.filePaused &&
          m.deletedAt == null &&
          m.delivery != Delivery.declined,
    )) {
      logical.putIfAbsent(m.file!.id, () => []).add(m);
    }
    for (final rows in logical.values) {
      if (_stopping) return;
      final file = rows.first.file!;
      try {
        final peers =
            rows
                .map((m) => m.peerId)
                .where(
                  (id) =>
                      store.friends.containsKey(id) &&
                      !store.blocked.contains(id),
                )
                .toSet()
                .toList()
              ..sort();
        if (peers.length != rows.length) {
          throw StateError('An attachment recipient is no longer approved.');
        }
        final group = store.groups[rows.first.groupId];
        if (group != null) {
          await (_groupDirectory ??= GroupDirectory(
            store,
            identity,
            _directory!,
          )).load(group.id, force: true);
        }
        await _fileService().upload(
          file,
          peers,
          group: group?.authorityProof == null ? null : group!.id,
          groupRevision: group?.authorityRevision,
        );
        if (_stopping) return;
        for (final row in rows) {
          row.fileUploaded = true;
        }
        try {
          await store.save();
        } catch (_) {
          for (final row in rows) {
            row.fileUploaded = false;
          }
          rethrow;
        }
        if (_mailbox != null) {
          await Future.wait([_mailbox!.sendPending(), _mailbox!.sync()]);
        }
      } on TransferPaused {
        fileProgress[file.id] = FileTransferProgress(
          fileProgress[file.id]?.confirmedBytes ?? 0,
          file.bytes,
          'Paused',
        );
      } catch (error) {
        fileProgress[file.id] = FileTransferProgress(
          fileProgress[file.id]?.confirmedBytes ?? 0,
          file.bytes,
          error is OnlineServiceException && error.status == 426
              ? 'Needs update'
              : 'Queued',
          error: error.toString(),
        );
      }
      notifyListeners();
    }
  }

  Future<void> pauseFile(FileAttachment file, bool pause) async {
    final rows = store.messages
        .where((m) => m.senderId == identity.id && m.file?.id == file.id)
        .toList();
    final previous = rows.map((m) => m.filePaused).toList();
    for (final row in rows) {
      row.filePaused = pause;
    }
    try {
      await store.save();
    } catch (_) {
      for (var i = 0; i < rows.length; i++) {
        rows[i].filePaused = previous[i];
      }
      rethrow;
    }
    pause ? _files?.pause(file.id) : _files?.resume(file.id);
    if (pause) {
      fileProgress[file.id] = FileTransferProgress(
        fileProgress[file.id]?.confirmedBytes ?? 0,
        file.bytes,
        'Paused',
      );
    } else {
      final community = rows
          .where((m) => m.communityServerId != null)
          .firstOrNull;
      if (community != null) {
        communities.resumeUpload(community);
      } else {
        unawaited(_pumpFileUploads());
      }
    }
    notifyListeners();
  }

  Future<void> downloadFile(FileAttachment file) async {
    try {
      await localMedia.verify(file);
      return;
    } on FileSystemException {
      // Only missing/corrupt local bytes require an online download.
    } on FormatException {
      // The online transfer verifies authenticated chunks again.
    } on Exception {
      // Includes authenticated-decryption failures from a damaged cache.
    }
    await _fileService().download(file);
  }

  Future<Uint8List> imageFilePreview(
    FileAttachment file,
    bool Function() active,
  ) async {
    if (!active()) throw StateError('Preview cancelled');
    try {
      final data = await localMedia.bytes(file, maxBytes: 20 * 1024 * 1024);
      if (!active()) throw StateError('Preview cancelled');
      return data;
    } catch (_) {
      if (!active()) rethrow;
      return _fileService().imagePreview(file, active: active);
    }
  }

  Future<File> openMediaFile(FileAttachment file) async {
    final extension = file.name.split('.').last.toLowerCase();
    if (!file.mediaCandidate) {
      throw StateError('No inline player is available for this file type.');
    }
    final support = await FileTransfers.defaultRoot();
    await StorageCapacity.require(file.bytes);
    final directory = await Directory(
      '${support.parent.path}${Platform.pathSeparator}loopchat-playback',
    ).create(recursive: true);
    final temporary = File(
      '${directory.path}${Platform.pathSeparator}${randomId()}.$extension',
    );
    try {
      await localMedia.materialize(file, temporary);
    } on LocalMediaUnavailable {
      // A missing/damaged cache should recover from the authenticated host.
      // A valid local video needs no network access or repeated decryption.
      await downloadFile(file);
      await localMedia.materialize(file, temporary);
    } catch (_) {
      if (await temporary.exists()) await temporary.delete();
      rethrow;
    }
    return temporary;
  }

  Future<void> saveFile(FileAttachment file, File destination) async {
    AttachmentExport.checkAllowed(file);
    await downloadFile(file);
    await localMedia.save(file, destination);
  }

  Future<void> exportFile(FileAttachment file, String destination) async {
    AttachmentExport.checkAllowed(file);
    await downloadFile(file);
    await AttachmentExport.saveCached(localMedia, file, destination);
  }

  Future<void> cancelFile(ChatMessage message) async {
    if (message.communityServerId != null) {
      return communities.cancelUpload(message);
    }
    final file = message.file;
    if (file == null ||
        message.senderId != identity.id ||
        message.fileUploaded) {
      throw StateError('Only an unfinished upload can be cancelled.');
    }
    await pauseFile(file, true);
    await _filePump;
    await _fileService().cancelUpload(file);
    final rows = store.messages
        .where((m) => m.senderId == identity.id && m.file?.id == file.id)
        .toList();
    for (final row in rows) {
      row.delivery = Delivery.declined;
    }
    await store.save();
    notifyListeners();
  }

  final Map<String, DateTime> _pushHints = {};
  Future<void> notifyWaiting(String peer) async {
    if (_directory == null || !_directoryRegistered || _stopping) return;
    final now = DateTime.now();
    if (now.difference(_pushHints[peer] ?? DateTime(2000)).inSeconds < 20) {
      return;
    }
    _pushHints[peer] = now;
    try {
      await _directory!.notifyWaiting(peer);
    } catch (_) {
      /* Text remains in its durable queue. */
    }
  }

  Future<void> registerPushToken(
    String? token, {
    String? platform,
    Map<String, dynamic>? preferences,
  }) async {
    await refreshOnlineFriends();
    if (!_directoryRegistered || _directory == null) {
      throw StateError('Connect online before enabling closed-app alerts.');
    }
    await _directory!.registerPushToken(
      token,
      platform: platform,
      preferences: preferences,
    );
  }

  Future<String> registerBackgroundToken(String token) async {
    await refreshOnlineFriends();
    if (!_directoryRegistered || _directory == null) {
      throw StateError('Connect online once to enable background alerts.');
    }
    await _directory!.call('background-token', {
      'token': token,
      'callAlerts': true,
    });
    return _directory!.server
        .replace(path: '/v2/directory/alerts/${identity.id}')
        .toString();
  }

  Future<void> createGroup(String name, List<String> friends) async {
    if (name.trim().isEmpty ||
        name.length > 48 ||
        friends.isEmpty ||
        friends.toSet().length > 14 ||
        friends.any(
          (f) => !store.friends.containsKey(f) || store.blocked.contains(f),
        )) {
      throw StateError(
        'Choose a group name and up to 14 friends (15 people with you).',
      );
    }
    final group = ChatGroup(randomId(), identity.id, name.trim(), [
      identity.id,
      ...friends.toSet(),
    ]);
    store.groups[group.id] = group;
    try {
      await store.save();
    } catch (_) {
      store.groups.remove(group.id);
      rethrow;
    }
    for (final friend in friends) {
      try {
        await sessionFor(friend)?.sendGroup(group);
      } catch (error) {
        report(error);
      }
    }
    // A real owner-authored message also carries the group invitation through
    // the durable inbox, so absent members can discover it when they return.
    if (friends.any(
      (peer) =>
          onlineRequests.any(
            (request) => request.invite != null && request.identity == peer,
          ) ||
          store.relayInvites.any(
            (invite) =>
                invite.directoryApproved && invite.expectedIdentity == peer,
          ),
    )) {
      await send(group.id, 'Group created');
    }
    notifyListeners();
  }

  Future<void> addGroupMembers(String id, Iterable<String> members) async {
    final group = store.groups[id];
    if (group == null || group.ownerId != identity.id) {
      throw StateError('Only the group owner can add members.');
    }
    final additions = members.where((m) => !group.members.contains(m)).toSet();
    if (additions.isEmpty) return;
    if (group.members.length + additions.length > 15 ||
        additions.any(
          (m) =>
              store.friends[m] == null ||
              store.friends[m]!.groupContact ||
              store.blocked.contains(m),
        )) {
      throw StateError(
        'Group chats fit 15 people, including you. Choose approved friends.',
      );
    }
    if (group.authorityProof != null || _directoryRegistered) {
      if (_directory == null || !_directoryRegistered) {
        throw StateError('Connect to invite members. Your group is unchanged.');
      }
      await (_groupDirectory ??= GroupDirectory(
        store,
        identity,
        _directory!,
      )).addMembers(id, additions);
      notifyListeners();
      await send(
        id,
        'Added ${additions.map((m) => store.friends[m]!.name).join(', ')} to the group.',
      );
      return;
    }
    final old = group.members.toList();
    group.members.addAll(additions);
    try {
      await store.save();
    } catch (_) {
      group.members
        ..clear()
        ..addAll(old);
      rethrow;
    }
    for (final member in group.members.where((m) => m != identity.id)) {
      final session = sessionFor(member);
      if (session != null) {
        unawaited(session.sendGroup(group).catchError(report));
      }
    }
    notifyListeners();
    await send(
      id,
      'Added ${additions.map((m) => store.friends[m]!.name).join(', ')} to the group.',
    );
  }

  Future<void> setGroupIcon(String id, MediaAsset? icon) async {
    final group = store.groups[id];
    if (group == null || group.ownerId != identity.id) {
      throw StateError('Only the group owner can change its icon.');
    }
    if (icon != null) MediaAsset.fromJson(icon.toJson());
    final old = group.icon;
    group.icon = icon;
    try {
      await store.save();
    } catch (_) {
      group.icon = old;
      rethrow;
    }
    notifyListeners();
    for (final member in group.members.where((m) => m != identity.id)) {
      final session = sessionFor(member);
      if (session != null) {
        unawaited(session.sendGroup(group).catchError(report));
      }
    }
  }

  Future<void> manageGroup(String id, String action, {String? member}) async {
    if (['ban', 'timeout', 'nickname'].contains(action)) {
      throw StateError(
        'Group chats support kicking only. Use a server for bans, timeouts and nicknames.',
      );
    }
    _requireAgreement();
    if (_directory == null || !_directoryRegistered) {
      throw StateError(
        'Connect to the internet to change group permissions. Your group is unchanged.',
      );
    }
    await (_groupDirectory ??= GroupDirectory(
      store,
      identity,
      _directory!,
    )).change(id, action, member: member);
    if (action == 'leave' || action == 'delete') {
      final group = store.groups[id]!;
      final old = group.members.toList(), wasDeleted = group.deleted;
      group.members.remove(identity.id);
      if (action == 'delete') group.deleted = true;
      try {
        await store.save();
      } catch (_) {
        group.members
          ..clear()
          ..addAll(old);
        group.deleted = wasDeleted;
        rethrow;
      }
    }
    notifyListeners();
  }

  Future<void> removeGroupMember(String groupId, String memberId) =>
      manageGroup(groupId, 'remove', member: memberId);

  Future<void> leaveGroup(String groupId) async {
    final group = store.groups[groupId];
    if (group == null || !group.members.contains(identity.id)) {
      throw StateError('Unknown group');
    }
    if (group.authorityProof != null || _directoryRegistered) {
      await manageGroup(groupId, 'leave');
      return;
    }
    if (group.ownerId == identity.id) {
      throw StateError(
        'Transfer ownership or delete your group before leaving.',
      );
    }
    final owner = sessionFor(group.ownerId);
    if (owner == null || !owner.supportsChatControls) {
      throw StateError(
        'This legacy nearby group needs its owner connected to leave. Online groups work independently.',
      );
    }
    await owner.sendGroupLeave(groupId);
    store.groups.remove(groupId);
    final revoked = store.social.revokedIncomingGroups.add(groupId);
    try {
      await store.save();
    } catch (_) {
      store.groups[groupId] = group;
      if (revoked) store.social.revokedIncomingGroups.remove(groupId);
      rethrow;
    }
    notifyListeners();
  }

  Future<void> cancelFriendRequest(OnlineFriendRequest request) async {
    if (request.incoming || request.status != 'pending') {
      throw StateError('Choose an outgoing pending request.');
    }
    if (_directory == null) throw StateError('Connect to cancel the request.');
    await _directory!.call('cancel-request', {'id': request.id});
    await refreshOnlineFriends();
  }

  Future<void> blockFriend(String id) async {
    if (!store.friends.containsKey(id)) throw StateError('Unknown friend');
    final previousPermission = store.social.permissions[id];
    final previousAction = store.social.pendingContacts[id];
    if (!store.blocked.add(id)) return;
    store.social.pendingContacts[id] = 'block';
    store.social.permissions[id] = DmPermission.declined;
    try {
      await store.save();
    } catch (_) {
      store.blocked.remove(id);
      if (previousAction == null) {
        store.social.pendingContacts.remove(id);
      } else {
        store.social.pendingContacts[id] = previousAction;
      }
      if (previousPermission == null) {
        store.social.permissions.remove(id);
      } else {
        store.social.permissions[id] = previousPermission;
      }
      rethrow;
    }
    await sessionFor(id)?.close();
    for (final route in store.relayInvites.where(
      (invite) => invite.expectedIdentity == id,
    )) {
      await relay.stop(route.id);
    }
    notifyListeners();
    unawaited(refreshOnlineFriends());
  }

  Future<void> removeFriend(String id) async {
    final friend = store.friends.remove(id);
    final wasGroupContact = friend?.groupContact ?? false;
    if (friend != null &&
        (store.social.memberContacts.containsKey(id) ||
            store.groups.values.any(
              (g) => g.members.contains(identity.id) && g.members.contains(id),
            ))) {
      friend.groupContact = true;
      store.friends[id] = friend;
    }
    if (friend == null) return;
    final permission = store.social.permissions.remove(id);
    final routes = store.relayInvites
        .where((invite) => invite.expectedIdentity == id)
        .toList();
    final routeIndexes = routes.map(store.relayInvites.indexOf).toList();
    store.relayInvites.removeWhere(routes.contains);
    final previousAction = store.social.pendingContacts[id];
    store.social.pendingContacts[id] = store.blocked.contains(id)
        ? 'block'
        : 'remove';
    try {
      await store.save();
    } catch (_) {
      friend.groupContact = wasGroupContact;
      store.friends[id] = friend;
      if (permission != null) store.social.permissions[id] = permission;
      if (previousAction == null) {
        store.social.pendingContacts.remove(id);
      } else {
        store.social.pendingContacts[id] = previousAction;
      }
      for (var index = 0; index < routes.length; index++) {
        store.relayInvites.insert(
          routeIndexes[index].clamp(0, store.relayInvites.length).toInt(),
          routes[index],
        );
      }
      rethrow;
    }
    for (final session in sessions.where((session) => session.remoteId == id)) {
      await session.close();
    }
    for (final route in routes) {
      await relay.stop(route.id);
    }
    notifyListeners();
    unawaited(refreshOnlineFriends());
  }

  Future<void> saveProfile(String name) async {
    if (name.trim().isEmpty || name.length > 48) {
      throw StateError('Use a name of 1–48 characters');
    }
    store.profileName = name.trim();
    await store.save();
    notifyListeners();
  }

  Future<void> _gifWrites = Future.value();
  Future<void> _changeGifs(GifLibrary Function(GifLibrary) change) {
    final job = _gifWrites.then((_) async {
      final old = store.gifs;
      store.gifs = change(old);
      try {
        await store.save();
      } catch (_) {
        store.gifs = old;
        rethrow;
      }
      notifyListeners();
    });
    _gifWrites = job.catchError((Object _) {});
    return job;
  }

  Future<void> importGif(MediaAsset asset) => _changeGifs((g) => g.add(asset));
  Future<void> favoriteGif(MediaAsset asset) =>
      _changeGifs((g) => g.toggle(asset));
  Future<void> favoriteOnlineGif(GifBookmark bookmark) =>
      _changeGifs((g) => g.toggleOnline(bookmark));

  Future<void> updateProfile(
    String name,
    UserProfile profile,
    String privateNote,
  ) async {
    if (name.trim().isEmpty || name.length > 48 || privateNote.length > 4000) {
      throw const FormatException('Invalid profile name or note');
    }
    UserProfile.fromJson(profile.toJson());
    final remoteBanner = profile.remoteBanner;
    if (remoteBanner != null && remoteBanner.owner != identity.id) {
      throw const FormatException('Banner identity mismatch');
    }
    if (remoteBanner != null &&
        remoteBanner.file.id != store.profile.remoteBanner?.file.id) {
      await bannerStorage.activate(remoteBanner);
    }
    if (accountUsername.isNotEmpty && profile.handle != accountUsername) {
      throw StateError('Your handle is your account username.');
    }
    if (name.trim() != store.profileName && accountUsername.isNotEmpty) {
      if (!_directoryRegistered || _directory == null) {
        throw StateError(
          'Connect to reserve a unique display name before saving. Your profile is unchanged.',
        );
      }
      final result = await _directory!.call('identity-set', {
        'displayName': name,
      });
      name = result['displayName'] as String;
    }
    final old = store.profile,
        oldName = store.profileName,
        oldNote = store.privateNote;
    store.profile = profile;
    store.profileName = name.trim();
    store.privateNote = privateNote;
    try {
      await store.save();
    } catch (_) {
      store.profile = old;
      store.profileName = oldName;
      store.privateNote = oldNote;
      rethrow;
    }
    if (name.trim() != oldName) {
      displayNameWarning = null;
    }
    notifyListeners();
    for (final session in sessions.where(
      (s) => s.stage == FriendStage.trusted,
    )) {
      unawaited(session.sendProfile().catchError(report));
    }
    unawaited(refreshProfiles().catchError((Object _) {}));
  }

  BannerStorage get bannerStorage {
    if (!_directoryRegistered || _directory == null) {
      throw StateError(
        'Connect to the internet to upload or view a large banner.',
      );
    }
    return BannerStorage(_directory!);
  }

  Future<RemoteBanner> uploadBanner(File file, String name, String mime) =>
      bannerStorage.upload(file, name, mime);
  Future<Uint8List> loadBanner(RemoteBanner banner, bool Function() active) =>
      bannerStorage.load(banner, active: active);

  Future<void> setThemeColor(int value) async {
    await setThemeAppearance(value, store.themeEffect);
  }

  Future<void> setThemeAppearance(int value, ColorEffect effect) async {
    if (!ColorEffect.validColor(value)) {
      throw const FormatException('Invalid color');
    }
    ColorEffect.fromJson(effect.toJson());
    final previous = store.themeColor,
        previousEffect = store.themeEffect,
        previousLight = store.lightMode;
    final previousBackground = store.social.ambientWorkspace;
    store.themeColor = value;
    store.themeEffect = effect;
    store.lightMode = effect.lightBase;
    // Applying a custom theme is explicit opt-in for every color mode.
    store.social.ambientWorkspace = true;
    try {
      await store.save();
    } catch (_) {
      store.themeColor = previous;
      store.themeEffect = previousEffect;
      store.lightMode = previousLight;
      store.social.ambientWorkspace = previousBackground;
      rethrow;
    }
    notifyListeners();
  }

  List<String> get messageRequests => store.social.permissions.entries
      .where(
        (entry) =>
            entry.value == DmPermission.pending &&
            store.friends.containsKey(entry.key),
      )
      .map((entry) => entry.key)
      .toList();

  Future<void> decideMessageRequest(
    String id, {
    required bool accept,
    bool block = false,
  }) async {
    if (store.social.permissions[id] != DmPermission.pending) {
      throw StateError('No message request from this user');
    }
    final old = store.social.permissions[id];
    store.social.permissions[id] = accept
        ? DmPermission.accepted
        : DmPermission.declined;
    if (block) store.blocked.add(id);
    try {
      await store.save();
    } catch (_) {
      store.social.permissions[id] = old!;
      if (block) store.blocked.remove(id);
      rethrow;
    }
    if (block) await sessionFor(id)?.close();
    notifyListeners();
  }

  Future<void> markRead(String id, {int? throughOrder}) async {
    final latest = normalizeTimeline(store.messages);
    final requested = throughOrder == null
        ? latest
        : throughOrder.clamp(0, latest);
    final priorOrder = store.social.readOrder[id] ?? 0;
    final order = requested < priorOrder ? priorOrder : requested;
    final opened = store.messages
        .where(
          (m) =>
              m.senderId != identity.id &&
              m.seenAt == null &&
              m.communityServerId == null &&
              m.timelineOrder <= order &&
              (m.groupId == id || (m.groupId == null && m.peerId == id)),
        )
        .toList();
    if (store.social.readOrder[id] == order && opened.isEmpty) return;
    final previousOrder = store.social.readOrder[id];
    final previousTime = store.social.readAt[id];
    store.social.readAt[id] = DateTime.now().millisecondsSinceEpoch;
    store.social.readOrder[id] = order;
    for (final message in opened) {
      message.seenAt = store.social.readAt[id];
      message.readReceiptPending = store.social.readReceipts;
    }
    try {
      await store.save();
    } catch (_) {
      for (final message in opened) {
        message.seenAt = null;
        message.readReceiptPending = false;
      }
      if (previousOrder == null) {
        store.social.readOrder.remove(id);
      } else {
        store.social.readOrder[id] = previousOrder;
      }
      if (previousTime == null) {
        store.social.readAt.remove(id);
      } else {
        store.social.readAt[id] = previousTime;
      }
      rethrow;
    }
    notifyListeners();
    for (final peer in opened.map((m) => m.peerId).toSet()) {
      unawaited(
        sessionFor(peer)?.sendReadReceipts().catchError(report) ??
            Future<void>.value(),
      );
    }
    unawaited(syncMailbox().catchError(report));
  }

  Future<void> unblock(String id) async {
    if (!store.blocked.remove(id)) return;
    final previous = store.social.permissions.remove(id);
    final previousAction = store.social.pendingContacts[id];
    store.social.pendingContacts[id] = 'unblock';
    try {
      await store.save();
    } catch (_) {
      store.blocked.add(id);
      if (previousAction == null) {
        store.social.pendingContacts.remove(id);
      } else {
        store.social.pendingContacts[id] = previousAction;
      }
      if (previous != null) store.social.permissions[id] = previous;
      rethrow;
    }
    notifyListeners();
    unawaited(refreshOnlineFriends());
  }

  int unreadCount(String id) => store.messages
      .where(
        (m) =>
            m.senderId != identity.id &&
            m.communityServerId == null &&
            !store.social.hiddenMessages.contains('${m.senderId}:${m.id}') &&
            (m.groupId == id || (m.groupId == null && m.peerId == id)) &&
            (store.social.readOrder.containsKey(id)
                ? m.timelineOrder > store.social.readOrder[id]!
                : m.timestamp > (store.social.readAt[id] ?? 0)),
      )
      .map((m) => '${m.senderId}:${m.id}')
      .toSet()
      .length;

  Future<void> saveFolder(ChatFolder folder) async {
    ChatFolder.fromJson(folder.toJson());
    if (folder.groups.any((id) => !store.groups.containsKey(id))) {
      throw StateError('Unknown group');
    }
    if (!store.social.folders.containsKey(folder.id) &&
        store.social.folders.length >= 20) {
      throw StateError('You can create up to 20 folders');
    }
    final old = store.social.folders[folder.id];
    store.social.folders[folder.id] = folder;
    try {
      await store.save();
    } catch (_) {
      if (old == null) {
        store.social.folders.remove(folder.id);
      } else {
        store.social.folders[folder.id] = old;
      }
      rethrow;
    }
    notifyListeners();
  }

  Future<void> removeFolder(String id) async {
    final old = store.social.folders.remove(id);
    try {
      await store.save();
    } catch (_) {
      if (old != null) store.social.folders[id] = old;
      rethrow;
    }
    notifyListeners();
  }

  Future<void> setSocialPrivacy({
    bool? requests,
    bool? mutual,
    bool? activity,
  }) async {
    final old = (
      store.social.allowMessageRequests,
      store.social.shareMutualFriends,
      store.social.shareActivity,
    );
    store.social.allowMessageRequests = requests ?? old.$1;
    store.social.shareMutualFriends = mutual ?? old.$2;
    store.social.shareActivity = activity ?? old.$3;
    try {
      await store.save();
    } catch (_) {
      store.social.allowMessageRequests = old.$1;
      store.social.shareMutualFriends = old.$2;
      store.social.shareActivity = old.$3;
      rethrow;
    }
    notifyListeners();
    await Future.wait(
      sessions
          .where((s) => s.stage == FriendStage.trusted)
          .map((s) => s.sendSocial().catchError(report)),
    );
  }

  List<Friend> mutualFriends(String id) => store.friends.values
      .where(
        (friend) =>
            !friend.groupContact &&
            friend.id != id &&
            store.friends[id]?.sharedFriendIds?.contains(friend.id) == true,
      )
      .toList();
  List<ChatGroup> sharedGroups(String id) => store.groups.values
      .where(
        (group) =>
            group.members.contains(id) && group.members.contains(identity.id),
      )
      .toList();

  Future<void> recordLogout() async {
    store.social.lastLogoutAt = DateTime.now().millisecondsSinceEpoch;
    await store.save();
    await Future.wait(
      sessions
          .where((s) => s.stage == FriendStage.trusted)
          .map(
            (s) => s
                .sendSocial()
                .timeout(const Duration(seconds: 2))
                .catchError(report),
          ),
    );
  }

  Future<void> setAutoReconnect(bool value) async {
    store.autoReconnect = value;
    await store.save();
    if (!value) _reconnect?.cancel();
    notifyListeners();
  }

  Future<void> addOnlineInvite(RelayInvite invite) async {
    _requireAgreement();
    if (store.relayInvites.any((i) => i.id == invite.id)) {
      throw StateError('Invitation already saved');
    }
    if (store.relayInvites.length >= 8) {
      throw StateError('Maximum eight online invitations');
    }
    store.relayInvites.add(invite);
    try {
      await store.save();
    } catch (_) {
      store.relayInvites.remove(invite);
      rethrow;
    }
    relay.start(invite);
    notifyListeners();
  }

  Future<void> removeOnlineInvite(RelayInvite invite) async {
    final index = store.relayInvites.indexOf(invite);
    if (index < 0) return;
    store.relayInvites.removeAt(index);
    try {
      await store.save();
    } catch (_) {
      store.relayInvites.insert(index, invite);
      rethrow;
    }
    await relay.stop(invite.id);
    notifyListeners();
  }

  Future<void> refreshOnlineFriends() {
    if (_stopping || !hasAcceptedAgreement || onlineUsername.isEmpty) {
      return Future.value();
    }
    if (_directoryRefresh != null) return _directoryRefresh!;
    return _directoryRefresh = _refreshDirectory().whenComplete(
      () => _directoryRefresh = null,
    );
  }

  Future<void> _refreshDirectory() async {
    try {
      _directory ??= OnlineDirectory(identity, defaultRelayUrl);
      if (!_directoryRegistered) {
        _directory!.displayNameForRegistration = store.profileName;
        final name = await _directory!.register(onlineUsername);
        displayNameWarning = _directory!.displayNameNeedsReview
            ? 'Your old display name needs review. Your reserved online name is ${_directory!.registeredDisplayName}. Edit your profile to choose another available name. Your handle and account are unchanged.'
            : null;
        if (_stopping) return;
        final previous = store.social.onlineUsername;
        store.social.onlineUsername = name;
        try {
          await store.save();
        } catch (_) {
          store.social.onlineUsername = previous;
          rethrow;
        }
        _directoryRegistered = true;
      }
      if (_stopping) return;
      (_mailboxHints ??= MailboxHints(
        _directory!,
        synchronize: syncMailbox,
        receiveMail: (row) async {
          if (_stopping || !_directoryRegistered || _directory == null) {
            return Future.value(false);
          }
          _ensureMailbox();
          final handled = await _mailbox!.receivePushed(row);
          if (handled && !_stopping) {
            unawaited(_mailbox!.flushReceipts().catchError((Object _) {}));
          }
          return handled;
        },
        callHint: () => calls.refresh(force: true),
      )).start();
      for (final entry in store.social.pendingContacts.entries.toList()) {
        await _directory!.call('contact', {
          'peer': entry.key,
          'action': entry.value,
        });
        if (store.social.pendingContacts[entry.key] == entry.value) {
          store.social.pendingContacts.remove(entry.key);
          try {
            await store.save();
          } catch (_) {
            store.social.pendingContacts[entry.key] = entry.value;
            rethrow;
          }
        }
      }
      final requests = (await _directory!.sync())
          .where((r) => !store.social.pendingContacts.containsKey(r.identity))
          .toList();
      if (_stopping) return;
      final serverBlocked = _directory!.serverBlocked;
      if (serverBlocked != null) {
        final old = store.blocked.toSet();
        store.blocked
          ..clear()
          ..addAll(serverBlocked);
        for (final entry in store.social.pendingContacts.entries) {
          if (entry.value == 'block') store.blocked.add(entry.key);
          if (entry.value == 'unblock') store.blocked.remove(entry.key);
        }
        try {
          if (!setEquals(old, store.blocked)) await store.save();
        } catch (_) {
          store.blocked
            ..clear()
            ..addAll(old);
          rethrow;
        }
      }
      onlineRequests = requests;
      final activeIds = requests
          .where((r) => r.invite != null && !store.blocked.contains(r.identity))
          .map((r) => r.invite!.id)
          .toSet();
      for (final saved
          in store.relayInvites
              .where((i) => i.directoryApproved && !activeIds.contains(i.id))
              .toList()) {
        final peer = saved.expectedIdentity;
        await removeOnlineInvite(saved);
        // The server removed this accepted relationship (unfriend, block or
        // retired account). Do not keep reconnecting the old local contact.
        if (peer != null &&
            store.friends.containsKey(peer) &&
            !requests.any(
              (r) => r.identity == peer && r.status == 'accepted',
            )) {
          await removeFriend(peer);
        }
      }
      for (final row in requests.where(
        (r) => r.invite != null && !store.blocked.contains(r.identity),
      )) {
        if (store.social.pendingContacts.containsKey(row.identity) ||
            store.blocked.contains(row.identity)) {
          continue;
        }
        // Signed request/acceptance proves private-key possession even when
        // the other app is closed. Pin the verified key before first TLS.
        if (row.certificate != null) {
          if (certificateId(row.certificate!) != row.identity) {
            throw StateError('Online friend identity changed');
          }
          final known = store.friends[row.identity];
          if (known != null &&
              certificateId(known.certificate) != row.identity) {
            throw StateError('Online friend identity changed');
          }
          if (known == null) {
            store.friends[row.identity] = Friend(
              row.identity,
              row.username,
              row.certificate!,
            );
            try {
              await store.save();
            } catch (_) {
              store.friends.remove(row.identity);
              rethrow;
            }
          }
          // A mutually signed, accepted friendship approves this private chat.
          // Leaving it Pending incorrectly applies the stranger-request quota
          // after 20 historical messages. Respect an explicit DM decline.
          final permission = store.social.permissions[row.identity];
          if (permission != DmPermission.accepted &&
              permission != DmPermission.declined) {
            store.social.permissions[row.identity] = DmPermission.accepted;
            try {
              await store.save();
            } catch (_) {
              if (permission == null) {
                store.social.permissions.remove(row.identity);
              } else {
                store.social.permissions[row.identity] = permission;
              }
              rethrow;
            }
          }
        }
        final invite = row.invite!;
        final friend = store.friends[row.identity];
        if (friend?.groupContact == true) {
          friend!.groupContact = false;
          try {
            await store.save();
          } catch (_) {
            friend.groupContact = true;
            rethrow;
          }
        }
        if (friend != null &&
            friend.supportsFiles != row.capabilities.contains('files-v1')) {
          final previous = friend.supportsFiles;
          friend.supportsFiles = row.capabilities.contains('files-v1');
          try {
            await store.save();
          } catch (_) {
            friend.supportsFiles = previous;
            rethrow;
          }
        }
        final saved = store.relayInvites
            .where((i) => i.id == invite.id)
            .firstOrNull;
        if (saved == null) {
          if (store.relayInvites.length >= 8) continue;
          await addOnlineInvite(invite);
        } else {
          if (saved.expectedIdentity != invite.expectedIdentity ||
              !saved.directoryApproved) {
            throw StateError('Online friend identity changed');
          }
          relay.start(saved);
        }
      }
      onlineStatus = 'Online · @$onlineUsername';
      await syncMailbox();
    } catch (error) {
      if (!_stopping) {
        onlineStatus = error.toString().replaceFirst('Bad state: ', '');
      }
    }
    notifyListeners();
  }

  Future<void> registerOnlineName(String name) async {
    _requireAgreement();
    if (_directoryRegistered || store.social.onlineUsername.isNotEmpty) {
      throw StateError('Your online username is already registered');
    }
    await _directoryRefresh;
    if (_directoryRegistered) return;
    final previous = store.social.onlineUsername;
    store.social.onlineUsername = normalizeUsername(name);
    await refreshOnlineFriends();
    if (!_directoryRegistered) {
      store.social.onlineUsername = previous;
      throw StateError(onlineStatus);
    }
  }

  Future<String> addFriendByUsername(
    String username, {
    String? expectedIdentity,
  }) async {
    _requireAgreement();
    await refreshOnlineFriends();
    if (!_directoryRegistered || _directory == null) {
      throw StateError(onlineStatus);
    }
    final result = await _directory!.request(
      normalizeUsername(username),
      expectedIdentity: expectedIdentity,
    );
    await refreshOnlineFriends();
    return result == 'accepted' ? 'Already friends' : 'Friend request sent';
  }

  Future<void> decideOnlineFriend(
    OnlineFriendRequest request,
    String decision,
  ) async {
    _requireAgreement();
    if (_directory == null) throw StateError('Connect to the internet first');
    await _directory!.decide(request, decision);
    if (decision == 'block') {
      store.blocked.add(request.identity);
      await store.save();
    }
    await refreshOnlineFriends();
  }

  Future<void>? _shutdown;
  final _shutdownTasks = RetryableCleanup();
  Future<void> shutdown() =>
      _shutdown ??= _shutdownNow().whenComplete(() => _shutdown = null);
  Future<void> _shutdownNow() async {
    _stopping = true;
    _files?.close();
    _directoryTimer?.cancel();
    await calls.close();
    _directory?.close();
    _reconnect?.cancel();
    _scanStatus?.cancel();
    await _shutdownTasks.run({
      'hints': () async => await _mailboxHints?.close(),
      'profiles': () async => await _profileSync?.close(),
      'mailbox': () async => await _mailbox?.close(),
      'communities': communities.close,
      'expressions': expressions.close,
      for (var i = 0; i < _subscriptions.length; i++)
        'subscription:$i': _subscriptions[i].cancel,
      for (var i = 0; i < sessions.length; i++) 'session:$i': sessions[i].close,
      'radio': radio.dispose,
      'lan': lan.dispose,
      'relay': relay.dispose,
    });
    // Directory reconciliation also writes the vault (registration, contacts,
    // keys and invitations). It must finish before a new account can open it.
    try {
      await _directoryRefresh;
    } catch (_) {}
    try {
      await _memberRefresh;
    } catch (_) {}
    while (_memberOperations.isNotEmpty) {
      await Future.wait(
        _memberOperations.toList().map((job) => job.catchError((Object _) {})),
      );
    }
    try {
      await _groupRefresh;
    } catch (_) {}
    try {
      await _filePump;
    } catch (_) {}
    await _shutdownTasks.run({'received': _received.close});
  }
}
