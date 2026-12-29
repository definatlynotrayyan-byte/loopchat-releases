import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';
import '../core/identity.dart';
import '../core/profile.dart';
import 'color_picker.dart';
import 'ambient_surface.dart';
import '../core/color_effect.dart';
import '../core/avatar_ring.dart';
import '../core/remote_banner.dart';
import 'dart:typed_data';
import 'avatar_ring_widgets.dart';
import 'still_gif.dart';

Future<File> _videoFile(MediaAsset asset) async {
  final dir = Directory(
    '${(await getApplicationSupportDirectory()).path}${Platform.pathSeparator}loopchat-playback',
  );
  await dir.create(recursive: true);
  return File(
    '${dir.path}${Platform.pathSeparator}${randomId()}.mp4',
  ).writeAsBytes(asset.bytes, flush: true);
}

// Repeated avatars share one muted decoder/texture for the same immutable
// clip. Ordinary chat videos retain their own interactive playback controls.
class _AvatarClip {
  final Future<({VideoPlayerController player, File file})> ready;
  final Set<Object> viewers = {};
  int references = 0, version = 0;
  _AvatarClip(MediaAsset asset) : ready = _prepare(asset);
  static Future<({VideoPlayerController player, File file})> _prepare(
    MediaAsset asset,
  ) async {
    final file = await _videoFile(asset),
        player = VideoPlayerController.file(file);
    try {
      await player.initialize().timeout(const Duration(seconds: 15));
      if (player.value.duration.inSeconds > 30 ||
          player.value.size.width * player.value.size.height > 4096 * 2160) {
        throw const FormatException('Clip exceeds playback limits');
      }
      await player.setVolume(0);
      await player.setLooping(true);
      return (player: player, file: file);
    } catch (_) {
      await player.dispose();
      if (await file.exists()) await file.delete();
      rethrow;
    }
  }

  void active(Object viewer, bool enabled) {
    if (viewers.contains(viewer) == enabled) return;
    enabled ? viewers.add(viewer) : viewers.remove(viewer);
    final update = ++version;
    ready
        .then((value) async {
          if (version != update || references == 0) return;
          if (viewers.isEmpty) {
            await value.player.pause();
          } else {
            await value.player.play();
          }
        })
        .catchError((Object _) {});
  }
}

class _AvatarClips {
  static final Map<String, _AvatarClip> _clips = {};
  static _AvatarClip acquire(MediaAsset asset) {
    final entry = _clips.putIfAbsent(asset.id, () => _AvatarClip(asset));
    entry.references++;
    return entry;
  }

  static void release(String id, _AvatarClip entry, Object viewer) {
    entry.active(viewer, false);
    entry.references--;
    if (entry.references > 0) return;
    if (identical(_clips[id], entry)) _clips.remove(id);
    entry.ready
        .then((value) async {
          await value.player.dispose();
          if (await value.file.exists()) await value.file.delete();
        })
        .catchError((Object _) {});
  }
}

Future<void> clearPlaybackFiles() async {
  final dir = Directory(
    '${(await getApplicationSupportDirectory()).path}${Platform.pathSeparator}loopchat-playback',
  );
  if (!await dir.exists()) return;
  await for (final item in dir.list(followLinks: false)) {
    if (item is File &&
        RegExp(
          r'^[A-Za-z0-9_-]{24}\.(mp4|mov|webm|m4a|aac|ogg|opus)$',
        ).hasMatch(item.uri.pathSegments.last)) {
      try {
        await item.delete();
      } on FileSystemException {
        /* A disposing player may still hold this file. Retry next startup. */
      }
    }
  }
}

Future<({int width, int height})> inspectImage(MediaAsset asset) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(asset.bytes);
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  try {
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    if (descriptor.width * descriptor.height > 16 * 1024 * 1024 ||
        descriptor.width > 8192 ||
        descriptor.height > 8192) {
      throw const FormatException('Choose an image up to 16 megapixels.');
    }
    final ratio = math.min(
      1.0,
      512 / math.max(descriptor.width, descriptor.height),
    );
    final width = math.max(1, (descriptor.width * ratio).round()),
        height = math.max(1, (descriptor.height * ratio).round());
    codec = await descriptor.instantiateCodec(
      targetWidth: width,
      targetHeight: height,
    );
    if (codec.frameCount > 180) {
      throw const FormatException('Use a GIF with up to 180 frames.');
    }
    return (width: width, height: height);
  } finally {
    codec?.dispose();
    descriptor?.dispose();
    buffer.dispose();
  }
}

Future<MediaAsset?> pickProfileMedia({bool banner = false}) async {
  final file = await openFile(
    acceptedTypeGroups: [
      XTypeGroup(
        label: 'Photos, GIFs and short clips',
        extensions: banner
            ? ['jpg', 'jpeg', 'png', 'webp', 'gif']
            : ['jpg', 'jpeg', 'png', 'webp', 'gif', 'mp4'],
        mimeTypes: banner ? ['image/*'] : ['image/*', 'video/mp4'],
        uniformTypeIdentifiers: banner
            ? [
                'public.jpeg',
                'public.png',
                'org.webmproject.webp',
                'com.compuserve.gif',
              ]
            : [
                'public.jpeg',
                'public.png',
                'org.webmproject.webp',
                'com.compuserve.gif',
                'public.mpeg-4',
              ],
      ),
    ],
  );
  if (file == null) return null;
  if (await file.length() > MediaAsset.maxBytes) {
    throw const FormatException('Choose a file smaller than 2 MB.');
  }
  final asset = MediaAsset(file.name, await file.readAsBytes());
  if (asset.isVideo) {
    if (banner) throw const FormatException('Banners support photos and GIFs.');
    final temp = await _videoFile(asset);
    final player = VideoPlayerController.file(temp);
    try {
      await player.initialize().timeout(const Duration(seconds: 15));
      if (player.value.duration.inSeconds > 30 ||
          player.value.size.width * player.value.size.height > 4096 * 2160) {
        throw const FormatException('Use a clip up to 30 seconds and 4K.');
      }
    } finally {
      await player.dispose();
      if (await temp.exists()) await temp.delete();
    }
  } else {
    await inspectImage(asset);
  }
  return asset;
}

Future<({MediaAsset preview, File? original, String mime, String name})?>
pickBannerMedia() async {
  final selected = await openFile(
    acceptedTypeGroups: const [
      XTypeGroup(
        label: 'Banner photos and GIFs (up to 20 MiB)',
        extensions: ['jpg', 'jpeg', 'png', 'webp', 'gif'],
        uniformTypeIdentifiers: [
          'public.jpeg',
          'public.png',
          'org.webmproject.webp',
          'com.compuserve.gif',
        ],
      ),
    ],
  );
  if (selected == null) return null;
  final file = File(selected.path), size = await selected.length();
  if (size < 1 || size > RemoteBanner.maxBytes) {
    throw const FormatException('Choose a banner up to 20 MiB.');
  }
  if (size <= MediaAsset.maxBytes) {
    final asset = MediaAsset(selected.name, await selected.readAsBytes());
    if (asset.isVideo) {
      throw const FormatException('Banners support photos and GIFs.');
    }
    await inspectImage(asset);
    return (
      preview: asset,
      original: null,
      mime: asset.mime,
      name: selected.name,
    );
  }
  final input = await file.open();
  final Uint8List signature;
  try {
    signature = await input.read(64);
  } finally {
    await input.close();
  }
  final mime = MediaAsset('header', signature).mime;
  if (mime == 'video/mp4') {
    throw const FormatException('Banners support photos and GIFs.');
  }
  final buffer = await ui.ImmutableBuffer.fromFilePath(file.path);
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  ui.Image? image;
  try {
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    if (descriptor.width * descriptor.height > 16 * 1024 * 1024 ||
        descriptor.width > 8192 ||
        descriptor.height > 8192) {
      throw const FormatException('Choose an image up to 16 megapixels.');
    }
    final ratio = math.min(
      1.0,
      512 / math.max(descriptor.width, descriptor.height),
    );
    codec = await descriptor.instantiateCodec(
      targetWidth: math.max(1, (descriptor.width * ratio).round()),
      targetHeight: math.max(1, (descriptor.height * ratio).round()),
    );
    if (codec.frameCount > 180) {
      throw const FormatException('Use a GIF with up to 180 frames.');
    }
    image = (await codec.getNextFrame()).image;
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    if (png == null) {
      throw const FormatException('Could not prepare banner preview');
    }
    return (
      preview: MediaAsset(
        'Banner-preview.png',
        png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
      ),
      original: file,
      mime: mime,
      name: selected.name,
    );
  } finally {
    image?.dispose();
    codec?.dispose();
    descriptor?.dispose();
    buffer.dispose();
  }
}

typedef BannerLoader =
    Future<Uint8List> Function(RemoteBanner, bool Function());

/// One visible original in memory, with the existing small encrypted preview
/// available offline. Disposing the profile cancels any remaining chunk reads.
class ProfileBanner extends StatefulWidget {
  final UserProfile profile;
  final BannerLoader? load;
  const ProfileBanner({super.key, required this.profile, this.load});
  @override
  State<ProfileBanner> createState() => _ProfileBannerState();
}

class _ProfileBannerState extends State<ProfileBanner> {
  Future<Uint8List>? _loading;
  int _generation = 0;
  String? _fingerprint;
  Uint8List? _bytes;
  @override
  void initState() {
    super.initState();
    _start();
  }

  void _start() {
    _evict();
    final generation = ++_generation,
        banner = widget.profile.remoteBanner,
        loader = widget.load;
    _fingerprint = banner?.file.fingerprint;
    _loading = banner == null || loader == null
        ? null
        : Future.sync(
            () => loader(banner, () => mounted && generation == _generation),
          ).then((bytes) {
            if (mounted && generation == _generation) {
              _bytes = bytes;
            }
            return bytes;
          });
  }

  void _evict() {
    final bytes = _bytes;
    _bytes = null;
    if (bytes != null) {
      ResizeImage.resizeIfNeeded(1024, null, MemoryImage(bytes)).evict();
    }
  }

  @override
  void didUpdateWidget(ProfileBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_fingerprint != widget.profile.remoteBanner?.file.fingerprint) {
      _start();
    }
  }

  @override
  void dispose() {
    _generation++;
    _evict();
    super.dispose();
  }

  Widget _preview() => widget.profile.banner == null
      ? AmbientSurface(
          color: widget.profile.backgroundColor,
          effect: widget.profile.backgroundEffect,
          child: const SizedBox.expand(),
        )
      : InlineMedia(asset: widget.profile.banner!, fit: BoxFit.cover);
  @override
  Widget build(BuildContext context) {
    if (_loading == null) return _preview();
    return FutureBuilder<Uint8List>(
      future: _loading,
      builder: (context, snapshot) {
        if (snapshot.data == null) return _preview();
        return TickerMode(
          enabled: !MediaQuery.disableAnimationsOf(context),
          child: Image.memory(
            snapshot.data!,
            fit: BoxFit.cover,
            cacheWidth: 1024,
            gaplessPlayback: true,
            errorBuilder: (_, error, stack) => _preview(),
          ),
        );
      },
    );
  }
}

class InlineMedia extends StatefulWidget {
  final MediaAsset asset;
  final bool autoplay;
  final BoxFit fit;
  final Alignment alignment;
  final bool interactive;
  final int? thumbnailPixels;
  const InlineMedia({
    super.key,
    required this.asset,
    this.autoplay = false,
    this.fit = BoxFit.contain,
    this.alignment = Alignment.center,
    this.interactive = true,
    this.thumbnailPixels,
  });
  @override
  State<InlineMedia> createState() => _InlineMediaState();
}

class _InlineMediaState extends State<InlineMedia> with WidgetsBindingObserver {
  _AvatarClip? _sharedClip;
  String? _sharedId;
  final Object _viewer = Object();
  bool _foreground = true;
  int _generation = 0;
  VideoPlayerController? _player;
  File? _file;
  String? _error;
  ({int width, int height})? _imageSize;
  @override
  void initState() {
    super.initState();
    _foreground =
        WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
    if (widget.asset.isVideo) {
      _open();
    } else {
      _inspect();
    }
  }

  Future<void> _inspect() async {
    final generation = _generation;
    try {
      final size = await inspectImage(widget.asset);
      if (mounted && generation == _generation) {
        setState(() => _imageSize = size);
      }
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(() => _error = 'This image could not be displayed safely.');
      }
    }
  }

  Future<void> _open() async {
    final generation = _generation, asset = widget.asset;
    if (!widget.interactive) {
      final asset = widget.asset, entry = _AvatarClips.acquire(widget.asset);
      _sharedClip = entry;
      _sharedId = asset.id;
      try {
        final value = await entry.ready;
        if (!mounted || !identical(_sharedClip, entry)) return;
        _player = value.player;
        _syncClip();
        setState(() {});
      } catch (_) {
        if (mounted) setState(() => _error = 'This media could not be played.');
      }
      return;
    }
    VideoPlayerController? player;
    File? file;
    try {
      file = await _videoFile(asset);
      player = VideoPlayerController.file(file);
      await player.initialize().timeout(const Duration(seconds: 15));
      if (player.value.duration.inSeconds > 30 ||
          player.value.size.width * player.value.size.height > 4096 * 2160) {
        throw const FormatException('Clip exceeds playback limits');
      }
      await player.setVolume(0);
      await player.setLooping(true);
      if (!mounted || generation != _generation) {
        await player.dispose();
        await file.delete();
        return;
      }
      if (widget.autoplay && !MediaQuery.disableAnimationsOf(context)) {
        await player.play();
      }
      if (!mounted || generation != _generation) {
        await player.dispose();
        await file.delete();
        return;
      }
      _player = player;
      _file = file;
      if (mounted) setState(() {});
    } catch (_) {
      await player?.dispose();
      if (file != null && await file.exists()) await file.delete();
      if (mounted && generation == _generation) {
        setState(() => _error = 'This media could not be played.');
      }
    }
  }

  void _syncClip() {
    _sharedClip?.active(
      _viewer,
      _foreground &&
          widget.autoplay &&
          !MediaQuery.disableAnimationsOf(context) &&
          TickerMode.valuesOf(context).enabled,
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final foreground = state == AppLifecycleState.resumed;
    if (_foreground != foreground && widget.asset.mime == 'image/gif') {
      setState(() => _foreground = foreground);
    } else {
      _foreground = foreground;
    }
    if (_sharedClip != null) {
      _syncClip();
      return;
    }
    if (state != AppLifecycleState.resumed) {
      _player?.pause();
    } else if (widget.autoplay && !MediaQuery.disableAnimationsOf(context)) {
      _player?.play();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_sharedClip != null) {
      _syncClip();
      return;
    }
    if (MediaQuery.disableAnimationsOf(context)) {
      _player?.pause();
    } else if (widget.autoplay) {
      _player?.play();
    }
  }

  @override
  void didUpdateWidget(InlineMedia oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.asset.id != widget.asset.id ||
        oldWidget.interactive != widget.interactive) {
      _generation++;
      if (_sharedClip != null) {
        _AvatarClips.release(_sharedId!, _sharedClip!, _viewer);
        _sharedClip = null;
      } else {
        final previous = _player, file = _file;
        if (previous != null) {
          previous.dispose().then((_) async {
            if (file != null && await file.exists()) await file.delete();
          });
        }
      }
      _player = null;
      _file = null;
      _error = null;
      _imageSize = null;
      widget.asset.isVideo ? _open() : _inspect();
      return;
    }
    if (_sharedClip != null) {
      _syncClip();
      return;
    }
    if (oldWidget.autoplay != widget.autoplay) {
      widget.autoplay && !MediaQuery.disableAnimationsOf(context)
          ? _player?.play()
          : _player?.pause();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (_sharedClip != null) {
      _AvatarClips.release(_sharedId!, _sharedClip!, _viewer);
      _sharedClip = null;
      _player = null;
    }
    final player = _player, file = _file;
    if (player != null) {
      player.dispose().then((_) async {
        if (file != null && await file.exists()) await file.delete();
      });
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) return Center(child: Text(_error!));
    if (!widget.asset.isVideo) {
      final size = _imageSize;
      final ratio = size == null || widget.thumbnailPixels == null
          ? 1.0
          : math.min(
              1.0,
              widget.thumbnailPixels! / math.min(size.width, size.height),
            );
      return _imageSize == null
          ? const Center(child: Icon(Icons.image_outlined))
          : widget.asset.mime == 'image/gif' &&
                MediaQuery.disableAnimationsOf(context)
          ? StillGif(
              asset: widget.asset,
              fit: widget.fit,
              alignment: widget.alignment,
            )
          : TickerMode(
              enabled: _foreground && TickerMode.valuesOf(context).enabled,
              child: Image.memory(
                widget.asset.bytes,
                fit: widget.fit,
                alignment: widget.alignment,
                cacheWidth: math.max(1, (_imageSize!.width * ratio).round()),
                cacheHeight: math.max(1, (_imageSize!.height * ratio).round()),
                filterQuality: FilterQuality.high,
                gaplessPlayback: true,
                errorBuilder: (_, _, _) =>
                    const Center(child: Icon(Icons.broken_image_outlined)),
              ),
            );
    }
    if (_error != null) return Center(child: Text(_error!));
    if (_player == null) return const Center(child: Icon(Icons.movie_outlined));
    final p = _player!;
    return GestureDetector(
      onTap: !widget.interactive
          ? null
          : () async {
              p.value.isPlaying ? await p.pause() : await p.play();
              if (mounted) setState(() {});
            },
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned.fill(
            child: FittedBox(
              fit: widget.fit,
              alignment: widget.alignment,
              child: SizedBox(
                width: p.value.size.width,
                height: p.value.size.height,
                child: VideoPlayer(p),
              ),
            ),
          ),
          if (widget.interactive)
            ValueListenableBuilder<VideoPlayerValue>(
              valueListenable: p,
              builder: (_, value, _) => value.isPlaying
                  ? const SizedBox.shrink()
                  : const Icon(
                      Icons.play_circle_fill,
                      size: 38,
                      color: Colors.white,
                    ),
            ),
        ],
      ),
    );
  }
}

// Buckets let 40/42px sidebar/header copies share a decoded thumbnail, while
// preserving enough pixels for device scaling and the user's avatar crop zoom.
int avatarDecodePixels(double size, double pixelRatio, double zoom) {
  final needed = (size * pixelRatio * zoom).ceil().clamp(32, 512);
  var bucket = 32;
  while (bucket < needed) {
    bucket *= 2;
  }
  return bucket;
}

class ProfileAvatar extends StatelessWidget {
  final UserProfile profile;
  final String name;
  final double size;
  final bool animateVideo;
  const ProfileAvatar({
    super.key,
    required this.profile,
    required this.name,
    this.size = 42,
    this.animateVideo = true,
  });
  @override
  Widget build(BuildContext context) => AvatarRingFrame(
    size: size,
    shape: profile.shape,
    ring: profile.ring,
    child: ClipPath(
      clipper: AvatarClipper(profile.shape),
      child: AmbientSurface(
        color: profile.avatarColor,
        effect: profile.avatarEffect,
        child: profile.avatar == null
            ? Center(
                child: Text(
                  name.trim().isEmpty
                      ? '?'
                      : name.trim().characters.first.toUpperCase(),
                  style: TextStyle(
                    fontSize: size * .4,
                    color:
                        ThemeData.estimateBrightnessForColor(
                              profile.avatarEffect.mode == ColorMode.solid
                                  ? Color(profile.avatarColor)
                                  : profile.avatarEffect.lightBase
                                  ? Colors.white
                                  : Colors.black,
                            ) ==
                            Brightness.dark
                        ? Colors.white
                        : Colors.black,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              )
            : Transform.scale(
                scale: profile.zoom,
                child: InlineMedia(
                  key: ValueKey(profile.avatar!.id),
                  asset: profile.avatar!,
                  autoplay: animateVideo,
                  interactive: false,
                  thumbnailPixels: avatarDecodePixels(
                    size,
                    MediaQuery.devicePixelRatioOf(context),
                    profile.zoom,
                  ),
                  fit: BoxFit.cover,
                  alignment: Alignment(profile.offsetX, profile.offsetY),
                ),
              ),
      ),
    ),
  );
}

class ProfileSurface extends StatelessWidget {
  final UserProfile profile;
  final Widget child;
  const ProfileSurface({super.key, required this.profile, required this.child});
  @override
  Widget build(BuildContext context) {
    final light = profile.cardEffect.mode == ColorMode.solid
        ? ThemeData.estimateBrightnessForColor(Color(profile.cardColor)) ==
              Brightness.light
        : profile.cardEffect.lightBase;
    final foreground = light
        ? const Color(0xff171b22)
        : const Color(0xfff3f5f7);
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: AmbientSurface(
        color: profile.cardColor,
        effect: profile.cardEffect,
        child: DefaultTextStyle.merge(
          style: TextStyle(color: foreground),
          child: Padding(padding: const EdgeInsets.all(18), child: child),
        ),
      ),
    );
  }
}

class AvatarClipper extends CustomClipper<Path> {
  final AvatarShape shape;
  AvatarClipper(this.shape);
  @override
  Path getClip(Size size) => avatarPath(size, shape);

  @override
  bool shouldReclip(AvatarClipper oldClipper) => oldClipper.shape != shape;
}

class ProfileEditor extends StatefulWidget {
  final String name, note;
  final UserProfile profile;
  final Future<void> Function(String, UserProfile, String) onSave;
  final Future<RemoteBanner> Function(File, String, String)? uploadBanner;
  final BannerLoader? loadBanner;
  const ProfileEditor({
    super.key,
    required this.name,
    required this.note,
    required this.profile,
    required this.onSave,
    this.uploadBanner,
    this.loadBanner,
  });
  @override
  State<ProfileEditor> createState() => _ProfileEditorState();
}

class _ProfileEditorState extends State<ProfileEditor> {
  late final TextEditingController _name, _about, _note, _pronouns;
  late UserProfile _profile;
  bool _saving = false;
  String? _error;
  File? _bannerSource;
  String? _bannerMime, _bannerName;
  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: widget.name);
    _about = TextEditingController(text: widget.profile.about);
    _pronouns = TextEditingController(text: widget.profile.pronouns);
    _note = TextEditingController(text: widget.note);
    _profile = UserProfile.fromJson(widget.profile.toJson());
  }

  @override
  void dispose() {
    _name.dispose();
    _about.dispose();
    _pronouns.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _pick(bool banner) async {
    if (_saving) return;
    try {
      if (banner) {
        final selection = await pickBannerMedia();
        if (selection != null && mounted) {
          setState(() {
            _profile.banner = selection.preview;
            _profile.remoteBanner = null;
            _bannerSource = selection.original;
            _bannerMime = selection.mime;
            _bannerName = selection.name;
            _error = null;
          });
        }
        return;
      }
      final asset = await pickProfileMedia(banner: banner);
      if (asset != null && mounted) {
        setState(() {
          banner ? _profile.banner = asset : _profile.avatar = asset;
          _error = null;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SizedBox(
        height: 160,
        child: Stack(
          children: [
            Positioned.fill(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: ProfileBanner(
                  profile: _profile,
                  load: widget.loadBanner,
                ),
              ),
            ),
            Positioned(
              left: 16,
              bottom: 12,
              child: ProfileAvatar(
                profile: _profile,
                name: _name.text,
                size: 88,
                animateVideo: true,
              ),
            ),
            Positioned(
              right: 8,
              top: 8,
              child: IconButton.filledTonal(
                tooltip: 'Change banner',
                onPressed: () => _pick(true),
                icon: const Icon(Icons.wallpaper),
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: 12),
      ProfileSurface(
        key: const Key('profileCardPreview'),
        profile: _profile,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              _name.text.isEmpty ? 'Your display name' : _name.text,
              style: TextStyle(
                color: Color(_profile.handleColor),
                fontWeight: FontWeight.w700,
                fontSize: 18,
              ),
            ),
            Text(
              '@${_profile.handle}',
              style: TextStyle(color: Color(_profile.handleColor)),
            ),
            const SizedBox(height: 16),
            const Text(
              'About me',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            Text(_about.text.isEmpty ? 'Nothing here yet.' : _about.text),
          ],
        ),
      ),
      const SizedBox(height: 12),
      Wrap(
        spacing: 8,
        children: [
          OutlinedButton.icon(
            onPressed: () => _pick(false),
            icon: const Icon(Icons.add_a_photo_outlined),
            label: const Text('Photo, GIF or clip'),
          ),
          if (_profile.avatar != null)
            TextButton(
              onPressed: () => setState(() => _profile.avatar = null),
              child: const Text('Remove photo'),
            ),
          if (_profile.banner != null || _profile.remoteBanner != null)
            TextButton(
              onPressed: _saving
                  ? null
                  : () => setState(() {
                      _profile.banner = null;
                      _profile.remoteBanner = null;
                      _bannerSource = null;
                    }),
              child: const Text('Remove banner'),
            ),
        ],
      ),
      const SizedBox(height: 12),
      const Text('Avatar shape'),
      const SizedBox(height: 8),
      Wrap(
        spacing: 6,
        children: AvatarShape.values
            .map(
              (shape) => ChoiceChip(
                label: Text(shape.name),
                selected: _profile.shape == shape,
                onSelected: (_) => setState(() => _profile.shape = shape),
              ),
            )
            .toList(),
      ),
      const SizedBox(height: 20),
      const Text(
        'Avatar outline',
        style: TextStyle(fontWeight: FontWeight.w600),
      ),
      const SizedBox(height: 6),
      const Text(
        'A thin black ring by default. Pick a style, then customize its color.',
        style: TextStyle(fontSize: 12),
      ),
      const SizedBox(height: 10),
      OutlineChoices(
        ring: _profile.ring,
        shape: _profile.shape,
        onChanged: (ring) => setState(() => _profile.ring = ring),
      ),
      const SizedBox(height: 10),
      const Text('Outline color'),
      const SizedBox(height: 8),
      ColorChoices(
        label: 'Outline color',
        value: _profile.ring.color,
        onChanged: (color) => setState(
          () => _profile.ring = AvatarRing(
            style: _profile.ring.style,
            color: color,
          ),
        ),
      ),
      if (_profile.avatar != null) ...[
        const SizedBox(height: 10),
        const Text('Crop / zoom'),
        Slider(
          value: _profile.zoom,
          min: 1,
          max: 3,
          onChanged: (v) => setState(() => _profile.zoom = v),
        ),
        const Text('Horizontal position'),
        Slider(
          value: _profile.offsetX,
          min: -1,
          max: 1,
          onChanged: (v) => setState(() => _profile.offsetX = v),
        ),
        const Text('Vertical position'),
        Slider(
          value: _profile.offsetY,
          min: -1,
          max: 1,
          onChanged: (v) => setState(() => _profile.offsetY = v),
        ),
      ],
      const SizedBox(height: 18),
      TextField(
        key: const Key('profileName'),
        controller: _name,
        onChanged: (_) => setState(() {}),
        maxLength: 48,
        decoration: const InputDecoration(labelText: 'Display name'),
      ),
      Text(
        _name.text.isEmpty ? 'Your display name' : _name.text,
        style: TextStyle(
          color: Color(_profile.handleColor),
          fontWeight: FontWeight.w600,
        ),
      ),
      Text(
        '@${_profile.handle.isEmpty ? 'choose_a_username_at_signup' : _profile.handle}',
        style: TextStyle(
          color: Color(_profile.handleColor),
          fontWeight: FontWeight.w600,
        ),
      ),
      const SizedBox(height: 12),
      const Text('Handle color'),
      const SizedBox(height: 8),
      ColorChoices(
        label: 'Handle color',
        value: _profile.handleColor,
        onChanged: (v) => setState(() => _profile.handleColor = v),
      ),
      const SizedBox(height: 16),
      const Text('Profile card color'),
      const SizedBox(height: 8),
      ColorChoices(
        label: 'Profile card',
        value: _profile.cardColor,
        effect: _profile.cardEffect,
        onChanged: (v) => setState(() => _profile.cardColor = v),
        onSelected: (selection) => setState(() {
          _profile.cardColor = selection.color;
          _profile.cardEffect = selection.effect;
        }),
      ),
      const SizedBox(height: 16),
      const Text('Avatar background color'),
      const SizedBox(height: 8),
      ColorChoices(
        label: 'Avatar background',
        value: _profile.avatarColor,
        effect: _profile.avatarEffect,
        onChanged: (v) => setState(() => _profile.avatarColor = v),
        onSelected: (selection) => setState(() {
          _profile.avatarColor = selection.color;
          _profile.avatarEffect = selection.effect;
        }),
      ),
      const SizedBox(height: 16),
      const Text('Banner background color'),
      const SizedBox(height: 8),
      ColorChoices(
        label: 'Background color',
        value: _profile.backgroundColor,
        effect: _profile.backgroundEffect,
        onChanged: (v) => setState(() => _profile.backgroundColor = v),
        onSelected: (selection) => setState(() {
          _profile.backgroundColor = selection.color;
          _profile.backgroundEffect = selection.effect;
        }),
      ),
      const SizedBox(height: 20),
      DropdownButtonFormField<ProfileStatus>(
        isExpanded: true,
        key: const Key('profileStatus'),
        initialValue: _profile.status,
        decoration: const InputDecoration(labelText: 'Status'),
        items: ProfileStatus.values
            .map(
              (status) => DropdownMenuItem(
                value: status,
                child: Text(_statusLabel(status)),
              ),
            )
            .toList(),
        onChanged: (status) {
          if (status != null) setState(() => _profile.status = status);
        },
      ),
      const SizedBox(height: 12),
      TextFormField(
        initialValue: _profile.statusMessage,
        maxLength: 80,
        decoration: const InputDecoration(
          labelText: 'Custom status',
          hintText: 'What are you up to?',
          helperText: 'Shared with verified friends.',
        ),
        onChanged: (value) => _profile.statusMessage = value,
      ),
      const SizedBox(height: 12),
      TextField(
        controller: _pronouns,
        maxLength: 40,
        decoration: const InputDecoration(
          labelText: 'Pronouns (optional)',
          helperText: 'Leave blank if you prefer.',
        ),
      ),
      const SizedBox(height: 12),
      TextField(
        key: const Key('profileAbout'),
        controller: _about,
        onChanged: (_) => setState(() {}),
        minLines: 2,
        maxLines: 5,
        maxLength: 1000,
        decoration: const InputDecoration(
          labelText: 'About me',
          helperText: 'Shared only with verified friends.',
        ),
      ),
      const SizedBox(height: 12),
      TextField(
        key: const Key('privateNote'),
        controller: _note,
        minLines: 2,
        maxLines: 5,
        maxLength: 4000,
        decoration: const InputDecoration(
          labelText: 'Note to self',
          helperText: 'Encrypted locally. Never sent to friends.',
        ),
      ),
      const SizedBox(height: 14),
      const Text(
        'Banners: up to 20 MiB. Banners over 2 MiB upload encrypted originals to the cloud; only a small preview is saved locally. Internet is needed to upload and view the original. Avatars: up to 2 MiB; clips up to 30 seconds.',
        style: TextStyle(fontSize: 12),
      ),
      if (_error != null)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Text(_error!, style: const TextStyle(color: Colors.redAccent)),
        ),
      const SizedBox(height: 20),
      FilledButton(
        onPressed: _saving
            ? null
            : () async {
                setState(() => _saving = true);
                _profile.about = _about.text;
                _profile.pronouns = _pronouns.text.trim();
                try {
                  if (_bannerSource != null && _profile.remoteBanner == null) {
                    final upload = widget.uploadBanner;
                    if (upload == null) {
                      throw StateError('Connect to upload a large banner.');
                    }
                    _profile.remoteBanner = await upload(
                      _bannerSource!,
                      _bannerName!,
                      _bannerMime!,
                    );
                    if (!mounted) return;
                  }
                  _profile.about = _about.text;
                  _profile.pronouns = _pronouns.text.trim();
                  await widget.onSave(_name.text, _profile, _note.text);
                } catch (error) {
                  if (mounted) setState(() => _error = error.toString());
                } finally {
                  if (mounted) setState(() => _saving = false);
                }
              },
        child: Text(_saving ? 'Saving…' : 'Save profile'),
      ),
    ],
  );
}

String _statusLabel(ProfileStatus status) => switch (status) {
  ProfileStatus.available => '🟢 Available',
  ProfileStatus.away => '🟡 Away',
  ProfileStatus.doNotDisturb => '🔴 Do Not Disturb',
  ProfileStatus.invisible => '⚫ Invisible',
  ProfileStatus.gaming => '🎮 Gaming',
  ProfileStatus.sleeping => '💤 Sleeping',
};
