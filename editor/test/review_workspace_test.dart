// Dart · review_workspace_test.dart · Flutter test · review never re-samples
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_form.dart';
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/workspace/documents.dart';
import 'package:metadata_editor/workspace/override_editor.dart';
import 'package:metadata_editor/workspace/post_review.dart';
import 'package:metadata_editor/workspace/review.dart';
import 'package:metadata_editor/workspace/storage.dart';

import 'fake_media_bridge.dart';

class _Storage extends FakeMediaBridge implements WorkspaceStorage {
  final writes = <String, MetadataPatch>{};
  bool unavailable = false;
  @override
  Future<MediaSession> processMetadata(String id, MetadataPatch patch) {
    writes[id] = patch;
    return super.processMetadata(id, patch);
  }

  @override
  Future<StorageSnapshot> storageSnapshot() async => const StorageSnapshot(
    sources: 40,
    history: 16,
    temporary: 0,
    previews: 2,
    count: 2,
    available: 1,
  );
  @override
  Future<StorageSnapshot> clearTemporary() async => storageSnapshot();
  @override
  Future<OutputReview> inspectOutput(String id, String output) async {
    if (unavailable) throw const FormatException('Test unavailable');
    return const OutputReview([
      InspectedTag('QuickTime', 'Camera', 'Apple'),
    ], null);
  }
}

void main() {
  test('an exception affects only its own values and restores a coordinate pair together', () {
    final item = FileOverride(
      MetadataPatch(values: {'latitude': 2, 'longitude': -5, 'iso': 450}),
      {'model'},
    );
    final filtered = item.restore('latitude');
    expect(filtered.keep, {'latitude', 'longitude', 'model'});
    expect(filtered.patch.values, {'iso': 450});
    expect(item.patch.values, hasLength(3));
    final common = commonValues([item.patch, filtered.patch]);
    expect(common, {'iso': 450});
    expect(
      commonValues([
        item.patch,
        MetadataPatch(values: {'make': 'Apple'}),
      ]),
      isEmpty,
    );
  });
  test(
    'differences distinguish absent, retained, edit, removal and unsupported',
    () {
      final item = fixture(
        additionalMetadata: {'iso': '100', 'software': '1.0'},
      );
      final rows = changesFor(
        item,
        MetadataPatch(
          values: {'iso': 100.0, 'make': 'New', 'title': 'My edit'},
          removals: ['software', 'hostComputer'],
        ),
        {'iso', 'make', 'model', 'title', 'software', 'hostComputer'},
        requested: {'fNumber'},
      );
      final seen = {for (final item in rows) item.key: item.kind};
      expect(seen['iso'], ChangeKind.retained);
      expect(seen['make'], ChangeKind.changed);
      expect(seen['title'], ChangeKind.added);
      expect(seen['software'], ChangeKind.removed);
      expect(seen['hostComputer'], ChangeKind.clearIfPresent);
      expect(seen['fNumber'], ChangeKind.unavailable);
      expect(rows.singleWhere((d) => d.key == 'iso').description, '100');
    },
  );
  test(
    'storage estimates allow sequential staging, capacity remains optional',
    () {
      final item = fixture(), bytes = item.inspection.byteCount;
      final a = SpaceEstimate([item, item], autoSave: true);
      expect(a.output, 2 * bytes);
      expect(a.working, 5 * bytes);
      expect(a.low(null), false);
      expect(a.low(5 * bytes - 1), true);
      expect(SpaceEstimate([item, item], autoSave: false).working, 3 * bytes);
      expect(
        () => StorageSnapshot.decode({
          'count': 0,
          'previews': 0,
          'history': 0,
          'temporary': -1,
          'sources': 0,
        }),
        throwsFormatException,
      );
      expect(
        () => OutputReview.from({'entries': [], 'preview': Uint8List(2097153)}),
        throwsFormatException,
      );
    },
  );

  Future<void> tap(WidgetTester tester, String key) async {
    final f = find.byKey(Key(key));
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await tester.pumpAndSettle();
  }

  testWidgets(
    'low space stops one-tap writing, excluding and restoring fields keep sibling plans',
    (tester) async {
      await tester.runAsync(loadCameraProfiles);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      const third = '00000000-0000-4000-8000-000000000004';
      final bridge = _Storage()
        ..sessions = [fixture(), fixture(id: nextOutputId), fixture(id: third)];
      final c = EditorController(bridge);
      addTearDown(c.dispose);
      await c.initialize();
      c.batchSelection.addAll(c.sessions.map((s) => s.id));
      c.startBatchEditing();
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme(),
          home: Scaffold(
            body: MetadataForm(
              controller: c,
              session: c.sessions.first,
              batch: true,
              fillAvailableSpace: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tap(tester, 'changeSources');
      await tap(tester, 'selectAllFiles');
      expect(tester.widget<Text>(find.text('Use 0 files')).data, isNotNull);
      await tap(tester, 'selectAllFiles');
      await tap(tester, 'include-$third');
      await tap(tester, 'applySelection');
      await tap(tester, 'processCopy');
      expect(bridge.writes, isEmpty);
      expect(find.textContaining('Space may run out'), findsOneWidget);
      final reserved = Map.of(bridge.reservedOutputNames);
      await tap(tester, 'reviewFile-$nextOutputId');
      await tap(tester, 'restore-$nextOutputId-iso');
      expect(bridge.writes, isEmpty);
      await tap(tester, 'editFile-$nextOutputId');
      await tap(tester, 'exceptionMode-make');
      await tester.tap(find.text('Set value').last);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('exceptionValue-make')),
        'Only this file',
      );
      await tap(tester, 'useExceptions');
      await tap(tester, 'primaryreviewAction');
      expect(bridge.writes.keys.toSet(), {sourceId, nextOutputId});
      expect(bridge.writes[sourceId]!.values['iso'], isNotNull);
      expect(bridge.writes[nextOutputId]!.values['iso'], isNull);
      expect(bridge.writes[sourceId]!.values['make'], 'Apple');
      expect(bridge.writes[nextOutputId]!.values['make'], 'Only this file');
      expect(
        bridge.writes[sourceId]!.values['dateTimeOriginal'],
        bridge.writes[nextOutputId]!.values['dateTimeOriginal'],
      );
      for (final item in c.queue) {
        expect(item.reservedName, reserved[item.sessionId]);
      }
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'readback unavailable is explicit, and manual retry inspects the output',
    (tester) async {
      final s = fixture(status: IntegrityStatus.verified);
      final storage = _Storage()..unavailable = true;
      await tester.pumpWidget(
        MaterialApp(
          home: CompareCopy(source: s, output: s.processing!, store: storage),
        ),
      );
      await tester.pumpAndSettle();
      final retry = find.text('Read the copy again');
      await tester.scrollUntilVisible(
        retry,
        260,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('saved receipt'), findsOneWidget);
      storage.unavailable = false;
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(retry, findsNothing);
      expect(find.textContaining('Device and software'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
