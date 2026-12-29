import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import '../controller.dart';
import '../core/identity.dart';
import '../core/store.dart';
import '../platform/gif_catalog.dart';
import 'gif_picker.dart';
import 'loopchat_app.dart';
import 'profile_widgets.dart';

/// Actual compiled provider config and native decoder; no real account vault.
Future<void> runNativeGifCheck(String output) async {
  final directory = Directory(output).absolute;
  await directory.create(recursive: true);
  final catalog = GifCatalog();
  final controller = LoopController(
    MemoryChatStore(),
    DeviceIdentity.generate(),
  );
  final boundaryKey = GlobalKey();
  final report = <String, Object?>{
    'realProvider': true,
    'userAccountAccessed': false,
    'compiledConfigPresent': catalog.configured,
    'passed': false,
  };
  try {
    // This is a real search, not a seed or a substituted catalog response.
    final found = await catalog.search('happy');
    if (found.items.isEmpty) throw StateError('No real GIF search results');
    final preview = await catalog.preview(found.items.first);
    await inspectImage(preview);
    final codec = await ui.instantiateImageCodec(
      preview.bytes,
      targetWidth: 256,
    );
    try {
      report['nativeDecodedFrames'] = codec.frameCount;
      final first = await codec.getNextFrame();
      first.image.dispose();
      if (codec.frameCount < 2) throw StateError('Expected an animated GIF');
      final second = await codec.getNextFrame();
      second.image.dispose();
    } finally {
      codec.dispose();
    }
    runApp(
      MaterialApp(
        theme: loopTheme(false),
        home: RepaintBoundary(
          key: boundaryKey,
          child: Scaffold(
            body: GifPicker(
              controller: controller,
              catalog: catalog,
              canSend: false,
            ),
          ),
        ),
      ),
    );
    var images = 0;
    final until = DateTime.now().add(const Duration(seconds: 18));
    while (DateTime.now().isBefore(until)) {
      images = 0;
      void visit(Element element) {
        if (element.widget is Image) images++;
        element.visitChildElements(visit);
      }

      final context = boundaryKey.currentContext;
      if (context != null && context.mounted) context.visitChildElements(visit);
      if (images > 0) break;
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    if (images == 0) {
      throw StateError('The actual online picker rendered no GIFs');
    }
    await WidgetsBinding.instance.endOfFrame;
    final boundary =
        boundaryKey.currentContext!.findRenderObject() as RenderRepaintBoundary;
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      await File(
        '${directory.path}/online-gif-picker.png',
      ).writeAsBytes(png!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
    report.addAll({
      'liveSearchResults': found.items.length,
      'nativePickerImages': images,
      'passed': true,
    });
  } catch (_) {
    report['error'] =
        'Native online GIF check failed; no credential or request URL retained.';
  } finally {
    await File('${directory.path}/online-gif-check.json').writeAsString(
      const JsonEncoder.withIndent('  ').convert(report),
      flush: true,
    );
    controller.dispose();
  }
  exit(report['passed'] == true ? 0 : 1);
}
