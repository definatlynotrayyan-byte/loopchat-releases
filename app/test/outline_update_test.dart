import 'support/fonts.dart';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/avatar_ring.dart';
import 'package:loopchat/core/color_effect.dart';
import 'package:loopchat/core/profile.dart';
import 'package:loopchat/ui/avatar_ring_widgets.dart';
import 'package:loopchat/ui/color_picker.dart';
import 'package:loopchat/ui/profile_widgets.dart';

void main() {
  test(
    'Old profiles migrate to a thin black outline without changing media or colors',
    () {
      final data = UserProfile(
        handle: 'alice',
        handleColor: 0xff123456,
      ).toJson()..remove('ring');
      final profile = UserProfile.fromJson(data);
      expect(profile.ring.style, RingStyle.classic);
      expect(profile.ring.color, 0xff000000);
      expect(profile.handleColor, 0xff123456);
      expect(outlineWidth(42, profile.ring.style), inInclusiveRange(1.8, 2));
      expect(outlineWidth(88, profile.ring.style), inInclusiveRange(2, 3));
      for (final style in RingStyle.values) {
        profile.ring = AvatarRing(style: style, color: 0xff112233);
        final restored = UserProfile.fromJson(profile.toJson());
        expect(restored.ring.style, style);
        expect(restored.ring.color, 0xff112233);
      }
    },
  );

  test(
    'Malformed remote outlines and oversized gradient arrays are rejected',
    () {
      for (final bad in [
        {'style': 'script', 'color': 0xff000000},
        {'style': 'gold', 'color': -1},
        {'style': 'gold', 'color': 0xffffffff + 1},
        {'style': 'gold', 'color': 'red'},
        {'style': 'gold', 'color': 0xff000000, 'code': 'anything'},
        [],
      ]) {
        expect(() => AvatarRing.fromJson(bad), throwsFormatException);
      }
      for (final bad in [
        List.filled(5, 0xff123456),
        [0xff123456, -1],
        ['script'],
        'colors',
      ]) {
        expect(
          () => ColorEffect.fromJson({
            ...const ColorEffect().toJson(),
            'extra': bad,
          }),
          throwsFormatException,
        );
      }
    },
  );

  test('Legacy appearance metadata omits outlines and additional colors', () {
    final profile = UserProfile(
      handle: 'alice',
      ring: const AvatarRing(style: RingStyle.ocean),
      cardEffect: const ColorEffect(
        mode: ColorMode.ambient,
        extraColors: [0xff010203, 0xff040506],
      ),
    );
    final modern = profile.metadata();
    expect(modern.length, 12);
    expect(modern['ring'], isNotNull);
    final old = profile.metadata(includeRichAppearance: false);
    expect(old.length, 11);
    expect(old.containsKey('ring'), false);
    expect(
      (old['appearance']['cardEffect'] as Map).containsKey('extra'),
      false,
    );
    expect(
      UserProfile.fromJson(old, metadataOnly: true).ring.style,
      RingStyle.classic,
    );
  });

  testWidgets(
    'SIMULATED picker: add, edit, remove and cap six independent ambient colors',
    (tester) async {
      ColorSelection? saved;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ColorChoices(
              label: 'Theme',
              value: 0xff112233,
              onChanged: (_) {},
              onSelected: (s) => saved = s,
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('choose-Theme')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ambient'));
      await tester.pumpAndSettle();
      for (var i = 2; i < 6; i++) {
        await tester.ensureVisible(find.byKey(const Key('addColor')));
        await tester.tap(find.byKey(const Key('addColor')));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.byKey(const Key('colorHex')));
        await tester.enterText(find.byKey(const Key('colorHex')), '00000$i');
        await tester.pumpAndSettle();
      }
      expect(
        tester.widget<TextButton>(find.byKey(const Key('addColor'))).onPressed,
        isNull,
      );
      final last = find.byKey(const ValueKey('colorStop5'));
      await tester.ensureVisible(last);
      tester.widget<InputChip>(last).onDeleted!();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('applyColor')));
      await tester.pumpAndSettle();
      expect(saved!.color, 0xff112233);
      expect(saved!.effect.extraColors, [0xff000002, 0xff000003, 0xff000004]);
      expect(saved!.effect.mode, ColorMode.ambient);
    },
  );

  testWidgets(
    'SIMULATED profile: save chosen outline and independently selected color',
    (tester) async {
      UserProfile? saved;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ProfileEditor(
                name: 'Alice',
                note: '',
                profile: UserProfile(handle: 'alice'),
                onSave: (_, p, _) async => saved = p,
              ),
            ),
          ),
        ),
      );
      await tester.ensureVisible(find.byKey(const ValueKey('outline-cyber')));
      await tester.tap(find.byKey(const ValueKey('outline-cyber')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(
        find.byKey(const ValueKey('choose-Outline color')),
      );
      await tester.tap(find.byKey(const ValueKey('choose-Outline color')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('colorHex')), 'FF3355');
      await tester.tap(find.byKey(const Key('applyColor')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Save profile'));
      await tester.tap(find.text('Save profile'));
      await tester.pumpAndSettle();
      expect(saved!.ring.style, RingStyle.cyber);
      expect(saved!.ring.color, 0xffff3355);
      expect(saved!.handleColor, 0xff69dbbd);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'SIMULATED rendering: all styles across circle, square, oval and pentagon, including small avatars',
    (tester) async {
      for (final shape in AvatarShape.values) {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Wrap(
                children: [
                  for (final style in RingStyle.values)
                    ProfileAvatar(
                      profile: UserProfile(
                        shape: shape,
                        ring: AvatarRing(
                          style: style,
                          color: style.defaultColor,
                        ),
                      ),
                      name: 'A',
                      size: 32,
                    ),
                ],
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.byType(AvatarRingFrame), findsNWidgets(14));
        expect(find.byIcon(Icons.play_arrow_rounded), findsNothing);
      }
    },
  );

  testWidgets(
    'SIMULATED rendering: export the actual vector outline gallery for visual review',
    (tester) async {
      await tester.runAsync(() async {
        final font = File(uiFont);
        if (await font.exists()) {
          final loader = FontLoader('Segoe UI')
            ..addFont(font.readAsBytes().then((b) => ByteData.sublistView(b)));
          await loader.load();
        }
      });
      final key = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(fontFamily: 'Segoe UI'),
          home: Scaffold(
            backgroundColor: const Color(0xff17191e),
            body: RepaintBoundary(
              key: key,
              child: Container(
                color: const Color(0xff17191e),
                width: 700,
                height: 330,
                child: Wrap(
                  spacing: 10,
                  runSpacing: 16,
                  children: [
                    for (final style in RingStyle.values)
                      SizedBox(
                        width: 88,
                        height: 145,
                        child: Column(
                          children: [
                            ProfileAvatar(
                              profile: UserProfile(
                                ring: AvatarRing(
                                  style: style,
                                  color: style.defaultColor,
                                ),
                              ),
                              name: 'A',
                              size: 76,
                            ),
                            const SizedBox(height: 8),
                            Text(
                              style.label,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        final boundary =
            key.currentContext!.findRenderObject() as RenderRepaintBoundary;
        final image = await boundary.toImage(pixelRatio: 2);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        await File(
          '../reports/outline-gallery.png',
        ).writeAsBytes(data!.buffer.asUint8List());
        image.dispose();
      });
      expect(tester.takeException(), isNull);
    },
  );
}
