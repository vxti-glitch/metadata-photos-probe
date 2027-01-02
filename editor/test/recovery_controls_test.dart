// Dart · recovery_controls_test.dart · Flutter · exercising the recovery screen and durable queue
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/workspace/batch_screen.dart';
import 'package:metadata_editor/workspace/history.dart';
import 'package:metadata_editor/workspace/recovery.dart' show newPlanId;

import 'qa/filename_layout.dart' show checkExtension;
import 'qa/matrix.dart' show configure, displays, frame;
import 'qa/precision_recovery.dart' show JsonJournal;
import 'qa/visual_windows.dart' show prepareEditorAssets;
import 'workspace_recovery_test.dart' as lab;

class _Bridge extends JsonJournal {
  _Bridge(int n) : super(n, MediaKind.png);
  final picks = <bool>[];
  final files = <List<String>>[];
  @override
  Future<MediaSession?> reconnectOriginal({
    required String sessionId,
    required String sourceDigest,
    required bool photos,
    required String expectedName,
  }) async {
    picks.add(photos);
    return super.reconnectOriginal(
      sessionId: sessionId,
      sourceDigest: sourceDigest,
      photos: photos,
      expectedName: expectedName,
    );
  }

  @override
  Future<bool> exportBatch(List<Map<String, Object?>> items) async {
    files.add(items.map((e) => e['sessionId'] as String).toList());
    return true;
  }

  @override
  Future<bool> exportFiles(
    String sessionId,
    String processingId,
    bool acknowledgeIncomplete,
  ) async {
    files.add([sessionId]);
    return true;
  }
}

class _View {
  _View(this.t, this.c, this.index);
  final WidgetTester t;
  final EditorController c;
  final int index;
  final key = GlobalKey();
  Future<void> mount() async {
    configure(
      t,
      displays[index],
      dark: index != 4,
      scale: index == 0 ? 1.9 : 1,
      reduce: index == 0,
      bold: index == 0,
      index: index,
    );
    await t.pumpWidget(
      RepaintBoundary(
        key: key,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.lightTheme(),
          darkTheme: AppTheme.darkTheme(),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => BatchScreen.open(context, c),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('Open'));
    await t.pumpAndSettle();
  }

  Future<void> tap(Finder f, {bool busy = false}) async {
    if (f.evaluate().isEmpty) {
      await t.scrollUntilVisible(
        f,
        100,
        scrollable: find.byType(Scrollable).first,
        maxScrolls: 25,
      );
    }
    if (f.hitTestable().evaluate().isEmpty) {
      await Scrollable.ensureVisible(t.element(f), alignment: .5);
      await t.pumpAndSettle();
    }
    await t.tap(f);
    if (busy) {
      await t.pump();
      await t.pump(const Duration(milliseconds: 520));
    } else {
      await t.pumpAndSettle();
    }
    expect(t.takeException(), isNull);
  }

  Future<void> action(String name, {bool busy = false}) async {
    await tap(find.byTooltip('Batch options'), busy: busy);
    await tap(find.text(name).last, busy: busy);
  }

  Future<void> shot(String state) async {
    if (Platform.isWindows &&
        Platform.environment.containsKey('EDITOR_QA_OUTPUT')) {
      await frame(t, key, '$index-$state', folder: 'repairs');
    }
  }
}

_Bridge _missing({bool completed = false}) {
  final b = _Bridge(0);
  final row = QueueItem(
    lab.idFor(78),
    lab.patch,
    sourceDigest: lab.hashFor(1),
    planId: newPlanId(),
    reservedName: 'IMG_1212.PNG',
    automaticSave: false,
    processingId: completed ? newPlanId() : null,
    status: completed ? 'completed' : 'pending',
  );
  b.editorState = {
    'schemaVersion': 1,
    'queue': [row.toMap()],
    ...const ActivityLog().starting([row], null).toMap(),
  };
  return b;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  for (final index in [0, 4, 10]) {
    testWidgets(
      'Keep the reviewed patch through a canceled, wrong, and matching original $index',
      (t) async {
        final b = _missing();
        final c = await lab.open(b);
        final l = _View(t, c, index);
        await l.mount();
        expect(c.queue.single.stage, WorkStage.missing);
        await l.shot('missing');
        final locate = find.byKey(Key('locate-${lab.idFor(78)}'));
        await l.tap(locate);
        await l.shot('sources');
        await l.tap(find.text('Cancel').last);
        expect(b.picks, isEmpty);
        await l.tap(locate);
        b.importResult = lab.source(2, null, MediaKind.png);
        await l.tap(find.text('Photos').last);
        expect(c.error, contains('match'));
        expect(c.queue.single.stage, WorkStage.missing);
        expect(b.imports, 0);
        await l.shot('rejected');
        final rejected = find.text(c.error!);
        expect(rejected, findsOneWidget);
        expect(
          t.getTopLeft(rejected).dy,
          greaterThanOrEqualTo(t.getBottomLeft(find.byType(AppBar)).dy - 1),
        );
        expect(
          t.getBottomLeft(rejected).dy,
          lessThanOrEqualTo(
            t.getTopLeft(find.byKey(const Key('closeQueue'))).dy,
          ),
        );
        await l.tap(locate);
        b.importResult = lab.source(1, null, MediaKind.png);
        await l.tap(find.text('Files').last);
        expect(c.error, isNull);
        expect(c.queue.single.canResume, isTrue);
        expect(b.picks, [true, false]);
        expect(c.activity.entries.single.files.single.session, lab.idFor(1));
        await l.shot('ready');
        await l.tap(find.byKey(const Key('resumeWaiting')));
        expect(c.queueCompletedCount, 1, reason: c.error);
        expect(
          c.completedCopies.single.processing?.outputDisplayName,
          'IMG_1212.PNG',
        );
        expect(b.calls, [lab.idFor(1)]);
        expect(c.queue.single.automaticSave, isFalse);
        expect(c.queue.single.patch.equivalent(lab.patch), isTrue);
        await l.shot('completed');
        checkExtension(t, 'IMG_1212.PNG');
        await l.tap(find.byTooltip('Back'));
        expect(find.text('Open'), findsOneWidget);
      },
    );
  }
  testWidgets(
    'Lost completed originals never offer blind reconnect or recreate',
    (t) async {
      final b = _missing(completed: true);
      final c = await lab.open(b);
      final v = _View(t, c, 1);
      await v.mount();
      expect(c.queue.single.stage, WorkStage.missing);
      await v.shot('lost');
      expect(find.text('Locate original'), findsNothing);
      expect(find.text('Check copy'), findsNothing);
      expect(find.textContaining('Choose the original'), findsNothing);
      await v.tap(find.text('Skip'));
      await v.tap(find.text('Skip file'));
      expect(c.queue.single.stage, WorkStage.skipped);
      expect(b.calls, isEmpty);
    },
  );
  testWidgets(
    'Mixed batch exports only ready files then retries only failures from menu',
    (t) async {
      final b = _Bridge(4)..reject.addAll([lab.idFor(2), lab.idFor(4)]);
      final c = await lab.open(b);
      await c.processBatch(lab.plan(b));
      expect(c.queueFailedCount, 2);
      final v = _View(t, c, 4);
      await v.mount();
      await v.tap(find.byTooltip('Batch options'));
      await v.shot('menu');
      await v.tap(find.text('Export ready copies (2)').last);
      expect(b.files.single, unorderedEquals([lab.idFor(1), lab.idFor(3)]));
      expect(c.queueFailedCount, 2);
      b.reject.clear();
      await v.action('Retry failures');
      expect(c.queueCompletedCount, 4);
      expect(b.calls, [
        for (var i = 1; i <= 4; i++) lab.idFor(i),
        lab.idFor(2),
        lab.idFor(4),
      ]);
      await v.shot('recovered');
      await v.tap(find.byKey(const Key('saveReady')));
      expect(b.files.last, hasLength(4));
      expect(b.files.length, 2);
    },
  );
  for (final index in [0, 1, 10]) {
    testWidgets(
      'Menu reviews values and removals, skip all honors confirmation $index',
      (t) async {
        final b = _Bridge(4)..reject.add(lab.idFor(2));
        final c = await lab.open(b);
        await c.changePreference('pauseOnError', true);
        final patch = MetadataPatch(
          values: {'make': 'Apple'},
          removals: ['software'],
        );
        await c.processBatch({...lab.plan(b), lab.idFor(1): patch});
        expect(c.queueWaitingCount, 2);
        final v = _View(t, c, index);
        await v.mount();
        await v.action('Review settings');
        await v.shot('review');
        await v.tap(find.text(c.queue.first.reservedName!).last);
        expect(find.text('Remove'), findsOneWidget);
        await Scrollable.ensureVisible(
          t.element(find.text('Remove')),
          alignment: .55,
        );
        await t.pumpAndSettle();
        await v.shot('fields');
        checkExtension(t, c.queue[1].reservedName!);
        for (var i = 0; i < 2; i++) {
          await v.tap(find.text(c.queue.first.reservedName!).last);
          expect(find.text('Remove'), findsNothing);
          await v.tap(find.text(c.queue.first.reservedName!).last);
          expect(find.text('Remove'), findsOneWidget);
        }
        Navigator.of(t.element(find.text('Remove'))).pop();
        await t.pumpAndSettle();
        await v.tap(find.text('Per-file edits'));
        expect(find.text('Batch settings'), findsOneWidget);
        Navigator.of(t.element(find.text('Batch settings'))).pop();
        await t.pumpAndSettle();
        await v.action('Skip unfinished files');
        await v.shot('confirm');
        await v.tap(find.text('Cancel'));
        expect(c.hasWorkToResume, isTrue);
        await v.action('Skip unfinished files');
        await v.tap(find.text('Skip files'));
        expect(c.queueCompletedCount, 1);
        expect(c.queue.where((q) => q.stage == WorkStage.skipped).length, 3);
        expect(b.calls.length, 2);
        await v.shot('skipped');
        final reopened = await lab.open(b);
        expect(reopened.hasWorkToResume, isFalse);
        expect(reopened.completedCopies.length, 1);
        expect(reopened.sessions.length, 4);
      },
    );
  }
  testWidgets(
    'Interrupt the in-flight job using the toolbar, reconcile before reprocessing',
    (t) async {
      final b = _Bridge(3)..metadataLease = Completer<void>();
      final c = await lab.open(b);
      final v = _View(t, c, 1);
      await v.mount();
      final work = c.processBatch(lab.plan(b));
      await t.pump();
      await t.pump(const Duration(milliseconds: 100));
      expect(b.calls.length, 1);
      await v.action('Interrupt current file', busy: true);
      expect(b.cancels, 1);
      await v.shot('cancel');
      expect(find.text('Pause after this file'), findsNothing);
      b.metadataLease!.complete();
      await work;
      await t.pumpAndSettle();
      expect(c.queue.first.stage, WorkStage.review);
      expect(c.completedCopies, isEmpty);
      await v.shot('held');
      await v.tap(find.text('Check copy'));
      expect(b.checks.last, lab.idFor(1));
      expect(c.completedCopies, hasLength(1));
      await v.tap(find.byKey(const Key('resumeWaiting')));
      expect(b.calls.length, 3);
      expect(c.completedCopies, hasLength(3));
      await v.shot('done');
    },
  );
  testWidgets(
    'Recheck failures leave a retry action until independent verification succeeds',
    (t) async {
      final b = _Bridge(2);
      final first = await lab.open(b);
      await first.processBatch(lab.plan(b));
      b.rejectedReceipts.add(lab.idFor(2));
      final c = await lab.open(b);
      final v = _View(t, c, 1);
      await v.mount();
      expect(c.queueCompletedCount, 1);
      await v.tap(find.text('Check copy'));
      expect(c.queueCompletedCount, 1);
      expect(c.error, isNotNull);
      await v.shot('failure');
      expect(find.byKey(const Key('exportPartial')), findsNothing);
      expect(find.byKey(const Key('saveReady')), findsOneWidget);
      b.rejectedReceipts.clear();
      b.stateSaveError = const FormatException('Storage unavailable');
      await v.tap(find.text('Check copy'));
      await v.shot('save-failed');
      expect(c.queueCompletedCount, 1);
      expect(find.text('Check copy'), findsOneWidget);
      expect(c.activity.entries.first.files.last.stage, WorkStage.review);
      b.stateSaveError = null;
      await v.tap(find.text('Check copy'));
      expect(c.error, isNull);
      expect(c.queueCompletedCount, 2);
      expect(b.calls, hasLength(2));
      expect((await lab.open(b)).queueCompletedCount, 2);
    },
  );
  testWidgets('A failed reload can be retried from Batch options', (t) async {
    final b = _Bridge(2)..blockRead = true;
    final c = await lab.open(b);
    final v = _View(t, c, 4);
    await v.mount();
    expect(c.ready, isFalse);
    b.blockRead = false;
    await v.action('Reload history');
    expect(c.ready, isTrue);
  });
  for (final many in [true, false]) {
    test(
      'failed skip never leaks optimistic History while active queue rolls back, all=$many',
      () async {
        final b = _Bridge(2)..reject.add(lab.idFor(2));
        final c = await lab.open(b);
        await c.processBatch(lab.plan(b));
        b.stateSaveError = const FormatException('Storage unavailable');
        if (many) {
          await c.skipRemaining();
        } else {
          await c.skipJob(lab.idFor(2));
        }
        expect(c.error, isNotNull);
        expect(c.queue.last.stage, WorkStage.failed);
        expect(c.activity.entries.first.files.last.stage, WorkStage.failed);
        expect((await lab.open(b)).hasWorkToResume, isTrue);
      },
    );
  }
  test(
    'check copy keeps the hold when the confirmation cannot be recorded',
    () async {
      final b = _Bridge(1);
      final first = await lab.open(b);
      await first.processBatch(lab.plan(b));
      b.rejectedReceipts.add(lab.idFor(1));
      final c = await lab.open(b);
      expect(c.queue.single.stage, WorkStage.review);
      b.rejectedReceipts.clear();
      b.stateSaveError = const FormatException('Storage unavailable');
      await c.useExistingCopy(lab.idFor(1));
      expect(c.error, isNotNull);
      expect(c.queue.single.stage, WorkStage.review);
      expect(c.needsPlanReview(c.sessions.single.processing), isTrue);
      expect(c.completedCopies, isEmpty);
      b.stateSaveError = null;
      await c.useExistingCopy(lab.idFor(1));
      expect(c.queueCompletedCount, 1);
      expect((await lab.open(b)).queueCompletedCount, 1);
      expect(b.calls.length, 1);
    },
  );
}
