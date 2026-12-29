import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:video_player/video_player.dart';
import '../core/call_expressions.dart';
import '../core/identity.dart';
import '../core/live_calls.dart';
import '../core/store.dart';
import 'file_transfers.dart';
import 'live_call_media.dart';

class CallEffects extends ChangeNotifier {
  final CallMediaBridge media;
  final ChatStore store;
  final String identity;
  final CallSnapshot? Function() current;
  final bool Function() connected, deafened;
  final Future<Directory> Function() root;
  final VideoPlayerController Function(File) playerFactory;
  late final StreamSubscription<CallData> _subscription;
  final _assembler = CallExpressionAssembler();
  final List<CallExpression> recent = [];
  final Map<String, double> volumes = {};
  VideoPlayerController? _player;
  File? _file;
  String? _playingSender;
  Timer? _expiry, _stop;
  int _audioGeneration = 0, _lastReaction = -100000, _lastSound = -100000;
  bool _closed = false, _sending = false;
  CallExpression? _waitingSound;
  Future<void>? _audioJob;
  CallEffects(
    this.media,
    this.store,
    this.identity, {
    required this.current,
    required this.connected,
    required this.deafened,
    Future<Directory> Function()? root,
    VideoPlayerController Function(File)? playerFactory,
  }) : root = root ?? FileTransfers.defaultRoot,
       playerFactory = playerFactory ?? VideoPlayerController.file {
    _subscription = media.data.listen(_receive);
  }
  bool get sounds => store.social.callPreferences['sounds'] == true;
  bool get reactions => store.social.callPreferences['callReactions'] != false;
  Future<void> volume(String sender, double level) async {
    volumes[sender] = level.clamp(0, 1);
    if (_playingSender == sender) {
      await _player?.setVolume(
        store.social.soundboardVolume * volumes[sender]!,
      );
    }
  }

  bool allowed(String capability) {
    if (!connected()) return false;
    try {
      final caps = jsonDecode(media.localMetadata ?? '');
      return caps is Map &&
          caps['v'] == 1 &&
          caps['call'] == current()?.id &&
          caps[capability] == true;
    } catch (_) {
      return false;
    }
  }

  Future<void> preferences({
    bool? sounds,
    bool? reactions,
    double? volume,
  }) async {
    final old = Map.of(store.social.callPreferences),
        oldVolume = store.social.soundboardVolume;
    if (sounds != null) {
      store.social.callPreferences['sounds'] = sounds;
    }
    if (reactions != null) {
      store.social.callPreferences['callReactions'] = reactions;
    }
    if (volume != null) {
      store.social.soundboardVolume = volume.clamp(0, 1);
    }
    try {
      await store.save();
    } catch (_) {
      for (final key in [
        if (sounds != null) 'sounds',
        if (reactions != null) 'callReactions',
      ]) {
        final value = old[key];
        if (value == null) {
          store.social.callPreferences.remove(key);
        } else {
          store.social.callPreferences[key] = value;
        }
      }
      if (volume != null) {
        store.social.soundboardVolume = oldVolume;
      }
      rethrow;
    }
    if (!this.sounds) {
      await _stopAudio();
    }
    if (!this.reactions) {
      recent.clear();
    }
    if (volume != null) {
      await _player?.setVolume(
        store.social.soundboardVolume * (volumes[_playingSender] ?? 1),
      );
    }
    if (!_closed) {
      notifyListeners();
    }
  }

  Future<void> send({
    String? emoji,
    Uint8List? bytes,
    String mime = '',
    bool sound = false,
  }) async {
    final call = current(), now = DateTime.now().millisecondsSinceEpoch;
    if (_closed ||
        _sending ||
        call == null ||
        !allowed(sound ? 'sound' : 'react')) {
      throw StateError('This call does not allow that expression.');
    }
    if (now - (sound ? _lastSound : _lastReaction) < (sound ? 5000 : 800)) {
      throw StateError('Wait a moment before sending another expression.');
    }
    final packets = callExpressionPackets(
      call.id,
      emoji: emoji,
      bytes: bytes,
      mime: mime,
      sound: sound,
    );
    _sending = true;
    if (sound) {
      _lastSound = now;
    } else {
      _lastReaction = now;
    }
    try {
      for (final packet in packets) {
        if (!connected() ||
            current()?.id != call.id ||
            !allowed(sound ? 'sound' : 'react')) {
          throw StateError('Call changed while sending.');
        }
        await media.publishExpression(packet);
      }
      for (final packet in packets) {
        _receive(CallData(identity, media.localMetadata ?? '', packet));
      }
    } finally {
      _sending = false;
    }
  }

  void _receive(CallData packet) {
    final call = current();
    if (_closed ||
        call == null ||
        !connected() ||
        deafened() ||
        !call.joined.contains(packet.identity) ||
        packet.identity != identity &&
            !media.peers.any((p) => p.identity == packet.identity)) {
      return;
    }
    final expression = _assembler.accept(
      call: call.id,
      sender: packet.identity,
      metadata: packet.metadata,
      packet: packet.bytes,
      now: DateTime.now().millisecondsSinceEpoch,
    );
    if (expression == null) return;
    if (expression.kind == 'sound') {
      if (sounds && !store.social.doNotDisturb) {
        _waitingSound = expression;
        _audioJob ??= _drainAudio();
      }
      return;
    }
    if (!reactions) return;
    recent.add(expression);
    while (recent.length > (store.social.lowPower ? 3 : 6)) {
      recent.removeAt(0);
    }
    _expiry?.cancel();
    _expiry = Timer(const Duration(seconds: 3), () {
      recent.clear();
      if (!_closed) {
        notifyListeners();
      }
    });
    notifyListeners();
  }

  Future<void> _stopAudio() async {
    _audioGeneration++;
    _stop?.cancel();
    final player = _player, file = _file;
    _player = null;
    _file = null;
    _playingSender = null;
    // Sound cleanup cannot prevent the actual call tracks from disconnecting.
    try {
      await player?.dispose();
    } catch (_) {}
    try {
      if (file != null && await file.exists()) await file.delete();
    } on FileSystemException {
      /* Retry temporary cleanup at next startup. */
    }
  }

  Future<void> _drainAudio() async {
    try {
      while (!_closed && _waitingSound != null) {
        final expression = _waitingSound!;
        _waitingSound = null;
        await _play(expression);
      }
    } catch (_) {
      /* Unsupported decoders do not affect the call. */
    } finally {
      _audioJob = null;
    }
  }

  Future<void> _play(CallExpression expression) async {
    await _stopAudio();
    final generation = _audioGeneration;
    VideoPlayerController? player;
    File? file;
    try {
      final root = await this.root();
      final folder = await Directory(
        '${root.parent.path}${Platform.pathSeparator}call-sounds',
      ).create(recursive: true);
      final extension = const {
        'audio/wav': 'wav',
        'audio/mpeg': 'mp3',
        'audio/mp4': 'm4a',
        'audio/ogg': 'ogg',
      }[expression.mime];
      if (extension == null) return;
      file = await File(
        '${folder.path}${Platform.pathSeparator}${randomId()}.$extension',
      ).writeAsBytes(expression.bytes!);
      player = playerFactory(file);
      await player.initialize().timeout(const Duration(seconds: 8));
      if (_closed ||
          generation != _audioGeneration ||
          !connected() ||
          !sounds ||
          deafened() ||
          player.value.duration <= Duration.zero ||
          player.value.duration > const Duration(seconds: 8)) {
        return;
      }
      await player.setVolume(
        store.social.soundboardVolume * (volumes[expression.sender] ?? 1.0),
      );
      if (_closed ||
          generation != _audioGeneration ||
          !connected() ||
          !sounds ||
          deafened()) {
        return;
      }
      _player = player;
      _file = file;
      _playingSender = expression.sender;
      await player.play();
      if (_closed || generation != _audioGeneration) {
        return;
      }
      _stop = Timer(
        player.value.duration + const Duration(milliseconds: 100),
        () => unawaited(_stopAudio().catchError((Object _) {})),
      );
      player = null;
      file = null;
    } catch (_) {
      /* Malformed sounds never interrupt microphone playback. */
    } finally {
      await player?.dispose();
      if (file != null && await file.exists()) {
        await file.delete();
      }
    }
  }

  Future<void> reset() async {
    _expiry?.cancel();
    recent.clear();
    _assembler.clear();
    _waitingSound = null;
    await _stopAudio();
    if (!_closed) {
      notifyListeners();
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _subscription.cancel();
    await reset();
    await _audioJob;
    super.dispose();
  }
}
