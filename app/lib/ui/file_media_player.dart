import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';
import 'package:flutter/services.dart';
import '../controller.dart';
import '../core/file_attachment.dart';
import '../platform/online_directory.dart';

String mediaPlaybackProblem(Object error, {bool voice = false}) {
  if (error is SocketException || error is TimeoutException) {
    return 'The media took too long to load. Check your connection and tap Play to retry.';
  }
  if (error is OnlineServiceException) {
    if (error.status == 404 || error.status == 410) {
      return 'The hosted copy is no longer available. Ask the sender to share it again.';
    }
    return 'Couldn’t download this media yet. Tap Play to retry.';
  }
  if (error is FileSystemException) {
    return 'Couldn’t prepare playback. Check free storage and tap Play to retry.';
  }
  if (error is StateError &&
      error.message == 'Not enough local storage to prepare this attachment.') {
    return 'There isn’t enough free storage for playback. Free some space and tap Play to retry.';
  }
  if (error is FormatException) {
    return 'This media failed its integrity check. Tap Play to download a clean copy.';
  }
  if (error is PlatformException) {
    return voice
        ? 'Couldn’t decode this voice message on this device. Tap Play to retry.'
        : 'This video’s format or codec is not supported on this device. You can download the original.';
  }
  return voice
      ? 'Couldn’t play this voice message. Tap Play to retry.'
      : 'Couldn’t play this video. Tap Play to retry.';
}

class FileMediaPlayer extends StatefulWidget {
  final FileAttachment file;
  final LoopController controller;
  const FileMediaPlayer({
    super.key,
    required this.file,
    required this.controller,
  });
  @override
  State<FileMediaPlayer> createState() => _FileMediaPlayerState();
}

class _FileMediaPlayerState extends State<FileMediaPlayer>
    with WidgetsBindingObserver {
  VideoPlayerController? player;
  File? temporary;
  String? error;
  bool busy = false, fullScreen = false;
  int _generation = 0;
  ScrollPosition? scroll;
  bool get audio => widget.file.audioCandidate;
  Future<void> _release(VideoPlayerController? p, File? file) async {
    try {
      await p?.dispose();
    } catch (_) {
      /* Cleanup must not strand a playback file. */
    }
    try {
      if (file != null && await file.exists()) await file.delete();
    } on FileSystemException {
      /* Next startup retries cleanup. */
    }
  }

  @override
  void didUpdateWidget(covariant FileMediaPlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.file.fingerprint != widget.file.fingerprint ||
        oldWidget.controller != widget.controller) {
      _generation++;
      final p = player, file = temporary;
      player = null;
      temporary = null;
      busy = false;
      error = null;
      unawaited(_release(p, file));
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = Scrollable.maybeOf(context)?.position;
    if (next != scroll) {
      scroll?.isScrollingNotifier.removeListener(pauseOffscreen);
      scroll = next;
      scroll?.isScrollingNotifier.addListener(pauseOffscreen);
    }
  }

  void pauseOffscreen() {
    if (scroll?.isScrollingNotifier.value == true) player?.pause();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) player?.pause();
  }

  Future<void> load() async {
    if (busy) return;
    final generation = ++_generation, file = widget.file;
    setState(() {
      busy = true;
      error = null;
    });
    VideoPlayerController? opened;
    File? decrypted;
    try {
      decrypted = await widget.controller.openMediaFile(file);
      opened = VideoPlayerController.file(decrypted);
      await opened.initialize().timeout(const Duration(seconds: 20));
      await opened.setVolume(1);
      if (!file.audioCandidate &&
          opened.value.size.width * opened.value.size.height > 4096 * 2160) {
        throw StateError('Video dimensions exceed the safe decoding budget.');
      }
      if (!mounted || generation != _generation) {
        await _release(opened, decrypted);
        return;
      }
      // Loading begins only after the user presses Play; one click should also
      // start playback instead of silently requiring a second press.
      await opened.play();
      if (!mounted || generation != _generation) {
        await _release(opened, decrypted);
        return;
      }
      player = opened;
      temporary = decrypted;
    } catch (failure) {
      await _release(opened, decrypted);
      if (mounted && generation == _generation) {
        setState(
          () =>
              error = mediaPlaybackProblem(failure, voice: file.voiceRecording),
        );
      }
    } finally {
      if (mounted && generation == _generation) setState(() => busy = false);
    }
  }

  Future<void> fullscreen() async {
    final current = player;
    if (current == null || fullScreen) return;
    fullScreen = true;
    try {
      await showDialog<void>(
        context: context,
        builder: (_) => Dialog.fullscreen(
          child: SafeArea(
            child: Column(
              children: [
                Align(
                  alignment: Alignment.centerRight,
                  child: IconButton(
                    tooltip: 'Close fullscreen',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ),
                Expanded(
                  child: Center(
                    child: AspectRatio(
                      aspectRatio: current.value.aspectRatio,
                      child: VideoPlayer(current),
                    ),
                  ),
                ),
                controls(current),
              ],
            ),
          ),
        ),
      );
    } finally {
      fullScreen = false;
    }
  }

  Future<void> retry() async {
    if (busy || fullScreen) return;
    final previous = player, file = temporary;
    setState(() {
      player = null;
      temporary = null;
    });
    await _release(previous, file);
    if (mounted) await load();
  }

  Widget controls(
    VideoPlayerController p,
  ) => ValueListenableBuilder<VideoPlayerValue>(
    valueListenable: p,
    builder: (context, value, _) => value.hasError
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                mediaPlaybackProblem(
                  PlatformException(code: 'playback'),
                  voice: widget.file.voiceRecording,
                ),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
              TextButton(
                onPressed: fullScreen ? null : retry,
                child: Text(
                  fullScreen ? 'Close fullscreen to retry' : 'Retry playback',
                ),
              ),
            ],
          )
        : Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              VideoProgressIndicator(
                p,
                allowScrubbing: true,
                padding: const EdgeInsets.symmetric(vertical: 6),
              ),
              Row(
                children: [
                  IconButton(
                    tooltip: value.isPlaying ? 'Pause' : 'Play',
                    onPressed: () => value.isPlaying ? p.pause() : p.play(),
                    icon: Icon(
                      value.isPlaying ? Icons.pause : Icons.play_arrow,
                    ),
                  ),
                  Expanded(
                    child: Text(
                      '${value.position.inMinutes}:${(value.position.inSeconds % 60).toString().padLeft(2, '0')} / ${value.duration.inMinutes}:${(value.duration.inSeconds % 60).toString().padLeft(2, '0')}',
                      style: const TextStyle(fontSize: 12),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    tooltip: value.volume == 0 ? 'Unmute' : 'Mute',
                    onPressed: () => p.setVolume(value.volume == 0 ? 1 : 0),
                    icon: Icon(
                      value.volume == 0
                          ? Icons.volume_off_outlined
                          : Icons.volume_up_outlined,
                    ),
                  ),
                  PopupMenuButton<double>(
                    tooltip: 'Playback speed',
                    initialValue: value.playbackSpeed,
                    onSelected: p.setPlaybackSpeed,
                    itemBuilder: (_) => [
                      for (final speed in [1.0, 1.5, 2.0])
                        PopupMenuItem(value: speed, child: Text('$speed×')),
                    ],
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: Text('${value.playbackSpeed}×'),
                    ),
                  ),
                  if (!audio)
                    IconButton(
                      tooltip: 'Fullscreen',
                      onPressed: fullScreen ? null : fullscreen,
                      icon: const Icon(Icons.fullscreen),
                    ),
                ],
              ),
            ],
          ),
  );
  @override
  void dispose() {
    _generation++;
    scroll?.isScrollingNotifier.removeListener(pauseOffscreen);
    WidgetsBinding.instance.removeObserver(this);
    final p = player, file = temporary;
    unawaited(_release(p, file));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (player == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextButton.icon(
            onPressed: busy ? null : load,
            icon: Icon(
              audio ? Icons.headphones_outlined : Icons.play_circle_outline,
            ),
            label: Text(
              busy
                  ? audio
                        ? 'Loading audio…'
                        : 'Loading video…'
                  : audio
                  ? widget.file.voiceRecording
                        ? 'Play voice message'
                        : 'Play audio'
                  : 'Play video inside LoopChat',
            ),
          ),
          if (error != null) Text(error!, style: const TextStyle(fontSize: 12)),
        ],
      );
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 480),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!audio)
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: AspectRatio(
                aspectRatio: player!.value.aspectRatio,
                child: VideoPlayer(player!),
              ),
            ),
          controls(player!),
        ],
      ),
    );
  }
}
