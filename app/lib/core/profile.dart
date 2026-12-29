import 'dart:convert';
import 'dart:typed_data';
import 'dart:async';
import 'package:crypto/crypto.dart';
import 'color_effect.dart';
import 'avatar_ring.dart';
import 'remote_banner.dart';

enum AvatarShape { circle, square, oval, pentagon }

enum ProfileStatus {
  available,
  away,
  doNotDisturb,
  invisible,
  gaming,
  sleeping,
}

class MediaAsset {
  static const maxBytes = 2 * 1024 * 1024;
  final String name;
  final String mime;
  final Uint8List bytes;
  late final String id = sha256.convert(bytes).toString();
  static final Object _snapshotZone = Object();
  static T captureBinarySnapshot<T>(T Function() capture) =>
      runZoned(capture, zoneValues: {_snapshotZone: true});
  bool get isVideo => mime == 'video/mp4';
  MediaAsset._(this.name, this.mime, this.bytes);
  factory MediaAsset(String name, List<int> input) {
    if (input.isEmpty || input.length > maxBytes) {
      throw const FormatException('Choose media smaller than 2 MB.');
    }
    final bytes = Uint8List.fromList(input);
    bool starts(List<int> signature) =>
        bytes.length >= signature.length &&
        List.generate(
          signature.length,
          (i) => bytes[i] == signature[i],
        ).every((v) => v);
    final String mime;
    if (starts([137, 80, 78, 71, 13, 10, 26, 10])) {
      mime = 'image/png';
    } else if (starts([255, 216, 255])) {
      mime = 'image/jpeg';
    } else if (starts(ascii.encode('GIF87a')) ||
        starts(ascii.encode('GIF89a'))) {
      mime = 'image/gif';
    } else if (bytes.length > 12 &&
        ascii.decode(bytes.sublist(0, 4), allowInvalid: true) == 'RIFF' &&
        ascii.decode(bytes.sublist(8, 12), allowInvalid: true) == 'WEBP') {
      mime = 'image/webp';
    } else if (bytes.length > 16 &&
        ascii.decode(bytes.sublist(4, 8), allowInvalid: true) == 'ftyp') {
      mime = 'video/mp4';
    } else {
      throw const FormatException(
        'Use a JPG, PNG, WebP, GIF or MP4 file. Executable files are never accepted.',
      );
    }
    final safeName = name.replaceAll(RegExp(r'[\\/\x00-\x1f]'), '_');
    if (safeName.isEmpty || safeName.length > 120) {
      throw const FormatException('Invalid media name');
    }
    return MediaAsset._(safeName, mime, bytes.asUnmodifiableView());
  }
  Map<String, dynamic> toJson() => {
    'name': name,
    'mime': mime,
    'data': Zone.current[_snapshotZone] == true ? bytes : base64Encode(bytes),
    'hash': id,
  };
  factory MediaAsset.fromJson(Map<String, dynamic> j) {
    if (j['data'] is! String ||
        (j['data'] as String).length > (maxBytes * 4 ~/ 3) + 8) {
      throw const FormatException('Media size limit');
    }
    final asset = MediaAsset(
      j['name'] as String,
      base64Decode(j['data'] as String),
    );
    if (asset.id != j['hash'] || asset.mime != j['mime']) {
      throw const FormatException('Media integrity mismatch');
    }
    return asset;
  }
}

class UserProfile {
  String handle;
  String about;
  String pronouns;
  int handleColor;
  int backgroundColor;
  int cardColor, avatarColor;
  ColorEffect cardEffect, avatarEffect, backgroundEffect;
  AvatarShape shape;
  AvatarRing ring;
  double zoom, offsetX, offsetY;
  MediaAsset? avatar, banner;
  RemoteBanner? remoteBanner;
  ProfileStatus status;
  String statusMessage;
  UserProfile({
    this.handle = '',
    this.about = '',
    this.pronouns = '',
    this.handleColor = 0xff69dbbd,
    this.backgroundColor = 0xff203b3e,
    this.cardColor = 0xff202125,
    int? avatarColor,
    this.cardEffect = const ColorEffect(),
    this.avatarEffect = const ColorEffect(),
    this.backgroundEffect = const ColorEffect(),
    this.shape = AvatarShape.circle,
    this.ring = const AvatarRing(),
    this.zoom = 1,
    this.offsetX = 0,
    this.offsetY = 0,
    this.avatar,
    this.banner,
    this.remoteBanner,
    this.status = ProfileStatus.available,
    this.statusMessage = '',
  }) : avatarColor = avatarColor ?? backgroundColor;
  // The private note is intentionally absent from this public schema.
  Map<String, dynamic> metadata({
    bool includeBackground = true,
    bool includeAppearance = true,
    bool includeRichAppearance = true,
    bool includeStatus = false,
  }) => {
    'handle': handle,
    'about': about,
    if (pronouns.isNotEmpty) 'pronouns': pronouns,
    'color': handleColor,
    if (includeBackground) 'backgroundColor': backgroundColor,
    if (includeAppearance)
      'appearance': {
        'card': cardColor,
        'avatar': avatarColor,
        'cardEffect': cardEffect.toJson(includeExtra: includeRichAppearance),
        'avatarEffect': avatarEffect.toJson(
          includeExtra: includeRichAppearance,
        ),
        'backgroundEffect': backgroundEffect.toJson(
          includeExtra: includeRichAppearance,
        ),
      },
    if (includeAppearance && includeRichAppearance) 'ring': ring.toJson(),
    'shape': shape.name,
    'zoom': zoom,
    'x': offsetX,
    'y': offsetY,
    'avatar': avatar?.id,
    'banner': banner?.id,
    if (remoteBanner != null) 'remoteBannerId': remoteBanner!.file.id,
    if (includeStatus) 'status': status.name,
    if (includeStatus) 'statusMessage': statusMessage,
  };
  Map<String, dynamic> toJson() => {
    ...metadata(includeStatus: true),
    'avatar': avatar?.toJson(),
    'banner': banner?.toJson(),
    if (remoteBanner != null) 'remoteBanner': remoteBanner!.toJson(),
  };
  factory UserProfile.fromJson(
    Map<String, dynamic> j, {
    bool metadataOnly = false,
  }) {
    final handle = j['handle'] ?? '', about = j['about'] ?? '';
    final pronouns = j['pronouns'] ?? '';
    final statusName = j['status'] as String? ?? 'available';
    final status = ProfileStatus.values
        .where((value) => value.name == statusName)
        .firstOrNull;
    final statusMessage = j['statusMessage'] ?? '';
    final color = j['color'] ?? 0xff69dbbd;
    final background = j['backgroundColor'] ?? 0xff203b3e;
    final appearance = j['appearance'];
    if (appearance != null &&
        (appearance is! Map ||
            appearance.length != 5 ||
            !appearance.keys.every(
              (k) => const [
                'card',
                'avatar',
                'cardEffect',
                'avatarEffect',
                'backgroundEffect',
              ].contains(k),
            ) ||
            !ColorEffect.validColor(appearance['card']) ||
            !ColorEffect.validColor(appearance['avatar']))) {
      throw const FormatException('Invalid profile appearance');
    }
    final zoom = j['zoom'] ?? 1, x = j['x'] ?? 0, y = j['y'] ?? 0;
    if (handle is! String ||
        (handle.isNotEmpty && !RegExp(r'^[a-z0-9_]{3,24}$').hasMatch(handle)) ||
        about is! String ||
        about.length > 1000 ||
        pronouns is! String ||
        pronouns.length > 40 ||
        RegExp(r'[\x00-\x1f\x7f]').hasMatch(pronouns) ||
        about.contains('\u0000') ||
        status == null ||
        statusMessage is! String ||
        statusMessage.length > 80 ||
        statusMessage.contains('\u0000') ||
        color is! int ||
        color < 0xff000000 ||
        color > 0xffffffff ||
        background is! int ||
        background < 0xff000000 ||
        background > 0xffffffff ||
        zoom is! num ||
        !zoom.isFinite ||
        zoom < 1 ||
        zoom > 3 ||
        x is! num ||
        !x.isFinite ||
        x < -1 ||
        x > 1 ||
        y is! num ||
        !y.isFinite ||
        y < -1 ||
        y > 1) {
      throw const FormatException('Invalid profile');
    }
    return UserProfile(
      handle: handle,
      about: about,
      pronouns: pronouns,
      handleColor: color,
      backgroundColor: background,
      cardColor: appearance?['card'] ?? 0xff202125,
      avatarColor: appearance?['avatar'] ?? background,
      cardEffect: ColorEffect.fromJson(appearance?['cardEffect']),
      avatarEffect: ColorEffect.fromJson(appearance?['avatarEffect']),
      backgroundEffect: ColorEffect.fromJson(appearance?['backgroundEffect']),
      shape: AvatarShape.values.byName(j['shape'] as String? ?? 'circle'),
      ring: AvatarRing.fromJson(j['ring']),
      zoom: zoom.toDouble(),
      offsetX: x.toDouble(),
      offsetY: y.toDouble(),
      avatar: !metadataOnly && j['avatar'] != null
          ? MediaAsset.fromJson(Map<String, dynamic>.from(j['avatar']))
          : null,
      banner: !metadataOnly && j['banner'] != null
          ? MediaAsset.fromJson(Map<String, dynamic>.from(j['banner']))
          : null,
      remoteBanner: !metadataOnly && j['remoteBanner'] != null
          ? RemoteBanner.fromJson(j['remoteBanner'])
          : null,
      status: status,
      statusMessage: statusMessage,
    );
  }
}
