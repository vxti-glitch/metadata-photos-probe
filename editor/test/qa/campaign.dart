// Dart · campaign.dart · Flutter production controller with synthetic in-memory platform replies.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_dates.dart';
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/workspace/delivery.dart';

import '../workspace_recovery_test.dart' as lab;
import 'precision_recovery.dart' show JsonJournal;
import '../simulator_fields.dart';

const seed = 107297;
Random replay(int i) => Random(seed + i);
const examples = [
  'Ångström',
  'Ελλάδα',
  '東京',
  'Gdańsk',
  'عمان',
  '👩‍💻',
  'שלום',
];
const codec = StandardMethodCodec();

String two(int n) => n.toString().padLeft(2, '0');

Future<EditorController> ready(JsonJournal b) async {
  final c = EditorController(b);
  await c.initialize();
  expect(c.ready, true, reason: c.error);
  expect(c.busy, false);
  return c;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('12,000 signed offsets preserve the instant across JSON, platform and header dates', () {
    final years = [
      1905,
      1938,
      1969,
      1970,
      1999,
      2000,
      2001,
      2024,
      2025,
      2026,
      2038,
      2040,
      2050,
      2099,
    ];
    final random = replay(1);
    for (var i = 0; i < 12000; i++) {
      final minutes = (i % 3 == 0
          ? [0, 345, 765, -210, -570, 840, -840][i % 7]
          : random.nextInt(1681) - 840);
      final offset =
          '${minutes < 0 ? '-' : '+'}${two(minutes.abs() ~/ 60)}:${two(minutes.abs() % 60)}';
      final start = DateTime.utc(
        years[i % years.length],
        1 + random.nextInt(12),
        1 + random.nextInt(28),
        random.nextInt(24),
        random.nextInt(60),
        random.nextInt(60),
      );
      final wall = start
          .toIso8601String()
          .substring(0, 19)
          .replaceAll('-', ':')
          .replaceAll('T', ' ');
      final p = MetadataPatch(
        values: {
          for (final field in sharedDateOffsets.keys) field: wall,
          for (final field in sharedDateOffsets.values) field: offset,
        },
      );
      final result = resolveMovieHeaderDates(datesForMedia(p, image: false));
      final reason = 'seed ${seed + 1} index $i offset $offset time $wall';
      expect(result.values, hasLength(9), reason: reason);
      expect(result.values.values.toSet().length, 1, reason: reason);
      expect(
        DateTime.parse(result.values.values.first as String),
        start.subtract(Duration(minutes: minutes)),
        reason: reason,
      );
      final encoded = codec.encodeSuccessEnvelope(
        jsonDecode(jsonEncode(result.toMap())),
      );
      final q = MetadataPatch.decode(codec.decodeEnvelope(encoded));
      expect(q.equivalent(result), isTrue, reason: reason);
      final restored = datesForMedia(
        q,
        image: true,
        keptOffsets: {for (final k in sharedDateOffsets.values) k: offset},
      );
      expect(restored.values, p.values, reason: reason);
    }
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('seeded state machine preserves identities, restores checkpoints, rejects stale completions', () async {
    final profiles = await loadCameraProfiles();
    final timer = Stopwatch()..start();
    var failures = 0,
        transitions = 0,
        batches = 0,
        lost = 0,
        files = 0,
        restarts = 0,
        cycles = 0;
    final samples = <int>[];
    for (var i = 0; i < 1040; i++) {
      final r = replay(i + 10);
      final n = 2 + r.nextInt(8);
      final k = MediaKind.values[r.nextInt(MediaKind.values.length)];
      final b = JsonJournal(0, k)
        ..batchImportResult = List.generate(
          n,
          (j) => lab.source(j + 1, null, k),
        );
      var c = await ready(b);
      final device = profiles[r.nextInt(profiles.length)];
      final fields = k.isImage ? imageFields : videoFields;
      final patch =
          RandomizationSettings(
            pastDays: r.nextInt(365) + 1,
            locationRadiusMeters: r.nextInt(10000).toDouble(),
            longitude: i.isEven ? 179.99 : -120.0,
            latitude: i % 3 == 0 ? 89.995 : -45.0,
          ).generate(
            device,
            device.cameras[r.nextInt(device.cameras.length)],
            k,
            r,
            DateTime.utc(2026, 12, 31),
            supportedFields: fields,
          );
      final reason =
          'seed ${seed + i + 10} n=$n type=${k.name} model=${device.id}';
      expect(patch.validate(image: k.isImage), isNull, reason: reason);
      final scheme = ['system', 'light', 'dark'][r.nextInt(3)];
      void idle() {
        expect(c.busy, false, reason: reason);
        expect(
          c.sessions.map((s) => s.id).toSet().length,
          c.sessions.length,
          reason: reason,
        );
        expect(
          c.queue.map((q) => q.planId).toSet().length,
          c.queue.length,
          reason: reason,
        );
        expect(
          c.sessions.every(
            (s) =>
                s.sourceDigest == lab.hashFor(int.parse(s.id.split('-').last)),
          ),
          true,
          reason: reason,
        );
        transitions++;
      }

      try {
        await c.importBatch(photos: r.nextBool());
        idle();
        expect(c.batchSelection, hasLength(n), reason: reason);
        final edits = {for (final entry in c.sessions) entry.id: patch};
        final problem = lab.idFor(1 + r.nextInt(n));
        if (i % 4 == 0) {
          b.reject.add(problem);
          failures++;
        } else if (i % 4 == 1) {
          b.lostReply.add(problem);
          lost++;
        }
        if (i % 7 == 0) {
          await c.savePreset(
            '${examples[(i ~/ 7) % examples.length]} $i',
            patch,
          );
          expect(
            c.presets.single.patch.equivalent(patch),
            true,
            reason: reason,
          );
          idle();
        }
        if (i % 5 == 1) b.metadataLease = Completer<void>();
        final inFlight = b.reject.contains(lab.idFor(1)) ? 2 : 1;
        final start = c.processBatch(edits);
        if (b.metadataLease != null) {
          await Future<void>.delayed(Duration.zero);
          expect(c.busy, true, reason: reason);
          expect(b.calls.length, inFlight, reason: reason);
          c.pauseAfterCurrent();
          await c.processBatch(edits);
          expect(b.calls.length, inFlight, reason: reason);
          await c.setAppearance(scheme);
          b.metadataLease!.complete();
        }
        await start;
        idle();
        expect(c.queue.length, n, reason: '$reason ${c.error}');
        if (b.metadataLease != null) {
          expect(c.queueWaitingCount, n - inFlight, reason: reason);
        } else {
          await c.setAppearance(scheme);
        }
        final names = {
          for (final q in c.queue) q.sessionId: (q.reservedName, q.planId),
        };
        expect(
          names.values.map((v) => v.$1).toSet(),
          hasLength(n),
          reason: reason,
        );
        if (i % 3 == 0 || b.metadataLease != null) {
          await Future<void>.delayed(Duration.zero);
          c.dispose();
          c = await ready(b);
          restarts++;
          idle();
          expect(c.appearance, scheme, reason: reason);
          if (i % 7 == 0) {
            expect(
              c.presets.single.patch.equivalent(patch),
              true,
              reason: reason,
            );
          }
        }
        if (c.queueWaitingCount > 0) {
          await c.resumeWaiting();
          idle();
        }
        expect(
          c.queueFailedCount,
          b.reject.length,
          reason: '$reason ${c.error}',
        );
        if (b.reject.isNotEmpty) {
          b.reject.clear();
          await c.retryFailures();
          idle();
        }
        expect(c.queueCompletedCount, n, reason: reason);
        expect(
          c.completedCopies.map((e) => e.processing!.id).toSet(),
          hasLength(n),
          reason: reason,
        );
        expect(b.calls.length, n + (i % 4 == 0 ? 1 : 0), reason: reason);
        for (final q in c.queue) {
          expect(
            (q.reservedName, q.planId),
            names[q.sessionId],
            reason: reason,
          );
          expect(q.patch.equivalent(patch), true, reason: reason);
          expect(
            q.matches(c.sessions.firstWhere((s) => s.id == q.sessionId)),
            true,
            reason: reason,
          );
        }
        if (i % 8 == 0) {
          await c.deliverCopies(Destination.files, c.completedCopies.toList());
          expect(b.exports, 1, reason: '$reason ${c.error}');
          idle();
          cycles++;
        }
        batches++;
        files += n;
        if (i % 100 == 0) samples.add(ProcessInfo.currentRss);
      } finally {
        c.dispose();
      }
    }
    expect(batches, 1040);
    expect(cycles, 130);
    expect(failures, 260);
    expect(lost, 260);
    expect(transitions, greaterThan(3000));
    stdout.writeln(
      'QA_STRESS ${jsonEncode({"baseSeed": seed, "batchConfigurations": batches, "files": files, "transitions": transitions, "cycles": cycles, "restarts": restarts, "lostReplies": lost, "rejected": failures, "wallMs": timer.elapsedMilliseconds, "workerRss": samples})}',
    );
  }, timeout: const Timeout(Duration(minutes: 10)));

  test('duplicate export gestures, cancelled destination and retry do not cause another write', () async {
    final b = JsonJournal(0, MediaKind.png)
      ..importResult = lab.source(1, null, MediaKind.png);
    final c = await ready(b);
    addTearDown(c.dispose);
    await c.importBatch(photos: false);
    await c.processMetadata(lab.patch);
    expect(c.canExport, true, reason: c.error);
    b.pendingExport = Completer<bool>();
    final first = c.exportFiles();
    await Future.wait([for (var i = 0; i < 24; i++) c.exportFiles()]);
    expect(b.exports, 1);
    b.pendingExport!.complete(false);
    await first;
    expect(c.canExport, true);
    b.pendingExport = null;
    b.exportError = PlatformException(code: 'ERR_EXPORT_FAILED');
    await c.exportFiles();
    expect(c.error, isNotNull);
    b.exportError = null;
    await c.exportFiles();
    expect(c.error, isNull);
    expect(b.calls.length, 1);
    expect(b.exports, 3);
    expect(b.exportedProcessingId, c.sessions.single.processing!.id);
  });
}
