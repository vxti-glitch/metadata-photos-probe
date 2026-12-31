// Dart · editor_viewport_test.dart · Flutter · regular type metrics in isolation
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/editor_app.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/camera_profiles.dart';

import 'fake_media_bridge.dart';
import 'form_test_helpers.dart';

void main() {
  testWidgets('a regular iPhone shows the closed manual editor above Review', (
    tester,
  ) async {
    // Flutter test's square placeholder font wraps almost every control.
    await tester.runAsync(() async {
      final fonts =
          "${Platform.environment['FLUTTER_ROOT']!}/bin/cache/artifacts/material_fonts";
      final loader = FontLoader('Roboto');
      for (final weight in ['regular', 'medium', 'bold']) {
        loader.addFont(
          File('$fonts/roboto-$weight.ttf')
              .readAsBytes()
              .then(ByteData.sublistView),
        );
      }
      await loader.load();
    });
    final bridge = FakeMediaBridge();
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.view.physicalSize = const Size(393, 852);
    const inset = FakeViewPadding(top: 59, bottom: 34);
    tester.view.padding = inset;
    tester.view.viewPadding = inset;
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.view.resetViewPadding);
    await tester.runAsync(loadCameraProfiles);
    final controller = EditorController(bridge);
    addTearDown(controller.dispose);
    await tester.pumpWidget(MetadataEditorApp(controller: controller));
    await tester.pumpAndSettle();
    await openImportSource(tester, 'importFiles');
    await tester.tap(find.byKey(const Key('importFiles')));
    await tester.pumpAndSettle();
    final manual = find.byKey(const Key('manualEditing'));
    final footer = find.byKey(const Key('primaryeditAction'));
    expect(manual, findsOneWidget);
    expect(find.text('Manual editing').hitTestable(), findsOneWidget);
    expect(
      tester.getBottomLeft(manual).dy + 6,
      lessThanOrEqualTo(tester.getTopLeft(footer).dy),
    );
    expect(footer.hitTestable(), findsOneWidget);
  });
}
