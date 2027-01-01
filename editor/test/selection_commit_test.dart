// Dart · selection_commit_test.dart · Flutter · native picker and journal boundaries.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/editor_app.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/workspace/acquisition.dart';

import 'acquisition_test.dart' show ImportLab;
import 'fake_media_bridge.dart';
import 'qa/matrix.dart' show frame;
import 'qa/visual_windows.dart' show loadAssets;
import 'workspace_recovery_test.dart' show idFor;

final _capture =
    Platform.isWindows && Platform.environment.containsKey('EDITOR_QA_OUTPUT');

class _Slow extends ImportLab {
  Completer<void>? gate;
  final entered = Completer<void>();
  @override
  Future<void> saveEditorState(Map<String, Object?> state) async {
    if (gate != null) {
      if (!entered.isCompleted) entered.complete();
      await gate!.future;
    }
    await super.saveEditorState(state);
  }
}

BatchImport _items(
  int start,
  int count, {
  bool partial = false,
  bool canceled = false,
}) => BatchImport(
  List.generate(count, (i) => fixture(id: idFor(start + i))),
  partial ? ['Another item could not be read'] : [],
  canceled,
);

Future<EditorController> _start(ImportLab api) async {
  final c = EditorController(api);
  addTearDown(c.dispose);
  await c.initialize();
  return c;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  if (_capture) setUpAll(loadAssets);
  for (final count in [1, 50, 100]) {
    testWidgets(
      'the saved recipe and names survive a slow journal for $count',
      (t) async {
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = const Size(390, 844);
        addTearDown(t.view.reset);
        final profiles = await t.runAsync(loadCameraProfiles);
        final model = profiles!.firstWhere(
          (p) => p.id == 'apple-iphone-15-pro-max',
        );
        final b = _Slow()..replies.add(_items(400, count));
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
        await c.savePreset(
          'Studio',
          MetadataPatch(values: {'make': 'Apple', 'model': model.model}),
          recipe: ProfileRecipe(
            model.id,
            model.cameras.first.id,
            const RandomizationSettings(),
            overrides: MetadataPatch(values: {'software': 'Studio 2.0'}),
          ),
        );
        await c.changePreference('preset', c.presets.single.id);
        c.dismissMessage();
        await t.pumpAndSettle();
        b.gate = Completer<void>();
        final op = c.importBatch(photos: false);
        await t.pump();
        expect(b.entered.isCompleted, isTrue);
        // A native progress notification already scheduled a rebuild.
        await t.pump(const Duration(milliseconds: 80));
        await t.pump(const Duration(milliseconds: 250));
        final early = c.selected?.id;
        if (_capture) await frame(t, key, 'pending-$count', folder: 'commit');
        b.gate!.complete();
        await t.pumpAndSettle();
        await op;
        if (_capture) await frame(t, key, 'editor-$count', folder: 'commit');
        expect(find.text('Default preset · Studio'), findsOneWidget);
        expect(find.textContaining('couldn’t be applied'), findsNothing);
        expect(b.reservedOutputNames.keys, unorderedEquals(c.batchSelection));
        expect(c.batchSelection, hasLength(count));
        expect(early, isNull);
      },
    );
  }

  test(
    'after the picker confirms cancel cannot race a selection commit',
    () async {
      final b = _Slow()..replies.add(_items(210, 2));
      final c = await _start(b);
      b.gate = Completer<void>();
      final op = c.importBatch(photos: true);
      await b.entered.future;
      await c.cancel();
      b.gate!.complete();
      await op;
      expect(b.cancels, 0);
      expect(c.selected?.id, idFor(210));
      expect(c.batchSelection.toList(), b.editorState['selection']);
    },
  );

  for (final prior in [0, 1, 2]) {
    test(
      'storage refusal retains the existing $prior selection and offers reopen',
      () async {
        final b = ImportLab();
        final c = await _start(b);
        if (prior > 0) {
          b.replies.add(_items(10, prior));
          await c.importBatch(photos: true);
        }
        final selected = c.selected?.id;
        final batch = c.isBatchMode;
        final revision = c.batchEditorRevision;
        final ids = c.batchSelection.toList();
        b.stateSaveError = const FormatException('Storage unavailable.');
        b.replies.add(_items(30, 3));
        await c.importSelection(
          ImportSource.files,
          intent: const ImportIntent.history('earlier'),
        );
        expect(c.error, isNotNull);
        expect(c.selected?.id, selected);
        expect(c.batchSelection.toList(), ids);
        expect(c.isBatchMode, batch);
        expect(c.batchEditorRevision, revision);
        final ready = c.pendingImport!;
        expect(ready.ids, hasLength(3));
        expect(ready.intent?.run, 'earlier');
        expect(ready.summary, isNot(contains('0 couldn’t open')));
        b.stateSaveError = null;
        await c.openPrepared(ready);
        expect(c.batchSelection.toList(), ready.ids);
        expect(c.batchEditorRevision, revision + 1);
        expect(c.pendingImport, isNull);
        expect(c.error, isNull);
      },
    );
  }

  for (final end in ['success', 'partial', 'canceled', 'late', 'limit']) {
    test('repeated picks do not open more than 100 files · $end', () async {
      final b = ImportLab()..replies.add(_items(30, 99, partial: true));
      final c = await _start(b);
      await c.importSelection(
        ImportSource.files,
        intent: const ImportIntent.saved('studio'),
      );
      final original = c.pendingImport!;
      final result = _items(
        230,
        end == 'limit' ? 1 : 2,
        partial: end == 'partial',
        canceled: end == 'canceled',
      );
      if (end == 'late') {
        b.wait = Completer();
      } else {
        b.replies.add(result);
      }
      final op = c.importSelection(ImportSource.files, retry: original);
      if (end == 'late') {
        await c.cancel();
        b.wait!.complete(result);
      }
      await op;
      if (end == 'limit') {
        expect(c.batchSelection, hasLength(100));
        expect(c.pendingImport, isNull);
        return;
      }
      expect(c.selected, isNull);
      final review = c.pendingImport!;
      expect(review.ids, original.ids);
      expect(review.summary, contains('100'));
      expect(review.intent?.preset, 'studio');
      expect(c.sessions, hasLength(101));
      if (end == 'partial') {
        expect(review.errors, contains(result.errors.single));
      }
      await c.openPrepared(review);
      expect(c.batchSelection.toList(), original.ids);
    });
  }
}
