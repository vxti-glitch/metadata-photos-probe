// Dart · batch_delivery_scope_test.dart · Flutter · result list and handoff scope
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/metadata_form.dart';
import 'package:metadata_editor/media_models.dart';

import 'qa/matrix.dart' show configure, displays, frame, press;
import 'qa/visual_windows.dart' show prepareEditorAssets;
import 'qa/precision_recovery.dart';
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
  Future<void> mount(WidgetTester t, EditorController c, GlobalKey key) async {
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
                batch: true,
                fillAvailableSpace: true,
              ),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(find.text('Batch results'), findsOneWidget);
  }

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
