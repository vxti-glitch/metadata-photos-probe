// Dart · batch_refresh_test.dart · Flutter iOS · reconcile queue identities across failed writes
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';

import 'workspace_recovery_test.dart' as lab;

class _RefreshedSources extends lab.DurableLab {
  _RefreshedSources(this.replaced, {this.target = 2}) : super(3) {
    reject.add(lab.idFor(1));
  }
  final bool replaced;
  final int target;
  bool refreshed = false;

  @override
  Future<List<MediaSession>> listSessions() {
    if (calls.isNotEmpty && !refreshed) {
      refreshed = true;
      final old = sessions.firstWhere((s) => s.id == lab.idFor(target));
      sessions.remove(old);
      if (replaced) {
        sessions.add(
          MediaSession(
            id: old.id,
            displayName: old.displayName,
            origin: old.origin,
            createdAt: old.createdAt,
            inspection: old.inspection,
            notes: const [],
            sourceDigest: lab.hashFor(55),
          ),
        );
      }
    }
    return super.listSessions();
  }
}

void main() {
  for (final replaced in [true, false]) {
    final action = replaced ? 'replaced' : 'lost';
    for (final pause in [true, false]) {
      test(
        'After a failure a $action sibling is excluded immediately (pause $pause)',
        () async {
          final b = _RefreshedSources(replaced);
          final c = await lab.open(b);
          await c.changePreference('pauseOnError', pause);
          final labels = <String>[];
          c.addListener(() {
            if (c.queue.length == 3 &&
                c.queue.last.stage == WorkStage.running) {
              labels.add(c.progressLabel);
            }
          });
          await c.processBatch(lab.plan(b));
          expect(c.queue[1].stage, WorkStage.missing);
          expect(c.queue[1].canReconnect, isTrue);
          expect(c.queue[1].sourceDigest, lab.hashFor(2));
          expect(c.queue[1].attempt, 0);
          expect(c.queueWaitingCount, pause ? 1 : 0);
          expect(c.queueAttentionCount, 2);
          expect(c.queue.first.canRetry, isTrue);
          if (!pause) expect(labels, contains('Processing file 3 of 3…'));
          expect(b.calls, [lab.idFor(1), if (!pause) lab.idFor(3)]);
          final again = await lab.open(b);
          expect(again.queue.map((e) => e.stage), c.queue.map((e) => e.stage));
          await again.resumeWaiting();
          b.reject.clear();
          await again.retryFailures();
          expect(b.calls, [lab.idFor(1), lab.idFor(3), lab.idFor(1)]);
          expect(again.queue[1].stage, WorkStage.missing);
          expect(again.queueCompletedCount, 2);
        },
      );
    }
    test(
      'A $action failed original still pauses the other two plans',
      () async {
        final b = _RefreshedSources(replaced, target: 1);
        final c = await lab.open(b);
        await c.changePreference('pauseOnError', true);
        await c.processBatch(lab.plan(b));
        expect(c.queue.first.stage, WorkStage.missing);
        expect(c.queue.first.canRetry, isFalse);
        expect(c.queueWaitingCount, 2);
        expect(b.calls, [lab.idFor(1)]);
        final again = await lab.open(b);
        await again.resumeWaiting();
        expect(b.calls, [lab.idFor(1), lab.idFor(2), lab.idFor(3)]);
        expect(again.queue.first.stage, WorkStage.missing);
        expect(again.queueCompletedCount, 2);
      },
    );
  }
}
