enum ColorMode { solid, ambient, rainbow }

/// Bounded public appearance metadata. Colors are opaque RGB, never code.
class ColorEffect {
  final ColorMode mode;
  final int secondColor;
  final List<int> extraColors;
  final bool lightBase;
  final double intensity, angle;
  const ColorEffect({
    this.mode = ColorMode.solid,
    this.secondColor = 0xff87baff,
    this.extraColors = const [],
    this.lightBase = false,
    this.intensity = .55,
    this.angle = 135,
  });

  ColorEffect copyWith({
    ColorMode? mode,
    int? secondColor,
    List<int>? extraColors,
    bool? lightBase,
    double? intensity,
    double? angle,
  }) => ColorEffect(
    mode: mode ?? this.mode,
    secondColor: secondColor ?? this.secondColor,
    extraColors: extraColors == null
        ? this.extraColors
        : List.unmodifiable(extraColors),
    lightBase: lightBase ?? this.lightBase,
    intensity: intensity ?? this.intensity,
    angle: angle ?? this.angle,
  );

  Map<String, dynamic> toJson({bool includeExtra = true}) => {
    'mode': mode.name,
    'second': secondColor,
    'light': lightBase,
    'intensity': intensity,
    'angle': angle,
    if (includeExtra && extraColors.isNotEmpty) 'extra': extraColors,
  };

  factory ColorEffect.fromJson(dynamic value) {
    if (value == null) return const ColorEffect();
    if (value is! Map ||
        (value.length != 5 && value.length != 6) ||
        !value.keys.every(
          (k) => const [
            'mode',
            'second',
            'light',
            'intensity',
            'angle',
            'extra',
          ].contains(k),
        ) ||
        value['mode'] is! String ||
        !ColorMode.values.any((m) => m.name == value['mode']) ||
        !validColor(value['second']) ||
        value['light'] is! bool ||
        value['intensity'] is! num ||
        !(value['intensity'] as num).isFinite ||
        value['intensity'] < 0 ||
        value['intensity'] > 1 ||
        value['angle'] is! num ||
        !(value['angle'] as num).isFinite ||
        value['angle'] < 0 ||
        value['angle'] > 360) {
      throw const FormatException('Invalid color effect');
    }
    final extra = value['extra'] ?? const <int>[];
    if (extra is! List || extra.length > 4 || !extra.every(validColor)) {
      throw const FormatException('Use up to six valid gradient colors');
    }
    return ColorEffect(
      mode: ColorMode.values.byName(value['mode']),
      secondColor: value['second'],
      lightBase: value['light'],
      intensity: (value['intensity'] as num).toDouble(),
      angle: (value['angle'] as num).toDouble(),
      extraColors: List<int>.unmodifiable(extra.cast<int>()),
    );
  }

  static bool validColor(dynamic value) =>
      value is int && value >= 0xff000000 && value <= 0xffffffff;
}
