// Dart · project_switch_test.dart · Flutter · Settings across live drafts and recovery
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/editor_app.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_form.dart';
import 'package:metadata_editor/workspace/history_screen.dart';
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/workspace/batch_screen.dart';

import 'workspace_recovery_test.dart'
    show DurableLab, hashFor, idFor, patch, source;
import 'fake_media_bridge.dart';
import 'qa/matrix.dart' show configure, displays, frame;
import 'qa/visual_windows.dart' show prepareEditorAssets;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  late FakeMediaBridge b;
  late EditorController c;
  late GlobalKey root;
  final render =
      Platform.isWindows &&
      Platform.environment.containsKey('EDITOR_QA_OUTPUT');
  const third = '00000000-0000-4000-8000-000000000008';
  Future<void> launch(
    WidgetTester t, {
    int index = 2,
    bool dark = false,
    double scale = 1,
    List<QueueItem>? rows,
    bool second = true,
  }) async {
    configure(
      t,
      displays[index],
      dark: dark,
      scale: scale,
      bold: dark,
      reduce: false,
      index: index,
    );
    root = GlobalKey();
    b = FakeMediaBridge()
      ..sessions = [fixture(), if (second) fixture(id: nextOutputId)];
    if (rows != null) {
      b.editorState = {
        'schemaVersion': 1,
        'queue': [for (final row in rows) row.toMap()],
      };
    }
    c = EditorController(b);
    addTearDown(c.dispose);
    await t.pumpWidget(
      RepaintBoundary(
        key: root,
        child: MetadataEditorApp(controller: c),
      ),
    );
    await t.pumpAndSettle();
    expect(c.ready, isTrue);
  }

  Future<void> shot(WidgetTester t, String name) async {
    if (render) await frame(t, root, name, folder: 'projects');
    expect(t.takeException(), isNull);
  }

  Future<void> tap(WidgetTester t, String key) async {
    final target = find.byKey(Key(key));
    if (target.evaluate().isEmpty) {
      await t.scrollUntilVisible(
        target,
        130,
        scrollable: find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first,
        maxScrolls: 24,
      );
      await t.pumpAndSettle();
    }
    await Scrollable.ensureVisible(t.element(target), alignment: .47);
    await t.pumpAndSettle();
    expect(target.hitTestable(), findsOneWidget, reason: key);
    await t.tap(target);
    await t.pumpAndSettle();
  }

  Future<void> projects(WidgetTester t) async {
    await tap(t, 'openSettings');
    await tap(t, 'localProjectsRow');
  }

  Future<void> back(WidgetTester t) async {
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
  }

  testWidgets('duplicate imports keep file positions throughout a batch', (
    t,
  ) async {
    await launch(t, index: 3);
    c.batchSelection.addAll([sourceId, nextOutputId]);
    c.startBatchEditing();
    await t.pumpAndSettle();
    final missing = <String>[];
    Future<void> check(String stage) async {
      await shot(t, 'duplicates-$stage');
      for (final i in [1, 2]) {
        if (find.text('$i · controlled.heic').evaluate().isEmpty) {
          missing.add('$stage $i');
        }
      }
    }

    await tap(t, 'changeSources');
    await check('selection');
    await tap(t, 'applySelection');
    await tap(t, 'primaryeditAction');
    await check('review');
    await tap(t, 'reviewFile-$nextOutputId');
    await tap(t, 'editFile-$nextOutputId');
    if (find.text('2 · controlled.heic').evaluate().isEmpty) {
      missing.add('exception');
    }
    await shot(t, 'duplicates-custom');
    await back(t);
    await tap(t, 'primaryreviewAction');
    expect(find.text('Batch results'), findsOneWidget);
    await check('results');
    expect(b.processes, 2);
    expect(c.sessions.every((s) => s.displayName == 'controlled.heic'), isTrue);
    expect(
      c.sessions.map((s) => s.processing!.outputDisplayName).toSet(),
      hasLength(2),
    );
    final context = t.element(find.byType(MetadataForm));
    final nav = Navigator.of(context);
    final open = BatchScreen.open(context, c);
    await t.pumpAndSettle();
    await check('recovery');
    await back(t);
    await open;
    expect(c.activity.entries.single.files, hasLength(2));
    final details = nav.push(
      MaterialPageRoute<bool>(
        builder: (_) =>
            RunDetails(controller: c, id: c.activity.entries.single.id),
      ),
    );
    await t.pumpAndSettle();
    final list = find
        .descendant(
          of: find.byType(ListView),
          matching: find.byType(Scrollable),
        )
        .first;
    await t.scrollUntilVisible(
      find.text('Files'),
      220,
      scrollable: list,
      maxScrolls: 30,
    );
    await t.pumpAndSettle();
    await Scrollable.ensureVisible(
      t.element(find.text('Files').last),
      alignment: .16,
    );
    await t.pumpAndSettle();
    await check('history');
    await back(t);
    await details;
    expect(missing, isEmpty);
  });
  test(
    'case and ordinal lookalikes cannot alias a duplicate or a missing row',
    () {
      final f = fixture();
      MediaSession named(String id, String name) => MediaSession(
        id: id,
        displayName: name,
        origin: f.origin,
        createdAt: f.createdAt,
        inspection: f.inspection,
        notes: const [],
      );
      final a = named(sourceId, 'a.jpg');
      final b = named(nextOutputId, 'A.JPG');
      final lookup = projectLabels([a, null, b, named(third, '1 · a.jpg')]);
      expect(lookup, {
        sourceId: '1 · a.jpg',
        nextOutputId: '3 · A.JPG',
        third: '4 · 1 · a.jpg',
      });
      expect(
        projectLabels([a, b, named(third, 'safe.jpg')])[third],
        'safe.jpg',
      );
      expect(projectLabels([null, b])[nextOutputId], 'A.JPG');
    },
  );
  Future<void> edit(WidgetTester t) async {
    c.select(c.sessions.first);
    await t.pumpAndSettle();
    await tap(t, 'manualEditing');
    final advanced = find.text('Advanced metadata');
    await t.ensureVisible(advanced);
    await t.tap(advanced);
    await t.pumpAndSettle();
    await tap(t, 'modelMode');
    await t.tap(find.text('Set').last);
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('model')), 'Unfinished');
    await t.pumpAndSettle();
  }

  for (final (index, dark, scale) in [
    (0, true, 1.7),
    (3, false, 1.0),
    (10, true, 1.0),
  ]) {
    testWidgets(
      'same-name local projects retain distinct deletion targets $index',
      (t) async {
        await launch(t, index: index, dark: dark, scale: scale);
        await projects(t);
        await tap(t, 'deleteLocalProject_$nextOutputId');
        await shot(t, 'target-$index');
        final confirmed = find.descendant(
          of: find.byType(AlertDialog),
          matching: find.textContaining('2 · controlled.heic'),
        );
        final matched = confirmed.evaluate().length;
        await back(t);
        await shot(t, 'siblings-$index');
        expect(b.deletedIds, isEmpty);
        expect(matched, 1);
        expect(find.text('1 · controlled.heic'), findsOneWidget);
        expect(find.text('2 · controlled.heic'), findsOneWidget);
        expect(find.byTooltip('Delete 2 · controlled.heic'), findsOneWidget);
        await tap(t, 'deleteLocalProject_$nextOutputId');
        await t.tap(find.text('Delete project'));
        await t.pumpAndSettle();
        expect(b.deletedIds, [nextOutputId]);
        expect(c.sessions.single.id, sourceId);
        expect(c.sessions.single.displayName, 'controlled.heic');
        expect(find.byTooltip('Delete controlled.heic'), findsOneWidget);
        await tap(t, 'deleteLocalProject_$sourceId');
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.textContaining('controlled.heic'),
          ),
          findsOneWidget,
        );
        await back(t);
        expect(b.deletedIds, [nextOutputId]);
      },
    );
  }
  for (final (index, dark, scale) in [
    (0, true, 1.7),
    (3, false, 1.0),
    (10, true, 1.0),
  ]) {
    testWidgets('protects manual changes on local switch $index', (t) async {
      await launch(t, index: index, dark: dark, scale: scale);
      await edit(t);
      final state = t.state(find.byType(MetadataForm));
      await projects(t);
      await tap(t, 'localProject_$nextOutputId');
      await shot(t, 'switch-$index');
      expect(find.byKey(const Key('continueEditing')), findsOneWidget);
      expect(c.selected?.id, sourceId);
      await tap(t, 'continueEditing');
      expect(find.text('Local projects'), findsOneWidget);
      await back(t);
      await back(t);
      expect(t.state(find.byType(MetadataForm)), same(state));
      expect(
        t.widget<TextField>(find.byKey(const Key('model'))).controller!.text,
        'Unfinished',
      );
      await projects(t);
      await tap(t, 'localProject_$nextOutputId');
      await tap(t, 'discardDraft');
      expect(c.selected?.id, nextOutputId);
      expect(t.state(find.byType(MetadataForm)), isNot(same(state)));
      expect(b.processes, 0);
      await back(t);
      expect(c.selected, isNull);
      expect(find.byKey(const Key('selectMedia')), findsOneWidget);
    });
  }
  testWidgets(
    'same project retains the mounted draft and back goes through discard',
    (t) async {
      await launch(t);
      await edit(t);
      final state = t.state(find.byType(MetadataForm));
      await projects(t);
      await tap(t, 'localProject_$sourceId');
      expect(t.state(find.byType(MetadataForm)), same(state));
      await back(t);
      expect(find.text('Keep editing'), findsOneWidget);
      await back(t);
      expect(t.state(find.byType(MetadataForm)), same(state));
      await back(t);
      await tap(t, 'discardDraft');
      expect(c.selected, isNull);
    },
  );
  testWidgets('opening even the leading file would drop a batch selection', (
    t,
  ) async {
    await launch(t);
    c.batchSelection.addAll([sourceId, nextOutputId]);
    c.startBatchEditing();
    await t.pumpAndSettle();
    await tap(t, 'changeSources');
    await tap(t, 'include-$nextOutputId');
    await tap(t, 'applySelection');
    expect(find.text('1 selected'), findsOneWidget);
    await projects(t);
    await tap(t, 'localProject_$sourceId');
    await shot(t, 'batch-replace');
    expect(find.text('Discard edits'), findsOneWidget);
    await back(t);
    await back(t);
    await back(t);
    expect(c.isBatchMode, isTrue);
    expect(find.text('1 selected'), findsOneWidget);
    await projects(t);
    await tap(t, 'deleteLocalProject_$nextOutputId');
    await shot(t, 'batch-delete');
    expect(find.textContaining('unsaved'), findsOneWidget);
    await back(t);
    await tap(t, 'deleteLocalProject_$sourceId');
    await back(t);
    expect(c.sessions, hasLength(2));
    expect(b.deletedIds, isEmpty);
    await tap(t, 'localProject_$sourceId');
    await tap(t, 'discardDraft');
    expect(c.isBatchMode, isFalse);
    expect(c.selected?.id, sourceId);
    expect(c.batchSelection.difference({sourceId}), isEmpty);
  });
  QueueItem job(String id, String status) => QueueItem(
    id,
    MetadataPatch(values: {'make': 'Example'}),
    status: status,
    reservedName: 'IMG_4234.HEIC',
    sourceDigest: 'a' * 64,
  );
  testWidgets('a batch with only skipped rows has no unfinished shortcut', (
    t,
  ) async {
    await launch(t, rows: [job(third, 'skipped')]);
    expect(c.queue.single.stage, WorkStage.skipped);
    await projects(t);
    await shot(t, 'skipped');
    expect(find.byKey(const Key('resumeStoredBatch')), findsNothing);
    await back(t);
    await tap(t, 'activityRow');
    expect(find.text('History & storage'), findsOneWidget);
    expect(find.byKey(const Key('resumeActivity')), findsNothing);
  });
  testWidgets('reconnect missing-only work without replacing the open draft', (
    t,
  ) async {
    await launch(t, rows: [job(third, 'interrupted')]);
    expect(c.queue.single.canReconnect, isTrue);
    await edit(t);
    final state = t.state(find.byType(MetadataForm));
    await projects(t);
    await tap(t, 'resumeStoredBatch');
    await shot(t, 'missing');
    expect(find.byType(BatchScreen), findsOneWidget);
    expect(c.selected?.id, sourceId);
    expect(find.byKey(const Key('locate-$third')), findsOneWidget);
    await back(t);
    await back(t);
    await back(t);
    expect(t.state(find.byType(MetadataForm)), same(state));
    expect(c.queue.single.canReconnect, isTrue);
    expect(b.processes, 0);
  });
  testWidgets(
    'recovering another project in History preserves the live batch',
    (t) async {
      configure(
        t,
        displays[3],
        dark: false,
        scale: 1,
        reduce: false,
        bold: false,
        index: 0,
      );
      final lab = DurableLab(2)..importResult = source(7);
      final row = QueueItem(
        idFor(8),
        patch,
        sourceDigest: hashFor(7),
        reservedName: 'IMG_6245.HEIC',
      );
      lab.editorState = {
        'schemaVersion': 1,
        'queue': [row.toMap()],
      };
      c = EditorController(lab);
      addTearDown(c.dispose);
      root = GlobalKey();
      await t.pumpWidget(
        RepaintBoundary(
          key: root,
          child: MetadataEditorApp(controller: c),
        ),
      );
      await t.pumpAndSettle();
      c.batchSelection.addAll({idFor(1), idFor(2)});
      c.startBatchEditing();
      await t.pumpAndSettle();
      await tap(t, 'changeSources');
      await tap(t, 'include-${idFor(2)}');
      await tap(t, 'applySelection');
      expect(find.text('1 selected'), findsOneWidget);
      final state = t.state(find.byType(MetadataForm));
      await tap(t, 'openSettings');
      await tap(t, 'activityRow');
      await tap(t, 'resumeActivity');
      await tap(t, 'locate-${idFor(8)}');
      await t.tap(find.text('Files').last);
      await t.pumpAndSettle();
      expect(c.error, isNull);
      expect(c.queue.single.sessionId, idFor(7));
      await back(t);
      await back(t);
      await back(t);
      await shot(t, 'history-draft');
      expect(c.batchSelection, {idFor(1), idFor(2)});
      expect(t.state(find.byType(MetadataForm)), same(state));
      expect(find.text('1 selected'), findsOneWidget);
      expect(c.queue.single.canResume, isTrue);
      expect(lab.calls, isEmpty);
      expect((lab.editorState['selection'] as List).toSet(), c.batchSelection);
    },
  );
  testWidgets('closing an untouched file needs no extra confirmation', (
    t,
  ) async {
    await launch(t);
    c.select(c.sessions.first);
    await t.pumpAndSettle();
    await projects(t);
    await tap(t, 'localProject_$nextOutputId');
    expect(c.selected?.id, nextOutputId);
    expect(find.byType(AlertDialog), findsNothing);
    expect(b.processes, 0);
  });
}
