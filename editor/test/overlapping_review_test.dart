// Dart · overlapping_review_test.dart · Flutter · disjoint and overlapping recovery while drafting
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/editor_app.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/metadata_form.dart';
import 'package:metadata_editor/workspace/batch_screen.dart';

import 'qa/matrix.dart' show configure, displays, frame, press;
import 'qa/visual_windows.dart' show prepareEditorAssets;
import 'workspace_recovery_test.dart' as lab;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  for (final index in [0, 3]) {
    testWidgets('One remaining copy stays singular through review $index', (
      t,
    ) async {
      configure(
        t,
        displays[index],
        dark: index == 3,
        scale: index == 0 ? 1.4 : 1,
        reduce: index == 0,
        bold: index == 0,
        index: index,
      );
      final b = lab.DurableLab(2);
      final c = EditorController(b);
      addTearDown(c.dispose);
      final key = GlobalKey();
      await t.pumpWidget(
        RepaintBoundary(
          key: key,
          child: MetadataEditorApp(controller: c),
        ),
      );
      await t.pumpAndSettle();
      c.batchSelection.addAll(c.sessions.map((s) => s.id));
      c.startBatchEditing();
      await t.pumpAndSettle();
      await press(t, 'changeSources');
      await press(t, 'include-${lab.idFor(2)}');
      await press(t, 'applySelection');
      await press(t, 'primaryeditAction');
      if (Platform.isWindows &&
          Platform.environment.containsKey('EDITOR_QA_OUTPUT')) {
        await frame(t, key, 'one-copy-$index', folder: 'interleave');
      }
      expect(find.text('Create 1 copy'), findsOneWidget);
      await press(t, 'primaryreviewAction');
      expect(b.calls, [lab.idFor(1)]);
      expect(c.queue.single.matches(c.sessions.first), isTrue);
      expect(t.takeException(), isNull);
    });
    for (final path in ['stay', 'early', 'back', 'other']) {
      testWidgets('Retry while a second review is open $path $index', (
        t,
      ) async {
        configure(
          t,
          displays[index],
          dark: index == 3,
          scale: index == 0 ? 1.4 : 1,
          reduce: index == 0,
          bold: index == 0,
          index: index,
        );
        final b = lab.DurableLab(2);
        final c = EditorController(b);
        addTearDown(c.dispose);
        final layer = GlobalKey();
        Future<void> snap(String label) async {
          if (Platform.isWindows &&
              Platform.environment.containsKey('EDITOR_QA_OUTPUT')) {
            await frame(
              t,
              layer,
              'draft-$path-$index-$label',
              folder: 'interleave',
            );
          }
          expect(t.takeException(), isNull);
        }

        await t.pumpWidget(
          RepaintBoundary(
            key: layer,
            child: MetadataEditorApp(controller: c),
          ),
        );
        await t.pumpAndSettle();
        expect(c.ready, isTrue);
        final broken = lab.idFor(1);
        b.reject.add(broken);
        await c.processBatch({broken: lab.patch});
        await t.pumpAndSettle();
        expect(c.queueFailedCount, 1, reason: c.error);
        final oldName = c.queue.single.reservedName!;
        final active = path == 'other' ? lab.idFor(2) : broken;
        c.select(c.sessions.singleWhere((s) => s.id == active));
        await t.pumpAndSettle();
        expect(find.byType(MetadataForm), findsOneWidget);
        await press(t, 'primaryeditAction');
        final planned = b.reservedOutputNames[active]!;
        expect(planned == oldName, path != 'other');
        await snap('review');
        await press(t, 'primaryreviewAction');
        expect(find.byType(BatchScreen), findsOneWidget);
        b.reject.clear();
        if (path == 'back') {
          await t.pageBack();
          await t.pumpAndSettle();
          expect(find.text('Review unfinished files'), findsOneWidget);
          expect(b.calls, [broken]);
          await press(t, 'primaryreviewAction');
        }
        if (path == 'early') {
          b.metadataLease = Completer<void>();
          await t.tap(find.byKey(const Key('retryFailures')));
          await t.pump(const Duration(milliseconds: 420));
          expect(c.busy, isTrue);
          await t.pageBack();
          await t.pump(const Duration(milliseconds: 555));
          b.metadataLease!.complete();
          await t.pumpAndSettle();
        } else {
          await press(t, 'retryFailures');
        }
        if (find.byType(BatchScreen).evaluate().isNotEmpty) {
          await t.pageBack();
          await t.pumpAndSettle();
        }
        expect(c.queueCompletedCount, 1, reason: c.error);
        expect(c.queue.single.reservedName, oldName);
        expect(b.calls, [broken, broken]);
        await snap('returned');
        if (path == 'other') {
          expect(find.text(EditorController.copyReadyNotice), findsNothing);
          expect(
            find.text(
              'Previous edit finished. Your current draft is unchanged.',
            ),
            findsOneWidget,
          );
        }
        if (path != 'other') {
          expect(
            find.textContaining('Review the new filename'),
            findsOneWidget,
          );
          expect(find.byKey(const Key('primaryreviewAction')), findsNothing);
          await press(t, path == 'stay' ? 'primaryeditAction' : 'processCopy');
          await snap('renewed');
          expect(b.calls, [broken, broken]);
          expect(find.byKey(const Key('primaryreviewAction')), findsOneWidget);
        }
        final next = b.reservedOutputNames[active]!;
        expect(next, isNot(oldName));
        if (path == 'other') expect(next, planned);
        expect(find.textContaining(next), findsWidgets);
        await press(t, 'primaryreviewAction');
        expect(c.queueCompletedCount, 1, reason: c.error);
        expect(c.queue.single.reservedName, next);
        expect(b.calls, [broken, broken, active]);
        expect(c.selected!.processing!.outputDisplayName, next);
        await snap('done');
      });
    }
  }
}
