// Dart · recovered_delivery_test.dart · Flutter · no eager library reads on cold launch
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/components/controls.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/workspace/delivery.dart';
import 'package:metadata_editor/workspace/save_screen.dart';

import 'delivery_test.dart' show DeliveryLab;
import 'workspace_recovery_test.dart' show source, idFor, hashFor, patch;

MediaSession recovered(
  int i, {
  bool cold = false,
  bool incomplete = false,
  String warning = 'Timing unavailable.',
  int? digest,
}) {
  final s = source(i);
  return source(
    i,
    Processing(
      id: idFor(i + 200),
      createdAt: DateTime.utc(2026),
      patch: const CameraPatch(make: '', model: ''),
      metadataPatch: patch,
      inspection: s.inspection,
      outputDisplayName: 'IMG_${1000 + i}.HEIC',
      planId: idFor(i + 500),
      outputDigest: hashFor(digest ?? i + 200),
      integrity: incomplete
          ? IntegrityReport(
              IntegrityStatus.incomplete,
              const [IntegrityCheck('Timing', 'notChecked', 'No timing data.')],
              [warning],
            )
          : const IntegrityReport(IntegrityStatus.verified, [
              IntegrityCheck('Media', 'passed', 'Same bytes.'),
            ], []),
      needsRecheck: cold,
    ),
  );
}

class RestoredDelivery extends DeliveryLab {
  RestoredDelivery(int count, {int? running}) {
    final rows = <Map<String, Object?>>[];
    sessions = List.generate(count, (n) {
      final i = n + 1;
      final s = recovered(i, cold: true);
      final out = s.processing!;
      rows.add(
        QueueItem(
          s.id,
          patch,
          status: running == i ? 'running' : 'completed',
          sourceDigest: s.sourceDigest,
          processingId: running == i ? null : out.id,
          planId: out.planId,
          reservedName: out.outputDisplayName,
        ).toMap(),
      );
      return s;
    });
    editorState = {'schemaVersion': 1, 'queue': rows};
  }
  int? altered, limited, unreadable, stale, wrongId;
  String warning = 'Timing unavailable.';
  Completer<void>? hold;
  @override
  Future<MediaSession> verifyReceipt(
    String sessionId,
    String processingId,
  ) async {
    checks.add(sessionId);
    final n = int.parse(sessionId.split('-').last);
    expect(processingId, idFor(n + 200));
    if (hold != null) await hold!.future;
    if (n == unreadable) throw const FormatException('Unavailable.');
    return recovered(
      n == wrongId ? 99 : n,
      cold: n == stale,
      incomplete: n == limited,
      warning: warning,
      digest: n == altered ? 44 : null,
    );
  }
}

void main() {
  Future<EditorController> open(RestoredDelivery b) async {
    final c = EditorController(b);
    addTearDown(c.dispose);
    await c.initialize();
    expect(c.error, isNull);
    return c;
  }

  test('100 completed files defer media reads until selected, preserving order and identity', () async {
    final b = RestoredDelivery(100);
    final c = await open(b);
    expect(c.queueCompletedCount, 100);
    expect(b.checks, isEmpty);
    final before = c.sessions;
    expect(() => deliveryTargets(before, {}), throwsFormatException);
    await c.checkRecoveredCopies([before[19], before[4]]);
    expect(c.error, isNull);
    expect(b.requested, isEmpty);
    expect(b.checks, [idFor(20), idFor(5)]);
    expect(c.sessions.map((e) => e.id), before.map((e) => e.id));
    final ready = c.sessions.where((s) => !s.processing!.needsRecheck);
    expect(ready.map((s) => s.id), [idFor(5), idFor(20)]);
    expect(deliveryTargets(ready, {}), hasLength(2));
    await c.deliverCopies(Destination.files, [before[3]]);
    expect(b.requested, isEmpty);
    expect(c.error, isNotNull);
  });

  test(
    'a native commit beyond the running checkpoint is rechecked at startup',
    () async {
      final b = RestoredDelivery(8, running: 5);
      final c = await open(b);
      expect(c.queueCompletedCount, 8);
      expect(b.checks, [idFor(5)]);
      expect(
        c.sessions.where((s) => !s.processing!.needsRecheck).single.id,
        idFor(5),
      );
      expect(b.calls, isEmpty);
    },
  );

  test('unreadable, stale, foreign and changed copies stay blocked. Verified siblings survive', () async {
    final b = RestoredDelivery(6)
      ..unreadable = 1
      ..stale = 3
      ..wrongId = 4
      ..altered = 6;
    final c = await open(b);
    await c.checkRecoveredCopies(c.sessions);
    expect(c.error, isNotNull);
    expect(b.checks, hasLength(6));
    expect(c.queueCompletedCount, 2);
    expect(c.completedCopies.map((e) => e.id), [idFor(2), idFor(5)]);
    expect(b.requested, isEmpty);
    expect(() => deliveryTargets(c.sessions, {}), throwsFormatException);
    b.unreadable = null;
    await c.checkRecoveredCopies([c.sessions.first]);
    expect(c.queueCompletedCount, 3);
    expect(c.error, isNull);
    expect(b.checks.last, idFor(1));
  });

  test('canceling a slow receipt ignores its late response and never opens a destination', () async {
    final b = RestoredDelivery(3)..hold = Completer<void>();
    final c = await open(b);
    final pending = c.checkRecoveredCopies(c.sessions);
    await Future<void>.delayed(Duration.zero);
    expect(c.progressLabel, contains('1 of 3'));
    await c.cancel();
    b.hold!.complete();
    await pending;
    expect(c.busy, isFalse);
    expect(b.checks, [idFor(1)]);
    expect(c.sessions.every((s) => s.processing!.needsRecheck), isTrue);
    expect(b.requested, isEmpty);
  });

  test('Cancel can refresh history without invalidating the same selected receipts', () async {
    final b = RestoredDelivery(3)..hold = Completer<void>();
    final c = await open(b);
    final before = c.sessions;
    final run = c.checkRecoveredCopies(before);
    await Future<void>.delayed(Duration.zero);
    await c.cancel();
    b.sessions = List.generate(3, (index) => recovered(index + 1, cold: true));
    b.hold!.complete();
    await run;
    expect(identical(c.sessions.first, before.first), isFalse);
    await c.checkRecoveredCopies(before);
    expect(c.error, isNull);
    expect(b.checks, [idFor(1), idFor(1), idFor(2), idFor(3)]);
    expect(c.sessions.every((s) => !s.processing!.needsRecheck), isTrue);
    expect(b.requested, isEmpty);
  });

  test('A refreshed token cannot approve changed bytes or warnings after confirmation', () async {
    final b = RestoredDelivery(1);
    final c = await open(b);
    await c.checkRecoveredCopies([recovered(1, cold: true, digest: 44)]);
    expect(c.error, isNotNull);
    expect(b.checks, isEmpty);
    await c.checkRecoveredCopies(c.sessions);
    expect(c.error, isNull);
    for (final changed in [
      recovered(1, digest: 44),
      recovered(1, incomplete: true),
      recovered(1, cold: true),
    ]) {
      await c.deliverCopies(
        Destination.files,
        [changed],
        acknowledgedIds: {idFor(201)},
      );
      expect(c.error, isNotNull);
      expect(b.requested, isEmpty);
    }
  });

  testWidgets(
    'Save first checks the selection, discards old consent, then requires fresh review',
    (t) async {
      final b = RestoredDelivery(2)..limited = 2;
      final c = await open(b);
      await t.pumpWidget(
        MaterialApp(
          home: SaveScreen(
            controller: c,
            copies: c.sessions,
            accepted: {idFor(202)},
          ),
        ),
      );
      await t.pumpAndSettle();
      Future<void> tap(String key) async {
        final f = find.byKey(Key(key));
        await t.ensureVisible(f);
        await t.pumpAndSettle();
        await t.tap(f);
        await t.pumpAndSettle();
      }

      expect(find.textContaining('Check before saving'), findsNWidgets(2));
      await tap('chooseOutput_${idFor(201)}');
      expect(find.text('Check copy'), findsOneWidget);
      await tap('deliverSelection');
      expect(b.checks, [idFor(2)]);
      expect(b.requested, isEmpty);
      final action = find.byKey(const Key('deliverSelection'));
      expect(t.widget<MainAction>(action).onPressed, isNull);
      expect(find.textContaining('Partially verified'), findsOneWidget);
      await tap('acceptOutput_${idFor(202)}');
      expect(t.widget<MainAction>(action).onPressed, isNotNull);
      await tap('deliverSelection');
      if (find.byKey(const Key('confirmDelivery')).evaluate().isNotEmpty) {
        await tap('confirmDelivery');
      }
      expect(b.requested, [Destination.files]);
      expect(b.sent.single['processingId'], idFor(202));
      expect(b.sent.single['acknowledgeIncomplete'], isTrue);
    },
  );
}
