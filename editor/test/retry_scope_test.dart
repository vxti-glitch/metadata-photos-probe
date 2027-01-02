// Dart · retry_scope_test.dart · Flutter iOS · stop only while work remains
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/workspace/batch_screen.dart';

import 'qa/matrix.dart' show configure, displays, frame;
import 'qa/visual_windows.dart' show prepareEditorAssets;
import 'workspace_recovery_test.dart' as lab;

class _LastMissing extends lab.DurableLab {
  _LastMissing() : super(3) {
    reject.add(lab.idFor(1));
  }
  @override
  Future<List<MediaSession>> listSessions() {
    if (calls.isNotEmpty) sessions.removeWhere((e) => e.id == lab.idFor(3));
    return super.listSessions();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  for (final pause in [true, false]) {
    test('A retry of failed files honors pause on error $pause', () async {
      final b = lab.DurableLab(4)
        ..reject.addAll([lab.idFor(1), lab.idFor(2), lab.idFor(3)]);
      final c = await lab.open(b);
      await c.processBatch(lab.plan(b));
      expect(c.queueFailedCount, 3);
      final plans = c.queue.map((q) => q.planId).toList();
      final done = c.queue.last.processingId;
      await c.changePreference('pauseOnError', pause);
      b.reject.remove(lab.idFor(2));
      b.reject.remove(lab.idFor(3));
      await c.retryFailures();
      expect(b.calls.skip(4), [
        lab.idFor(1),
        if (!pause) lab.idFor(2),
        if (!pause) lab.idFor(3),
      ]);
      expect(c.queueFailedCount, pause ? 3 : 1);
      expect(c.queue.map((q) => q.attempt), [
        2,
        pause ? 1 : 2,
        pause ? 1 : 2,
        1,
      ]);
      if (pause) expect(c.notice, contains('paused'));
      final copy = await lab.open(b);
      b.reject.clear();
      await copy.retryFailures();
      expect(copy.queueCompletedCount, 4);
      expect(copy.queue.map((q) => q.planId), plans);
      expect(copy.queue.last.processingId, done);
      expect(copy.queue.map((q) => q.attempt), [3, 2, 2, 1]);
    });
  }
  for (final cause in ['manual', 'background', 'memory']) {
    test('A $cause pause during retries leaves the rest for Retry', () async {
      final b = lab.DurableLab(3)..reject.addAll([lab.idFor(1), lab.idFor(2)]);
      final c = await lab.open(b);
      await c.processBatch(lab.plan(b));
      expect(c.queueFailedCount, 2);
      final completedId = c.queue.last.processingId;
      b.reject.clear();
      b.metadataLease = Completer<void>();
      final pending = c.retryFailures();
      await Future<void>.delayed(Duration.zero);
      expect(c.queueRunningCount, 1);
      expect(c.canPause, isTrue);
      if (cause == 'manual') {
        c.pauseAfterCurrent();
      } else {
        c.pauseForResources(memoryPressure: cause == 'memory');
      }
      expect(c.pauseRequested, isTrue);
      b.metadataLease!.complete();
      await pending;
      expect(c.queueFailedCount, 1);
      expect(c.queueWaitingCount, 0);
      expect(c.notice, contains('paused'));
      expect(c.notice, isNot(contains('Resume when ready')));
      if (cause != 'manual') expect(c.notice, contains(cause));
      final again = await lab.open(b);
      await again.retryFailures();
      expect(b.calls.skip(3), [lab.idFor(1), lab.idFor(2)]);
      expect(again.queueCompletedCount, 3);
      expect(again.queue.last.processingId, completedId);
    });
  }
  test('A missing source after the current file cannot be paused', () async {
    final b = _LastMissing()..metadataLease = Completer<void>();
    final c = await lab.open(b);
    await c.changePreference('pauseOnError', false);
    final work = c.processBatch(lab.plan(b));
    await Future<void>.delayed(Duration.zero);
    final canPause = c.canPause;
    final stages = c.queue.map((e) => e.stage).toList();
    c.pauseAfterCurrent();
    final paused = c.pauseRequested;
    b.metadataLease!.complete();
    await work;
    expect(stages, [WorkStage.failed, WorkStage.running, WorkStage.missing]);
    expect(canPause, isFalse);
    expect(paused, isFalse);
    expect(c.queueCompletedCount, 1);
    expect(c.queueAttentionCount, 2);
    expect(c.notice, isNot(contains('paused')));
    expect(b.calls, [lab.idFor(1), lab.idFor(2)]);
  });
  for (final index in [1, 11]) {
    testWidgets('Only the last failed file is running in recovery $index', (
      t,
    ) async {
      configure(
        t,
        displays[index],
        dark: index == 1,
        scale: index == 1 ? 1 : 1.3,
        reduce: true,
        bold: index == 11,
        index: index,
      );
      final b = lab.DurableLab(3)..reject.add(lab.idFor(2));
      final c = await lab.open(b);
      await c.processBatch(lab.plan(b));
      expect(c.queueFailedCount, 1);
      final layer = GlobalKey();
      await t.pumpWidget(
        RepaintBoundary(
          key: layer,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: AppTheme.lightTheme(),
            darkTheme: AppTheme.darkTheme(),
            home: BatchScreen(controller: c),
          ),
        ),
      );
      await t.pumpAndSettle();
      b.reject.clear();
      b.metadataLease = Completer<void>();
      await t.tap(find.byKey(const Key('retryFailures')));
      await t.pump();
      await t.pump(const Duration(milliseconds: 480));
      final staleButton = find
          .text('Pause after this file')
          .evaluate()
          .isNotEmpty;
      final allowed = c.canPause;
      final label = c.progressLabel;
      if (Platform.environment.containsKey('EDITOR_QA_OUTPUT')) {
        await frame(t, layer, 'last-retry-$index', folder: 'states');
      }
      b.metadataLease!.complete();
      await t.pumpAndSettle();
      expect(b.calls, [lab.idFor(1), lab.idFor(2), lab.idFor(3), lab.idFor(2)]);
      expect(allowed, isFalse);
      expect(staleButton, isFalse);
      expect(label, isNot(contains('Pausing')));
      expect(c.queueCompletedCount, 3);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  }
}
