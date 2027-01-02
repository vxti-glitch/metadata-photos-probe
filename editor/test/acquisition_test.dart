// Dart · acquisition_test.dart · Flutter · transfer identities, retries and picker decisions
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/editor_app.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_bridge.dart';
import 'package:metadata_editor/workspace/acquisition.dart';

import 'fake_media_bridge.dart';
import 'support_test.dart' show tap;

class _Repeat extends ImportLab {
  _Repeat(this.ids);
  final List<String> ids;
  @override
  Future<BatchImport> acquire(
    ImportSource source,
    void Function(ImportProgress) progress,
  ) async => BatchImport([for (final id in ids) fixture(id: id)], [], false);
}

class ImportLab extends FakeMediaBridge implements MediaAcquisition {
  final sources = <ImportSource>[];
  final replies = <BatchImport>[];
  Completer<BatchImport>? wait;
  void Function(ImportProgress)? report;
  @override
  Future<BatchImport> acquire(
    ImportSource source,
    void Function(ImportProgress) progress,
  ) async {
    sources.add(source);
    report = progress;
    final value = wait == null ? replies.removeAt(0) : await wait!.future;
    sessions = [...value.sessions, ...sessions];
    return value;
  }
}

Future<EditorController> launch(
  WidgetTester t,
  ImportLab b, {
  double scale = 1,
}) async {
  t.view.physicalSize = const Size(344, 680);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.resetPhysicalSize);
  addTearDown(t.view.resetDevicePixelRatio);
  t.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
  await t.runAsync(loadCameraProfiles);
  final c = EditorController(b);
  addTearDown(c.dispose);
  await t.pumpWidget(MetadataEditorApp(controller: c));
  await t.pumpAndSettle();
  return c;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('progress protocol discards malformed events and late requests', () {
    final frame = <String, Object>{
      'requestId': 'trace',
      'version': 2,
      'index': 2,
      'total': 3,
      'phase': 'downloading',
      'percent': 39,
    };
    final valid = ImportProgress.read(frame, 'trace')!;
    expect(valid.label, 'Downloading from iCloud · 2 of 3 · 39%');
    for (final data in [
      {'version': 2.0},
      {'index': 0},
      {'index': 4},
      {'total': 101},
      {'phase': 'inspecting'},
      {'requestId': 'late'},
      {'percent': 101},
      {'percent': -1},
      {'percent': 23.5},
      {'metadata': 'private'},
    ]) {
      expect(ImportProgress.read({...frame, ...data}, 'trace'), isNull);
    }
    expect(valid.follows(valid), isFalse);
    expect(
      const ImportProgress(2, 3, ImportPhase.downloading, 20).follows(valid),
      isFalse,
    );
    expect(
      const ImportProgress(2, 3, ImportPhase.inspecting, null).follows(valid),
      isTrue,
    );
    expect(
      const ImportProgress(3, 3, ImportPhase.preparing, null).follows(valid),
      isTrue,
    );
    expect(
      const ImportProgress(1, 3, ImportPhase.inspecting, null).follows(valid),
      isFalse,
    );
  });

  test('wire validates request identity, detaches callbacks and rejects concurrent pickers', () async {
    const channel = MethodChannel('editor_import_tests');
    final bridge = NativeMediaBridge(channel: channel);
    final bus =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() => bus.setMockMethodCallHandler(channel, null));
    final continuation = Completer<void>();
    final started = Completer<void>();
    final seen = <String>[];
    late Map<String, Object?> frame;
    Future<void> emit(Map<String, Object?> changes) async {
      await bus.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(
          MethodCall('workspace.importProgress', {...frame, ...changes}),
        ),
        (_) {},
      );
    }

    bus.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'workspace.acquire');
      expect(call.arguments['source'], 'edited');
      expect(call.arguments['version'], 2);
      frame = {
        'version': 2,
        'requestId': call.arguments['requestId'],
        'index': 1,
        'total': 1,
        'phase': 'copying',
        'percent': 46,
      };
      started.complete();
      await continuation.future;
      return {
        'version': 2,
        'result': {
          'sessions': [sessionMap()],
          'errors': [],
          'canceled': false,
        },
      };
    });
    final result = bridge.acquire(
      ImportSource.edited,
      (p) => seen.add(p.label),
    );
    await started.future;
    await expectLater(
      bridge.acquire(ImportSource.original, (_) {}),
      throwsA(isA<PlatformException>()),
    );
    await emit({'requestId': 'old'});
    await emit({});
    await emit({'percent': 12});
    await emit({'percent': 85});
    continuation.complete();
    expect((await result).sessions.single.id, sourceId);
    await emit({'percent': 90});
    expect(seen, ['Copying · 1 of 1 · 46%', 'Copying · 1 of 1 · 85%']);
  });

  test('bad import records and duplicate or oversized selections never reach a draft', () {
    final record = {
      'sessions': [sessionMap()],
      'errors': [],
      'canceled': false,
    };
    expect(
      () => BatchImport.decode({
        ...record,
        'sessions': [sessionMap(), sessionMap()],
      }),
      throwsFormatException,
    );
    expect(
      () => BatchImport.decode({
        ...record,
        'errors': List.filled(100, {'name': 'Item', 'message': 'Retry'}),
      }),
      throwsFormatException,
    );
    expect(
      () => BatchImport.decode({
        ...record,
        'errors': [
          {'name': '', 'message': 'Check access'},
        ],
      }),
      throwsFormatException,
    );
  });

  test(
    'cancel keeps only committed records after native reconciliation',
    () async {
      final b = ImportLab()..wait = Completer();
      final c = EditorController(b);
      addTearDown(c.dispose);
      await c.initialize();
      final op = c.importSelection(ImportSource.files);
      await Future<void>.delayed(Duration.zero);
      b.report!(const ImportProgress(1, 3, ImportPhase.copying, 14));
      expect(c.progressFraction, .14);
      await c.cancel();
      b.report!(const ImportProgress(1, 3, ImportPhase.copying, 55));
      expect(c.progressFraction, isNull);
      expect(c.progressLabel, startsWith('Cancel'));
      b.wait!.complete(BatchImport([fixture()], [], true));
      await op;
      expect(b.cancels, 1);
      expect(c.selected, isNull);
      expect(c.pendingImport!.ids, [sourceId]);
      expect(c.busy, isFalse);
      await c.openPrepared(c.pendingImport!);
      expect(c.selected!.id, sourceId);
      expect(c.pendingImport, isNull);
      expect(c.selected!.processing, isNull);
    },
  );

  for (final item in ['exact', 'upper', 'two']) {
    test(
      'a picker cannot reuse the identifier of an existing project · $item',
      () async {
        const old = 'ae018019-cccb-49be-80ac-129938117a03';
        final b = _Repeat(
          item == 'two'
              ? [old, old.toUpperCase()]
              : [item == 'exact' ? old : old.toUpperCase()],
        );
        if (item != 'two') b.sessions = [fixture(id: old)];
        final c = EditorController(b);
        addTearDown(c.dispose);
        await c.initialize();
        await c.importSelection(ImportSource.original);
        expect(c.selected, isNull);
        expect(c.error, isNotEmpty);
        expect(c.batchSelection, isEmpty);
        expect(c.sessions, hasLength(item == 'two' ? 0 : 1));
      },
    );
  }
  test('abandoning retry leaves the original prepared set and pending work unchanged', () async {
    final b = ImportLab()
      ..replies.addAll([
        BatchImport([fixture()], ['Item 2 failed'], false),
        const BatchImport([], [], true),
      ]);
    final c = EditorController(b);
    addTearDown(c.dispose);
    await c.initialize();
    await c.importBatch(photos: true);
    final previous = c.pendingImport!;
    await c.importSelection(ImportSource.files, retry: previous);
    expect(c.pendingImport, previous);
    expect(c.sessions.single.id, sourceId);
    expect(c.selected, isNull);
    c.dismissImport();
    await c.openPrepared(previous);
    expect(c.selected, isNull);
    expect(c.sessions.single.id, sourceId);
  });

  testWidgets(
    'explicit Photos edit fails visibly and only an extra tap switches to an original',
    (t) async {
      final b = ImportLab()
        ..replies.addAll([
          const BatchImport([], ['Item 1 · No full-size edit.'], false),
          BatchImport([fixture()], [], false),
        ]);
      final c = await launch(t, b, scale: 1.45);
      await tap(t, 'selectMedia');
      await tap(t, 'importEdited');
      expect(b.sources, [ImportSource.edited]);
      expect(c.selected, isNull);
      await tap(t, 'incompleteImport');
      expect(find.textContaining('No full-size edit'), findsOneWidget);
      await tap(t, 'retryOriginal');
      expect(b.sources, [ImportSource.edited, ImportSource.original]);
      expect(c.selected!.id, sourceId);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'retry just the missing items with Files without dropping Photos selections',
    (t) async {
      final b = ImportLab()
        ..replies.addAll([
          BatchImport([fixture()], ['Item 2 · Check access.'], false),
          BatchImport([fixture(id: nextOutputId)], [], false),
        ]);
      final c = await launch(t, b);
      await tap(t, 'selectMedia');
      await tap(t, 'importPhotos');
      expect(c.selected, isNull);
      expect(c.pendingImport!.ids, [sourceId]);
      await tap(t, 'incompleteImport');
      await tap(t, 'retryAsFiles');
      expect(b.sources, [ImportSource.original, ImportSource.files]);
      expect(c.batchSelection.toList(), [sourceId, nextOutputId]);
      expect(c.selected!.id, sourceId);
      expect(c.isBatchMode, isTrue);
      expect(c.pendingImport, isNull);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'item count and actual percentage are visible while processing, cancel remains usable',
    (t) async {
      final b = ImportLab()..wait = Completer();
      final c = await launch(t, b, scale: 1.55);
      final op = c.importSelection(ImportSource.original);
      await t.pump();
      b.report!(const ImportProgress(4, 6, ImportPhase.downloading, 31));
      await t.pump();
      expect(find.textContaining('4 of 6 · 31%'), findsOneWidget);
      expect(
        t
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .value,
        .31,
      );
      await t.ensureVisible(find.byKey(const Key('cancel')));
      await t.pump();
      await t.tap(find.byKey(const Key('cancel')));
      await t.pump();
      expect(b.cancels, 1);
      b.wait!.complete(const BatchImport([], [], true));
      await op;
      await t.pumpAndSettle();
      expect(c.selected, isNull);
      expect(t.takeException(), isNull);
    },
  );
}
