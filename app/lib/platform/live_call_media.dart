import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:livekit_client/livekit_client.dart' as lk;
import '../core/live_calls.dart';
import '../core/call_expressions.dart';
import 'call_audio_input.dart';

class CallData {
  final String identity, metadata;
  final List<int> bytes;
  CallData(this.identity, this.metadata, this.bytes);
}

class CallVideo {
  final lk.VideoTrack track;
  final bool screen;
  CallVideo(this.track, this.screen);
}

class CallPeer {
  final String identity, quality;
  final bool local, speaking, muted;
  final List<CallVideo> videos;
  CallPeer(
    this.identity, {
    this.local = false,
    this.speaking = false,
    this.muted = true,
    this.quality = 'unknown',
    this.videos = const [],
  });
}

abstract class CallMediaBridge extends ChangeNotifier {
  String? get inputDeviceId => null;
  String? get inputNotice => null;
  Stream<CallData> get data => const Stream.empty();
  String? get localMetadata => null;
  Future<void> publishExpression(List<int> bytes) =>
      Future.error(UnsupportedError('Call expressions are not available'));
  bool get connected;
  bool get reconnecting;
  List<CallPeer> get peers;
  Future<void> connect(String url, String token, {required bool lowPower});
  Future<void> microphone(bool enabled);
  Future<void> camera(bool enabled);
  Future<void> screen(bool enabled, {String? source});
  Future<void> deafen(bool enabled);
  Future<void> volume(String identity, double level);
  Future<List<lk.MediaDevice>> devices();
  Future<void> selectDevice(lk.MediaDevice device);
  Future<void> disconnect();
}

/// Only SDK connection/track events supply participant and speaking state.
class LiveKitCallMedia extends CallMediaBridge {
  String? _inputDeviceId;
  String? _inputNotice;
  @override
  String? get inputNotice => _inputNotice;
  LiveKitCallMedia({String? inputDeviceId}) : _inputDeviceId = inputDeviceId;
  @override
  String? get inputDeviceId => _inputDeviceId;
  lk.Room? _room;
  lk.EventsListener<lk.RoomEvent>? _events;
  final _data = StreamController<CallData>.broadcast();
  @override
  Stream<CallData> get data => _data.stream;
  @override
  String? get localMetadata => _room?.localParticipant?.metadata;
  @override
  Future<void> publishExpression(List<int> bytes) async {
    final participant = _room?.localParticipant;
    if (!connected || participant == null || bytes.length > 12288) {
      throw StateError('Call is not connected');
    }
    await participant.publishData(
      bytes,
      reliable: true,
      topic: callExpressionTopic,
    );
  }

  bool _deafened = false,
      _lowPower = false,
      _subscribing = false,
      _subscriptionAgain = false;
  final Map<String, double> _volumes = {};
  final Map<String, bool> _subscriptionsWanted = {};
  final Map<String, double> _appliedVolumes = {};
  Timer? _notifyTimer;
  @override
  bool get connected => _room?.connectionState == lk.ConnectionState.connected;
  @override
  bool get reconnecting =>
      _room?.connectionState == lk.ConnectionState.reconnecting;
  @override
  List<CallPeer> get peers => [
    if (_room?.localParticipant case final p?) _peer(p, true),
    for (final p
        in _room?.remoteParticipants.values ?? <lk.RemoteParticipant>[])
      _peer(p, false),
  ];
  CallPeer _peer(lk.Participant p, bool local) => CallPeer(
    p.identity,
    local: local,
    speaking: p.isSpeaking,
    muted: local
        ? !localMicrophoneCapturing(p.audioTrackPublications)
        : !p.isMicrophoneEnabled(),
    quality: p.connectionQuality.name,
    videos: [
      for (final screen in [true, false])
        for (final publication in p.videoTrackPublications)
          if (publication.isScreenShare == screen && !publication.muted)
            if (publication.track case final lk.VideoTrack track)
              CallVideo(track, publication.isScreenShare),
    ],
  );
  void _changed() {
    _notifyTimer ??= Timer(const Duration(milliseconds: 33), () {
      _notifyTimer = null;
      notifyListeners();
    });
    unawaited(_subscriptions());
  }

  Future<void> _subscriptions() async {
    if (_subscribing) {
      _subscriptionAgain = true;
      return;
    }
    _subscribing = true;
    try {
      do {
        _subscriptionAgain = false;
        final room = _room;
        if (room == null || !connected) return;
        final videoSlots = callVideoSubscriptions(
          room.remoteParticipants.values.expand(
            (p) => p.videoTrackPublications.map(
              (track) => (
                id: track.sid,
                screen: track.isScreenShare,
                active: !track.muted,
              ),
            ),
          ),
          lowPower: _lowPower,
        );
        for (final p in room.remoteParticipants.values) {
          for (final publication in p.trackPublications.values) {
            final wanted = publication.kind == lk.TrackType.AUDIO
                ? !_deafened
                : videoSlots.contains(publication.sid);
            if (_subscriptionsWanted[publication.sid] != wanted) {
              _subscriptionsWanted[publication.sid] = wanted;
              try {
                if (wanted) {
                  await publication.subscribe();
                } else {
                  await publication.unsubscribe();
                }
              } catch (_) {
                _subscriptionsWanted.remove(publication.sid);
                rethrow;
              }
            }
            final track = publication.track;
            final volume = _deafened ? 0.0 : (_volumes[p.identity] ?? 1.0);
            if (track is lk.RemoteAudioTrack &&
                _appliedVolumes[publication.sid] != volume) {
              await rtc.Helper.setVolume(volume, track.mediaStreamTrack);
              _appliedVolumes[publication.sid] = volume;
            }
          }
        }
      } while (_subscriptionAgain);
    } catch (_) {
      /* SDK connection events report transport errors. */
    } finally {
      _subscribing = false;
    }
  }

  @override
  Future<void> connect(
    String url,
    String token, {
    required bool lowPower,
  }) async {
    await disconnect();
    _lowPower = lowPower;
    _deafened = false;
    final room = lk.Room(
      roomOptions: lk.RoomOptions(
        adaptiveStream: true,
        dynacast: true,
        defaultAudioCaptureOptions: const lk.AudioCaptureOptions(
          noiseSuppression: true,
          echoCancellation: true,
          autoGainControl: true,
        ),
        defaultCameraCaptureOptions: lk.CameraCaptureOptions(
          params: lowPower
              ? lk.VideoParametersPresets.h360_169
              : lk.VideoParametersPresets.h720_169,
          maxFrameRate: lowPower ? 15 : 24,
        ),
      ),
    );
    _room = room;
    _events = room.createListener()
      ..on<lk.DataReceivedEvent>((event) {
        final participant = event.participant;
        if (_room == room &&
            event.topic == callExpressionTopic &&
            participant != null &&
            event.data.length <= 12288) {
          _data.add(
            CallData(
              participant.identity,
              participant.metadata ?? '',
              event.data,
            ),
          );
        }
      });
    room.addListener(_changed);
    try {
      await room.connect(
        url,
        token,
        connectOptions: const lk.ConnectOptions(autoSubscribe: false),
      );
      if (_room != room) {
        await room.disconnect();
        return;
      }
      await _subscriptions();
      _changed();
    } catch (_) {
      if (_room == room) await disconnect();
      rethrow;
    }
  }

  @override
  Future<void> microphone(bool enabled) async {
    final room = _room, participant = _room?.localParticipant;
    if (room == null || participant == null || !connected) {
      throw const CallMicrophoneException(
        'Reconnect the call before enabling your microphone.',
      );
    }
    try {
      if (!enabled) {
        await participant.setMicrophoneEnabled(false);
        return;
      }
      // Explicit source constraints also survive mute/unmute restarts on Windows.
      _inputNotice = null;
      final input = await resolveCallInput(
        devices,
        _inputDeviceId,
        systemManaged: Platform.isIOS,
        onFallback: () => _inputNotice =
            'Your previous microphone is unavailable. Using the current default microphone.',
      );
      if (input != null) {
        await room.setAudioInputDevice(input);
        // A muted publication can retain a removed USB/headset source. The
        // SDK reuses that publication on unmute and ignores new capture options.
        for (final publication in participant.audioTrackPublications) {
          final track = publication.track;
          if (track is lk.LocalAudioTrack) {
            await track.setDeviceId(input.deviceId);
          }
        }
      }
      final publication = await participant.setMicrophoneEnabled(
        true,
        audioCaptureOptions: room.roomOptions.defaultAudioCaptureOptions
            .copyWith(deviceId: input?.deviceId),
      );
      if (_room != room || !connected) {
        await participant.setMicrophoneEnabled(false);
        throw const CallMicrophoneException(
          'The call changed. Rejoin before enabling your microphone.',
        );
      }
      await ensureCallMicrophoneCapture(publication);
      _inputDeviceId = input?.deviceId;
      _changed();
    } on CallMicrophoneException {
      rethrow;
    } catch (_) {
      throw const CallMicrophoneException(
        'Couldn’t start your microphone. Check its permission in system settings, then try again.',
      );
    }
  }

  @override
  Future<void> camera(bool enabled) async {
    await _room?.localParticipant?.setCameraEnabled(enabled);
  }

  @override
  Future<void> screen(bool enabled, {String? source}) async {
    await _room?.localParticipant?.setScreenShareEnabled(
      enabled,
      screenShareCaptureOptions: lk.ScreenShareCaptureOptions(
        sourceId: source,
        maxFrameRate: _lowPower ? 10 : 15,
        params: lk.VideoParametersPresets.screenShareH720FPS15,
        captureScreenAudio: false,
      ),
    );
  }

  @override
  Future<void> deafen(bool enabled) async {
    _deafened = enabled;
    await _subscriptions();
  }

  @override
  Future<void> volume(String identity, double level) async {
    _volumes[identity] = level.clamp(0, 1);
    await _subscriptions();
  }

  @override
  Future<List<lk.MediaDevice>> devices() =>
      lk.Hardware.instance.enumerateDevices();
  @override
  Future<void> selectDevice(lk.MediaDevice device) async {
    if (device.kind == 'audioinput') {
      final room = _room;
      if (room == null) {
        throw const CallMicrophoneException(
          'Join a call before choosing its microphone.',
        );
      }
      await room.setAudioInputDevice(device);
      // The SDK's Windows device setter changes the ADM but does not restart
      // an already-published track. Bind/restart that track as well.
      for (final publication
          in room.localParticipant?.audioTrackPublications ??
              <lk.LocalTrackPublication<lk.LocalAudioTrack>>[]) {
        final track = publication.track;
        if (track is lk.LocalAudioTrack) {
          await track.setDeviceId(device.deviceId);
        }
      }
      _inputDeviceId = device.deviceId;
      _inputNotice = null;
      _changed();
    }
    if (device.kind == 'audiooutput') await _room?.setAudioOutputDevice(device);
    if (device.kind == 'videoinput') await _room?.setVideoInputDevice(device);
  }

  Future<void> preferSpeaker(bool enabled) async {
    if (Platform.isAndroid) {
      await lk.AudioManager.instance.setSpeakerOutputPreferred(enabled);
    }
  }

  @override
  Future<void> disconnect() async {
    final room = _room;
    _room = null;
    await _events?.dispose();
    _events = null;
    _subscriptionsWanted.clear();
    _appliedVolumes.clear();
    _volumes.clear();
    _notifyTimer?.cancel();
    _notifyTimer = null;
    if (room != null) {
      room.removeListener(_changed);
      try {
        await room.disconnect();
      } finally {
        await room.dispose();
      }
    }
  }

  @override
  void dispose() {
    _notifyTimer?.cancel();
    unawaited(disconnect());
    unawaited(_data.close());
    super.dispose();
  }
}
