// Dart · inset_editor_test.dart · Flutter · bottom toolbar in the iPhone safe area.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/editor_app.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/workspace/acquisition.dart';

import 'acquisition_test.dart' show ImportLab;
import 'fake_media_bridge.dart';
import 'qa/matrix.dart' show configure, displays, frame, press;
import 'qa/visual_windows.dart' show prepareEditorAssets;
import 'workspace_recovery_test.dart' show idFor;

final _capture =
    Platform.isWindows && Platform.environment.containsKey('EDITOR_QA_OUTPUT');

Future<(EditorController, GlobalKey)> _open(
  WidgetTester t,
  ImportLab api,
  int screen,
) async {
  configure(
    t,
    displays[screen],
    dark: screen.isOdd,
    scale: 1,
    reduce: false,
    bold: false,
    index: 0,
  );
  await t.runAsync(loadCameraProfiles);
  final c = EditorController(api);
  addTearDown(c.dispose);
  final key = GlobalKey();
  await t.pumpWidget(
    RepaintBoundary(
      key: key,
      child: MetadataEditorApp(controller: c),
    ),
  );
  await t.pumpAndSettle();
  return (c, key);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  for (final index in [2, 3, 4, 5, 6, 7, 8]) {
    for (final count in [1, 2]) {
      final width = displays[index].$1;
      testWidgets(
        'guide fits above fixed actions at $width with $count items',
        (t) async {
          final b = ImportLab()
            ..replies.add(
              BatchImport(
                [for (int i = 1; i <= count; i++) fixture(id: idFor(i))],
                [],
                false,
              ),
            );
          final (c, key) = await _open(t, b, index);
          await c.importBatch(photos: false);
          await t.pumpAndSettle();
          final guide = find.byKey(const Key('savingGuide'));
          if (_capture) {
            await frame(t, key, 'editor-$width-$count', folder: 'bounds');
          }
          final viewport =
              RenderAbstractViewport.of(t.renderObject(guide)) as RenderBox;
          final lower = viewport
              .localToGlobal(Offset(0, viewport.size.height))
              .dy;
          final end = t.getBottomLeft(guide).dy;
          expect(
            end,
            lessThanOrEqualTo(lower + 0.1),
            reason: 'guide bottom $end, viewport edge $lower',
          );
          expect(guide.hitTestable(), findsOneWidget);
          for (final name in [
            'chooseHostProfile',
            'chooseMainCamera',
            'pickLocationMap',
            'manualEditing',
            'randomizationSummary',
            'savingGuide',
            'processCopy',
          ]) {
            final item = find.byKey(Key(name));
            expect(
              t.getSize(item).height,
              greaterThanOrEqualTo(44),
              reason: name,
            );
            expect(item.hitTestable(), findsOneWidget, reason: name);
          }
        },
      );
    }
  }
  testWidgets('show exactly what happened to a retry over the import limit', (
    t,
  ) async {
    final b = ImportLab()
      ..replies.addAll([
        BatchImport(
          [for (int i = 1; i <= 99; i++) fixture(id: idFor(i))],
          ['Unavailable'],
          false,
        ),
        BatchImport(
          [fixture(id: idFor(100)), fixture(id: idFor(101))],
          [],
          false,
        ),
      ]);
    final (c, key) = await _open(t, b, 3);
    await c.importBatch(photos: false);
    await t.pumpAndSettle();
    await press(t, 'incompleteImport');
    await press(t, 'retryAcquisition');
    await press(t, 'incompleteImport');
    if (_capture) await frame(t, key, 'overflow', folder: 'bounds');
    expect(find.textContaining('Local projects'), findsOneWidget);
    expect(find.text('Continue with 99'), findsOneWidget);
    await press(t, 'openPrepared');
    expect(c.batchSelection.length, 99);
    expect(c.sessions, hasLength(101));
  });
}
