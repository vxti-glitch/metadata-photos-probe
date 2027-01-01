// Dart · manual_adjustments_test.dart · Flutter iOS · original timestamps and field intent.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_form.dart';
import 'package:metadata_editor/metadata_patch.dart';

import 'fake_media_bridge.dart';
import 'form_test_helpers.dart';
import 'qa/matrix.dart' show configure, displays, frame;
import 'qa/visual_windows.dart' show prepareEditorAssets;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  late EditorController editor;
  late FakeMediaBridge bridge;
  late GlobalKey key;
  final render =
      Platform.isWindows &&
      Platform.environment.containsKey('EDITOR_QA_OUTPUT');
  final photo = fixture(
    kind: MediaKind.png,
    additionalMetadata: {
      'dateTimeOriginal': '2024:03:01 00:10:05',
      'offsetTimeOriginal': '+05:45',
      'modifyDate': '2024:03:01 13:59:59',
      'model': 'Studio',
      'iso': '222',
      'latitude': '3.0',
      'longitude': '-4.5',
    },
  );
  final movie = fixture(
    id: nextOutputId,
    kind: MediaKind.mp4,
    additionalMetadata: {
      'dateTimeOriginal': '2025-01-01T00:15:04.128-03:30',
      'movieCreateDate': '2025-01-01T00:30:02Z',
      'createDate': '2025-01-01T00:30:02Z',
      'trackModifyDate': '2025-01-01T00:12:45Z',
    },
  );
  final missing = fixture(id: outputId, kind: MediaKind.jpeg);
  Finder by(String id) => find.byKey(Key(id));
  Future<void> press(WidgetTester t, Finder target) async {
    expect(target, findsOneWidget);
    if (target.hitTestable().evaluate().isEmpty) {
      await Scrollable.ensureVisible(t.element(target), alignment: .45);
      await t.pumpAndSettle();
    }
    expect(target.hitTestable(), findsOneWidget);
    await t.tap(target);
    await t.pumpAndSettle();
  }

  Future<void> snap(WidgetTester t, String name) async {
    if (render) await frame(t, key, name, folder: 'manual');
    expect(t.takeException(), isNull);
  }

  Future<void> start(
    WidgetTester t,
    List<MediaSession> sources, {
    int display = 3,
    double scale = 1,
    Map<String, List<String>> fields = const {},
  }) async {
    key = GlobalKey();
    configure(
      t,
      displays[display],
      dark: display.isOdd,
      scale: scale,
      reduce: false,
      bold: scale > 1,
      index: display,
    );
    bridge = FakeMediaBridge()
      ..sessions = sources
      ..fieldsByFormat = fields;
    editor = EditorController(bridge);
    final c = editor;
    addTearDown(c.dispose);
    await c.initialize();
    if (sources.length > 1) {
      c.batchSelection.addAll(sources.map((s) => s.id));
      c.startBatchEditing();
    } else {
      c.select(c.sessions.single);
    }
    await t.pumpWidget(
      RepaintBoundary(
        key: key,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: display.isOdd ? AppTheme.darkTheme() : AppTheme.lightTheme(),
          home: Scaffold(
            body: SafeArea(
              child: MetadataForm(
                controller: c,
                session: c.selected!,
                batch: sources.length > 1,
                fillAvailableSpace: true,
              ),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    await expandManualEditing(t);
  }

  Future<void> amount(WidgetTester t, String value, {String? unit}) async {
    if (unit != null) {
      await press(
        t,
        find.descendant(
          of: find.byType(Dialog),
          matching: find.byType(DropdownButton<int>),
        ),
      );
      await press(t, find.text(unit).last);
    }
    await t.enterText(by('shiftAmount'), value);
    await t.pumpAndSettle();
    await press(t, find.text('Apply shift'));
  }

  Future<void> process(WidgetTester t) async {
    await press(t, by('primaryeditAction'));
    expect(bridge.processes, 0);
    await press(t, by('primaryreviewAction'));
    expect(bridge.processes, bridge.sessions.length);
    expect(t.takeException(), isNull);
  }

  MetadataPatch patch(String id) =>
      bridge.sessions.singleWhere((s) => s.id == id).processing!.metadataPatch!;
  void check(String name, Future<void> Function(WidgetTester) body) =>
      testWidgets(
        name,
        body,
        variant: TargetPlatformVariant.only(TargetPlatform.iOS),
      );
  check(
    'relative shift survives undo, redo and cancellation with separate original time zones',
    (t) async {
      await start(t, [photo, movie, missing]);
      await press(t, by('shiftTime'));
      await snap(t, 'before');
      await amount(t, ' -1 ', unit: 'Hours');
      expect(find.text('-3600 seconds'), findsOneWidget);
      await press(t, by('undoEdit'));
      expect(find.text('Apply an offset to each original'), findsOneWidget);
      await press(t, by('redoEdit'));
      expect(find.text('-3600 seconds'), findsOneWidget);
      await press(t, by('shiftTime'));
      expect(t.widget<TextField>(by('shiftAmount')).controller!.text, '-3600');
      await t.enterText(by('shiftAmount'), '350');
      await press(t, find.text('Cancel'));
      expect(find.text('-3600 seconds'), findsOneWidget);
      await snap(t, 'offset');
      await process(t);
      expect(patch(sourceId).values['dateTimeOriginal'], '2024:02:29 23:10:05');
      expect(patch(sourceId).values['modifyDate'], '2024:03:01 12:59:59');
      expect(patch(sourceId).values, isNot(contains('offsetTimeOriginal')));
      expect(patch(sourceId).values, isNot(contains('createDate')));
      expect(
        patch(nextOutputId).values['dateTimeOriginal'],
        '2024-12-31T23:15:04.128-03:30',
      );
      expect(
        patch(nextOutputId).values['movieCreateDate'],
        '2024-12-31T23:30:02Z',
      );
      expect(
        patch(nextOutputId).values['trackModifyDate'],
        '2024-12-31T23:12:45Z',
      );
      expect(
        patch(outputId).values.keys
            .where((k) => k.toLowerCase().contains('date')),
        isEmpty,
      );
      expect(photo.inspection.metadata['offsetTimeOriginal'], '+05:45');
    },
  );
  for (final display in [0, 10]) {
    check('an invalid time shift can be corrected on viewport $display', (
      t,
    ) async {
      await start(t, [photo], display: display, scale: 1.6);
      await Scrollable.ensureVisible(
        t.element(by('dateIntentSegment')),
        alignment: .32,
      );
      await t.pumpAndSettle();
      await snap(t, 'seg-$display');
      if (display == 0) {
        expect(
          t.widget<SegmentedButton<String>>(by('dateIntentSegment')).direction,
          Axis.vertical,
        );
      }
      await press(t, by('shiftTime'));
      await snap(t, 'compact-$display');
      for (final value in [
        '0',
        '-52560001',
        '52560001',
        '1.5',
        '1e3',
        '0x18',
        '',
      ]) {
        await amount(t, value);
        expect(find.textContaining('whole number'), findsOneWidget);
      }
      await snap(t, 'validation-$display');
      expect(find.textContaining('whole number').hitTestable(), findsOneWidget);
      await amount(t, '-25');
      expect(by('shiftAmount'), findsNothing);
      await process(t);
      expect(patch(sourceId).values['dateTimeOriginal'], '2024:02:29 23:45:05');
    });
  }
  check(
    'detect missing stamps before accepting edits, cancellation keeps the draft',
    (t) async {
      await start(t, [missing]);
      await press(t, by('shiftTime'));
      await amount(t, '7', unit: 'Days');
      expect(
        find.textContaining('No supported source timestamps'),
        findsOneWidget,
      );
      await snap(t, 'missing');
      await press(t, find.text('Cancel'));
      expect(find.text('Apply an offset to each original'), findsOneWidget);
      await process(t);
      expect(patch(outputId).values['dateTimeOriginal'], isA<String>());
    },
  );
  for (final invalidFirst in [true, false]) {
    check(
      'validate every original before applying a shift invalidFirst=$invalidFirst',
      (t) async {
        final bad = fixture(
          id: nextOutputId,
          additionalMetadata: {'dateTimeOriginal': '2025:02:29 13:30:00'},
        );
        await start(t, invalidFirst ? [bad, photo] : [photo, bad]);
        await press(t, by('shiftTime'));
        await amount(t, '2');
        await snap(t, 'bad-$invalidFirst');
        expect(find.textContaining('metadata date is invalid'), findsOneWidget);
        expect(by('shiftAmount'), findsOneWidget);
        expect(bridge.processes, 0);
      },
    );
  }
  check(
    'unsupported timestamps on a second source cannot make an empty shift look applicable',
    (t) async {
      await start(
        t,
        [missing, movie],
        fields: {
          'mp4': ['make', 'model', 'software'],
        },
      );
      await press(t, by('shiftTime'));
      await amount(t, '2');
      expect(
        find.textContaining('No supported source timestamps'),
        findsOneWidget,
      );
      expect(by('shiftAmount'), findsOneWidget);
    },
  );
  check('invalid movie epoch is rejected inside the offset dialog', (t) async {
    await start(t, [
      fixture(
        kind: MediaKind.mov,
        additionalMetadata: {'movieCreateDate': '1904-01-01T00:00:01Z'},
      ),
    ]);
    await press(t, by('shiftTime'));
    await amount(t, '-1', unit: 'Seconds');
    expect(find.textContaining('1904'), findsOneWidget);
    expect(by('shiftAmount'), findsOneWidget);
  });
  check(
    'advanced restoration of a camera tag preserves other requested edits',
    (t) async {
      await start(t, [photo]);
      await press(t, find.text('Advanced metadata'));
      await press(t, by('restore-model'));
      expect(t.widget<DropdownButton<String>>(by('modelMode')).value, 'keep');
      await press(t, by('undoEdit'));
      expect(t.widget<DropdownButton<String>>(by('modelMode')).value, 'set');
      await press(t, by('redoEdit'));
      await process(t);
      expect(patch(sourceId).values, isNot(contains('model')));
      expect(patch(sourceId).values['make'], 'Apple');
    },
  );
  check('restore the full location pair if either coordinate is restored', (
    t,
  ) async {
    await start(t, [photo]);
    await press(t, find.text('Advanced metadata'));
    await press(
      t,
      find
          .descendant(
            of: by('advancedMetadata'),
            matching: find.text('Location'),
          )
          .last,
    );
    for (final field in ['latitude', 'longitude']) {
      await press(t, by('${field}Mode'));
      await press(t, find.text('Set').last);
      await t.enterText(by(field), field == 'latitude' ? '-12.5801' : '4.9');
      await t.pumpAndSettle();
    }
    await press(t, by('restore-longitude'));
    for (final field in ['latitude', 'longitude']) {
      expect(
        t.widget<DropdownButton<String>>(by('${field}Mode')).value,
        'keep',
      );
    }
    await process(t);
    expect(patch(sourceId).values.keys, isNot(contains('latitude')));
    expect(patch(sourceId).values.keys, isNot(contains('longitude')));
  });
}
