// Dart · stage_navigation_test.dart · Flutter iOS app · page transitions from a scrolled draft
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/editor_app.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';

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
  for (final index in [0, 1, 8, 10]) {
    testWidgets(
      'The proposal and new result start at the top after scrolling at ${displays[index].$1}',
      (t) async {
        final dark = index == 1 || index == 8;
        configure(
          t,
          displays[index],
          dark: dark,
          scale: index == 0 ? 1.8 : 1,
          reduce: false,
          bold: index == 0,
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
        await press(t, 'manualEditing');
        final w = displays[index].$1;
        Future<void> shot(String stage) async {
          if (render) await frame(t, layer, '$w-$stage', folder: 'stages');
        }

        Future<double> inspect(Finder anchor, String stage) async {
          final p = Scrollable.of(t.element(anchor)).position;
          final offset = p.pixels;
          await shot(stage);
          if (stage != 'result') {
            expect(p.maxScrollExtent, greaterThan(80));
            p.jumpTo(p.maxScrollExtent);
            await t.pumpAndSettle();
            expect(p.pixels, greaterThan(80));
          }
          return offset;
        }

        await inspect(find.byKey(const Key('manualEditing')), 'editing');
        await press(t, 'primaryeditAction');
        final review = await inspect(
          find.text('One new copy · original stays untouched'),
          'review',
        );
        await press(t, 'primaryreviewAction');
        expect(c.queueCompletedCount, 1, reason: c.error);
        final result = await inspect(find.text('Copy created').first, 'result');
        expect(t.takeException(), isNull);
        expect([review, result], [0, 0]);
        await t.pumpWidget(const SizedBox());
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }
}
