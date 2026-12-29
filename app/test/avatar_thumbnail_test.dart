import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:loopchat/core/profile.dart';
import 'package:loopchat/ui/profile_widgets.dart';

void main() {
  testWidgets(
    'REAL PNG decode: small avatars use shared size buckets; large preview keeps its resolution',
    (tester) async {
      final asset = (await tester.runAsync(() async {
        final recorder = ui.PictureRecorder();
        Canvas(recorder).drawRect(
          const Rect.fromLTWH(0, 0, 400, 400),
          Paint()..color = Colors.blue,
        );
        final picture = recorder.endRecording(),
            pixels = await picture.toImage(400, 400);
        final data = await pixels.toByteData(format: ui.ImageByteFormat.png);
        pixels.dispose();
        picture.dispose();
        return MediaAsset('synthetic-avatar.png', data!.buffer.asUint8List());
      }))!;
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(devicePixelRatio: 1),
            child: Column(
              children: [
                ProfileAvatar(
                  profile: UserProfile(avatar: asset),
                  name: 'Test',
                  size: 40,
                ),
                ProfileAvatar(
                  profile: UserProfile(avatar: asset),
                  name: 'Test',
                  size: 42,
                ),
                SizedBox(
                  width: 200,
                  height: 200,
                  child: InlineMedia(asset: asset),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 150));
      });
      await tester.pumpAndSettle();
      final providers = tester
          .widgetList<Image>(find.byType(Image))
          .map((w) => w.image)
          .cast<ResizeImage>()
          .toList();
      expect(providers.length, 3);
      expect(providers.map((p) => p.width), [64, 64, 400]);
      expect(
        await providers[0].obtainKey(ImageConfiguration.empty),
        await providers[1].obtainKey(ImageConfiguration.empty),
      );
      expect(avatarDecodePixels(42, 2, 2), 256);
      expect(avatarDecodePixels(120, 4, 4), 512);
    },
  );
}
