// Dart · precision_recovery.dart · Windows Flutter host · controller replay and interrupted jobs
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_patch.dart';

import '../workspace_recovery_test.dart' as lab;
import '../simulator_fields.dart';

class JsonJournal extends lab.DurableLab {
  JsonJournal(super.count, MediaKind kind) : super(kind: kind) {
    fieldsByFormat = {
      for (final k in MediaKind.values)
        k.name: (k.isImage ? imageFields : videoFields).toList(),
    };
  }
  @override
  Future<void> saveEditorState(Map<String, Object?> state) =>
      super.saveEditorState(
        (jsonDecode(jsonEncode(state)) as Map).cast<String, Object?>(),
      );
  @override
  Future<Map<String, Object?>> loadEditorState() async =>
      (jsonDecode(jsonEncode(await super.loadEditorState())) as Map)
          .cast<String, Object?>();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('Different coordinate after a lost reply stays blocked', () async {
    final labBridge = JsonJournal(1, MediaKind.png)
      ..returnedPatch = MetadataPatch(
        values: {'latitude': -35.35002, 'longitude': 179.8},
      )
      ..lostReply.add(lab.idFor(1));
    final c = await lab.open(labBridge);
    await c.processBatch({
      lab.idFor(1): MetadataPatch(
        values: {'latitude': -35.35, 'longitude': 179.8},
      ),
    });
    expect(labBridge.calls, hasLength(1));
    expect(c.completedCopies, isEmpty);
    expect(c.queueFailedCount, 1);
    final reopened = await lab.open(labBridge);
    expect(reopened.completedCopies, isEmpty);
    expect(labBridge.calls, hasLength(1));
  });
  for (final k in MediaKind.values) {
    test(
      '100 ${k.name} jobs interrupted, persisted, 10 lost replies, 6 actual errors, restart and retry',
      () async {
        final random = Random(99554 + k.index);
        final selected = (await loadCameraProfiles()).firstWhere(
          (p) => p.id == 'apple-iphone-15-pro-max',
        );
        final p =
            const RandomizationSettings(
              latitude: -35.35,
              locationRadiusMeters: 0,
              longitude: 179.8,
              altitude: -7.25,
              shutters: [1 / 120],
            ).generate(
              selected,
              selected.cameras.first,
              k,
              random,
              DateTime.utc(2026, 12, 31, 19, 20, 30),
              supportedFields: k.isImage ? imageFields : videoFields,
            );
        expect(p.validate(image: k.isImage), isNull);
        final b = JsonJournal(100, k)
          ..metadataLease = Completer<void>()
          ..returnedPatch = MetadataPatch(
            values: {
              ...p.values,
              'exposureTime': 0.008333333333333337,
              'latitude': -35.35000000000001,
            },
          );
        final errors = {
          for (final i in [3, 17, 32, 57, 78, 96]) lab.idFor(i),
        };
        b.reject.addAll(errors);
        b.lostReply.addAll({for (int i = 1; i <= 100; i += 10) lab.idFor(i)});
        final first = await lab.open(b);
        final task = first.processBatch({for (final s in b.sessions) s.id: p});
        await Future<void>.delayed(Duration.zero);
        expect(b.calls, [lab.idFor(1)], reason: first.error);
        first.pauseForResources(memoryPressure: true);
        b.metadataLease!.complete();
        await task;
        expect(first.queueWaitingCount, 99);
        expect(first.queueCompletedCount, 1);
        final plans = {
          for (final q in first.queue) q.sessionId: (q.planId, q.reservedName),
        };
        expect(plans.values.map((e) => e.$2).toSet().length, 100);
        final resume = await lab.open(b);
        expect(resume.ready, isTrue, reason: resume.error);
        await resume.resumeWaiting();
        expect(resume.queueFailedCount, errors.length, reason: resume.error);
        expect(resume.queueCompletedCount, 100 - errors.length);
        expect(resume.queueWaitingCount, 0);
        expect(b.calls, hasLength(100));
        expect(b.checks.toSet().containsAll(b.lostReply), isTrue);
        final completed = {
          for (final q in resume.queue)
            if (q.stage == WorkStage.completed) q.sessionId: q.processingId,
        };
        final second = await lab.open(b);
        b.reject.clear();
        await second.retryFailures();
        expect(second.queueCompletedCount, 100, reason: second.error);
        expect(second.queueFailedCount, 0);
        expect(second.damagedJobs, 0);
        expect(b.calls.skip(100).toSet(), errors);
        expect(b.calls, hasLength(106));
        final verified = await lab.open(b);
        expect(verified.queue, hasLength(100));
        expect(verified.completedCopies, hasLength(100));
        expect(
          verified.completedCopies
              .map((s) => s.processing!.outputDigest)
              .toSet(),
          hasLength(100),
        );
        expect(
          verified.completedCopies.map((s) => s.processing!.id).toSet(),
          hasLength(100),
        );
        for (final q in verified.queue) {
          expect(q.stage, WorkStage.completed);
          expect((q.planId, q.reservedName), plans[q.sessionId]);
          expect(q.patch.equivalent(p), isTrue);
          expect(q.attempt, errors.contains(q.sessionId) ? 2 : 1);
          if (completed.containsKey(q.sessionId)) {
            expect(q.processingId, completed[q.sessionId]);
          }
        }
        await verified.retryFailures();
        await verified.resumeWaiting();
        expect(b.calls, hasLength(106));
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );
  }
  test('A batch larger than 100 cannot write the first 100 silently', () async {
    final b = JsonJournal(101, MediaKind.png);
    final c = await lab.open(b);
    await c.processBatch(lab.plan(b));
    expect(c.error, contains('100'));
    expect(b.calls, isEmpty);
    expect(b.reservations, 0);
  });
}
