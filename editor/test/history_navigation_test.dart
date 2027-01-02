// Dart · history_navigation_test.dart · Flutter · cross-route history and recovery
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/workspace/history.dart';
import 'package:metadata_editor/workspace/acquisition.dart';
import 'package:metadata_editor/workspace/delivery.dart';
import 'package:metadata_editor/workspace/documents.dart';
import 'package:metadata_editor/workspace/history_screen.dart';
import 'package:metadata_editor/workspace/post_review.dart';
import 'package:metadata_editor/workspace/save_screen.dart';
import 'package:metadata_editor/workspace/storage.dart';

import 'history_test.dart' show HistoryLab;
import 'qa/matrix.dart' show configure, displays, frame, exampleInspection;
import 'qa/visual_windows.dart' show prepareEditorAssets;
import 'workspace_recovery_test.dart' show source, open, plan, patch, idFor;

class _Copies extends HistoryLab {
  _Copies() : super(1);
  @override
  MediaInspection receiptInspection(
    MediaSession original,
    MetadataPatch edit,
  ) => exampleInspection(original, edit);
  final inspections = <(String, String)>[];
  Completer<void>? waitFor;
  Completer<BatchImport>? lateSelection;
  BatchImport? partial;
  bool? photos;
  @override
  Future<OutputReview> inspectOutput(
    String sessionId,
    String processingId,
  ) async {
    inspections.add((sessionId, processingId));
    if (inspections.length == 1) throw const FormatException('Unavailable.');
    return const OutputReview([
      InspectedTag('EXIF', 'Artist', 'Studio'),
      InspectedTag('GPS', 'Latitude', '0.125'),
    ], null);
  }

  @override
  Future<MediaSession> restoreVersion(
    String sessionId,
    String processingId,
  ) async {
    if (waitFor != null) await waitFor!.future;
    return super.restoreVersion(sessionId, processingId);
  }

  @override
  Future<BatchImport> importBatch({required bool photos}) {
    this.photos = photos;
    if (lateSelection case final reply?) return reply.future;
    if (partial case final reply?) {
      sessions = [...reply.sessions, ...sessions];
      partial = null;
      return Future.value(reply);
    }
    return super.importBatch(photos: photos);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  final render =
      Platform.isWindows &&
      Platform.environment.containsKey('EDITOR_QA_OUTPUT');
  late _Copies store;
  late EditorController c;
  late GlobalKey boundary;
  int opened = 0;
  late String firstRun, firstCopy;
  Future<void> history(
    WidgetTester t, {
    bool two = false,
    bool held = false,
    bool waiting = false,
    bool dark = false,
    int display = 4,
    double scale = 1,
  }) async {
    configure(
      t,
      displays[display],
      dark: dark,
      scale: scale,
      reduce: false,
      bold: scale > 1,
      index: 0,
    );
    opened = 0;
    boundary = GlobalKey();
    store = _Copies();
    final base = await open(store);
    await base.processBatch(plan(store));
    firstRun = base.activity.entries.single.id;
    final earlier = base.sessions.single;
    firstCopy = earlier.processing!.id;
    store.old[firstCopy] = earlier;
    if (two) {
      await base.processBatch(plan(store));
      final latest = base.sessions.single;
      store.sessions = [
        MediaSession(
          id: latest.id,
          displayName: latest.displayName,
          origin: latest.origin,
          createdAt: latest.createdAt,
          inspection: latest.inspection,
          notes: latest.notes,
          processing: latest.processing,
          sourceDigest: latest.sourceDigest,
          previous: [StoredVersion(firstCopy, earlier.processing!.createdAt)],
        ),
      ];
    }
    if (waiting) {
      store.drop = true;
      await base.deliverCopies(Destination.photos, base.completedCopies);
    }
    if (held) {
      store.editorState = {
        ...store.editorState,
        'heldReceipts': {
          idFor(1): [firstCopy],
        },
      };
    }
    c = await open(store);
    c.select(null);
    await t.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          theme: dark ? AppTheme.darkTheme() : AppTheme.lightTheme(),
          debugShowCheckedModeBanner: false,
          home: Builder(
            builder: (ctx) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () {
                    Navigator.push<void>(
                      ctx,
                      MaterialPageRoute(
                        builder: (_) => HistoryScreen(
                          controller: c,
                          onOpenEditor: () => opened++,
                        ),
                      ),
                    );
                  },
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('Open'));
    await t.pumpAndSettle();
  }

  Future<void> snap(WidgetTester t, String name) async {
    if (render) await frame(t, boundary, name, folder: 'archives');
    expect(t.takeException(), isNull);
  }

  Future<void> hit(WidgetTester t, Finder target) async {
    if (target.evaluate().isEmpty) {
      await t.scrollUntilVisible(
        target,
        182,
        scrollable: find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
    }
    await Scrollable.ensureVisible(t.element(target), alignment: .45);
    await t.pumpAndSettle();
    await t.tap(target);
    await t.pumpAndSettle();
  }

  Future<void> press(WidgetTester t, String key) =>
      hit(t, find.byKey(Key(key)));
  Future<void> back(WidgetTester t) async {
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
  }

  for (final (width, dark, scale) in [
    (0, true, 1.7),
    (3, false, 1.0),
    (10, true, 1.0),
  ]) {
    testWidgets('history fields are expandable, readable and private $width', (
      t,
    ) async {
      await history(t, display: width, dark: dark, scale: scale);
      final first = c.activity.entries.single;
      final run = ProcessingRun.capture([
        QueueItem(
          first.files.first.session,
          MetadataPatch(
            values: {
              'make': 'Apple',
              'model': 'Studio',
              'exposureTime': 1 / 120,
              'iso': 640.0,
              'flash': 16,
              'meteringMode': 5,
              'description': 'Private phrase',
              'latitude': 34.504,
              'longitude': 117.532,
            },
            removals: {'artist'},
          ),
        ),
      ]);
      c.activity = ActivityLog(entries: [run]);
      await back(t);
      await t.tap(find.text('Open'));
      await t.pumpAndSettle();
      await press(t, 'run_${run.id}');
      final panel = find.byKey(const Key('activityFields'));
      final head = find.text('Configuration');
      final list = find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first;
      Future<void> show(Finder target) async {
        if (target.evaluate().isEmpty) {
          await t.scrollUntilVisible(target, 160, scrollable: list);
        }
        await Scrollable.ensureVisible(t.element(target), alignment: .13);
        await t.pumpAndSettle();
      }

      await show(head);
      await snap(t, 'fields-$width');
      expect(panel, findsOneWidget);
      await hit(t, find.text('10 fields'));
      await show(head);
      await snap(t, 'expanded-$width');
      expect(find.text('1/120'), findsOneWidget);
      expect(find.text('640'), findsOneWidget);
      expect(find.text('Off (16)'), findsOneWidget);
      expect(find.text('Pattern (5)'), findsOneWidget);
      expect(find.textContaining('0.008333'), findsNothing);
      expect(find.textContaining('Private phrase'), findsNothing);
      expect(find.textContaining('117.532'), findsNothing);
      expect(find.text('Not saved'), findsNWidgets(3));
      expect(find.text('Remove'), findsOneWidget);
      expect(run.reusable!.values['exposureTime'], 1 / 120);
      expect(run.reusable!.values, hasLength(6));
      expect(run.reusable!.removals, {'artist'});
      await show(find.text('Shutter speed (s)'));
      await snap(t, 'exposure-$width');
      await hit(t, find.text('10 fields'));
      expect(find.text('1/120'), findsNothing);
      await press(t, 'reuseRun');
      expect(find.byKey(const Key('reusePhotos')), findsOneWidget);
      await back(t);
      expect(c.selected, isNull);
    });
  }
  for (final mixed in [true, false]) {
    testWidgets(
      'history reports mixed and private-only runs without reuse mixed=$mixed',
      (t) async {
        await history(t, dark: mixed);
        final run = ProcessingRun.capture([
          QueueItem(
            idFor(1),
            MetadataPatch(
              values: {'title': 'private title', if (mixed) 'iso': 50},
            ),
          ),
          if (mixed)
            QueueItem(
              idFor(2),
              MetadataPatch(values: {'title': 'private title', 'iso': 500}),
            ),
        ]);
        c.activity = ActivityLog(entries: [run]);
        await back(t);
        await t.tap(find.text('Open'));
        await t.pumpAndSettle();
        await press(t, 'run_${run.id}');
        expect(find.text('No reusable settings.'), findsOneWidget);
        await press(t, 'activityFields');
        await snap(t, 'no-reuse-$mixed');
        expect(find.textContaining('private title'), findsNothing);
        expect(find.text('Not saved'), findsOneWidget);
        expect(
          find.text('Varies by file'),
          mixed ? findsOneWidget : findsNothing,
        );
        expect(find.byKey(const Key('reuseRun')), findsNothing);
        expect(run.reusable, isNull);
      },
    );
  }

  testWidgets('unrelated partial import is never assigned to a history entry', (
    t,
  ) async {
    await history(t);
    store.partial = BatchImport([source(8)], ['Unsupported file'], false);
    await c.importBatch(photos: true);
    await t.pumpAndSettle();
    expect(c.pendingImport?.ids, [idFor(8)]);
    await press(t, 'run_$firstRun');
    await snap(t, 'different-selection');
    expect(find.byKey(const Key('incompleteImport')), findsNothing);
    expect(c.selected, isNull);
  });
  for (final move in [true, false]) {
    testWidgets(
      'delayed history retry respects its owner route after leaving=$move',
      (t) async {
        await history(t);
        store.partial = BatchImport([source(8)], ['Bad photo'], false);
        await press(t, 'run_$firstRun');
        await press(t, 'reuseRun');
        await press(t, 'reusePhotos');
        store.lateSelection = Completer();
        await press(t, 'incompleteImport');
        await t.tap(find.byKey(const Key('retryAsFiles')));
        await t.pump();
        await t.pump(const Duration(seconds: 1));
        expect(c.busy, isTrue);
        if (move) {
          await t.binding.handlePopRoute();
          await t.pump();
          await t.pump(const Duration(seconds: 1));
        }
        store.lateSelection!.complete(BatchImport([source(7)], [], false));
        await t.pumpAndSettle();
        await snap(t, 'late-history-$move');
        expect(c.batchSelection, {idFor(7), idFor(8)});
        expect(c.pendingPreset?.patch.values, move ? null : patch.values);
        expect(opened, move ? 0 : 1);
      },
    );
  }
  for (final again in [false, true]) {
    testWidgets(
      'partial history reuse keeps the intended recipe through retry=$again',
      (t) async {
        await history(t);
        store.partial = BatchImport([source(8)], ['Can’t open'], false);
        await press(t, 'run_$firstRun');
        await press(t, 'reuseRun');
        await press(t, 'reusePhotos');
        if (again) {
          store.partial = BatchImport([source(7)], ['Another issue'], false);
          await press(t, 'incompleteImport');
          await press(t, 'retryAsFiles');
          expect(store.photos, isFalse);
        }
        await snap(t, 'partial-reuse-$again');
        await press(t, 'incompleteImport');
        await press(t, 'openPrepared');
        expect(c.pendingPreset?.patch.values, patch.values);
        expect(c.batchSelection, {idFor(8), if (again) idFor(7)});
        expect(c.pendingImport, isNull);
        expect(opened, 1);
      },
    );
  }
  for (final input in ['Photos', 'Files', 'Current']) {
    testWidgets(
      'stage reusable history on $input and leave originals untouched',
      (t) async {
        await history(
          t,
          dark: input == 'Current',
          scale: input == 'Files' ? 1.7 : 1,
          display: input == 'Files' ? 1 : 4,
        );
        store.batchImportResult = [source(9)];
        if (input == 'Current') c.select(source(9));
        await t.pumpAndSettle();
        await press(t, 'run_$firstRun');
        await press(t, 'reuseRun');
        await snap(t, 'reuse-$input');
        final expected = input == 'Current' ? ['Current'] : ['Files', 'Photos'];
        for (final id in expected) {
          expect(
            find.byKey(Key('reuse$id')).hitTestable(),
            findsOneWidget,
            reason: 'The first choice must be visible without guessing the sheet is scrollable.',
          );
        }
        await press(t, 'reuse$input');
        expect(c.selected?.id, idFor(9));
        expect(c.pendingPreset?.patch.values, patch.values);
        expect(store.photos, input == 'Current' ? null : input == 'Photos');
        expect(opened, 1);
        expect(store.calls, [idFor(1)]);
        expect(find.text('Open'), findsOneWidget);
      },
    );
  }
  testWidgets(
    'canceled reuse keeps the details screen until a new file is staged',
    (t) async {
      await history(t);
      store.importResult = null;
      await press(t, 'run_$firstRun');
      await press(t, 'reuseRun');
      await press(t, 'reuseFiles');
      expect(find.byType(RunDetails), findsOneWidget);
      expect(c.pendingPreset, isNull);
      expect(opened, 0);
      store.batchImportResult = [source(7), source(8)];
      await press(t, 'reuseRun');
      await press(t, 'reusePhotos');
      expect(opened, 1);
      expect(c.isBatchMode, isTrue);
      expect(c.pendingPreset?.patch.values, patch.values);
      expect(store.calls, [idFor(1)]);
    },
  );

  for (final index in [0, 4]) {
    testWidgets(
      'A blocked earlier copy explains its disabled action at width $index',
      (t) async {
        await history(
          t,
          two: true,
          held: true,
          dark: index == 0,
          display: index,
          scale: index == 0 ? 1.7 : 1,
        );
        final latest = c.sessions.single.processing!.id;
        await press(t, 'versionDetails');
        await snap(t, 'held-$index');
        await press(t, 'version_$firstCopy');
        expect(find.text('Reopen earlier copy?'), findsNothing);
        expect(
          find.textContaining("Couldn't verify this copy"),
          findsOneWidget,
        );
        expect(c.sessions.single.processing!.id, latest);
        expect(store.inspections, isEmpty);
      },
    );
  }

  for (final waiting in [false, true]) {
    testWidgets(
      'earlier result respects pending save lock=$waiting and requires confirmation',
      (t) async {
        await history(t, two: true, waiting: waiting, dark: waiting);
        expect(c.hasPendingDestination, waiting);
        final latest = c.sessions.single.processing!.id;
        final settings = c.activity.entries;
        expect(settings, hasLength(2));
        expect(c.currentResults(settings.last), isEmpty);
        expect(c.currentResults(settings.first), hasLength(1));
        await press(t, 'run_$firstRun');
        expect(find.byKey(const Key('runSaveOptions')), findsNothing);
        await hit(t, find.text('controlled.heic'));
        await snap(t, 'earlier-$waiting');
        await press(t, 'version_$firstCopy');
        if (waiting) {
          expect(find.text('Reopen earlier copy?'), findsNothing);
          expect(find.textContaining('Resolve unconfirmed'), findsOneWidget);
          expect(c.sessions.single.processing!.id, latest);
          await back(t);
          await back(t);
          await hit(t, find.text('Check a save'));
          await snap(t, 'pending');
          await press(t, 'resolve_${latest}_photos');
          await press(t, 'saveFound');
          expect(c.unconfirmedSaves, isEmpty);
          expect(store.requested, [Destination.photos]);
          await back(t);
          await press(t, 'versionDetails');
          await press(t, 'version_$firstCopy');
        }
        expect(find.text('Reopen earlier copy?'), findsOneWidget);
        await hit(t, find.text('Cancel'));
        expect(c.sessions.single.processing!.id, latest);
        await press(t, 'version_$firstCopy');
        await hit(t, find.text('Check and reopen'));
        expect(find.byType(CompareCopy), findsOneWidget);
        expect(c.sessions.single.processing!.id, firstCopy);
        expect(c.queue, isEmpty);
        expect(store.calls, [idFor(1), idFor(1)]);
        expect(store.inspections.single, (idFor(1), firstCopy));
        await snap(t, 'reopened-$waiting');
        expect(find.textContaining('320'), findsOneWidget);
        expect(find.text('Not reported in copy'), findsNothing);
        expect(t.takeException(), isNull);
      },
    );
  }
  testWidgets(
    'compare current summary, refresh readback, filter and select save options',
    (t) async {
      await history(t, display: 1);
      await press(t, 'run_$firstRun');
      await hit(t, find.text('controlled.heic'));
      await hit(t, find.text('Read the copy again'));
      expect(store.inspections, [(idFor(1), firstCopy), (idFor(1), firstCopy)]);
      await hit(t, find.text('Changes only'));
      await hit(t, find.byType(TextField));
      await t.enterText(find.byType(TextField), 'nowhere');
      await t.pumpAndSettle();
      expect(find.text('No matches.'), findsOneWidget);
      await t.enterText(find.byType(TextField), 'Artist');
      await t.pumpAndSettle();
      await Scrollable.ensureVisible(
        t.element(find.text('Artist').last),
        alignment: .4,
      );
      await t.pumpAndSettle();
      await snap(t, 'readback');
      expect(
        find.byWidgetPredicate((w) => w is SelectableText && w.data == '0.125'),
        findsNothing,
      );
      expect(
        find.byWidgetPredicate(
          (w) => w is SelectableText && w.data == 'Studio',
        ),
        findsOneWidget,
      );
      await back(t);
      await press(t, 'runSaveOptions');
      final page = t.widget<SaveScreen>(find.byType(SaveScreen));
      expect(page.copies.single.processing?.id, firstCopy);
      expect(store.requested, isEmpty);
      await snap(t, 'options');
    },
  );

  testWidgets(
    'dismissing the version picker during a native check never opens a late review',
    (t) async {
      await history(t, two: true);
      await press(t, 'versionDetails');
      store.waitFor = Completer();
      await press(t, 'version_$firstCopy');
      await t.tap(find.text('Check and reopen'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
      expect(c.busy, isTrue);
      await t.binding.handlePopRoute();
      await t.pump();
      await t.pump(const Duration(milliseconds: 600));
      store.waitFor!.complete();
      await t.pumpAndSettle();
      expect(find.byType(CompareCopy), findsNothing);
      expect(c.sessions.single.processing!.id, firstCopy);
      expect(opened, 0);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'history retention rollback preserves active output on write failure',
    (t) async {
      await history(t);
      await press(t, 'retentionDetails');
      store.stateSaveError = StateError('save');
      await press(t, 'summaries_0');
      await press(t, 'confirmRetention');
      expect(c.activity.entries, hasLength(1));
      expect(c.activity.limit, 30);
      expect(c.error, isNotNull);
      store.stateSaveError = null;
      await press(t, 'summaries_0');
      await press(t, 'confirmRetention');
      expect(c.activity.entries, isEmpty);
      expect(c.activity.limit, 0);
      expect(c.sessions.single.processing?.id, firstCopy);
      expect(t.takeException(), isNull);
    },
  );
}
