// Dart · task_feedback_test.dart · Flutter iOS app · visible state matches active work
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/editor_app.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/workspace/import_feedback.dart';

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
    'Preset and skipped job operations never say a media copy is being removed',
    () async {
      final b = lab.DurableLab(2);
      final c = await lab.open(b);
      final events = <String>[];
      c.addListener(() {
        if (c.busy) events.add(c.progressLabel);
      });
      await c.savePreset('Trial', lab.patch);
      await c.changePreset(c.presets.single.revised(name: 'Latest'));
      await c.deletePreset(c.presets.single);
      await c.resetPresets();
      expect(c.error, isNull);
      b.reject.add(lab.idFor(2));
      await c.processBatch(lab.plan(b));
      await c.skipRemaining();
      expect(c.queueCompletedCount, 1);
      expect(events, isNotEmpty);
      expect(events, isNot(contains('Removing app-owned copies…')));
      expect(events, contains('Saving presets…'));
      expect(events, contains('Updating batch…'));
    },
  );
  test('Progress counts attempted files separately from saved files and resets on retry', () async {
    final b = lab.DurableLab(5)..reject.addAll([lab.idFor(1), lab.idFor(3)]);
    final c = await lab.open(b);
    await c.changePreference('pauseOnError', false);
    final fractions = <double?>[], labels = <String>[];
    c.addListener(() {
      if (c.queueRunningCount == 1 &&
          c.operation == EditorOperation.processing) {
        fractions.add(c.progressFraction);
        labels.add(c.progressLabel);
      }
    });
    await c.processBatch(lab.plan(b));
    expect(c.queueCompletedCount, 3);
    expect(c.queueFailedCount, 2);
    expect(fractions, [0, .2, .4, .6, .8]);
    expect(labels, List.generate(5, (i) => 'Processing file ${i + 1} of 5…'));
    expect(c.progressFraction, isNull);
    b.reject.clear();
    fractions.clear();
    labels.clear();
    await c.retryFailures();
    expect(fractions, [0, .5]);
    expect(labels, ['Processing file 1 of 2…', 'Processing file 2 of 2…']);
    expect(c.queueCompletedCount, 5);
    expect(c.progressLabel, isEmpty);
  });
  for (final index in [0, 1, 8, 10]) {
    testWidgets(
      'Batch review stays readable while writing at ${displays[index].$1}',
      (t) async {
        final dark = index.isEven;
        configure(
          t,
          displays[index],
          dark: dark,
          scale: index == 0 ? 2 : 1.0,
          reduce: dark,
          bold: dark,
          index: index,
        );
        final b = JsonJournal(0, MediaKind.png)
          ..batchImportResult = List.generate(
            5,
            (i) => lab.source(i + 1, null, MediaKind.png),
          )
          ..metadataLease = Completer<void>();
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
        await press(t, 'browseFiles');
        await press(t, 'primaryeditAction');
        final start = find.byKey(const Key('primaryreviewAction'));
        await t.ensureVisible(start);
        await t.pumpAndSettle();
        await t.tap(start);
        await t.pump();
        await t.pump(const Duration(milliseconds: 520));
        await t.pump();
        expect(b.calls, hasLength(1), reason: c.error);
        final label = c.progressLabel;
        final indicator = find.descendant(
          of: find.byType(TransferProgress),
          matching: find.byType(LinearProgressIndicator),
        );
        final unfinished = find
            .text('Review unfinished files')
            .evaluate()
            .isNotEmpty;
        final value = t.widget<LinearProgressIndicator>(indicator).value;
        final width = displays[index].$1;
        if (render) await frame(t, key, '$width-run', folder: 'feedback');
        c.pauseAfterCurrent();
        await t.pump();
        final pause = c.progressLabel;
        if (render) await frame(t, key, '$width-pause', folder: 'feedback');
        b.metadataLease!.complete();
        await t.pumpAndSettle();
        expect(c.queueWaitingCount, 4);
        expect(c.queueCompletedCount, 1);
        expect(t.takeException(), isNull);
        expect(label, 'Processing file 1 of 5…');
        expect(value, 0);
        expect(unfinished, isFalse);
        expect(pause, 'Pausing after this file…');
        await t.pumpWidget(const SizedBox());
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }
}
