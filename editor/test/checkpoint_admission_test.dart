// Dart · checkpoint_admission_test.dart · Flutter · durable queue failure boundaries.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/workspace/recovery.dart' show newPlanId;

import 'workspace_recovery_test.dart' as lab;

class _Journal extends lab.DurableLab {
  _Journal([super.count = 2]);
  String? changeReceipt;
  @override
  Future<Map<String, Object?>> loadEditorState() async {
    final saved = await super.loadEditorState();
    if (changeReceipt == null || checkpoint != inject) return saved;
    if (changeReceipt == 'offline') {
      throw const FormatException('Storage unavailable');
    }
    if (changeReceipt == 'unrecognized') {
      return {'schemaVersion': 3, 'queue': false};
    }
    final rows = (saved['queue'] as List).cast<Map>();
    final stale = {
      ...rows.first,
      if (changeReceipt == 'another plan') 'planId': newPlanId(),
      if (changeReceipt == 'wrong patch')
        'patch': {
          'values': {'iso': 800},
          'remove': [],
        },
    };
    return {
      ...saved,
      'queue': [stale, rows.last],
    };
  }

  int inject = -1;
  bool afterCommit = false;
  String? mismatch;
  int checkpoint = 0;
  bool pause = false;
  final waiting = Completer<void>();
  final release = Completer<void>();

  @override
  Future<void> saveEditorState(Map<String, Object?> state) async {
    final n = ++checkpoint;
    if (n == inject && pause) {
      waiting.complete();
      await release.future;
    }
    if (n != inject || afterCommit || pause) {
      await super.saveEditorState(
        jsonDecode(jsonEncode(state)) as Map<String, Object?>,
      );
    }
    if (n == inject && !pause) {
      throw const FormatException('Checkpoint write failed.');
    }
  }

  @override
  Future<Map<String, String>> reserveOutputNames(
    List<String> sessionIds,
  ) async {
    final reply = await super.reserveOutputNames(sessionIds);
    if (mismatch == 'type') reply[sessionIds.first] = 'IMG_1234.MOV';
    if (mismatch == 'alias') reply[sessionIds.last] = reply[sessionIds.first]!;
    if (mismatch == 'extra') reply[lab.idFor(99)] = 'IMG_1234.HEIC';
    return reply;
  }
}

Map<String, Object?> _waiting(int n) => QueueItem(
  lab.idFor(n),
  lab.patch,
  planId: newPlanId(),
  reservedName: 'IMG_000$n.HEIC',
  sourceDigest: lab.hashFor(n),
  automaticSave: false,
).toMap();

void main() {
  for (final outcome in [
    'offline',
    'unrecognized',
    'another plan',
    'wrong patch',
  ]) {
    test(
      'An unreadable $outcome admission never permits diagnostics to replace the durable queue',
      () async {
        final b = _Journal()..afterCommit = true;
        final c = await lab.open(b);
        b.inject = b.checkpoint + 1;
        b.changeReceipt = outcome;
        await c.processBatch(lab.plan(b));
        expect(c.ready, isFalse);
        final stored = jsonEncode(b.editorState);
        expect((b.editorState['queue'] as List), hasLength(2));
        await c.setAppearance('light');
        c.clearLastError();
        await Future<void>.delayed(Duration.zero);
        expect(b.checkpoint, b.inject);
        expect(jsonEncode(b.editorState), stored);
        expect(b.calls, isEmpty);
        b.changeReceipt = null;
        await c.initialize();
        await c.retryBatch();
        expect(c.queueCompletedCount, 2);
        expect(b.calls, [lab.idFor(1), lab.idFor(2)]);
      },
    );
  }
  test(
    'An exhausted attempt never submits a request beyond the native bound',
    () async {
      final b = _Journal(1)..reject.add(lab.idFor(1));
      b.editorState = {
        'schemaVersion': 1,
        'queue': [
          {..._waiting(1), 'status': 'failed', 'attempt': 999999},
        ],
      };
      final c = await lab.open(b);
      await c.retryBatch();
      expect(c.queue.single.attempt, 1000000);
      expect(c.queue.single.stage, WorkStage.review);
      await c.retryBatch();
      expect(b.calls, [lab.idFor(1)]);
      expect((await lab.open(b)).queue.single.stage, WorkStage.review);
    },
  );
  test('Restoring a mismatched extension cannot make an unverified result exportable', () async {
    final b = _Journal(1);
    final c = await lab.open(b);
    await c.processBatch(lab.plan(b));
    final row = {...c.queue.single.toMap(), 'reservedName': 'wrong.MOV'};
    b.editorState = {
      ...b.editorState,
      'queue': [row],
    };
    final again = await lab.open(b);
    again.select(again.sessions.single);
    expect(again.canExport, isFalse);
    expect(again.queue.single.stage, WorkStage.review);
    await again.skipRemaining();
    expect(again.canExport, isFalse);
    final later = await lab.open(b);
    later.select(later.sessions.single);
    expect(later.canExport, isFalse);
  });
  test(
    'A failed readback of a stale waiting job cannot be retried as a new copy',
    () async {
      final b = _Journal(1);
      final c = await lab.open(b);
      await c.processBatch(lab.plan(b));
      final row = {...c.queue.single.toMap(), 'status': 'pending'}
        ..remove('processingId')
        ..remove('attempt');
      b.editorState = {
        ...b.editorState,
        'queue': [row],
      };
      b.rejectedReceipts.add(lab.idFor(1));
      final again = await lab.open(b);
      expect(again.queue.single.stage, WorkStage.review);
      await again.retryBatch();
      expect(b.calls, [lab.idFor(1)]);
      b.rejectedReceipts.clear();
      await again.useExistingCopy(lab.idFor(1));
      expect(again.queueCompletedCount, 1);
      expect(b.calls, [lab.idFor(1)]);
    },
  );

  for (final defect in ['type', 'alias', 'extra']) {
    test(
      'A malformed $defect reservation stops direct batch execution before writing',
      () async {
        final b = _Journal()..mismatch = defect;
        final c = await lab.open(b);
        await c.processBatch(lab.plan(b));
        expect(b.calls, isEmpty);
        expect(c.queue, isEmpty);
        expect(c.error, isNotNull);
        b.mismatch = null;
        await c.processBatch(lab.plan(b));
        expect(c.queueCompletedCount, 2);
        expect(b.calls, [lab.idFor(1), lab.idFor(2)]);
      },
    );
  }
  for (final defect in ['type', 'alias', 'claim', 'exhausted']) {
    test(
      'Recovering a damaged $defect record never executes it or blocks an intact sibling',
      () async {
        final b = _Journal();
        final damaged = {
          ..._waiting(2),
          if (defect == 'type') 'reservedName': 'IMG_0002.MOV',
          if (defect == 'alias') 'reservedName': 'img_0001.HEIC',
          if (defect == 'claim') 'processingId': newPlanId(),
          if (defect == 'exhausted') ...{
            'status': 'failed',
            'attempt': 1000000,
          },
        };
        b.editorState = {
          'schemaVersion': 1,
          'queue': [_waiting(1), damaged],
        };
        final c = await lab.open(b);
        expect(c.ready, isTrue);
        await c.retryBatch();
        expect(b.calls, [lab.idFor(1)]);
        expect(c.queueCompletedCount, 1);
        expect(c.damagedJobs + c.queueAttentionCount, 1);
        final relaunch = await lab.open(b);
        await relaunch.retryBatch();
        expect(b.calls, [lab.idFor(1)]);
        expect(relaunch.damagedJobs + relaunch.queueAttentionCount, 1);
      },
    );
  }
  for (final stale in ['pending', 'interrupted', 'running', 'failed']) {
    test(
      'An older $stale checkpoint recognizes a matching committed plan only after a readback',
      () async {
        final b = _Journal(1);
        final c = await lab.open(b);
        await c.processBatch(lab.plan(b));
        final row = {...c.queue.single.toMap(), 'status': stale}
          ..remove('processingId');
        if (stale == 'pending') row.remove('attempt');
        b.editorState = {
          ...b.editorState,
          'queue': [row],
        };
        final again = await lab.open(b);
        expect(b.checks, [lab.idFor(1)]);
        expect(again.queueCompletedCount, 1);
        await again.retryBatch();
        expect(b.calls, [lab.idFor(1)]);
      },
    );
  }
  test('Unreadable post-commit journal blocks further work until the same plan is checked', () async {
    final b = _Journal()..lostReply.add(lab.idFor(1));
    final c = await lab.open(b);
    b.historyError = const FormatException('Missing journal.');
    await c.processBatch(lab.plan(b));
    expect(b.calls, [lab.idFor(1)]);
    expect(c.ready, isFalse);
    expect(c.canExport, isFalse);
    await c.retryBatch();
    expect(b.calls, hasLength(1));
    b.historyError = null;
    await c.initialize();
    expect(c.ready, isTrue);
    await c.retryBatch();
    expect(c.queueCompletedCount, 2);
    expect(b.calls, [lab.idFor(1), lab.idFor(2)]);
  });
  for (int n = 1; n <= 6; n++) {
    for (final commit in [false, true]) {
      test(
        'Checkpoint $n lost ${commit ? "after" : "before"} save resumes without a duplicate write',
        () async {
          final b = _Journal()..afterCommit = commit;
          final c = await lab.open(b);
          b.inject = b.checkpoint + n;
          await c.processBatch(lab.plan(b));
          expect(c.error, isNotNull);
          expect(c.busy, isFalse);
          expect(b.calls, hasLength((n - 1) ~/ 2));
          final next = await lab.open(b);
          if (n == 1 && !commit) {
            expect(next.queue, isEmpty);
            await next.processBatch(lab.plan(b));
          } else {
            await next.retryBatch();
          }
          expect(next.queueCompletedCount, 2, reason: next.error);
          expect(b.calls, [lab.idFor(1), lab.idFor(2)]);
          expect(next.queue.map((q) => q.processingId).toSet(), hasLength(2));
        },
      );
    }
    if (n <= 4) {
      test(
        'Cancel at checkpoint $n fences unissued work and retains committed copies',
        () async {
          final b = _Journal()..pause = true;
          final c = await lab.open(b);
          b.inject = b.checkpoint + n;
          final run = c.processBatch(lab.plan(b));
          await b.waiting.future;
          await c.cancel();
          b.release.complete();
          await run;
          expect(c.busy, isFalse);
          expect(b.calls, hasLength((n - 1) ~/ 2));
          final next = await lab.open(b);
          await next.retryBatch();
          expect(next.queueCompletedCount, 2);
          expect(b.calls, [lab.idFor(1), lab.idFor(2)]);
        },
      );
    }
  }
}
