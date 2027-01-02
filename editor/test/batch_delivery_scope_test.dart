// Dart · batch_delivery_scope_test.dart · Flutter · result list and handoff scope
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/components/controls.dart';
import 'package:metadata_editor/editor_app.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/metadata_form.dart';
import 'package:metadata_editor/media_models.dart';

import 'qa/matrix.dart' show configure, displays, frame, press;
import 'qa/visual_windows.dart' show prepareEditorAssets;
import 'qa/precision_recovery.dart';
import 'recovered_delivery_test.dart' show RestoredDelivery, recovered;
import 'workspace_recovery_test.dart' as lab;

class _Captures extends JsonJournal {
  _Captures(int count) : super(count, MediaKind.png);
  final callsToFiles = <List<String>>[];
  @override
  Future<bool> exportBatch(List<Map<String, Object?>> items) async {
    callsToFiles.add(items.map((r) => r['sessionId'] as String).toList());
    return true;
  }

  @override
  Future<bool> exportFiles(
    String sessionId,
    String processingId,
    bool acknowledgeIncomplete,
  ) async {
    callsToFiles.add([sessionId]);
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  final render =
      Platform.isWindows &&
      Platform.environment.containsKey('EDITOR_QA_OUTPUT');
  Future<void> mount(
    WidgetTester t,
    EditorController c,
    GlobalKey key, {
    bool batch = true,
  }) async {
    await t.pumpWidget(
      RepaintBoundary(
        key: key,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.lightTheme(),
          darkTheme: AppTheme.darkTheme(),
          home: Scaffold(
            body: SafeArea(
              child: MetadataForm(
                controller: c,
                session: c.selected!,
                batch: batch,
                fillAvailableSpace: true,
              ),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(find.text(batch ? 'Batch results' : 'Saved copy'), findsOneWidget);
  }

  Future<(RestoredDelivery, EditorController)> resume(
    WidgetTester t,
    GlobalKey key, {
    bool mixed = false,
    int index = 3,
  }) async {
    configure(
      t,
      displays[index],
      dark: index != 1,
      scale: index == 0 ? 1.8 : 1,
      reduce: true,
      bold: index == 0,
      index: index,
    );
    final b = RestoredDelivery(3);
    // Cold results have a persisted report, but no current read of the media.
    // Keep a third edit unfinished so the actual Settings action is available.
    b.sessions = [
      recovered(1, cold: true, incomplete: true),
      recovered(2, cold: true),
      lab.source(3),
    ];
    final rows = b.editorState['queue'] as List;
    rows.last = QueueItem(
      lab.idFor(3),
      lab.patch,
      status: 'failed',
      attempt: 1,
      sourceDigest: lab.hashFor(3),
      planId: lab.idFor(503),
      reservedName: 'IMG_1003.HEIC',
      message: 'Retry this edit.',
    ).toMap();
    final c = await lab.open(b);
    expect(c.hasWorkToResume, isTrue);
    expect(c.completedCopies, hasLength(2));
    expect(b.checks, isEmpty);
    if (mixed) {
      b.limited = 1;
      await c.checkRecoveredCopies([c.sessions.first]);
      expect(c.error, isNull);
      expect(c.sessions.first.processing!.needsRecheck, isFalse);
    }
    c.resumeStoredBatch();
    await mount(t, c, key);
    return (b, c);
  }

  testWidgets('Recovered results check a single copy before offering export', (
    t,
  ) async {
    final key = GlobalKey();
    configure(
      t,
      displays[1],
      dark: true,
      scale: 1,
      reduce: true,
      bold: false,
      index: 1,
    );
    final b = RestoredDelivery(1)..limited = 1;
    final c = await lab.open(b);
    c.select(c.sessions.single);
    await mount(t, c, key, batch: false);
    if (render) await frame(t, key, 'single', folder: 'scope');
    expect(find.text('Check copy'), findsOneWidget);
    expect(find.byKey(const Key('acknowledge')), findsNothing);
    expect(b.checks, isEmpty);
    await press(t, 'exportFiles');
    await press(t, 'deliverSelection');
    expect(c.error, isNull);
    expect(b.checks, [lab.idFor(1)]);
    expect(b.requested, isEmpty);
    await t.pageBack();
    await t.pumpAndSettle();
    expect(find.text('Check copy'), findsNothing);
    final ack = find.byKey(const Key('acknowledge'));
    expect(t.widget<CheckboxListTile>(ack).value, isFalse);
    expect(
      t.widget<FilledButton>(find.byKey(const Key('exportFiles'))).onPressed,
      isNull,
    );
    await press(t, 'acknowledge');
    expect(c.canExport, isTrue);
    expect(b.requested, isEmpty);
  });

  testWidgets('Recovered results ignore consent from a retired single report', (
    t,
  ) async {
    final key = GlobalKey();
    final b = RestoredDelivery(1)..limited = 1;
    final c = await lab.open(b);
    await c.checkRecoveredCopies([c.sessions.single]);
    expect(c.sessions.single.processing!.integrity.needsAcknowledgment, isTrue);
    c.select(c.sessions.single);
    await mount(t, c, key, batch: false);
    final ack = find.byKey(const Key('acknowledge'));
    final old = t.widget<CheckboxListTile>(ack).onChanged!;
    final before = c.selected!.processing!;
    b.warning = 'Additional tag unavailable.';
    b.sessions = [recovered(1, cold: true)];
    await c.initialize();
    await c.checkRecoveredCopies([c.sessions.single]);
    c.select(c.sessions.single);
    await t.pumpAndSettle();
    expect(c.selected!.processing!.id, before.id);
    expect(c.selected!.processing!.integrity.limitations, [b.warning]);
    expect(before.integrity.limitations, isNot(contains(b.warning)));
    old(true);
    await t.pumpAndSettle();
    expect(c.acknowledged, isFalse);
    expect(c.canExport, isFalse);
    expect(b.requested, isEmpty);
    await press(t, 'acknowledge');
    expect(c.canExport, isTrue);
  });

  testWidgets(
    'Reopen 50 files through Settings without saving or losing progress',
    (t) async {
      configure(
        t,
        displays[3],
        dark: false,
        scale: 1,
        reduce: false,
        bold: false,
        index: 3,
      );
      final key = GlobalKey();
      final b = RestoredDelivery(4, running: 4)..limited = 4;
      for (var i = 5; i <= 50; i++) {
        b.sessions.add(lab.source(i));
        (b.editorState['queue'] as List).add(
          QueueItem(
            lab.idFor(i),
            lab.patch,
            sourceDigest: lab.hashFor(i),
            planId: lab.idFor(500 + i),
            reservedName: 'IMG_${1000 + i}.HEIC',
          ).toMap(),
        );
      }
      final c = EditorController(b);
      addTearDown(c.dispose);
      await t.pumpWidget(
        RepaintBoundary(
          key: key,
          child: MetadataEditorApp(controller: c),
        ),
      );
      await t.pumpAndSettle();
      expect(c.error, isNull);
      expect(c.queueWaitingCount, 46);
      expect(c.queueCompletedCount, 4);
      expect(b.checks, [lab.idFor(4)]);
      await press(t, 'openSettings');
      await press(t, 'localProjectsRow');
      if (render) await frame(t, key, 'projects-resume', folder: 'scope');
      expect(
        find.byKey(const Key('resumeStoredBatch')).hitTestable(),
        findsOneWidget,
      );
      await press(t, 'resumeStoredBatch');
      if (render) await frame(t, key, 'restart', folder: 'scope');
      expect(find.text('Check copies'), findsOneWidget);
      expect(find.textContaining('Check before saving'), findsWidgets);
      expect(
        c.completedCopies.where((s) => s.processing!.needsRecheck),
        hasLength(3),
      );
      expect(
        t
            .widget<FilledButton>(
              find.byKey(const Key('exportReadyBatchCopies')),
            )
            .onPressed,
        isNotNull,
      );
      await press(t, 'exportReadyBatchCopies');
      expect(find.text('Check selected copies'), findsOneWidget);
      b.limited = 2;
      await press(t, 'deliverSelection');
      expect(c.error, isNull);
      if (render) await frame(t, key, 'rechecked', folder: 'scope');
      expect(
        t
            .widget<MainAction>(find.byKey(const Key('deliverSelection')))
            .onPressed,
        isNull,
      );
      expect(c.receipts, isEmpty);
      expect(
        c.completedCopies.every((s) => !s.processing!.needsRecheck),
        isTrue,
      );
      expect(b.checks, [4, 1, 2, 3].map(lab.idFor));
      expect(b.requested, isEmpty);
      await t.pageBack();
      await t.pumpAndSettle();
      expect(find.text('Check copies'), findsNothing);
      expect(
        t
            .widget<CheckboxListTile>(
              find.byKey(const Key('acknowledgeBatchExport')),
            )
            .value,
        isFalse,
      );
      await press(t, 'backToHome');
      await press(t, 'resumeHome');
      expect(find.byKey(const Key('resumeWaiting')), findsOneWidget);
      expect(c.queueWaitingCount, 46);
      expect(c.queueCompletedCount, 4);
      expect(b.calls, isEmpty);
      expect(b.requested, isEmpty);
      expect(t.takeException(), isNull);
    },
  );

  for (final index in [0, 1, 3]) {
    testWidgets('Recovered results withhold stale checks at display $index', (
      t,
    ) async {
      final key = GlobalKey();
      final (b, c) = await resume(t, key, index: index);
      if (render) await frame(t, key, 'cold-$index', folder: 'scope');
      final last = find.textContaining('IMG_1002.HEIC');
      await Scrollable.ensureVisible(t.element(last), alignment: .55);
      await t.pumpAndSettle();
      if (render) await frame(t, key, 'cold-$index-row', folder: 'scope');
      expect(find.textContaining('Verification passed'), findsNothing);
      expect(find.textContaining('Verification limited'), findsNothing);
      expect(find.textContaining('Check before saving'), findsNWidgets(2));
      expect(find.byKey(const Key('acknowledgeBatchExport')), findsNothing);
      expect(find.byKey(const Key('batchVerificationNotice')), findsNothing);
      expect(
        find.byKey(Key('batchIntegrityDetails-${lab.idFor(201)}')),
        findsNothing,
      );
      expect(find.byKey(Key('compare-${lab.idFor(202)}')), findsNothing);
      expect(b.checks, isEmpty);
      expect(find.text('Check copies'), findsOneWidget);
      await press(t, 'exportReadyBatchCopies');
      expect(find.text('Check selected copies'), findsOneWidget);
      b.limited = 2;
      await press(t, 'deliverSelection');
      expect(c.error, isNull);
      expect(b.checks, [lab.idFor(1), lab.idFor(2)]);
      expect(b.requested, isEmpty);
      await t.pageBack();
      await t.pumpAndSettle();
      await Scrollable.ensureVisible(t.element(last), alignment: .5);
      await t.pumpAndSettle();
      if (render) await frame(t, key, 'checked-$index-row', folder: 'scope');
      expect(find.textContaining('Verification passed'), findsOneWidget);
      expect(find.textContaining('Verification limited'), findsOneWidget);
      expect(
        find.byKey(Key('batchIntegrityDetails-${lab.idFor(201)}')),
        findsOneWidget,
      );
      expect(find.byKey(Key('compare-${lab.idFor(202)}')), findsOneWidget);
      expect(
        t
            .widget<CheckboxListTile>(
              find.byKey(const Key('acknowledgeBatchExport')),
            )
            .value,
        isFalse,
      );
      expect(b.requested, isEmpty);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets(
    'A new warning on the same output clears earlier batch acceptance',
    (t) async {
      final key = GlobalKey();
      final (b, c) = await resume(t, key, mixed: true);
      final ack = find.byKey(const Key('acknowledgeBatchExport'));
      final apply = t.widget<CheckboxListTile>(ack).onChanged!;
      await press(t, 'acknowledgeBatchExport');
      expect(t.widget<CheckboxListTile>(ack).value, isTrue);
      await press(t, 'exportReadyBatchCopies');
      b.limited = 2;
      await press(t, 'deliverSelection');
      expect(c.error, isNull);
      expect(b.checks, [lab.idFor(1), lab.idFor(2)]);
      expect(b.requested, isEmpty);
      await t.pageBack();
      await t.pumpAndSettle();
      await Scrollable.ensureVisible(t.element(ack), alignment: .5);
      await t.pumpAndSettle();
      if (render) await frame(t, key, 'changed', folder: 'scope');
      expect(t.widget<CheckboxListTile>(ack).value, isFalse);
      apply(true);
      await t.pumpAndSettle();
      expect(t.widget<CheckboxListTile>(ack).value, isFalse);
      expect(
        t
            .widget<FilledButton>(
              find.byKey(const Key('exportReadyBatchCopies')),
            )
            .onPressed,
        isNull,
      );
      expect(find.textContaining('Limitations accepted.'), findsNothing);
      await press(t, 'saveOptions');
      expect(
        t
            .widget<MainAction>(find.byKey(const Key('deliverSelection')))
            .onPressed,
        isNull,
      );
      for (final i in [201, 202]) {
        await press(t, 'acceptOutput_${lab.idFor(i)}');
      }
      await press(t, 'deliverSelection');
      if (find.byKey(const Key('confirmDelivery')).evaluate().isNotEmpty) {
        await press(t, 'confirmDelivery');
      }
      expect(b.requested, hasLength(1));
      expect(b.sent.map((e) => e['processingId']), [
        lab.idFor(201),
        lab.idFor(202),
      ]);
      expect(b.sent.every((e) => e['acknowledgeIncomplete'] == true), isTrue);
      expect(t.takeException(), isNull);
    },
  );

  for (final pick in [1, 2]) {
    testWidgets('Reselected $pick copies never share older unselected files', (
      t,
    ) async {
      final b = _Captures(4);
      final c = await lab.open(b);
      await c.processBatch(lab.plan(b));
      expect(c.completedCopies, hasLength(4));
      final wanted = [lab.idFor(1), if (pick == 2) lab.idFor(3)];
      for (final s in c.sessions) {
        c.toggleBatch(s, wanted.contains(s.id));
      }
      c.startBatchEditing();
      final key = GlobalKey();
      await mount(t, c, key);
      if (render) await frame(t, key, '$pick-selected', folder: 'scope');
      expect(
        find.text(pick == 1 ? 'Export 1 copy' : 'Export 2 copies'),
        findsOneWidget,
      );
      await press(t, 'exportReadyBatchCopies');
      expect(c.error, isNull);
      await press(t, 'shareReadyBatchCopies');
      expect(c.error, isNull);
      final shared =
          b.sharedBatchItems?.map((r) => r['sessionId']).toList() ??
          [
            if (b.sharedProcessingId != null)
              c.sessions
                  .singleWhere((s) => s.processing?.id == b.sharedProcessingId)
                  .id,
          ];
      expect(b.callsToFiles, [wanted]);
      expect(shared, wanted);
      expect(c.queueCompletedCount, 4);
      await t.pumpWidget(const SizedBox.shrink());
    });
  }
  testWidgets(
    'A delayed handoff cannot include a replacement for the reviewed output',
    (t) async {
      final b = _Captures(3);
      final c = await lab.open(b);
      await c.processBatch(lab.plan(b));
      c.resumeStoredBatch();
      final key = GlobalKey();
      await mount(t, c, key);
      final before = c.sessions.first.processing!.id;
      final send = t
          .widget<FilledButton>(find.byKey(const Key('exportReadyBatchCopies')))
          .onPressed!;
      await c.processBatch(lab.plan(b));
      expect(c.sessions.first.processing!.id, isNot(before));
      send();
      await t.pumpAndSettle();
      expect(b.callsToFiles, isEmpty);
      expect(c.error, isNotNull);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final interrupted in [true, false]) {
    testWidgets(
      'Subset recovery only attempts visible members (paused $interrupted)',
      (t) async {
        final b = _Captures(5);
        final c = await lab.open(b);
        b.reject.addAll([lab.idFor(1), lab.idFor(2), lab.idFor(4)]);
        await c.changePreference('pauseOnError', interrupted);
        await c.processBatch(lab.plan(b));
        final notice = c.notice;
        final have = c.queueCompletedCount;
        expect(have, interrupted ? 0 : 2);
        final prefix = b.calls.length;
        final wanted = [lab.idFor(2), lab.idFor(3)];
        for (final s in c.sessions) {
          c.toggleBatch(s, wanted.contains(s.id));
        }
        c.startBatchEditing();
        final key = GlobalKey();
        await mount(t, c, key);
        b.reject.clear();
        await press(t, 'retryUnfinishedBatch');
        final attempts = b.calls.skip(prefix).toList();
        expect(attempts, interrupted ? wanted : [wanted.first]);
        expect(c.queueAttentionCount, interrupted ? 1 : 2);
        expect(c.queueWaitingCount, interrupted ? 2 : 0);
        expect(notice, isNot(contains('Completed copies are ready')));
        expect(notice, isNot(contains('Batch finished')));
        expect(find.textContaining('needs attention'), findsNothing);
        await t.pumpWidget(const SizedBox.shrink());
      },
    );
  }
  testWidgets(
    'Removing one reviewed file invalidates a queued export before rebuilding',
    (t) async {
      final b = _Captures(3);
      final c = await lab.open(b);
      await c.processBatch(lab.plan(b));
      c.resumeStoredBatch();
      final key = GlobalKey();
      await mount(t, c, key);
      final send = t
          .widget<FilledButton>(find.byKey(const Key('exportReadyBatchCopies')))
          .onPressed!;
      c.toggleBatch(c.sessions.first, false);
      send();
      await t.pumpAndSettle();
      expect(b.callsToFiles, isEmpty);
      expect(c.error, isNotNull);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final size in [10, 50, 100]) {
    testWidgets(
      'Lazy results keep all $size copies accessible while bounding row creation',
      (t) async {
        configure(
          t,
          displays[1],
          dark: false,
          scale: 1.0,
          reduce: false,
          bold: false,
          index: 1,
        );
        final b = _Captures(size);
        final c = await lab.open(b);
        await c.processBatch(lab.plan(b));
        expect(c.completedCopies, hasLength(size));
        c.resumeStoredBatch();
        final key = GlobalKey();
        final first = Stopwatch()..start();
        await mount(t, c, key);
        first.stop();
        final rows = find.byType(ExpansionTile).evaluate().length;
        final times = <int>[];
        for (var i = 0; i < 14; i++) {
          final watch = Stopwatch()..start();
          c.toggleBatch(c.sessions.first, true);
          await t.pump();
          watch.stop();
          if (i > 1) times.add(watch.elapsedMicroseconds);
        }
        times.sort();
        // ignore: avoid_print
        print(
          'RESULT-LIST $size mounted=$rows firstUs=${first.elapsedMicroseconds} refreshP50Us=${times[times.length ~/ 2]} refreshMaxUs=${times.last}',
        );
        if (render) await frame(t, key, '$size-top', folder: 'scope');
        final ids = c.queue.map((s) => s.processingId!).toList();
        Finder expand(String id) =>
            find.byKey(Key('batchIntegrityDetails-$id'));
        await Scrollable.ensureVisible(
          t.element(expand(ids.first)),
          alignment: .3,
        );
        await t.pumpAndSettle();
        await t.tap(expand(ids.first));
        await t.pumpAndSettle();
        final seen = <String>{};
        final pos = Scrollable.of(t.element(expand(ids.first))).position;
        for (var i = 0; i < size * 3; i++) {
          for (final tile in t.widgetList<ExpansionTile>(
            find.byType(ExpansionTile),
          )) {
            final token = tile.key;
            if (token is ValueKey<String> &&
                token.value.startsWith('batchIntegrityDetails-')) {
              seen.add(token.value.substring('batchIntegrityDetails-'.length));
            }
          }
          if (pos.extentAfter < .1) break;
          pos.jumpTo(
            (pos.pixels + pos.viewportDimension * .76)
                .clamp(0, pos.maxScrollExtent)
                .toDouble(),
          );
          await t.pumpAndSettle();
        }
        expect(seen, unorderedEquals(ids));
        expect(expand(ids.last), findsOneWidget);
        if (render) await frame(t, key, '$size-bottom', folder: 'scope');
        pos.jumpTo(0);
        await t.pumpAndSettle();
        expect(expand(ids.first), findsOneWidget);
        expect(
          find.textContaining('Same bytes.'),
          findsOneWidget,
          reason: 'Preserve expanded details on return',
        );
        expect(t.takeException(), isNull);
        expect(rows, lessThanOrEqualTo(8));
        await t.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
