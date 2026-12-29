import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/semantics.dart';
import '../core/color_effect.dart';
import 'ambient_surface.dart';

typedef ColorSelection = ({int color, ColorEffect effect});

String colorHex(int value) =>
    (value & 0xffffff).toRadixString(16).padLeft(6, '0').toUpperCase();

/// A single committed change; dragging and typing only change the preview.
class ColorChoices extends StatelessWidget {
  final int value;
  final ValueChanged<int> onChanged;
  final String label;
  final ColorEffect effect;
  final ValueChanged<ColorSelection>? onSelected;
  const ColorChoices({
    super.key,
    required this.value,
    required this.onChanged,
    this.label = 'Color',
    this.effect = const ColorEffect(),
    this.onSelected,
  });

  @override
  Widget build(BuildContext context) => OutlinedButton(
    key: ValueKey('choose-$label'),
    style: OutlinedButton.styleFrom(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      alignment: Alignment.centerLeft,
    ),
    onPressed: () async {
      final selected = await showDialog<ColorSelection>(
        context: context,
        builder: (_) => ColorPickerDialog(
          value: value,
          label: label,
          effect: effect,
          allowEffects: onSelected != null,
        ),
      );
      if (context.mounted && selected != null) {
        if (onSelected != null) {
          onSelected!(selected);
        } else if (selected.color != value) {
          onChanged(selected.color);
        }
      }
    },
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: AmbientSurface(
            color: value,
            effect: effect,
            child: Container(
              width: 26,
              height: 26,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: Theme.of(context).colorScheme.outline,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 12),
        Text(switch (effect.mode) {
          ColorMode.rainbow => 'Rainbow',
          ColorMode.ambient =>
            'Ambient · ${2 + effect.extraColors.length} colors',
          ColorMode.solid => '#${colorHex(value)}',
        }, style: const TextStyle(fontFamily: 'monospace')),
        const SizedBox(width: 18),
        const Icon(Icons.tune, size: 18),
      ],
    ),
  );
}

class ColorPickerDialog extends StatefulWidget {
  final int value;
  final String label;
  final ColorEffect effect;
  final bool allowEffects;
  const ColorPickerDialog({
    super.key,
    required this.value,
    required this.label,
    this.effect = const ColorEffect(),
    this.allowEffects = false,
  });

  @override
  State<ColorPickerDialog> createState() => _ColorPickerDialogState();
}

class _ColorPickerDialogState extends State<ColorPickerDialog> {
  static const _background = Color(0xff081421);
  static const _border = Color(0xff293747);
  static const _accent = Color(0xffb9f5e7);
  late HSVColor _hsv;
  late final TextEditingController _hex;
  bool _valid = true;
  late int _primary;
  late ColorEffect _effect;
  int _stop = 0;

  int get _value => _hsv.toColor().toARGB32();

  @override
  void initState() {
    super.initState();
    _hsv = HSVColor.fromColor(Color(widget.value));
    _primary = widget.value;
    _effect = widget.effect;
    _hex = TextEditingController(text: colorHex(widget.value));
  }

  @override
  void dispose() {
    _hex.dispose();
    super.dispose();
  }

  void _select(HSVColor color) {
    setState(() {
      _hsv = color;
      _storeColor();
      _valid = true;
      _hex.text = colorHex(_value);
    });
  }

  void _storeColor() {
    if (_stop == 0) {
      _primary = _value;
    } else if (_stop == 1) {
      _effect = _effect.copyWith(secondColor: _value);
    } else {
      final colors = [..._effect.extraColors];
      colors[_stop - 2] = _value;
      _effect = _effect.copyWith(extraColors: colors);
    }
  }

  void _chooseStop(int stop) {
    setState(() {
      _stop = stop;
      _hsv = HSVColor.fromColor(Color(_colors[stop]));
      _valid = true;
      _hex.text = colorHex(_value);
    });
  }

  List<int> get _colors => [
    _primary,
    _effect.secondColor,
    ..._effect.extraColors,
  ];

  void _addStop() {
    setState(
      () => _effect = _effect.copyWith(
        extraColors: [..._effect.extraColors, _primary],
      ),
    );
    _chooseStop(_colors.length - 1);
  }

  void _removeStop(int stop) {
    setState(() {
      final colors = [..._effect.extraColors]..removeAt(stop - 2);
      _effect = _effect.copyWith(extraColors: colors);
    });
    _chooseStop(0);
  }

  void _apply() => Navigator.pop(context, (color: _primary, effect: _effect));

  void _type(String input) {
    final text = input.trim().replaceFirst(RegExp(r'^#'), '');
    setState(() {
      _valid = RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(text);
      if (_valid) {
        final next = HSVColor.fromColor(
          Color(0xff000000 | int.parse(text, radix: 16)),
        );
        // A neutral color has no hue. Keep the last hue ready for the next drag.
        _hsv = next.saturation == 0 || next.value == 0
            ? next.withHue(_hsv.hue)
            : next;
        _storeColor();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = ThemeData.dark(useMaterial3: true).copyWith(
      colorScheme: const ColorScheme.dark(
        primary: _accent,
        onPrimary: _background,
        surface: _background,
        onSurface: Color(0xffeef3f8),
        outline: _border,
      ),
    );
    return Theme(
      data: theme,
      child: Dialog(
        alignment: Alignment.centerRight,
        insetPadding: const EdgeInsets.all(16),
        backgroundColor: _background,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: const BorderSide(color: _border),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360, maxHeight: 760),
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Customize your ${widget.label.toLowerCase()}',
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close color picker',
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close, size: 18),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (widget.allowEffects) ...[
                          const Text(
                            'Appearance',
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 12,
                            ),
                          ),
                          const SizedBox(height: 10),
                          SegmentedButton<bool>(
                            segments: const [
                              ButtonSegment(
                                value: false,
                                label: Text('Black'),
                                icon: Icon(Icons.dark_mode_outlined, size: 16),
                              ),
                              ButtonSegment(
                                value: true,
                                label: Text('White'),
                                icon: Icon(Icons.light_mode_outlined, size: 16),
                              ),
                            ],
                            selected: {_effect.lightBase},
                            showSelectedIcon: false,
                            onSelectionChanged: (values) => setState(
                              () => _effect = _effect.copyWith(
                                lightBase: values.single,
                              ),
                            ),
                          ),
                          const SizedBox(height: 20),
                        ],
                        const Text(
                          'Colors',
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 12,
                          ),
                        ),
                        const SizedBox(height: 12),
                        if (widget.allowEffects) ...[
                          SegmentedButton<ColorMode>(
                            segments: const [
                              ButtonSegment(
                                value: ColorMode.ambient,
                                label: Text('Ambient'),
                              ),
                              ButtonSegment(
                                value: ColorMode.solid,
                                label: Text('Palette'),
                              ),
                              ButtonSegment(
                                value: ColorMode.rainbow,
                                label: Text('Rainbow'),
                              ),
                            ],
                            selected: {_effect.mode},
                            showSelectedIcon: false,
                            onSelectionChanged: (values) {
                              if (values.single != ColorMode.ambient) {
                                _chooseStop(0);
                              }
                              setState(
                                () => _effect = _effect.copyWith(
                                  mode: values.single,
                                ),
                              );
                            },
                          ),
                          const SizedBox(height: 12),
                        ],
                        ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: AmbientSurface(
                            color: _primary,
                            effect: _effect,
                            child: Container(
                              key: const Key('colorPreview'),
                              height: _effect.mode == ColorMode.rainbow
                                  ? 110
                                  : 40,
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: _border),
                              ),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                              ),
                              child: _effect.mode == ColorMode.ambient
                                  ? const SizedBox.expand()
                                  : Align(
                                      alignment: Alignment.centerRight,
                                      child: Tooltip(
                                        message: 'Restore original color',
                                        child: InkWell(
                                          onTap: () => _select(
                                            HSVColor.fromColor(
                                              Color(widget.value),
                                            ),
                                          ),
                                          child: Container(
                                            width: 22,
                                            height: 22,
                                            decoration: BoxDecoration(
                                              color: Color(widget.value),
                                              borderRadius:
                                                  BorderRadius.circular(4),
                                              border: Border.all(
                                                color: Colors.white,
                                                width: 2,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        if (_effect.mode == ColorMode.ambient) ...[
                          const Text(
                            'Blend 2–6 colors over the Black or White base above.',
                            style: TextStyle(fontSize: 12),
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              for (var stop = 0; stop < _colors.length; stop++)
                                InputChip(
                                  key: ValueKey('colorStop$stop'),
                                  selected: _stop == stop,
                                  showCheckmark: false,
                                  avatar: CircleAvatar(
                                    backgroundColor: Color(_colors[stop]),
                                    radius: 9,
                                  ),
                                  label: Text('Color ${stop + 1}'),
                                  onPressed: () => _chooseStop(stop),
                                  onDeleted: stop < 2
                                      ? null
                                      : () => _removeStop(stop),
                                  deleteButtonTooltipMessage:
                                      'Remove color ${stop + 1}',
                                ),
                              TextButton.icon(
                                key: const Key('addColor'),
                                onPressed: _colors.length >= 6
                                    ? null
                                    : _addStop,
                                icon: const Icon(Icons.add, size: 16),
                                label: const Text('Add color'),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                        ],
                        if (_effect.mode != ColorMode.rainbow) ...[
                          SaturationValueArea(color: _hsv, onChanged: _select),
                          const SizedBox(height: 8),
                          Stack(
                            alignment: Alignment.center,
                            children: [
                              Container(
                                margin: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                ),
                                height: 10,
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(6),
                                  gradient: const LinearGradient(
                                    colors: [
                                      Color(0xffff0000),
                                      Color(0xffffff00),
                                      Color(0xff00ff00),
                                      Color(0xff00ffff),
                                      Color(0xff0000ff),
                                      Color(0xffff00ff),
                                      Color(0xffff0000),
                                    ],
                                  ),
                                ),
                              ),
                              SliderTheme(
                                data: SliderTheme.of(context).copyWith(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                  ),
                                  trackHeight: 10,
                                  activeTrackColor: Colors.transparent,
                                  inactiveTrackColor: Colors.transparent,
                                  thumbColor: Colors.white,
                                  overlayColor: Colors.white12,
                                  thumbShape: const RoundSliderThumbShape(
                                    enabledThumbRadius: 7,
                                  ),
                                  trackShape:
                                      const RectangularSliderTrackShape(),
                                ),
                                child: Slider(
                                  key: const Key('colorHue'),
                                  value: _hsv.hue,
                                  max: 360,
                                  label: 'Hue',
                                  semanticFormatterCallback: (v) =>
                                      'Hue ${v.round()} degrees',
                                  onChanged: (v) => _select(_hsv.withHue(v)),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          TextField(
                            key: const Key('colorHex'),
                            controller: _hex,
                            autocorrect: false,
                            enableSuggestions: false,
                            inputFormatters: [
                              TextInputFormatter.withFunction((old, next) {
                                final text = next.text.replaceFirst(
                                  RegExp(r'^#'),
                                  '',
                                );
                                return TextEditingValue(
                                  text: text,
                                  selection: TextSelection.collapsed(
                                    offset: next.selection.extentOffset.clamp(
                                      0,
                                      text.length,
                                    ),
                                  ),
                                );
                              }),
                              LengthLimitingTextInputFormatter(6),
                            ],
                            style: const TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 14,
                            ),
                            decoration: InputDecoration(
                              labelText: 'Hex color',
                              prefixText: '#',
                              errorText: _valid
                                  ? null
                                  : 'Enter six hex digits, like F0140C',
                              filled: true,
                              fillColor: const Color(0xff101e2b),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(6),
                              ),
                            ),
                            onChanged: _type,
                            onSubmitted: (_) {
                              if (_valid) _apply();
                            },
                          ),
                          const SizedBox(height: 12),
                          const Text(
                            'Drag to choose a color. Arrow keys fine-tune the square.',
                            style: TextStyle(
                              color: Color(0xffa3b0be),
                              fontSize: 11,
                            ),
                          ),
                        ],
                        if (widget.allowEffects &&
                            _effect.mode != ColorMode.solid) ...[
                          const SizedBox(height: 18),
                          Row(
                            children: [
                              const Expanded(
                                child: Text(
                                  'Rotation',
                                  style: TextStyle(fontSize: 12),
                                ),
                              ),
                              Text(
                                '${_effect.angle.round()}°',
                                style: const TextStyle(fontSize: 12),
                              ),
                            ],
                          ),
                          Slider(
                            key: const Key('colorRotation'),
                            value: _effect.angle,
                            max: 360,
                            semanticFormatterCallback: (v) =>
                                '${v.round()} degrees rotation',
                            onChanged: (v) => setState(
                              () => _effect = _effect.copyWith(angle: v),
                            ),
                          ),
                          Row(
                            children: [
                              const Expanded(
                                child: Text(
                                  'Color intensity',
                                  style: TextStyle(fontSize: 12),
                                ),
                              ),
                              Text(
                                '${(_effect.intensity * 100).round()}%',
                                style: const TextStyle(fontSize: 12),
                              ),
                            ],
                          ),
                          Slider(
                            key: const Key('colorIntensity'),
                            value: _effect.intensity,
                            semanticFormatterCallback: (v) =>
                                '${(v * 100).round()} percent intensity',
                            onChanged: (v) => setState(
                              () => _effect = _effect.copyWith(intensity: v),
                            ),
                          ),
                          if (_effect.mode == ColorMode.rainbow)
                            const Text(
                              'The spectrum shifts slowly. Reduced motion pauses the animation.',
                              style: TextStyle(
                                color: Color(0xffa3b0be),
                                fontSize: 11,
                              ),
                            ),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('Cancel'),
                    ),
                    const Spacer(),
                    FilledButton(
                      key: const Key('applyColor'),
                      onPressed: _valid ? _apply : null,
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(132, 38),
                      ),
                      child: const Text('Apply'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Two overlaid gradients produce HSV without allocating an image or texture.
class SaturationValueArea extends StatelessWidget {
  final HSVColor color;
  final ValueChanged<HSVColor> onChanged;
  const SaturationValueArea({
    super.key,
    required this.color,
    required this.onChanged,
  });

  void _step(double saturation, double brightness) => onChanged(
    color
        .withSaturation((color.saturation + saturation).clamp(0.0, 1.0))
        .withValue((color.value + brightness).clamp(0.0, 1.0)),
  );

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'Color saturation and brightness',
    value:
        '${(color.saturation * 100).round()} percent saturation, ${(color.value * 100).round()} percent brightness',
    customSemanticsActions: {
      const CustomSemanticsAction(label: 'Increase saturation'): () =>
          _step(.01, 0),
      const CustomSemanticsAction(label: 'Decrease saturation'): () =>
          _step(-.01, 0),
      const CustomSemanticsAction(label: 'Increase brightness'): () =>
          _step(0, .01),
      const CustomSemanticsAction(label: 'Decrease brightness'): () =>
          _step(0, -.01),
    },
    child: Focus(
      onKeyEvent: (_, event) {
        if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
          return KeyEventResult.ignored;
        }
        if (event.logicalKey == LogicalKeyboardKey.arrowLeft) {
          _step(-.01, 0);
        } else if (event.logicalKey == LogicalKeyboardKey.arrowRight) {
          _step(.01, 0);
        } else if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
          _step(0, .01);
        } else if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
          _step(0, -.01);
        } else {
          return KeyEventResult.ignored;
        }
        return KeyEventResult.handled;
      },
      child: Builder(
        builder: (context) => LayoutBuilder(
          builder: (context, constraints) {
            final size = Size(constraints.maxWidth, constraints.maxWidth * .64);
            void choose(Offset position) {
              Focus.of(context).requestFocus();
              onChanged(
                color
                    .withSaturation((position.dx / size.width).clamp(0.0, 1.0))
                    .withValue((1 - position.dy / size.height).clamp(0.0, 1.0)),
              );
            }

            return MouseRegion(
              cursor: SystemMouseCursors.precise,
              child: GestureDetector(
                key: const Key('colorSquare'),
                behavior: HitTestBehavior.opaque,
                onTapDown: (event) => choose(event.localPosition),
                onPanStart: (event) => choose(event.localPosition),
                onPanUpdate: (event) => choose(event.localPosition),
                child: CustomPaint(size: size, painter: _SquarePainter(color)),
              ),
            );
          },
        ),
      ),
    ),
  );
}

class _SquarePainter extends CustomPainter {
  final HSVColor color;
  _SquarePainter(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.save();
    canvas.clipRRect(RRect.fromRectAndRadius(rect, const Radius.circular(6)));
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          colors: [
            Colors.white,
            HSVColor.fromAHSV(1, color.hue, 1, 1).toColor(),
          ],
        ).createShader(rect),
    );
    canvas.drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.transparent, Colors.black],
        ).createShader(rect),
    );
    canvas.restore();
    final center = Offset(
      (color.saturation * size.width).clamp(7.0, size.width - 7),
      ((1 - color.value) * size.height).clamp(7.0, size.height - 7),
    );
    canvas.drawCircle(
      center,
      6,
      Paint()
        ..color = Colors.black
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4,
    );
    canvas.drawCircle(
      center,
      6,
      Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(_SquarePainter oldDelegate) => oldDelegate.color != color;
}
