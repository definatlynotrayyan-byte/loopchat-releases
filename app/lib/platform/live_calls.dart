import '../core/connection_config.dart';
import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import '../core/live_calls.dart';
import '../core/store.dart';
import 'live_call_media.dart';
import 'online_directory.dart';
import 'call_lifecycle.dart';
import 'call_effects.dart';
import '../core/call_history.dart';
import 'call_audio_input.dart';
import '../core/alert_policy.dart';

typedef CallRequest =
    Future<Map<String, dynamic>> Function(Map<String, dynamic>);

class LiveCalls extends ChangeNotifier {
  final ChatStore store;
  final String identity;
  final CallRequest request;
  final String trustedOrigin;
  final CallMediaBridge media;
  final CallLifecycle lifecycle;
  final VoidCallback? historyChanged;
  LiveCalls(
    this.store,
    this.identity, {
    required this.request,
    this.trustedOrigin = callOrigin,
    CallMediaBridge? media,
    CallLifecycle? lifecycle,
    this.historyChanged,
  }) : media =
           media ??
           LiveKitCallMedia(inputDeviceId: store.social.callAudioInput),
       lifecycle = lifecycle ?? CallLifecycle() {
    this.media.addListener(_mediaChanged);
    this.lifecycle.onHangup = () => unawaited(leave());
  }
  bool configured = false,
      busy = false,
      muted = true,
      deafened = false,
      cameraOn = false,
      sharing = false;
  bool _closed = false,
      _refreshing = false,
      _heartbeating = false,
      _refreshAgain = false;
  bool _joining = false;
  bool _rejoining = false, _checkingDisconnect = false;
  bool controlBusy = false;
  bool _pttWanted = false, _pttRunning = false;
  int _generation = 0;
  CallPhase phase = CallPhase.idle;
  CallSnapshot? current;
  List<CallSnapshot> calls = [];
  List<Map<String, dynamic>> recent = [];
  Set<String> publishSources = {};
  String? error, _lease;
  Timer? _heartbeat, _deadline, _invitationExpiry;
  DateTime? _checked;
  String? _preferenceSignature;
  bool get connected => phase == CallPhase.connected && media.connected;
  bool get active => current != null;
  bool get incomingAllowed => store.social.callPreferences['incoming'] != false;
  late final effects = CallEffects(
    media,
    store,
    identity,
    current: () => current,
    connected: () => connected,
    deafened: () => deafened,
  );
  List<CallSnapshot> get incoming =>
      !incomingAllowed || store.social.doNotDisturb
      ? []
      : calls
            .where(
              (c) =>
                  c.id != current?.id &&
                  callInvitationAllowed(
                    store,
                    c,
                    DateTime.now().millisecondsSinceEpoch,
                  ),
            )
            .toList();
  void _changed() {
    if (!_closed) notifyListeners();
  }

  void _mediaChanged() {
    if (_closed || current == null) return;
    if (!media.connected) unawaited(effects.reset());
    if (media.connected) {
      phase = CallPhase.connected;
      final local = media.peers.where((p) => p.local).firstOrNull;
      if (local != null) {
        muted = local.muted;
        cameraOn = local.videos.any((v) => !v.screen);
        sharing = local.videos.any((v) => v.screen);
      }
    } else if (media.reconnecting) {
      phase = CallPhase.reconnecting;
    } else if (!busy &&
        [CallPhase.connected, CallPhase.reconnecting].contains(phase)) {
      unawaited(_checkDisconnected());
      return;
    }
    _changed();
  }

  Future<void> refresh({bool force = false}) async {
    if (_refreshing && force) _refreshAgain = true;
    if (_closed ||
        _refreshing ||
        !force &&
            _checked != null &&
            DateTime.now().difference(_checked!) <
                Duration(
                  seconds: !configured
                      ? 60
                      : active || incoming.isNotEmpty
                      ? 5
                      : 30,
                )) {
      return;
    }
    _refreshing = true;
    _checked = DateTime.now();
    try {
      final result = await request({'op': 'sync'});
      if (_closed) return;
      if (result['configured'] is! bool ||
          result['calls'] is! List ||
          result['calls'].length > 32) {
        throw const FormatException('Invalid call directory');
      }
      final parsed = (result['calls'] as List)
          .map(CallSnapshot.fromJson)
          .toList();
      configured = result['configured'];
      calls = parsed;
      // Publish invitations immediately. A slow preference/history save must
      // not swallow the incoming-call UI or hold ringing behind another RPC.
      _invitationExpiry?.cancel();
      final pending = incoming;
      if (pending.isNotEmpty) {
        final expires = pending
            .map((c) => c.createdAt + 60000)
            .reduce((a, b) => a < b ? a : b);
        _invitationExpiry = Timer(
          Duration(
            milliseconds: (expires - DateTime.now().millisecondsSinceEpoch)
                .clamp(1, 60000),
          ),
          _changed,
        );
      }
      _changed();
      final remote = parsed.where((c) => c.id == current?.id).firstOrNull;
      if (remote != null &&
          remote.data['revision'] >= current!.data['revision']) {
        current = remote;
        if (remote.needsRejoin) unawaited(_refreshGrant());
      }
      final signature = '$incomingAllowed:${store.social.doNotDisturb}';
      if (configured && _preferenceSignature != signature) {
        await request({
          'op': 'preferences',
          'incoming': incomingAllowed,
          'doNotDisturb': store.social.doNotDisturb,
        });
        _preferenceSignature = signature;
      }
      final history = result['recent'];
      if (history is List && history.length <= 24) {
        final parsed = history.map(CallHistoryEntry.fromJson).toList();
        final before = Map.of(store.social.callHistory);
        for (final entry in parsed) {
          store.social.callHistory[entry.id] = entry;
        }
        final entries = store.social.callHistory.values.toList()
          ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
        for (final entry in entries.skip(512)) {
          store.social.callHistory.remove(entry.id);
        }
        final changed =
            before.length != store.social.callHistory.length ||
            parsed.any((e) => before[e.id] != e);
        if (changed) {
          try {
            await store.save();
          } catch (_) {
            store.social.callHistory
              ..clear()
              ..addAll(before);
            rethrow;
          }
          historyChanged?.call();
        }
        recent = parsed.map((entry) => entry.toJson()).toList();
      }
      _changed();
    } on OnlineServiceException catch (e) {
      if (e.status == 404 || e.status == 503) configured = false;
      if (current != null) {
        error = 'Call service temporarily unavailable.';
        _changed();
      }
    } catch (_) {
      if (current != null) {
        error = 'Call status could not be refreshed.';
        _changed();
      }
    } finally {
      _refreshing = false;
      if (_refreshAgain && !_closed) {
        _refreshAgain = false;
        unawaited(refresh(force: true));
      }
    }
  }

  Future<void> preferences({
    required bool incoming,
    required bool doNotDisturb,
  }) async {
    store.social.callPreferences['incoming'] = incoming;
    await store.save();
    _preferenceSignature = null;
    await refresh(force: true);
    _changed();
  }

  Future<CallSnapshot> start(CallContext target) async {
    if (_closed || busy || _joining || controlBusy || _pttRunning) {
      throw StateError('Finish the current call action first.');
    }
    final result = await request({'op': 'start', 'context': target.toJson()});
    final call = CallSnapshot.fromJson(result['call']);
    configured = true;
    return call;
  }

  Future<Map<String, dynamic>> _joinGrant(String id, int generation) async {
    for (var attempt = 0; ; attempt++) {
      if (_closed || generation != _generation) {
        throw StateError('Call join cancelled');
      }
      try {
        return await request({'op': 'join', 'call': id});
      } on OnlineServiceException catch (e) {
        if (e.status == 423) throw const VoiceChannelFullException();
        if (e.status != 409 || attempt >= 5) rethrow;
        // A revoked room token has a server-enforced cutoff. Wait for fresh
        // authorization instead of reusing the old token or weakening it.
        await Future<void>.delayed(
          Duration(milliseconds: [500, 750, 1000, 1500, 2000][attempt]),
        );
      }
    }
  }

  Future<void> _checkDisconnected() async {
    final call = current, lease = _lease, generation = _generation;
    if (_closed ||
        call == null ||
        lease == null ||
        _checkingDisconnect ||
        _rejoining) {
      return;
    }
    _checkingDisconnect = true;
    try {
      try {
        await request({'op': 'heartbeat', 'call': call.id, 'lease': lease});
      } on OnlineServiceException catch (e) {
        if (generation != _generation || _closed) return;
        if (e.status == 409) {
          await _refreshGrant();
          return;
        }
      }
      if (generation == _generation && !_closed) {
        await _lostAccess(
          'The call disconnected. You can join again when ready.',
        );
      }
    } catch (_) {
      if (generation == _generation && !_closed) {
        await _lostAccess(
          'The call disconnected. You can join again when ready.',
        );
      }
    } finally {
      _checkingDisconnect = false;
    }
  }

  Future<void> _refreshGrant() async {
    final call = current, generation = _generation;
    if (_closed ||
        call == null ||
        _rejoining ||
        busy ||
        _joining ||
        controlBusy ||
        _pttRunning) {
      return;
    }
    _rejoining = true;
    busy = true;
    phase = CallPhase.reconnecting;
    _heartbeat?.cancel();
    _deadline?.cancel();
    _changed();
    try {
      await media.disconnect();
      await lifecycle.stop();
      if (_closed || generation != _generation) return;
      busy = false;
      // Changing roles never automatically activates a microphone, camera or
      // screen share. The participant chooses whether to publish again.
      await join(call);
    } catch (_) {
      // join() handles failures after incrementing the generation. A capture
      // teardown failure before that point still needs to close this session.
      if (generation == _generation && !_closed) {
        await _lostAccess(
          'Could not refresh call access. Join again when ready.',
        );
      }
    } finally {
      if (generation == _generation) busy = false;
      _rejoining = false;
      _changed();
    }
  }

  Future<void> join(CallSnapshot call, {bool microphone = false}) async {
    if (_closed || busy || _joining || controlBusy || _pttRunning) {
      throw StateError('Finish the current call action first.');
    }
    if (current != null && current!.id != call.id) await leave();
    final generation = ++_generation;
    busy = true;
    _joining = true;
    phase = CallPhase.joining;
    current = call;
    error = null;
    _changed();
    try {
      final joined = await _joinGrant(call.id, generation);
      if (_closed || generation != _generation) {
        try {
          await request({
            'op': 'leave',
            'call': call.id,
            'lease': joined['lease'],
          }).timeout(const Duration(seconds: 3));
        } catch (_) {}
        return;
      }
      final url = Uri.parse(joined['url'] as String);
      if (!trustedCallOrigin(url, trustedOrigin)) {
        throw const FormatException('Untrusted call host');
      }
      if (joined['token'] is! String ||
          joined['token'].length > 8192 ||
          joined['lease'] is! String ||
          !RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(joined['lease']) ||
          joined['leaseUntil'] is! int) {
        throw const FormatException('Invalid call authorization');
      }
      current = CallSnapshot.fromJson(joined['call']);
      _lease = joined['lease'];
      final sources = joined['publishSources'];
      if (sources is! List ||
          sources.length > 4 ||
          sources.any(
            (s) => ![
              'microphone',
              'camera',
              'screen_share',
              'screen_share_audio',
            ].contains(s),
          )) {
        throw const FormatException('Invalid call permissions');
      }
      publishSources = Set<String>.from(sources);
      _renewDeadline(joined['leaseDurationMs']);
      if (generation != _generation) return;
      await lifecycle.prepare();
      if (_closed || generation != _generation) {
        await lifecycle.stop();
        return;
      }
      await media.connect(
        url.toString(),
        joined['token'],
        lowPower: store.social.lowPower,
      );
      if (_closed || generation != _generation) {
        await media.disconnect();
        return;
      }
      muted = true;
      deafened = false;
      cameraOn = false;
      sharing = false;
      if (microphone && publishSources.contains('microphone')) {
        try {
          await lifecycle.prepare(microphone: true);
          if (generation != _generation) {
            await lifecycle.stop();
            return;
          }
          await media.microphone(true);
          if (generation != _generation) {
            await media.disconnect();
            return;
          }
          muted = false;
          error = media.inputNotice;
        } catch (failure) {
          if (generation != _generation) return;
          muted = true;
          error = failure is CallMicrophoneException
              ? failure.message
              : 'Could not start your microphone. Choose a microphone in Call devices and try unmuting.';
          try {
            await media.microphone(false);
          } catch (_) {}
        }
      }
      phase = media.connected ? CallPhase.connected : CallPhase.joining;
      _heartbeat?.cancel();
      _heartbeat = Timer.periodic(
        const Duration(seconds: 10),
        (_) => unawaited(heartbeat()),
      );
    } catch (e) {
      if (generation == _generation) {
        error =
            'Could not join the call. Check your connection and permissions, then try again.';
        phase = CallPhase.failed;
        await media.disconnect();
        await lifecycle.stop();
        try {
          await request({
            'op': 'leave',
            'call': call.id,
            if (_lease != null) 'lease': _lease,
          }).timeout(const Duration(seconds: 3));
        } catch (_) {}
        current = null;
        _lease = null;
      }
      rethrow;
    } finally {
      busy = false;
      _joining = false;
      _changed();
    }
  }

  void _renewDeadline(dynamic duration) {
    _deadline?.cancel();
    if (duration is! int || duration <= 0 || duration > 45000) {
      unawaited(_lostAccess('Call authorization expired.'));
      return;
    }
    _deadline = Timer(
      Duration(milliseconds: duration),
      () => unawaited(
        _lostAccess('Call authorization expired. Rejoin when online.'),
      ),
    );
  }

  Future<void> _lostAccess(String message) async {
    final call = current, lease = _lease;
    _generation++;
    _heartbeat?.cancel();
    _deadline?.cancel();
    _lease = null;
    current = null;
    muted = true;
    cameraOn = false;
    sharing = false;
    phase = CallPhase.ended;
    await effects.reset();
    error = message;
    await media.disconnect();
    await lifecycle.stop();
    _changed();
    if (call != null && lease != null) {
      try {
        await request({
          'op': 'leave',
          'call': call.id,
          'lease': lease,
        }).timeout(const Duration(seconds: 3));
      } catch (_) {}
    }
  }

  Future<void> heartbeat() async {
    final call = current, lease = _lease, generation = _generation;
    if (_closed || call == null || lease == null || _heartbeating) return;
    _heartbeating = true;
    try {
      final result = await request({
        'op': 'heartbeat',
        'call': call.id,
        'lease': lease,
      });
      if (generation != _generation || _closed) return;
      current = CallSnapshot.fromJson(result['call']);
      if (result['leaseUntil'] is! int) {
        throw const FormatException('Invalid call lease');
      }
      _renewDeadline(result['leaseDurationMs']);
    } on OnlineServiceException catch (e) {
      if (generation != _generation || _closed) return;
      if (e.status == 409) {
        await _refreshGrant();
        return;
      }
      if ([401, 403, 404, 410].contains(e.status)) {
        await _lostAccess('Call access changed or the call ended.');
      } else {
        error = 'Connection interrupted. Retrying…';
        _changed();
      }
    } catch (_) {
      if (generation != _generation || _closed) return;
      error = 'Call connection interrupted. Retrying…';
      _changed();
    } finally {
      _heartbeating = false;
    }
  }

  Future<void> toggleMicrophone() async {
    if (!connected || !publishSources.contains('microphone') || deafened) {
      return;
    }
    await _control(() async {
      final next = !muted;
      await lifecycle.prepare(microphone: !next, camera: cameraOn);
      if (!active) return;
      await media.microphone(!next);
      if (active) {
        muted = next;
        error = media.inputNotice;
      }
    });
  }

  Future<void> pushToTalk(bool held) async {
    if (!connected || !publishSources.contains('microphone') || deafened) {
      return;
    }
    _pttWanted = held;
    if (_pttRunning) return;
    _pttRunning = true;
    try {
      while (connected && muted == _pttWanted) {
        final desired = _pttWanted, generation = _generation;
        await lifecycle.prepare(microphone: desired, camera: cameraOn);
        if (generation != _generation) {
          await lifecycle.stop();
          return;
        }
        await media.microphone(desired);
        if (generation != _generation) return;
        muted = !desired;
        error = media.inputNotice;
        _changed();
      }
    } finally {
      _pttRunning = false;
    }
  }

  Future<void> toggleDeafen() async {
    if (!connected) return;
    await _control(() async {
      final next = !deafened;
      if (next) {
        await effects.reset();
        await media.microphone(false);
        muted = true;
      }
      await media.deafen(next);
      if (active) deafened = next;
    });
  }

  Future<void> toggleCamera() async {
    if (!connected || !publishSources.contains('camera')) return;
    await _control(() async {
      final next = !cameraOn;
      await lifecycle.prepare(microphone: !muted, camera: next);
      if (!active) return;
      await media.camera(next);
      if (active) cameraOn = next;
    });
  }

  Future<void> screen(bool enabled, {String? source}) async {
    if (!connected || !publishSources.contains('screen_share')) return;
    await _control(() async {
      await lifecycle.prepare(
        microphone: !muted,
        camera: cameraOn,
        screen: enabled,
      );
      if (!active) return;
      await media.screen(enabled, source: source);
      if (active) sharing = enabled;
    });
  }

  Future<void> _control(Future<void> Function() action) async {
    if (controlBusy || _closed) return;
    final generation = _generation;
    controlBusy = true;
    _changed();
    try {
      await action();
    } on CallMicrophoneException catch (failure) {
      error = failure.message;
      rethrow;
    } finally {
      controlBusy = false;
      if (generation != _generation) {
        await media.disconnect();
        await lifecycle.stop();
      }
      _changed();
    }
  }

  Future<void> decline(CallSnapshot call) async {
    await request({'op': 'decline', 'call': call.id});
    await refresh(force: true);
  }

  Future<void> selectDevice(lk.MediaDevice device) async {
    await _control(() async {
      await media.selectDevice(device);
      if (device.kind == 'audioinput') {
        store.social.callAudioInput = device.deviceId;
        await store.save();
        error = null;
      }
    });
  }

  Future<void> _stageControl(Map<String, dynamic> data) async {
    if (current == null) return;
    final id = current!.id;
    await _control(() async {
      final result = await request({'call': id, ...data});
      final call = CallSnapshot.fromJson(result['call']);
      if (current?.id == id &&
          call.id == id &&
          call.data['revision'] >= current!.data['revision']) {
        current = call;
      }
    });
  }

  Future<void> raiseHand(bool enabled) async {
    if (!connected || current?.stage != true) return;
    await _stageControl({'op': 'raise-hand', 'enabled': enabled});
  }

  Future<void> moderate(String member, String action, bool enabled) async {
    await _stageControl({
      'op': 'moderate',
      'member': member,
      'action': action,
      'enabled': enabled,
    });
  }

  Future<void> leave() async {
    final call = current, lease = _lease;
    _generation++;
    current = null;
    _lease = null;
    _heartbeat?.cancel();
    _deadline?.cancel();
    muted = true;
    cameraOn = false;
    sharing = false;
    phase = CallPhase.ended;
    busy = false;
    await effects.reset();
    await media.disconnect();
    await lifecycle.stop();
    _changed();
    if (call != null) {
      try {
        await request({
          'op': 'leave',
          'call': call.id,
          'lease': ?lease,
        }).timeout(const Duration(seconds: 3));
      } catch (_) {
        /* Server lease expires independently. */
      }
      if (!_closed) await refresh(force: true);
    }
  }

  Future<void> close() async {
    if (_closed) return;
    await leave();
    _closed = true;
    _invitationExpiry?.cancel();
    await effects.close();
    lifecycle.onHangup = null;
    media.removeListener(_mediaChanged);
    media.dispose();
  }
}
