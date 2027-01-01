// Dart · startup_presentation_test.dart · Flutter on iOS · initial, delayed and failed startup
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/editor_app.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';

import 'fake_media_bridge.dart';
import 'qa/matrix.dart' show frame;
import 'qa/visual_windows.dart' show loadAssets;

class _Delayed extends FakeMediaBridge {
  final ready = Completer<void>();
  int attempts = 0;
  @override
  Future<MediaCapabilities> capabilities() async {
    attempts++;
    await ready.future;
    return super.capabilities();
  }
}

void main() {
  final capture =
      Platform.isWindows &&
      Platform.environment.containsKey('EDITOR_QA_OUTPUT');
  TestWidgetsFlutterBinding.ensureInitialized();
  if (capture) setUpAll(loadAssets);
  for (final first in [true, false]) {
    for (final dark in [false, true]) {
      testWidgets(
        'Home avoids false startup warnings at ${first ? "first paint" : "pending read"} in ${dark ? "dark" : "light"} mode',
        (t) async {
          t.view.devicePixelRatio = 1;
          t.view.physicalSize = Size(dark ? 375 : 430, dark ? 667 : 932);
          t.platformDispatcher.platformBrightnessTestValue = dark
              ? Brightness.dark
              : Brightness.light;
          addTearDown(t.view.reset);
          addTearDown(t.platformDispatcher.clearAllTestValues);
          final bridge = _Delayed(),
              c = EditorController(bridge),
              key = GlobalKey();
          addTearDown(c.dispose);
          await t.pumpWidget(
            RepaintBoundary(
              key: key,
              child: MetadataEditorApp(controller: c),
            ),
          );
          if (!first) await t.pump(const Duration(milliseconds: 250));
          if (capture) {
            await frame(
              t,
              key,
              '${dark ? 'dark' : 'light'}-${first ? 'first' : 'waiting'}',
              folder: 'startup',
            );
          }
          expect(find.text('Retry startup'), findsNothing);
          expect(find.textContaining('media engine must'), findsNothing);
          expect(find.text('Select photos or videos'), findsNothing);
          expect(find.text('Opening your projects…'), findsOneWidget);
          bridge.ready.complete();
          await t.pumpAndSettle();
          expect(bridge.attempts, 1);
          expect(find.text('Select photos or videos'), findsOneWidget);
        },
      );
    }
  }

  testWidgets(
    'A real startup error still offers one retry until successful recovery',
    (t) async {
      final bridge = _Delayed()
        ..startupError = const FormatException("Startup not available");
      final c = EditorController(bridge);
      addTearDown(c.dispose);
      final key = GlobalKey();
      await t.pumpWidget(
        RepaintBoundary(
          key: key,
          child: MetadataEditorApp(controller: c),
        ),
      );
      bridge.ready.complete();
      await t.pumpAndSettle();
      expect(find.text('Retry startup'), findsOneWidget);
      expect(find.text('Select photos or videos'), findsNothing);
      bridge.startupError = null;
      await t.tap(find.text('Retry startup'));
      await t.pumpAndSettle();
      expect(bridge.attempts, 2);
      expect(find.text('Retry startup'), findsNothing);
      expect(find.text('Select photos or videos'), findsOneWidget);
    },
  );
}
