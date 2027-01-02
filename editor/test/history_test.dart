// Dart · history_test.dart · Flutter · retention, retry and safe reuse
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/workspace/delivery.dart';
import 'package:metadata_editor/workspace/history.dart';
import 'package:metadata_editor/workspace/history_screen.dart';
import 'package:metadata_editor/workspace/storage.dart';

import 'delivery_test.dart' show DeliveryLab;
import 'workspace_recovery_test.dart' show source, patch, open, plan, idFor;

class HistoryLab extends DeliveryLab implements WorkspaceStorage, VersionStore {
  HistoryLab(int n) {
    sessions = List.generate(n, (i) => source(i + 1));
  }
  int cleanCount = 0;
  final Map<String, MediaSession> old = {};
  @override
  Future<StorageSnapshot> storageSnapshot() async => StorageSnapshot(
    available: 3400000000,
    sources: 2381234,
    history: 4352770,
    previous: 11000,
    summaries: 2130,
    temporary: cleanCount == 0 ? 231000 : 0,
    previews: cleanCount == 0 ? 12300 : 0,
    count: sessions.length,
  );
  @override
  Future<StorageSnapshot> clearTemporary() async {
    cleanCount++;
    return storageSnapshot();
  }

  @override
  Future<OutputReview> inspectOutput(
    String sessionId,
    String processingId,
  ) async => throw const FormatException('No thumbnail.');
  @override
  Future<MediaSession> restoreVersion(
    String sessionId,
    String processingId,
  ) async {
    final item = old[processingId]!;
    sessions = [
      for (final s in sessions)
        if (s.id == sessionId) item else s,
    ];
    return item;
  }
}

void main() {
  test('summary stores common settings, no plaintext caption, file path, GPS or digest', () {
    final p = MetadataPatch(
      values: {
        'make': 'Apple',
        'title': 'PRIVATE',
        'latitude': 39.12345,
        'longitude': -71.23456,
        'imageDirection': 230,
        'iso': 200,
      },
      removals: ['artist'],
    );
    final q = MetadataPatch(
      values: {...p.values, 'iso': 250},
      removals: p.removals,
    );
    final run = ProcessingRun.capture([
      QueueItem(idFor(1), p, message: 'private.jpg'),
      QueueItem(idFor(2), q),
    ]);
    final text = jsonEncode(run.toMap());
    for (final secret in [
      'PRIVATE',
      'private.jpg',
      '39.12345',
      '-71.23456',
      '230.0',
      'sourceDigest',
      'reservedName',
    ]) {
      expect(text, isNot(contains(secret)));
    }
    final saved = ProcessingRun.read(jsonDecode(text));
    expect(saved.mixed, isTrue);
    expect(saved.reusable!.values, {'make': 'Apple'});
    expect(saved.reusable!.removals, {'artist'});
    expect(saved.fields, contains('latitude'));
    expect(reusableSettings(MetadataPatch(values: {'title': 'alone'})), isNull);
  });
  test('a saved run cannot reuse fields that are absent from its summary', () {
    final run = ProcessingRun.capture([
      QueueItem(idFor(1), MetadataPatch(values: {'make': 'Lab', 'iso': 160})),
    ]);
    final original = run.toMap();
    final bad = [
      {
        ...original,
        'fields': ['make'],
      },
      {
        ...original,
        'fields': ['iso', 'make', 'iso'],
      },
      {
        ...original,
        'reuse': MetadataPatch(removals: {'artist'}).toMap(),
      },
    ];
    for (final row in bad) {
      expect(() => ProcessingRun.read(row), throwsFormatException);
      final recovered = ActivityLog.restore({
        'activity': [row, original],
      });
      expect(recovered.damaged, 1);
      expect(recovered.entries.single.reusable!.values, {
        'make': 'Lab',
        'iso': 160,
      });
    }
  });

  test(
    'one damaged summary cannot block a good summary, preset, or project',
    () async {
      final b = HistoryLab(1);
      final c = await open(b);
      await c.savePreset('Street', patch);
      await c.processBatch(plan(b), presetId: c.presets.single.id);
      final previous = c.activity.entries.single;
      final bad = {...previous.toMap(), 'started': 'bad'};
      b.editorState = {
        ...b.editorState,
        'activity': [bad, previous.toMap(), previous.toMap(), null],
        'versionLimit': 1.0,
      };
      final next = await open(b);
      expect(next.activity.damaged, 3);
      expect(next.activity.entries.single.presetLabel(next.presets), 'Street');
      expect(next.activity.versions, 10);
      expect(next.queue.single.stage, WorkStage.completed);
      expect(next.sessions.single.processing, isNotNull);
      expect(next.ready, isTrue);
    },
  );
  test('resume and retry update a single entry, save receipts survive startup, reuse stages a draft', () async {
    final b = HistoryLab(3)..reject.add(idFor(2));
    final c = await open(b);
    await c.processBatch(plan(b));
    final summary = c.activity.entries.single;
    expect(summary.completed, 2);
    expect(summary.issues, 1);
    await c.deliverCopies(Destination.files, c.completedCopies);
    expect(c.activity.entries.single.confirmed, 2);
    final next = await open(b);
    expect(next.activity.entries.single.confirmed, 2);
    b.reject.clear();
    await next.retryFailures();
    final done = next.activity.entries.single;
    expect(done.id, summary.id);
    expect(done.files[1].attempt, 2);
    expect(done.completed, 3);
    expect(done.confirmed, 2);
    expect(next.currentResults(done), hasLength(3));
    expect(b.calls, [idFor(1), idFor(2), idFor(3), idFor(2)]);
    b.batchImportResult = [source(9)];
    await next.useRun(done, photos: false);
    expect(next.selected?.id, idFor(9));
    expect(next.pendingPreset?.patch.values, patch.values);
    expect(b.calls, hasLength(4));
  });
  test('unconfirmed handoff cannot be overwritten, unresolved receipts remain independent of summary clearing', () async {
    final b = HistoryLab(1);
    final c = await open(b);
    await c.processBatch(plan(b));
    b.drop = true;
    await c.deliverCopies(Destination.photos, c.completedCopies);
    expect(c.activity.entries.single.pending, 1);
    await c.preferencesForHistory(clear: true);
    expect(c.unconfirmedSaves, hasLength(1));
    expect(c.queue, hasLength(1));
    await c.processBatch(plan(b));
    expect(b.calls, hasLength(1));
    await c.checkDestination(c.unconfirmedSaves.single, false);
    await c.processBatch(plan(b));
    expect(b.calls, hasLength(2));
  });
  test(
    'limiting or disabling activity never discards working copies or retries',
    () async {
      final b = HistoryLab(1);
      final c = await open(b);
      for (int i = 0; i < 12; i++) {
        await c.processBatch(plan(b));
      }
      expect(c.activity.entries.length, 12);
      final latest = c.activity.entries.first;
      await c.preferencesForHistory(keep: 10, versions: 3);
      final app = await open(b);
      expect(app.activity.entries.length, 10);
      expect(app.activity.entries.first.id, latest.id);
      expect(app.activity.versions, 3);
      b.stateSaveError = StateError('unavailable');
      await app.preferencesForHistory(clear: true);
      expect(app.activity.entries.length, 10);
      b.stateSaveError = null;
      await app.preferencesForHistory(keep: 0);
      b.reject.add(idFor(1));
      await app.processBatch(plan(b));
      expect(app.activity.entries, isEmpty);
      expect(app.queue.single.canRetry, isTrue);
      expect(app.sessions.length, 1);
      final again = await open(b);
      expect(again.activity.limit, 0);
      expect(again.queue.single.canRetry, isTrue);
    },
  );
  test('verified older result detaches its completed queue without processing again', () async {
    final b = HistoryLab(1);
    final c = await open(b);
    await c.processBatch(plan(b));
    final old = c.sessions.first;
    final id = old.processing!.id;
    b.old[id] = old;
    await c.processBatch(plan(b));
    await c.restoreVersion(old.id, id);
    expect(c.queue, isEmpty);
    expect(c.sessions.first.processing!.id, id);
    expect(c.currentResults(c.activity.entries.last), hasLength(1));
    expect(c.currentResults(c.activity.entries.first), isEmpty);
    expect(c.acknowledgedProcessingId, isNull);
    expect(b.calls, hasLength(2));
  });
  Future<void> press(WidgetTester t, String id) async {
    final f = find.byKey(Key(id));
    if (f.evaluate().isEmpty) {
      await t.scrollUntilVisible(
        f,
        210,
        scrollable: find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
    }
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
  }

  testWidgets(
    'history row exposes one-file retry, temporary cleanup preserves results, clear is separate',
    (t) async {
      await t.binding.setSurfaceSize(const Size(393, 852));
      addTearDown(() => t.binding.setSurfaceSize(null));
      final b = HistoryLab(2)..reject.add(idFor(2));
      final c = await open(b);
      await c.processBatch(plan(b));
      b.reject.clear();
      await t.pumpWidget(MaterialApp(home: HistoryScreen(controller: c)));
      await t.pumpAndSettle();
      await press(t, 'run_${c.activity.active}');
      await press(t, 'historyRetry_${idFor(2)}');
      expect(c.activity.entries.single.completed, 2);
      expect(b.calls, hasLength(3));
      await press(t, 'settingsDestinationBack');
      await press(t, 'storageDetails');
      await press(t, 'cleanTemporary');
      expect(b.cleanCount, 0);
      await press(t, 'confirmTemporary');
      expect(b.cleanCount, 1);
      expect(c.disk!.temporary, 0);
      expect(c.sessions, hasLength(2));
      await press(t, 'settingsDestinationBack');
      await press(t, 'clearHistory');
      await press(t, 'clearHistoryConfirm');
      expect(c.activity.entries, isEmpty);
      expect(c.completedCopies, hasLength(2));
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'retention and storage work at large text sizes without deleting a project',
    (t) async {
      await t.binding.setSurfaceSize(const Size(320, 650));
      addTearDown(() => t.binding.setSurfaceSize(null));
      t.platformDispatcher.textScaleFactorTestValue = 1.7;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      final b = HistoryLab(1);
      final c = await open(b);
      await t.pumpWidget(MaterialApp(home: HistoryScreen(controller: c)));
      await t.pumpAndSettle();
      await press(t, 'retentionDetails');
      await press(t, 'versions_1');
      await press(t, 'confirmRetention');
      expect(c.activity.versions, 1);
      await press(t, 'settingsDestinationBack');
      await press(t, 'storageDetails');
      await press(t, 'refreshStorage');
      expect(c.disk?.count, 1);
      expect(b.cleanCount, 0);
      expect(t.takeException(), isNull);
    },
  );
}
