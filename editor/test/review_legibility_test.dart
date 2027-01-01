// Dart · review_legibility_test.dart · iOS Flutter · review values at large type
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/editor_app.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_patch.dart';

import 'qa/matrix.dart' show configure, displays, frame, press;
import 'qa/precision_recovery.dart';
import 'qa/visual_windows.dart' show prepareEditorAssets;
import 'workspace_recovery_test.dart' as lab;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final render =
      Platform.isWindows &&
      Platform.environment.containsKey('EDITOR_QA_OUTPUT');
  setUpAll(prepareEditorAssets);
  test(
    'Display exact shutter reciprocals without rounding unrelated values',
    () {
      for (final denominator in [24, 30, 60, 120, 240, 500, 1000, 8000]) {
        expect(
          MetadataField.readable('exposureTime', (1 / denominator).toString()),
          '1/$denominator',
        );
      }
      for (final other in [
        '1.1',
        '0.137',
        '0.016667',
        '0.016666666666666677',
        'NaN',
        'Infinity',
        '',
        '1/30',
        '-1',
        '0',
        '4.25',
      ]) {
        expect(MetadataField.readable('exposureTime', other), other);
      }
      expect(MetadataField.readable('fNumber', '0.5'), '0.5');
    },
  );
  for (final index in [0, 1, 8]) {
    testWidgets(
      'Proposal labels use available width at ${displays[index].$1}',
      (t) async {
        configure(
          t,
          displays[index],
          dark: index != 1,
          scale: index == 8 ? 1.6 : 1.8,
          reduce: false,
          bold: true,
          index: index,
        );
        final b = JsonJournal(0, MediaKind.png)
          ..batchImportResult = [lab.source(1, null, MediaKind.png)];
        final c = EditorController(b);
        addTearDown(c.dispose);
        final layer = GlobalKey();
        await t.pumpWidget(
          RepaintBoundary(
            key: layer,
            child: MetadataEditorApp(controller: c),
          ),
        );
        await t.pumpAndSettle();
        await press(t, 'browseFiles');
        await press(t, 'primaryeditAction');
        final key = find.text('Exposure compensation');
        await Scrollable.ensureVisible(t.element(key), alignment: .68);
        await t.pumpAndSettle();
        final id = c.sessions.single.id;
        final restore = find.byKey(Key('restore-$id-exposureCompensation'));
        final paragraph = t.renderObject<RenderParagraph>(key);
        final boxes = paragraph.getBoxesForSelection(
          const TextSelection(baseOffset: 9, extentOffset: 21),
        );
        final w = displays[index].$1;
        if (render) await frame(t, layer, '$w-read', folder: 'details');
        expect(restore, findsOneWidget);
        expect(t.getSize(restore).shortestSide, greaterThanOrEqualTo(44));
        expect(boxes.map((e) => e.top).toSet(), hasLength(1));
        await press(t, 'restore-$id-exposureCompensation');
        expect(restore, findsNothing);
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox());
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }
}
