import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:record/record.dart';
import 'package:video_player/video_player.dart';
import '../platform/file_transfers.dart';

class VoiceRecorder extends StatefulWidget {
  const VoiceRecorder({super.key});
  @override
  State<VoiceRecorder> createState() => _VoiceRecorderState();
}

class _VoiceRecorderState extends State<VoiceRecorder>
    with WidgetsBindingObserver {
  final _recorder = AudioRecorder();
  Directory? _temporary;
  File? _recorded;
  VideoPlayerController? _preview;
  Timer? _timer;
  final _clock = Stopwatch();
  bool _recording = false, _busy = false, _requested = false, _locked = false;
  String? _error;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  Future<void> start({bool hold = false}) async {
    if (_busy || _recording) return;
    _requested = true;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (!await _recorder.hasPermission()) {
        throw StateError('Microphone permission was not granted.');
      }
      if (!_requested || !mounted) return;
      _temporary ??= await Directory.systemTemp.createTemp('loopchat-voice-');
      final path = '${_temporary!.path}${Platform.pathSeparator}Voice note.m4a';
      await _recorder.start(
        const RecordConfig(
          encoder: AudioEncoder.aacLc,
          bitRate: 64000,
          sampleRate: 44100,
          numChannels: 1,
        ),
        path: path,
      );
      if (!mounted || !_requested) {
        await _recorder.cancel();
        return;
      }
      _clock
        ..reset()
        ..start();
      setState(() {
        _recording = true;
        _locked = !hold;
      });
      _timer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> stop() async {
    _requested = false;
    if (!_recording || _busy) return;
    setState(() => _busy = true);
    try {
      final path = await _recorder.stop();
      _clock.stop();
      _timer?.cancel();
      _timer = null;
      if (path == null) throw StateError('No recording was saved.');
      _recorded = File(path);
      final player = VideoPlayerController.file(_recorded!);
      await player.initialize();
      if (!mounted) {
        await player.dispose();
        return;
      }
      _preview = player;
      setState(() => _recording = false);
    } catch (e) {
      if (mounted) {
        setState(() {
          _recording = false;
          _error = e.toString();
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> stage() async {
    if (_recorded == null || _busy) return;
    setState(() => _busy = true);
    try {
      await _preview?.pause();
      final file = await FileTransfers.stage(_recorded!);
      if (mounted) Navigator.pop(context, file);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e.toString();
        });
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && _recording) unawaited(stop());
    if (state != AppLifecycleState.resumed) _preview?.pause();
  }

  Future<void> cleanup() async {
    await _recorder.dispose();
    await _preview?.dispose();
    final temporary = _temporary;
    if (temporary != null &&
        temporary.absolute.path.startsWith(
          '${Directory.systemTemp.absolute.path}${Platform.pathSeparator}loopchat-voice-',
        ) &&
        await temporary.exists()) {
      await temporary.delete(recursive: true);
    }
  }

  @override
  void dispose() {
    _requested = false;
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    unawaited(cleanup());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Voice message'),
    content: SizedBox(
      width: 340,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '${_clock.elapsed.inMinutes}:${(_clock.elapsed.inSeconds % 60).toString().padLeft(2, '0')}',
            style: const TextStyle(fontSize: 28),
          ),
          const SizedBox(height: 12),
          if (_recorded == null)
            GestureDetector(
              supportedDevices: const {
                PointerDeviceKind.touch,
                PointerDeviceKind.stylus,
                PointerDeviceKind.invertedStylus,
              },
              onLongPressStart: (_) => start(hold: true),
              onLongPressEnd: (_) {
                if (!_locked) stop();
              },
              child: FilledButton.icon(
                onPressed: _busy
                    ? null
                    : _recording
                    ? stop
                    : start,
                icon: Icon(_recording ? Icons.stop_rounded : Icons.mic_rounded),
                label: Text(_recording ? 'Stop recording' : 'Record'),
              ),
            ),
          if (_recording && !_locked)
            TextButton.icon(
              onPressed: () => setState(() => _locked = true),
              icon: const Icon(Icons.lock_outline),
              label: const Text('Lock recording'),
            ),
          if (_recorded != null && _preview != null)
            ValueListenableBuilder(
              builder: (context, value, _) => Row(
                children: [
                  IconButton(
                    tooltip: value.isPlaying ? 'Pause preview' : 'Play preview',
                    onPressed: () =>
                        value.isPlaying ? _preview!.pause() : _preview!.play(),
                    icon: Icon(
                      value.isPlaying ? Icons.pause : Icons.play_arrow,
                    ),
                  ),
                  Expanded(
                    child: VideoProgressIndicator(
                      _preview!,
                      allowScrubbing: true,
                    ),
                  ),
                ],
              ),
              valueListenable: _preview!,
            ),
          if (_busy)
            const Padding(
              padding: EdgeInsets.all(12),
              child: CircularProgressIndicator(),
            ),
          if (_error != null)
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          const SizedBox(height: 8),
          const Text(
            'Record only after granting microphone access. Preview before sending.',
            style: TextStyle(fontSize: 12),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Discard'),
      ),
      FilledButton(
        onPressed: _recorded == null || _busy ? null : stage,
        child: const Text('Add to message'),
      ),
    ],
  );
}
