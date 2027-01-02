// Dart · workspace_recovery_test.dart · Flutter test
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/workspace/job_executor.dart';
import 'package:metadata_editor/workspace/delivery.dart';
import 'package:metadata_editor/workspace/recovery.dart' show newPlanId;
import 'package:metadata_editor/workspace/history.dart';

import 'fake_media_bridge.dart';

final patch = MetadataPatch(values: {'make': 'Apple', 'iso': 320});
String idFor(int i) =>
    '00000000-0000-4000-8000-${i.toString().padLeft(12, '0')}';
String hashFor(int i) => i.toRadixString(16).padLeft(64, '0');
MediaSession source(
  int i, [
  Processing? result,
  MediaKind kind = MediaKind.heic,
]) {
  final original = fixture(id: idFor(i), kind: kind);
  return MediaSession(
    id: original.id,
    displayName: original.displayName,
    origin: 'Files',
    createdAt: original.createdAt,
    inspection: original.inspection,
    notes: const [],
    processing: result,
    sourceDigest: hashFor(i),
  );
}

class DurableLab extends FakeMediaBridge implements JobExecutor {
  DurableLab(int count, {this.kind = MediaKind.heic}) {
    sessions = List.generate(count, (i) => source(i + 1, null, kind));
    nextStatus = IntegrityStatus.verified;
  }
  final calls = <String>[];
  String? rejectedCode;
  final checks = <String>[];
  final reject = <String>{};
  final lostReply = <String>{};
  final rejectedReceipts = <String>{};
  bool blockRead = false;
  bool wrongReceipt = false;
  final MediaKind kind;
  MetadataPatch? returnedPatch;
  bool badPlan = false;
  int writes = 0;
  @override
  Future<Map<String, Object?>> loadEditorState() async {
    if (blockRead) throw const FormatException('Storage unavailable');
    return super.loadEditorState();
  }

  @override
  Future<void> saveEditorState(Map<String, Object?> state) async {
    writes++;
    return super.saveEditorState(state);
  }

  MediaSession receiptSource(int index, Processing? output) =>
      source(index, output, kind);
  MediaInspection receiptInspection(
    MediaSession original,
    MetadataPatch edit,
  ) => original.inspection;

  @override
  Future<MediaSession> executePlan({
    required String sessionId,
    required String planId,
    required int attempt,
    required MetadataPatch patch,
    required String expectedName,
    required String sourceDigest,
    required bool automaticSave,
  }) async {
    final row = (editorState['queue'] as List).cast<Map>().firstWhere(
      (r) => r['sessionId'] == sessionId,
    );
    expectSync(row['status'], 'running');
    expectSync(row['planId'], planId);
    expectSync(row['reservedName'], expectedName);
    expectSync(row['sourceDigest'], sourceDigest);
    expectSync(row['attempt'], attempt);
    expectSync(row['patch'], patch.toMap());
    calls.add(sessionId);
    if (reject.contains(sessionId)) {
      final code = rejectedCode;
      if (code != null) {
        throw PlatformException(
          code: code,
          message: code == 'processing'
              ? 'Native media processing failed. Retry with the original file. No new output is available.'
              : 'This copy needs another check.',
        );
      }
      throw const FormatException('Fixture failure.');
    }
    if (metadataLease != null) await metadataLease!.future;
    final n = int.parse(sessionId.split('-').last);
    final media = receiptSource(n, null);
    final output = Processing(
      id: newPlanId(),
      createdAt: DateTime.utc(2026),
      patch: const CameraPatch(make: '', model: ''),
      metadataPatch: returnedPatch ?? patch,
      inspection: receiptInspection(media, returnedPatch ?? patch),
      integrity: const IntegrityReport(IntegrityStatus.verified, [
        IntegrityCheck('Media', 'passed', 'Same bytes.'),
      ], []),
      planId: badPlan ? newPlanId() : planId,
      outputDisplayName: expectedName,
      outputDigest: hashFor(n + 105),
    );
    final result = receiptSource(n, output);
    sessions = [for (final s in sessions) s.id == result.id ? result : s];
    reservedOutputNames.remove(sessionId);
    if (lostReply.contains(sessionId)) {
      throw const FormatException('Delivery response lost.');
    }
    return result;
  }

  @override
  Future<MediaSession> verifyReceipt(
    String sessionId,
    String processingId,
  ) async {
    checks.add(sessionId);
    if (rejectedReceipts.contains(sessionId)) {
      throw const FormatException('Missing copy.');
    }
    return sessions.firstWhere(
      (s) => s.id == sessionId && s.processing?.id == processingId,
    );
  }

  final reconnected = <String, MediaSession>{};
  @override
  Future<MediaSession?> reconnectOriginal({
    required String sessionId,
    required String sourceDigest,
    required bool photos,
    required String expectedName,
  }) async {
    final prior = reconnected[sessionId];
    if (prior != null) return prior;
    if (importResult != null && importResult!.sourceDigest != sourceDigest) {
      throw const FormatException(
        'That file does not match the missing original.',
      );
    }
    final replacement = await importMedia(photos: photos);
    if (replacement != null) reconnected[sessionId] = replacement;
    return replacement;
  }
}

Future<EditorController> open(FakeMediaBridge b) async {
  final c = EditorController(b);
  addTearDown(c.dispose);
  await c.initialize();
  return c;
}

Map<String, MetadataPatch> plan(FakeMediaBridge b) => {
  for (final s in b.sessions) s.id: patch,
};

void main() {
  MetadataPatch screenshotEdit(double seconds) => MetadataPatch(
    values: {'make': 'Apple', 'iso': 320, 'exposureTime': seconds},
    removals: ['software'],
  );
  for (final lost in [false, true]) {
    test(
      'PNG shutter roundoff survives processing and restart (lost reply $lost)',
      () async {
        final b = DurableLab(1, kind: MediaKind.png)
          ..returnedPatch = screenshotEdit(0.008333333333333335);
        if (lost) b.lostReply.add(sourceId);
        final c = await open(b);
        c.select(c.sessions.single);
        await c.processMetadata(screenshotEdit(1 / 120));
        expect(c.error, isNull);
        expect(c.queue.single.stage, WorkStage.completed);
        expect(c.canExport, isTrue);
        final restored = await open(b);
        expect(restored.queue.single.stage, WorkStage.completed);
        expect(restored.queue.single.matches(restored.sessions.single), isTrue);
        expect(b.calls, [sourceId]);
      },
    );
  }
  test('PNG with a different shutter speed stays blocked', () async {
    final b = DurableLab(1, kind: MediaKind.png)
      ..returnedPatch = screenshotEdit(1 / 60);
    final c = await open(b);
    c.select(c.sessions.single);
    await c.processMetadata(screenshotEdit(1 / 120));
    expect(c.queue.single.stage, WorkStage.failed);
    expect(c.canExport, isFalse);
    expect(c.completedCopies, isEmpty);
  });

  test(
    'a taken filename survives restart, then retries exactly one plan',
    () async {
      final b = DurableLab(2)
        ..reject.add(sourceId)
        ..rejectedCode = 'name_in_use';
      final c = await open(b);
      await c.processBatch(plan(b));
      expect(c.queueFailedCount, 1);
      final failed = c.queue.firstWhere((q) => q.sessionId == sourceId);
      final originalPlan = failed.planId;
      final name = failed.reservedName;
      expect(name, isNotNull);
      expect(failed.message, contains(name!));
      expect(failed.message, contains('Files'));
      expect(failed.message, isNot(contains('journal')));
      expect(c.recentFailures.first, 'ERR_NAME_IN_USE');
      final restored = await open(b);
      expect(restored.recentFailures.first, 'ERR_NAME_IN_USE');
      final held = restored.queue.firstWhere((q) => q.sessionId == sourceId);
      expect(held.message, failed.message);
      b.reject.clear();
      await restored.retryFile(sourceId);
      expect(restored.queueCompletedCount, 2);
      expect(held.planId, originalPlan);
      expect(held.reservedName, name);
      expect(held.attempt, 2);
      expect(b.calls, [sourceId, outputId, sourceId]);
    },
  );
  test(
    'batch failures keep the native classification even with neutral text',
    () async {
      final b = DurableLab(2)
        ..reject.add(sourceId)
        ..rejectedCode = 'readback';
      final c = await open(b);
      await c.processBatch(plan(b));
      expect(c.queueFailedCount, 1);
      expect(c.recentFailures.first, 'ERR_MEDIA_INTEGRITY');
      final restored = await open(b);
      expect(restored.recentFailures.first, 'ERR_MEDIA_INTEGRITY');
    },
  );

  for (final pending in [true, false]) {
    test(
      'clear local projects releases broken rows and active history with cleanup pending = $pending',
      () async {
        final b = DurableLab(2)
          ..reject.add(sourceId)
          ..editorState = {
            'schemaVersion': 1,
            'rejectedJobs': [
              {'broken': true},
            ],
          };
        final c = await open(b);
        expect(c.damagedJobs, 1);
        await c.processBatch(plan(b));
        expect(c.activity.entries, isNotEmpty);
        expect(c.queue, hasLength(2));
        if (pending) {
          b.clearAfterCommitError = PlatformException(
            code: 'cleanup_pending',
            message: 'Retry in Storage.',
          );
        }
        await c.clear();
        expect(c.queue, isEmpty);
        expect(c.damagedJobs, 0);
        expect(c.activity.entries, isEmpty);
        expect(c.error, pending ? 'Retry in Storage.' : isNull);
        expect(c.sessions, isEmpty);
        await c.setAppearance('light');
        final resumed = await open(b);
        expect(resumed.appearance, 'light');
        expect(resumed.queue, isEmpty);
        expect(resumed.damagedJobs, 0);
        expect(resumed.activity.entries, isEmpty);
      },
    );
  }

  test('a canceled native write that completed is checked once and never sent twice', () async {
    final b = DurableLab(1)..metadataLease = Completer<void>();
    final c = await open(b);
    c.select(c.sessions.single);
    final processing = c.processMetadata(patch);
    for (var attempts = 0; b.calls.isEmpty && attempts < 100; attempts++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(b.calls, hasLength(1));
    await c.cancel();
    b.metadataLease!.complete();
    await processing;
    expect(c.notice, contains('cancellation'));
    expect(c.queue.single.stage, WorkStage.review);
    expect(c.completedCopies, isEmpty);
    expect(c.canExport, isFalse);
    expect(c.queue.single.matches(c.sessions.single), isTrue);
    await c.deliverCopies(Destination.files, c.sessions);
    expect(b.exports, 0);
    expect(c.error, contains('unfinished edit'));
    await c.retryBatch();
    expect(b.calls, hasLength(1));
    expect(b.checks, isEmpty);
    await c.useExistingCopy(sourceId);
    expect(b.checks, [sourceId]);
    expect(c.queue.single.stage, WorkStage.completed);
    expect(
      c.completedCopies.single.processing!.id,
      c.queue.single.processingId,
    );
    expect(c.canExport, isTrue);
    expect(b.calls, hasLength(1));
  });

  test('a blocked second edit never reports an older result as new', () async {
    final b = DurableLab(1);
    final c = await open(b);
    c.select(c.sessions.single);
    await c.processMetadata(patch);
    final completed = c.queue.single;
    expect(c.notice, 'Processed copy ready.');
    expect(completed.catalogRevision, cameraCatalogRevision);
    final next = MetadataPatch(values: {'iso': 420});
    c.receiptIssue = true;
    await c.processMetadata(next);
    expect(c.error, contains('previous save'));
    expect(c.notice, isNull);
    c.receiptIssue = false;
    b.reservationError = const FormatException('Cannot reserve name.');
    await c.processMetadata(next);
    expect(c.error, isNotNull);
    expect(c.notice, isNot('Processed copy ready.'));
    b.reservationError = null;
    b.stateSaveError = const FormatException('Storage not available.');
    await c.processMetadata(next);
    expect(c.error, isNotNull);
    expect(c.notice, isNot('Processed copy ready.'));
    expect(c.queue.single, same(completed));
    expect(b.calls, hasLength(1));
  });

  test(
    'a new plan cannot replace the same failed file without a deliberate skip',
    () async {
      final b = DurableLab(1)..reject.add(sourceId);
      final c = await open(b);
      c.select(c.sessions.single);
      await c.processMetadata(patch);
      final failed = c.queue.single;
      expect(failed.stage, WorkStage.failed);
      expect(failed.catalogRevision, cameraCatalogRevision);
      final next = MetadataPatch(values: {'iso': 440});
      b.reject.clear();
      await c.processMetadata(next);
      expect(c.error, contains('unfinished'));
      expect(c.queue.single, same(failed));
      expect(b.calls, hasLength(1));
      final restored = await open(b);
      expect(restored.queue.single.planId, failed.planId);
      expect(restored.queue.single.catalogRevision, cameraCatalogRevision);
      restored.select(restored.sessions.single);
      await restored.skipJob(sourceId);
      await restored.processMetadata(next);
      expect(restored.queue.single.patch.equivalent(next), isTrue);
      expect(restored.queue.single.planId, isNot(failed.planId));
      expect(b.calls, hasLength(2));
    },
  );

  test(
    'legacy plans preserve unknown revision while new plans retain their own',
    () {
      final row = QueueItem(sourceId, patch);
      expect(QueueItem.decode(row.toMap()).catalogRevision, isNull);
      final raw = {...row.toMap(), 'catalogRevision': '2026-12-01'};
      expect(QueueItem.decode(raw).toMap()['catalogRevision'], '2026-12-01');
      for (final revision in [
        false,
        'v2',
        '2026-04-31',
        '../2026-10-01',
        '2026-01-10\n',
      ]) {
        expect(
          () => QueueItem.decode({...raw, 'catalogRevision': revision}),
          throwsFormatException,
        );
      }
    },
  );

  test('a lost v2 output requires review and cannot silently repeat', () async {
    final row = QueueItem(
      idFor(1),
      patch,
      planId: newPlanId(),
      status: 'completed',
      processingId: newPlanId(),
    );
    row.restore(source(1));
    expect(row.stage, WorkStage.review);
    expect(row.canResume, isFalse);
    expect(row.canRetry, isFalse);
  });

  test('automatic save preference survives cold launch and is frozen for a single edit', () async {
    final b = DurableLab(1);
    final c = await open(b);
    await c.setAutomaticSave(false);
    final next = await open(b);
    expect(next.automaticSave, isFalse);
    next.select(next.sessions.single);
    await next.processMetadata(patch);
    expect(next.queue.single.stage, WorkStage.completed);
    expect(next.queue.single.automaticSave, isFalse);
    expect(b.calls, hasLength(1));
  });

  test(
    'R4 a rejected selection consumes no project and cannot change the queue',
    () async {
      final b = DurableLab(0)..importResult = source(2);
      final old = QueueItem(
        idFor(78),
        patch,
        sourceDigest: hashFor(1),
        planId: newPlanId(),
        reservedName: 'IMG_3714.HEIC',
      );
      b.editorState = {
        'schemaVersion': 1,
        'queue': [old.toMap()],
      };
      final c = await open(b);
      await c.reconnectFile(old.sessionId, photos: true);
      expect(c.error, contains('match'));
      expect(c.sessions, isEmpty);
      expect(b.sessions, isEmpty);
      final again = await open(b);
      expect(again.queue.single.stage, WorkStage.missing);
      expect(again.queue.single.planId, old.planId);
    },
  );

  test('R4 History follows the recovered row across relaunch without changing other runs', () async {
    final b = DurableLab(0)..importResult = source(1);
    final old = QueueItem(
      idFor(78),
      patch,
      sourceDigest: hashFor(1),
      planId: newPlanId(),
      reservedName: 'IMG_3714.HEIC',
      automaticSave: false,
    );
    final earlier = const ActivityLog().starting([old], null);
    final active = earlier.starting([old], null);
    b.editorState = {
      'schemaVersion': 1,
      'queue': [old.toMap()],
      ...active.toMap(),
    };
    final c = await open(b);
    await c.reconnectFile(old.sessionId, photos: false);
    expect(c.error, isNull);
    final again = await open(b);
    expect(again.activity.active, active.active);
    expect(again.activity.entries.first.files.single.session, idFor(1));
    expect(again.activity.entries.last.files.single.session, old.sessionId);
    await again.resumeWaiting();
    final finalState = await open(b);
    expect(b.calls, [idFor(1)]);
    expect(finalState.activity.entries.first.completed, 1);
    expect(finalState.activity.entries.last.completed, 0);
    expect(
      finalState.activity.entries.first.files.single.output,
      finalState.queue.single.processingId,
    );
  });

  test(
    'R4 cancel and a lost checkpoint can retry the same reservation once',
    () async {
      final b = DurableLab(0)..importResult = null;
      final old = QueueItem(
        idFor(78),
        patch,
        sourceDigest: hashFor(1),
        planId: newPlanId(),
        reservedName: 'IMG_3714.HEIC',
        automaticSave: false,
      );
      final log = const ActivityLog().starting([old], null);
      b.editorState = {
        'schemaVersion': 1,
        'queue': [old.toMap()],
        ...log.toMap(),
      };
      final c = await open(b);
      await c.reconnectFile(old.sessionId, photos: true);
      expect(c.error, isNull);
      expect(c.queue.single.stage, WorkStage.missing);
      expect(b.sessions, isEmpty);
      b.importResult = source(1);
      b.stateSaveError = const FormatException('Storage not available.');
      await c.reconnectFile(old.sessionId, photos: false);
      expect(c.queue.single.sessionId, old.sessionId);
      expect(c.activity.entries.single.files.single.session, old.sessionId);
      expect(c.batchSelection, isNot(contains(idFor(1))));
      expect(b.sessions.single.id, idFor(1));
      b.stateSaveError = null;
      b.importResult = null;
      final again = await open(b);
      final count = b.imports;
      await again.reconnectFile(old.sessionId, photos: false);
      expect(again.queue.single.stage, WorkStage.pending);
      expect(again.activity.entries.single.files.single.session, idFor(1));
      expect(b.imports, count);
      expect(b.sessions, hasLength(1));
      await again.resumeWaiting();
      expect(b.calls, [idFor(1)]);
    },
  );

  test('R4 wrong original stays missing and the matching import preserves settings', () async {
    final b = DurableLab(0);
    final old = QueueItem(
      idFor(78),
      patch,
      sourceDigest: hashFor(1),
      planId: newPlanId(),
      reservedName: 'IMG_3714.HEIC',
      automaticSave: false,
      catalogRevision: '2026-11-10',
    );
    b.editorState = {
      'schemaVersion': 1,
      'queue': [old.toMap()],
    };
    final c = await open(b);
    b.importResult = source(2);
    await c.reconnectFile(old.sessionId, photos: false);
    expect(c.queue.single.stage, WorkStage.missing);
    expect(b.calls, isEmpty);
    b.importResult = source(1);
    await c.reconnectFile(old.sessionId, photos: false);
    final row = c.queue.single;
    expect(row.sessionId, idFor(1));
    expect(row.reservedName, old.reservedName);
    expect(row.sourceDigest, old.sourceDigest);
    expect(row.patch.equivalent(old.patch), isTrue);
    expect(row.automaticSave, isFalse);
    expect(row.catalogRevision, old.catalogRevision);
    expect(row.planId, isNot(old.planId));
    expect(row.stage, WorkStage.pending);
    expect(b.calls, isEmpty);
    await c.resumeWaiting();
    expect(c.queue.single.stage, WorkStage.completed);
  });
  test(
    'R2 a confirmed native completion wins over a stale running checkpoint',
    () async {
      final b = DurableLab(1);
      final first = await open(b);
      await first.processBatch(plan(b));
      final complete = b.sessions.single.processing!;
      final stale = first.queue.single.toMap()
        ..remove('processingId')
        ..['status'] = 'running';
      b.editorState['queue'] = [stale];
      final again = await open(b);
      expect(again.ready, isTrue, reason: again.error);
      expect(again.queue.single.stage, WorkStage.completed);
      expect(again.queue.single.processingId, complete.id);
      expect(again.queue.single.reservedName, complete.outputDisplayName);
      expect(b.checks, [sourceId]);
      await again.resumeWaiting();
      await again.retryFailures();
      expect(b.calls, [sourceId]);
    },
  );
  test(
    'R2 uncertain matching legacy output requires review, no implicit replay',
    () async {
      final b = FakeMediaBridge()
        ..sessions = [fixture()]
        ..nextStatus = IntegrityStatus.verified;
      await b.processMetadata(sourceId, patch);
      b.editorState = {
        'schemaVersion': 1,
        'queue': [QueueItem(sourceId, patch, status: 'running').toMap()],
      };
      final c = await open(b);
      expect(c.queue.single.stage, WorkStage.review);
      await c.retryBatch();
      expect(b.processes, 1);
      await c.useExistingCopy(sourceId);
      expect(c.queue.single.stage, WorkStage.completed);
      expect(b.processes, 1);
    },
  );
  test('R3 a damaged preset, duplicate ID and malformed job do not block healthy records', () async {
    final valid = SavedPreset(outputId, 'Working', patch).toMap();
    final b = DurableLab(1)
      ..editorState = {
        'schemaVersion': 1,
        'presets': [
          {'schemaVersion': 1},
          valid,
          valid,
        ],
        'queue': [QueueItem(sourceId, patch).toMap(), false],
      };
    final c = await open(b);
    expect(c.ready, isTrue, reason: c.error);
    expect(c.presets.single.name, 'Working');
    expect(c.damagedPresets, 2);
    expect(c.damagedJobs, 1);
    expect(c.queue.single.stage, WorkStage.pending);
    await c.setAppearance('light');
    expect(b.editorState['rejectedPresets'], [
      {'schemaVersion': 1},
      valid,
    ]);
    final again = await open(b);
    expect(again.damagedPresets, 2);
    expect(again.damagedJobs, 1);
    expect(again.queue.single.stage, WorkStage.pending);
  });
  test(
    'R4 missing original persists through a settings change and retry',
    () async {
      final b = DurableLab(1)
        ..editorState = {
          'schemaVersion': 1,
          'queue': [
            QueueItem(sourceId, patch).toMap(),
            QueueItem(outputId, patch, status: 'failed').toMap(),
          ],
        };
      final c = await open(b);
      expect(c.queue.last.stage, WorkStage.missing);
      await c.setAppearance('dark');
      await c.resumeWaiting();
      final again = await open(b);
      expect(again.queue.last.stage, WorkStage.missing);
      expect(again.queue.first.stage, WorkStage.completed);
      expect(b.calls, [sourceId]);
    },
  );
  test('unreadable or newer journal is never replaced by a startup error or preference', () async {
    for (final blocked in [true, false]) {
      final b = DurableLab(1)
        ..blockRead = blocked
        ..editorState = {'schemaVersion': blocked ? 1 : 999, 'keep': 42};
      final c = await open(b);
      expect(c.ready, isFalse);
      await c.setAppearance('light');
      await Future<void>.delayed(Duration.zero);
      expect(b.writes, 0);
      expect(b.editorState['keep'], 42);
    }
  });
  test(
    'failure after commit recovers a valid receipt without another write',
    () async {
      final b = DurableLab(1)..lostReply.add(sourceId);
      final c = await open(b);
      await c.processBatch(plan(b));
      expect(c.queue.single.stage, WorkStage.completed, reason: c.error);
      expect(b.checks, [sourceId]);
      await c.retryBatch();
      expect(b.calls, [sourceId]);
    },
  );
  test(
    'a failed recheck or a foreign plan cannot qualify as complete',
    () async {
      final b = DurableLab(1);
      final c = await open(b);
      await c.processBatch(plan(b));
      b.rejectedReceipts.add(sourceId);
      final restored = await open(b);
      expect(restored.queue.single.stage, WorkStage.review);
      await restored.exportSelectedBatch(onlyReady: true);
      expect(b.exports, 0);
      final foreign = DurableLab(1)..badPlan = true;
      final d = await open(foreign);
      await d.processBatch(plan(foreign));
      expect(d.queue.single.stage, WorkStage.failed);
      expect(d.queueCompletedCount, 0);
    },
  );
  test('pause, relaunch, resume and retry preserve the plan, name and exact subset', () async {
    final b = DurableLab(5)
      ..metadataLease = Completer<void>()
      ..reject.add(outputId);
    final c = await open(b);
    final run = c.processBatch(plan(b));
    await Future<void>.delayed(Duration.zero);
    expect(b.calls, [sourceId]);
    c.pauseAfterCurrent();
    b.metadataLease!.complete();
    await run;
    expect(c.queueCompletedCount, 1);
    expect(c.queueWaitingCount, 4);
    final names = c.queue.map((q) => q.reservedName).toList();
    final ids = c.queue.map((q) => q.planId).toList();
    final again = await open(b);
    await again.resumeWaiting();
    expect(again.queueFailedCount, 1);
    expect(again.queueCompletedCount, 4);
    await again.resumeWaiting();
    expect(b.calls, List.generate(5, (i) => idFor(i + 1)));
    b.reject.clear();
    await again.retryFile(outputId);
    expect(b.calls.last, outputId);
    expect(b.calls, hasLength(6));
    expect(again.queueCompletedCount, 5);
    expect(again.queue.map((q) => q.reservedName), names);
    expect(again.queue.map((q) => q.planId), ids);
    await again.retryFailures();
    expect(b.calls, hasLength(6));
  });
  for (final count in [1, 5, 10, 25, 50, 100]) {
    test(
      '$count jobs use unique reservations with one shared frozen plan',
      () async {
        final b = DurableLab(count);
        final c = await open(b);
        await c.processBatch(plan(b));
        expect(c.queueCompletedCount, count, reason: c.error);
        expect(b.calls.toSet().length, count);
        expect(c.queue.map((q) => q.planId).toSet().length, count);
        expect(c.queue.map((q) => q.reservedName).toSet().length, count);
        expect(c.queue.every((q) => q.patch.equivalent(patch)), isTrue);
        expect(
          b.sessions.every(
            (s) => s.processing?.metadataPatch?.equivalent(patch) == true,
          ),
          isTrue,
        );
      },
    );
  }
}
