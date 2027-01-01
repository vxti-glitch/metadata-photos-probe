// Dart · review_preflight_test.dart · Flutter · repeat the native preflight on the exact draft.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/metadata_form.dart';
import 'package:metadata_editor/workspace/storage.dart';

import 'draft_filenames_test.dart' show tap;
import 'preferences_test.dart' show PreferredLab;
import 'qa/matrix.dart' show configure, displays, frame;
import 'qa/visual_windows.dart' show prepareEditorAssets;
import 'workspace_recovery_test.dart' show open;

class _Preflight extends PreferredLab {
  _Preflight(super.n);
  int? bytes = 3000000000;
  int queried = 0;
  Completer<void>? spaceReply;
  @override
  Future<StorageSnapshot> storageSnapshot() async {
    queried++;
    if (spaceReply != null) await spaceReply!.future;
    return StorageSnapshot(
      available: bytes,
      sources: 23000000,
      history: 0,
      temporary: 0,
      previews: 0,
      count: sessions.length,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  final render =
      Platform.isWindows &&
      Platform.environment.containsKey('EDITOR_QA_OUTPUT');
  late GlobalKey key;
  Future<EditorController> mount(
    WidgetTester t,
    _Preflight bridge,
    int index,
  ) async {
    configure(
      t,
      displays[index],
      dark: index == 0,
      scale: index == 0 ? 1.45 : 1.0,
      reduce: index == 0,
      bold: index == 0,
      index: index,
    );
    final controller = await open(bridge);
    controller.batchSelection.addAll(controller.sessions.map((s) => s.id));
    controller.startBatchEditing();
    key = GlobalKey();
    await t.pumpWidget(
      RepaintBoundary(
        key: key,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.lightTheme(),
          darkTheme: AppTheme.darkTheme(),
          home: Scaffold(
            body: SafeArea(
              child: MetadataForm(
                controller: controller,
                session: controller.selected!,
                batch: true,
                fillAvailableSpace: true,
              ),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    return controller;
  }

  Future<void> shot(WidgetTester t, String name) async {
    if (render) await frame(t, key, name, folder: 'capacity');
  }

  for (final index in [0, 3]) {
    testWidgets(
      'returning to review after storage falls requires fresh evidence at $index',
      (t) async {
        final b = _Preflight(3);
        final c = await mount(t, b, index);
        await tap(t, 'primaryeditAction');
        expect(find.textContaining('2.79 GB available.'), findsOneWidget);
        final originalNames = Map.of(b.reservedOutputNames);
        final count = b.queried;
        await tap(t, 'returnToEdit');
        b.bytes = 1;
        await tap(t, 'primaryeditAction');
        final warning = find.textContaining('Space may run out');
        await shot(t, '$index-low');
        expect(b.queried, greaterThan(count));
        expect(warning.hitTestable(), findsOneWidget);
        expect(find.textContaining('1 B available.'), findsOneWidget);
        expect(b.calls, isEmpty);
        expect(c.queue, isEmpty);
        await tap(t, 'returnToEdit');
        b.bytes = 2000000000;
        await tap(t, 'primaryeditAction');
        expect(warning, findsNothing);
        expect(find.textContaining('1.86 GB available.'), findsOneWidget);
        await shot(t, '$index-restored');
        expect(b.reservedOutputNames, originalNames);
        expect(t.takeException(), isNull);
      },
    );
  }
  testWidgets('a repeated quick process checks free space before committing', (
    t,
  ) async {
    final b = _Preflight(2);
    final c = await mount(t, b, 3);
    expect(c.preferences.reviewFirst, isFalse);
    await tap(t, 'primaryeditAction');
    await tap(t, 'returnToEdit');
    b.bytes = 0;
    await tap(t, 'processCopy');
    expect(b.calls, isEmpty);
    expect(c.queue, isEmpty);
    expect(find.textContaining('Space may run out'), findsOneWidget);
    expect(find.byKey(const Key('primaryreviewAction')), findsOneWidget);
  });
  testWidgets(
    'delayed space estimate signals work and catches changed selection without writing',
    (t) async {
      final b = _Preflight(3);
      final c = await mount(t, b, 3);
      b.spaceReply = Completer<void>();
      await t.tap(find.byKey(const Key('primaryeditAction')));
      await t.pump();
      await t.pump(const Duration(milliseconds: 550));
      expect(b.queried, 1);
      await shot(t, '3-wait');
      final pending = find.text('Preparing review…').evaluate().length;
      c.toggleBatch(c.sessions.last, false);
      b.spaceReply!.complete();
      await t.pumpAndSettle();
      expect(
        find.textContaining('edits changed while preparing'),
        findsOneWidget,
      );
      expect(b.calls, isEmpty);
      expect(c.queue, isEmpty);
      await tap(t, 'primaryeditAction');
      expect(find.textContaining('2 copies planned'), findsOneWidget);
      expect(pending, 1);
    },
  );
  testWidgets(
    'failed reservations keep review closed and a retry does not repeat the error',
    (t) async {
      final b = _Preflight(2);
      final c = await mount(t, b, 3);
      b.reservationError = const FormatException('Cannot prepare the names.');
      await tap(t, 'primaryeditAction');
      expect(find.textContaining('Cannot prepare the names.'), findsOneWidget);
      expect(find.byKey(const Key('primaryreviewAction')), findsNothing);
      expect(b.calls, isEmpty);
      expect(c.queue, isEmpty);
      b.reservationError = null;
      await tap(t, 'primaryeditAction');
      expect(find.byKey(const Key('primaryreviewAction')), findsOneWidget);
      expect(find.textContaining('Cannot prepare the names.'), findsNothing);
      expect(c.error, isNull);
      c.toggleBatch(c.sessions.last, false);
      await tap(t, 'primaryreviewAction');
      expect(find.textContaining('These edits changed'), findsOneWidget);
      expect(b.calls, isEmpty);
    },
  );
}
