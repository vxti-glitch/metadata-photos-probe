// Dart · version_recovery_test.dart · Flutter · interrupted native version switches
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';

import 'history_test.dart' show HistoryLab;
import 'workspace_recovery_test.dart' show open, plan;

MediaSession archived(MediaSession current, MediaSession previous) =>
    MediaSession(
      id: current.id,
      displayName: current.displayName,
      origin: current.origin,
      createdAt: current.createdAt,
      inspection: current.inspection,
      notes: current.notes,
      processing: current.processing,
      sourceDigest: current.sourceDigest,
      previous: [
        StoredVersion(previous.processing!.id, previous.processing!.createdAt),
      ],
    );

class _InterruptedSwitch extends HistoryLab {
  _InterruptedSwitch() : super(1);

  final committed = Completer<void>();
  final reply = Completer<void>();
  bool unchanged = false, detached = true, loseSnapshot = false;
  int requests = 0;
  Object? persistedStatus;
  @override
  Future<MediaSession> restoreVersion(
    String sessionId,
    String processingId,
  ) async {
    requests++;
    persistedStatus = ((editorState['queue'] as List).single as Map)['status'];
    if (!unchanged) {
      final item = old[processingId]!;
      sessions = [archived(item, sessions.single)];
      if (detached) {
        editorState = {...editorState, 'queue': [], 'activeRun': null};
      }
    }
    if (loseSnapshot) historyError = StateError('Unavailable');
    committed.complete();
    await reply.future;
    throw const FormatException('Reply was lost');
  }
}

void main() {
  late _InterruptedSwitch b;
  late EditorController c;
  late MediaSession earlier, latest;

  setUp(() async {
    b = _InterruptedSwitch();
    final initial = await open(b);
    await initial.processBatch(plan(b));
    earlier = initial.sessions.single;
    b.old[earlier.processing!.id] = earlier;
    await initial.processBatch(plan(b));
    latest = archived(initial.sessions.single, earlier);
    b.sessions = [latest];
    c = await open(b);
    c.select(latest);
    expect(c.queue.single.processingId, latest.processing!.id);
    expect(c.activity.active, isNotNull);
  });

  Future<void> interrupt({bool cancel = false}) async {
    final action = c.restoreVersion(earlier.id, earlier.processing!.id);
    await b.committed.future;
    if (cancel) await c.cancel();
    b.reply.complete();
    await action;
    await Future<void>.delayed(Duration.zero);
    expect(b.requests, 1);
    expect(b.requested, isEmpty);
    expect(b.calls, hasLength(2));
    expect(c.acknowledgedProcessingId, isNull);
    expect(c.notice ?? '', isNot(contains('Earlier copy checked')));
  }

  for (final cancel in [false, true]) {
    test(
      'Lost version reply honours committed detachment after cancel=$cancel',
      () async {
        await interrupt(cancel: cancel);
        expect(c.ready, isTrue);
        expect(c.selected?.processing?.id, earlier.processing!.id);
        expect(c.queue, isEmpty);
        expect(c.activity.active, isNull);
        expect(c.activity.entries, hasLength(2));
        expect(c.needsPlanReview(c.selected!.processing), isFalse);
        await c.setAppearance('light');
        final fresh = await open(b);
        expect(fresh.queue, isEmpty);
        expect(fresh.currentResults(fresh.activity.entries.last), hasLength(1));
        expect(fresh.currentResults(fresh.activity.entries.first), isEmpty);
        expect(fresh.sessions.single.previous.single.id, latest.processing!.id);
      },
    );
    test(
      'Loss of refreshed history never rewrites an old queue after cancel=$cancel',
      () async {
        b.loseSnapshot = true;
        await interrupt(cancel: cancel);
        expect(c.ready, isFalse);
        expect(c.canExport, isFalse);
        await c.setAppearance('dark');
        expect(b.editorState['queue'], isEmpty);
        b.historyError = null;
        await c.initialize();
        expect(c.ready, isTrue);
        expect(c.queue, isEmpty);
        expect(c.activity.active, isNull);
      },
    );
  }
  test('An unavailable switch journal waits for startup without overwriting valid work', () async {
    b.blockRead = true;
    await interrupt();
    expect(c.ready, isFalse);
    expect(b.editorState['queue'], isEmpty);
    b.blockRead = false;
    await c.initialize();
    expect(c.ready, isTrue);
    expect(c.queue, isEmpty);
    expect(c.sessions.single.processing!.id, earlier.processing!.id);
  });
  test('A verified cold recovery checkpoints the repaired job before switching versions', () async {
    final row =
        Map<String, Object?>.from(
            (b.editorState['queue'] as List).single as Map,
          )
          ..remove('processingId')
          ..['status'] = 'running';
    b.editorState = {
      ...b.editorState,
      'queue': [row],
    };
    c = await open(b);
    expect(c.queue.single.recoveredCommit, isTrue);
    expect(c.queue.single.stage, WorkStage.completed);
    await interrupt();
    expect(b.persistedStatus, 'completed');
    expect(c.queue, isEmpty);
  });
  test(
    'Failed repair cannot start a version switch or displace the current copy',
    () async {
      final job = c.queue.single;
      job.recoveredCommit = true;
      b.stateSaveError = StateError('Save unavailable');
      await c.restoreVersion(earlier.id, earlier.processing!.id);
      expect(b.requests, 0);
      expect(c.error, isNotNull);
      expect(c.statePersistenceError, isNotNull);
      expect(c.sessions.single.processing!.id, latest.processing!.id);
      expect(c.queue.single, same(job));
    },
  );
  test('Refused switch preserves completed work and activity', () async {
    b.unchanged = true;
    await interrupt();
    expect(c.queue.single.processingId, latest.processing!.id);
    expect(c.activity.active, isNotNull);
    expect(c.error, isNotNull);
  });
  test(
    'A changed output without a committed detachment stays blocked',
    () async {
      b.detached = false;
      await interrupt();
      expect(c.canExport, isFalse);
      expect(c.needsPlanReview(c.selected?.processing), isTrue);
      expect(c.queue.single.stage, WorkStage.review);
    },
  );
}
