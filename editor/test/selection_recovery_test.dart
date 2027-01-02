// Dart · selection_recovery_test.dart · Flutter · replace or restore a source without discarding a draft
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/editor_app.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_bridge.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_form.dart';

import 'fake_media_bridge.dart';
import 'qa/filename_layout.dart' show checkExtension;
import 'qa/matrix.dart' show frame;
import 'qa/visual_windows.dart' show prepareEditorAssets;

class _Chooser extends FakeMediaBridge {
  final requests = <bool>[];
  BatchImport? simulate;
  @override
  Future<BatchImport> importBatch({required bool photos}) async {
    requests.add(photos);
    if (simulate case final reply?) {
      sessions = [...reply.sessions, ...sessions];
      return reply;
    }
    return super.importBatch(photos: photos);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  final art =
      Platform.isWindows &&
      Platform.environment.containsKey('EDITOR_QA_OUTPUT');
  late GlobalKey root;
  late _Chooser api;
  late EditorController c;
  Finder by(String k) => find.byKey(Key(k));
  Future<void> snap(WidgetTester t, String name) async {
    if (art) await frame(t, root, name, folder: 'selection');
    expect(t.takeException(), isNull);
  }

  Future<void> touch(WidgetTester t, Finder f) async {
    if (f.evaluate().isEmpty &&
        find.byType(CheckboxListTile).evaluate().isNotEmpty) {
      await t.scrollUntilVisible(
        f,
        160,
        scrollable: find
            .descendant(
              of: find.byType(CustomScrollView),
              matching: find.byType(Scrollable),
            )
            .first,
        maxScrolls: 12,
      );
      await t.pumpAndSettle();
    }
    expect(f, findsOneWidget);
    if (f.hitTestable().evaluate().isEmpty) {
      await Scrollable.ensureVisible(t.element(f), alignment: .45);
      await t.pumpAndSettle();
    }
    expect(f.hitTestable(), findsOneWidget);
    await t.tap(f);
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, String k) => touch(t, by(k));
  Future<void> launch(
    WidgetTester t,
    int w, {
    bool batch = false,
    bool large = false,
    bool film = false,
  }) async {
    t.view.physicalSize = Size(w.toDouble(), w == 320 ? 568 : 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    t.platformDispatcher.textScaleFactorTestValue = large ? 1.9 : 1;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    root = GlobalKey();
    api = _Chooser()
      ..batchImportResult = [
        fixture(kind: film ? MediaKind.mp4 : MediaKind.heic),
        if (batch) fixture(id: nextOutputId, kind: MediaKind.png),
      ];
    c = EditorController(api);
    addTearDown(c.dispose);
    await t.pumpWidget(
      RepaintBoundary(
        key: root,
        child: MetadataEditorApp(controller: c),
      ),
    );
    await t.pumpAndSettle();
    await tap(t, 'selectMedia');
    await tap(t, 'importFiles');
    api.batchImportResult = null;
    api.importResult = null;
    api.requests.clear();
    expect(c.selected?.id, sourceId);
    expect(c.isBatchMode, batch);
    expect(c.error, isNull);
  }

  for (final mode in ['openPrepared', 'retryAcquisition']) {
    testWidgets('Check edits made after a partial import before $mode', (
      t,
    ) async {
      await launch(t, 390);
      api.simulate = BatchImport(
        [fixture(id: nextOutputId, kind: MediaKind.mov)],
        ['Unsupported file'],
        false,
      );
      await tap(t, 'changeSources');
      await touch(t, find.text('Choose from Files'));
      final pending = c.pendingImport!;
      await tap(t, 'randomizationSummary');
      await tap(t, 'rollAll');
      await tap(t, 'useGenerator');
      final pendingDraft = t.state(find.byType(MetadataForm));
      api.simulate = null;
      for (final yes in [false, true]) {
        await tap(t, 'incompleteImport');
        await tap(t, mode);
        await snap(t, 'pending-$mode');
        if (!yes) {
          expect(c.pendingImport, same(pending));
          expect(c.selected?.id, sourceId);
          expect(api.requests, [false]);
        }
        await touch(t, find.text(yes ? 'Continue' : 'Keep editing'));
        if (!yes || mode == 'retryAcquisition') {
          expect(t.state(find.byType(MetadataForm)), same(pendingDraft));
          expect(t.widget<IconButton>(by('undoEdit')).onPressed, isNotNull);
          expect(c.pendingImport, same(pending));
        } else {
          expect(c.selected?.id, nextOutputId);
          expect(c.pendingImport, isNull);
        }
      }
      expect(
        api.requests,
        mode == 'retryAcquisition' ? [false, false] : [false],
      );
      expect(api.processes, 0);
    });
  }
  for (final size in [320, 390]) {
    testWidgets(
      'Editing a selection with keyboard at $size does not lose access to results',
      (t) async {
        await launch(t, size, batch: true, large: size == 320);
        await tap(t, 'changeSources');
        await t.enterText(find.byType(TextField), 'png');
        t.view.viewInsets = const FakeViewPadding(bottom: 300);
        await t.pumpAndSettle();
        await snap(t, '$size-search');
        await tap(t, 'include-$nextOutputId');
        await t.enterText(find.byType(TextField), 'never');
        await t.pumpAndSettle();
        t.view.viewInsets = const FakeViewPadding();
        await t.pumpAndSettle();
        await snap(t, '$size-empty');
        expect(find.text('No matching files'), findsOneWidget);
        await tap(t, 'applySelection');
        expect(find.text('1 selected'), findsOneWidget);
      },
    );
  }
  testWidgets('Deselect matches preserves files outside the filtered list', (
    t,
  ) async {
    await launch(t, 390, batch: true);
    await tap(t, 'changeSources');
    await t.enterText(find.byType(TextField), ' png ');
    await t.pumpAndSettle();
    await touch(t, find.text('Deselect matches'));
    expect(find.text('Use 1 file'), findsOneWidget);
    await t.enterText(find.byType(TextField), '');
    await t.pumpAndSettle();
    expect(
      t.widget<CheckboxListTile>(by('include-$nextOutputId')).value,
      isFalse,
    );
    expect(t.widget<CheckboxListTile>(by('include-$sourceId')).value, isTrue);
    await touch(t, find.byTooltip('Back').last);
    expect(find.text('2 selected'), findsOneWidget);
    expect(api.processes, 0);
  });
  for (final w in [320, 390]) {
    testWidgets(
      'Batch can bring a second file back at $w after deselecting it',
      (t) async {
        await launch(t, w, batch: true, large: w == 320);
        await tap(t, 'changeSources');
        await snap(t, '$w-all');
        checkExtension(t, 'controlled.heic');
        await tap(t, 'include-$nextOutputId');
        await tap(t, 'applySelection');
        await snap(t, '$w-reduced');
        expect(find.text('1 selected'), findsOneWidget);
        expect(find.textContaining('1 filenames'), findsNothing);
        await tap(t, 'changeSources');
        await snap(t, '$w-choose');
        await tap(t, 'include-$nextOutputId');
        await tap(t, 'applySelection');
        expect(find.text('2 selected'), findsOneWidget);
        expect(api.requests, isEmpty);
        await snap(t, '$w-restored');
      },
    );
    testWidgets(
      'Single file picker can cancel or replace at $w without touching history',
      (t) async {
        await launch(t, w, large: w == 320, film: w == 390);
        final original = t.state(find.byType(MetadataForm));
        final name = api.reservedOutputNames[sourceId];
        await snap(t, '$w-single');
        await tap(t, 'changeSources');
        await snap(t, '$w-options');
        await touch(t, find.text('Choose from Photos'));
        expect(api.requests, [true]);
        expect(c.selected!.id, sourceId);
        expect(t.state(find.byType(MetadataForm)), same(original));
        expect(api.reservedOutputNames[sourceId], name);
        api.importResult = fixture(kind: MediaKind.png, id: nextOutputId);
        await tap(t, 'changeSources');
        await touch(t, find.text('Choose from Files'));
        expect(api.requests, [true, false]);
        expect(c.selected!.id, nextOutputId);
        expect(c.sessions.map((s) => s.id), [nextOutputId, sourceId]);
        expect(api.deletedIds, isEmpty);
        expect(t.state(find.byType(MetadataForm)), isNot(same(original)));
        await snap(t, '$w-replaced');
      },
    );
    testWidgets(
      'Protect unsaved changes before replacement at $w and on cancellation',
      (t) async {
        await launch(t, w, large: w == 320);
        await tap(t, 'randomizationSummary');
        await tap(t, 'rollAll');
        await tap(t, 'useGenerator');
        expect(t.widget<IconButton>(by('undoEdit')).onPressed, isNotNull);
        final original = t.state(find.byType(MetadataForm));
        final names = Map.of(api.reservedOutputNames);
        for (final action in ['Keep editing', 'Choose files']) {
          await tap(t, 'changeSources');
          await touch(t, find.text('Choose from Photos'));
          if (action == 'Keep editing') await snap(t, '$w-confirm');
          await touch(t, find.text(action));
          expect(api.requests, action == 'Keep editing' ? [] : [true]);
          expect(t.state(find.byType(MetadataForm)), same(original));
          expect(api.reservedOutputNames, names);
          expect(t.widget<IconButton>(by('undoEdit')).onPressed, isNotNull);
        }
        await tap(t, 'undoEdit');
        expect(t.widget<IconButton>(by('redoEdit')).onPressed, isNotNull);
        await tap(t, 'redoEdit');
        expect(api.processes, 0);
      },
    );
  }
  testWidgets(
    'Partial replacement stays pending until the prepared copy is explicitly chosen',
    (t) async {
      await launch(t, 390);
      api.simulate = BatchImport(
        [fixture(id: nextOutputId, kind: MediaKind.mov)],
        ['Unsupported file'],
        false,
      );
      await tap(t, 'changeSources');
      await touch(t, find.text('Choose from Files'));
      expect(c.selected!.id, sourceId);
      expect(c.pendingImport!.ids, [nextOutputId]);
      await snap(t, 'partial');
      await tap(t, 'incompleteImport');
      await snap(t, 'partial-choose');
      await touch(t, find.text('Continue with 1'));
      expect(c.selected?.id, nextOutputId);
      expect(c.pendingImport, isNull);
      expect(api.processes, 0);
      expect(api.deletedIds, isEmpty);
    },
  );
}
