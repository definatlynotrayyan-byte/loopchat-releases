import 'color_effect.dart';

enum RingStyle {
  classic,
  metal,
  gold,
  roman,
  cyber,
  football,
  basketball,
  cloud,
  constellation,
  spiderMan,
  ironMan,
  hulk,
  ocean,
  hacker,
}

extension RingStyleDescription on RingStyle {
  String get label => switch (this) {
    RingStyle.classic => 'Classic',
    RingStyle.metal => 'Metal',
    RingStyle.gold => 'Gold',
    RingStyle.roman => 'Roman',
    RingStyle.cyber => 'Tech / cyber',
    RingStyle.football => 'Football',
    RingStyle.basketball => 'Basketball hoop',
    RingStyle.cloud => 'Cloud',
    RingStyle.constellation => 'Constellation',
    RingStyle.spiderMan => 'Spider-Man',
    RingStyle.ironMan => 'Iron Man',
    RingStyle.hulk => 'Hulk',
    RingStyle.ocean => 'Ocean',
    RingStyle.hacker => 'Hacker',
  };
  int get defaultColor => switch (this) {
    RingStyle.classic => 0xff000000,
    RingStyle.metal => 0xffbbc5d1,
    RingStyle.gold => 0xffd9ad45,
    RingStyle.roman => 0xffbfa66d,
    RingStyle.cyber => 0xff28dcf0,
    RingStyle.football => 0xffeeeeee,
    RingStyle.basketball => 0xfff18b37,
    RingStyle.cloud => 0xffcde9ff,
    RingStyle.constellation => 0xffb0afff,
    RingStyle.spiderMan => 0xffed3046,
    RingStyle.ironMan => 0xffe4ad3c,
    RingStyle.hulk => 0xff54c347,
    RingStyle.ocean => 0xff28bdd7,
    RingStyle.hacker => 0xff00ed71,
  };
}

class AvatarRing {
  final RingStyle style;
  final int color;
  const AvatarRing({this.style = RingStyle.classic, this.color = 0xff000000});
  Map<String, dynamic> toJson() => {'style': style.name, 'color': color};
  factory AvatarRing.fromJson(dynamic value) {
    if (value == null) return const AvatarRing();
    if (value is! Map ||
        value.length != 2 ||
        !value.keys.every((k) => k == 'style' || k == 'color') ||
        !ColorEffect.validColor(value['color']) ||
        value['style'] is! String ||
        !RingStyle.values.any((s) => s.name == value['style'])) {
      throw const FormatException('Invalid avatar outline');
    }
    return AvatarRing(
      style: RingStyle.values.byName(value['style']),
      color: value['color'],
    );
  }
}
