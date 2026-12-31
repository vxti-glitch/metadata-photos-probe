// Dart · draft_filenames_test.dart · Flutter · exact names across edits and recovery
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/metadata_form.dart';
import 'package:metadata_editor/workspace/filenames.dart';

import 'form_test_helpers.dart';
import 'preferences_test.dart' show PreferredLab;
import 'workspace_recovery_test.dart' show open;

class _ReservationLab extends PreferredLab {
  _ReservationLab(super.n);
  bool rejectNames = false;
  @override
  Future<Map<String, String>> reserveFilenames(
    Map<String, String> stems,
  ) async {
    if (rejectNames) {
      throw const FormatException('Couldn’t reserve this set of names.');
    }
    return super.reserveFilenames(stems);
  }
}

Future<void> tap(WidgetTester t, String key) async {
  final target = find.byKey(Key(key));
  await t.ensureVisible(target);
  await t.pumpAndSettle();
  await t.tap(target);
  await t.pumpAndSettle();
}

Future<EditorController> draft(WidgetTester t, PreferredLab b) async {
  t.view.physicalSize = const Size(430, 932);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  await t.runAsync(loadCameraProfiles);
  final c = await open(b);
  await c.changePreference(
    'names',
    const NameOptions(style: NamingStyle.counter, prefix: 'Day_').toMap(),
  );
  c.batchSelection.addAll(c.sessions.map((s) => s.id));
  c.startBatchEditing();
  await t.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: MetadataForm(
          controller: c,
          session: c.selected!,
          batch: true,
          fillAvailableSpace: true,
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  return c;
}

Future<void> rename(WidgetTester t, String prefix) async {
  await expandManualEditing(t);
  await tap(t, 'editFilenames');
  await t.enterText(find.byType(TextField).first, prefix);
  await t.pumpAndSettle();
  await tap(t, 'saveNames');
}

void main() {
  testWidgets(
    'undo and redo restore each reserved name before creating files',
    (t) async {
      final b = _ReservationLab(3);
      final c = await draft(t, b);
      final first = Map.of(b.reservedOutputNames);
      expect(
        first.values,
        orderedEquals(['Day_0001.HEIC', 'Day_0002.HEIC', 'Day_0003.HEIC']),
      );
      await rename(t, 'Sun_');
      final renamed = Map.of(b.reservedOutputNames);
      expect(renamed.values.first, 'Sun_0001.HEIC');
      await tap(t, 'undoEdit');
      expect(b.reservedOutputNames, first);
      await tap(t, 'redoEdit');
      expect(b.reservedOutputNames, renamed);
      await tap(t, 'primaryeditAction');
      await tap(t, 'primaryreviewAction');
      expect({
        for (final row in c.queue) row.sessionId: row.reservedName,
      }, renamed);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'retry an undo after a reservation failure without moving history',
    (t) async {
      final b = _ReservationLab(2);
      await draft(t, b);
      final original = Map.of(b.reservedOutputNames);
      await rename(t, 'Rain_');
      b.rejectNames = true;
      await tap(t, 'undoEdit');
      expect(b.reservedOutputNames.values.first, 'Rain_0001.HEIC');
      expect(b.calls, isEmpty);
      b.rejectNames = false;
      await tap(t, 'undoEdit');
      expect(b.reservedOutputNames, original);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('restoring excluded sources also restores sequential numbers', (
    t,
  ) async {
    final b = _ReservationLab(3);
    final c = await draft(t, b);
    final first = Map.of(b.reservedOutputNames);
    final id = c.sessions.first.id;
    await tap(t, 'changeSources');
    await tap(t, 'include-$id');
    await tap(t, 'applySelection');
    final reduced = Map.of(b.reservedOutputNames);
    expect(reduced, isNot(first));
    await tap(t, 'undoEdit');
    expect(b.reservedOutputNames, first);
    await tap(t, 'redoEdit');
    expect(b.reservedOutputNames, reduced);
    await tap(t, 'primaryeditAction');
    await tap(t, 'primaryreviewAction');
    expect({
      for (final row in c.queue) row.sessionId: row.reservedName,
    }, Map.of(reduced)..remove(id));
  });

  testWidgets('a successful new selection clears a failed name reservation', (
    t,
  ) async {
    final b = _ReservationLab(3)..rejectNames = true;
    final c = await draft(t, b);
    expect(b.reservedOutputNames, isEmpty);
    b.rejectNames = false;
    await tap(t, 'changeSources');
    await tap(t, 'include-${c.sessions.last.id}');
    await tap(t, 'applySelection');
    expect(b.reservedOutputNames.length, 2);
    await tap(t, 'primaryeditAction');
    expect(find.byKey(const Key('primaryreviewAction')), findsOneWidget);
    await tap(t, 'primaryreviewAction');
    expect(
      c.queue.map((q) => q.reservedName),
      orderedEquals(['Day_0001.HEIC', 'Day_0002.HEIC']),
    );
  });
}
