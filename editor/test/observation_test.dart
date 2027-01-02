// Dart · observation_test.dart · Flutter · read-only selections and disposal
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/editor_app.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_bridge.dart';
import 'package:metadata_editor/workspace/acquisition.dart';
import 'package:metadata_editor/workspace/inspection.dart';
import 'package:metadata_editor/workspace/observation.dart';

import 'fake_media_bridge.dart';

const idA = '00000000-0000-4000-8000-000000001001';
const idB = '00000000-0000-4000-8000-000000001002';

Map<String, Object?> entry(String id) => {
  'id': id,
  'name': id == idA ? 'A.jpg' : 'B.tiff',
  'byteCount': 2435,
  'image': true,
  'format': 'TIFF',
  'entries': [
    for (final n in ['PixelWidth', 'PixelHeight'])
      {'group': 'Image', 'name': n, 'value': '400'},
    for (final s in (id == idA ? ['East', 'West'] : ['East\nWest']))
      {'group': 'IPTC', 'name': 'Author', 'value': s},
    for (final s in (id == idA ? ['A', 'B'] : ['B', 'A']))
      {'group': 'IPTC', 'name': 'Keywords', 'value': s},
    {'group': 'GPS', 'name': 'Latitude', 'value': '0'},
  ],
};
List<FileObservation> decode(List<Object?> items) =>
    FileObservation.decode({'reports': items});

Map<String, Object?> photo(String id, String role, {bool image = true}) => {
  ...entry(id),
  'image': image,
  'name': image ? 'Pair.heic' : 'Pair.mov',
  'format': image ? 'HEIC' : 'MOV',
  'entries': [
    {'group': 'Photos library', 'name': 'Component', 'value': role},
    {'group': 'Photos library', 'name': 'Asset resources', 'value': '3'},
  ],
};
List<Map<String, Object?>> livePair() => [
  photo(idA, 'Live Photo · Still'),
  photo(idB, 'Live Photo · Motion', image: false),
];

class ObservationLab extends FakeMediaBridge
    implements FileObserver, PhotoObserver {
  @override
  Future<List<FileObservation>> inspectPhotos(
    void Function(ImportProgress) progress,
  ) async {
    if (pause != null) await pause!.future;
    progress(const ImportProgress(1, 2, ImportPhase.inspecting, null));
    progress(const ImportProgress(2, 2, ImportPhase.inspecting, null));
    return FileObservation.decode({'reports': livePair()}, photos: true);
  }

  List<FileObservation> values = const [];
  void Function(ImportProgress event)? push;
  Completer<void>? pause;
  @override
  Future<List<FileObservation>> inspectFiles(
    void Function(ImportProgress) progress,
  ) async {
    push = progress;
    progress(const ImportProgress(1, 1, ImportPhase.preparing, null));
    if (pause != null) await pause!.future;
    return values;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'a file report exposes no editable values, project identifier or data path',
    () {
      final media = decode([entry(idA)]).single;
      final data = Inspection.observe(media);
      expect(data.source.readOnly, true);
      expect(data.source.session, isNull);
      expect(data.report['readOnly'], true);
      expect(data.fields.every((e) => !e.editable), true);
      expect(data.fields.any((e) => e.tag.value == '400 × 400'), true);
      expect(data.differs('author'), true);
      expect(data.hasSensitive, true);
      expect(data.canonicalValues, isEmpty);
      expect(jsonEncode(data.report), isNot(contains(idA)));
      expect(jsonEncode(data.report), contains('TIFF'));
      final movie = Inspection.observe(
        decode([
          {
            ...entry(idA),
            'image': false,
            'format': 'MOV',
            'entries': [
              {
                'group': 'Track 3 · meta',
                'name': 'Media type',
                'value': 'meta',
              },
            ],
          },
        ]).single,
      );
      expect(movie.timedLocation, true);
    },
  );

  test('bounded reports reject paths, oversized previews and duplicate identifiers', () {
    final base = entry(idA);
    final header = Uint8List.fromList([
      137,
      80,
      78,
      71,
      13,
      10,
      26,
      10,
      0,
      0,
      0,
      13,
      73,
      72,
      68,
      82,
      0,
      0,
      2,
      1,
      0,
      0,
      0,
      5,
      ...List.filled(9, 0),
    ]);
    for (final change in [
      {'id': 'bad'},
      {'name': '..'},
      {'name': 'source/project'},
      {'name': r'folder\private'},
      {'original': 'local'},
      {'format': 'untrusted\nformat'},
      {'image': 0},
      {'byteCount': 0},
      {'byteCount': 4294967297},
      {'preview': header},
      {'preview': Uint8List(80)},
      {
        'preview': ['bytes'],
      },
      {
        'entries': List.filled(302, {
          'group': 'TIFF',
          'name': 'Make',
          'value': 'text',
        }),
      },
      {
        'entries': List.filled(80, {
          'group': 'TIFF',
          'name': 'Make',
          'value': 'x' * 2000,
        }),
      },
    ]) {
      expect(
        () => decode([
          {...base, ...change},
        ]),
        throwsFormatException,
      );
    }
    expect(() => decode([base, base]), throwsFormatException);
    expect(() => decode([base, entry(idB), base]), throwsFormatException);
    expect(decode([]), isEmpty);
  });

  test(
    'Photos origin and both Live roles are validated by the selected route',
    () {
      final parts = livePair();
      List<FileObservation> read(List<Object?> values) =>
          FileObservation.decode({'reports': values}, photos: true);
      final observations = read(parts);
      expect(observations.first.component, 'Live Photo · Still');
      expect(observations.last.component, 'Live Photo · Motion');
      expect(
        Inspection.observe(observations.first).source.origin,
        'Photos original',
      );
      expect(Inspection.observe(decode(parts).first).source.origin, 'Files');
      expect(read([]), isEmpty);
      expect(read([photo(idA, 'Original photo')]).single.image, isTrue);
      expect(
        read([photo(idB, 'Original video', image: false)]).single.image,
        isFalse,
      );
      for (final invalid in [
        [parts.first],
        [parts.last],
        parts.reversed.toList(),
        [entry(idA)],
        [photo(idA, 'Original video')],
        [photo(idA, 'Original photo'), parts.last],
        [parts.first, photo(idB, 'Live Photo · Motion')],
      ]) {
        expect(() => read(invalid), throwsFormatException);
      }
    },
  );
  test(
    'a Photos report uses the observation method and sends no library IDs',
    () async {
      const channel = MethodChannel('photo_report_tests');
      final bridge = NativeMediaBridge(channel: channel);
      final bus =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() => bus.setMockMethodCallHandler(channel, null));
      bus.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'workspace.inspectPhotos');
        expect(
          (call.arguments as Map).keys,
          unorderedEquals(['version', 'requestId']),
        );
        return {
          'version': 2,
          'result': {'reports': livePair()},
        };
      });
      expect((await bridge.inspectPhotos((_) {})).length, 2);
    },
  );
  testWidgets(
    'Home inspects a Live Photo and switches to its motion without adding a project',
    (t) async {
      await t.runAsync(loadCameraProfiles);
      final controller = EditorController(ObservationLab());
      addTearDown(controller.dispose);
      await t.pumpWidget(MetadataEditorApp(controller: controller));
      await t.pumpAndSettle();
      Future<void> select(Finder found) async {
        await t.ensureVisible(found.first);
        await t.pumpAndSettle();
        await t.tap(found.first);
        await t.pumpAndSettle();
      }

      await select(find.byKey(const Key('selectMedia')));
      await select(find.byKey(const Key('inspectPhotos')));
      expect(
        find.textContaining('Both parts of this Live Photo'),
        findsOneWidget,
      );
      await select(find.text('Change'));
      await select(find.text('Live Photo · Motion'));
      expect(find.text('Live Photo · Motion'), findsWidgets);
      expect(find.text('Pair.mov'), findsWidgets);
      expect(controller.sessions, isEmpty);
      expect(t.takeException(), isNull);
    },
  );

  test('wire sends a separate request ID and releases the picker on cancel or malformed reply', () async {
    const channel = MethodChannel('file_report_tests');
    final bridge = NativeMediaBridge(channel: channel);
    final bus =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() => bus.setMockMethodCallHandler(channel, null));
    final ids = <String>{};
    bus.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'workspace.inspectFiles');
      expect(call.arguments['version'], 2);
      expect(ids.add(call.arguments['requestId'] as String), true);
      return {
        'version': 2,
        'result': {
          'reports': switch (ids.length) {
            1 => [],
            2 => [entry('invalid')],
            _ => [entry(idA)],
          },
        },
      };
    });
    expect(await bridge.inspectFiles((_) {}), isEmpty);
    await expectLater(bridge.inspectFiles((_) {}), throwsFormatException);
    expect((await bridge.inspectFiles((_) {})).single.id, idA);
  });

  test('Cancel a Photos inspection without consulting or clearing the selected project', () async {
    final lab = ObservationLab()
      ..sessions = [fixture()]
      ..pause = Completer<void>();
    final c = EditorController(lab);
    addTearDown(c.dispose);
    await c.initialize();
    c.select(c.sessions.single);
    final labels = <String>[];
    c.addListener(() {
      if (c.busy) labels.add(c.progressLabel);
    });
    final pending = c.inspectFiles(photos: true);
    expect(c.progressLabel, 'Choose one item in Photos…');
    lab.historyError = const FormatException('No journal available');
    await c.cancel();
    lab.pause!.complete();
    expect(await pending, isEmpty);
    expect(c.ready, isTrue);
    expect(c.selected?.id, lab.sessions.single.id);
    expect(c.notice, 'Inspection canceled.');
    expect(c.progressLabel, isEmpty);
    expect(labels.first, 'Choose one item in Photos…');
    expect(labels.last, startsWith('Cancel'));
  });

  test('late inspection messages have no effect and canceled reports leave sessions alone', () async {
    final lab = ObservationLab()
      ..pause = Completer<void>()
      ..values = decode([entry(idA)]);
    final c = EditorController(lab);
    addTearDown(c.dispose);
    await c.initialize();
    final future = c.inspectFiles();
    await Future<void>.delayed(Duration.zero);
    expect(c.progressLabel, startsWith('Opening'));
    lab.historyError = const FormatException('Project store unavailable');
    await c.cancel();
    lab.pause!.complete();
    expect(await future, isEmpty);
    expect(c.ready, isTrue);
    expect(c.error, isNull);
    expect(c.notice, 'Inspection canceled.');
    lab.push!(const ImportProgress(1, 1, ImportPhase.inspecting, null));
    expect(c.busy, isFalse);
    expect(c.progressFraction, isNull);
    expect(c.sessions, isEmpty);
    expect(c.selected, isNull);
    expect(c.pendingImport, isNull);
  });

  testWidgets(
    'Home opens a read-only comparison at large type without creating projects',
    (t) async {
      t.view.physicalSize = const Size(320, 680);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      t.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      await t.runAsync(loadCameraProfiles);
      final c = EditorController(
        ObservationLab()..values = decode([entry(idA), entry(idB)]),
      );
      addTearDown(c.dispose);
      await t.pumpWidget(MetadataEditorApp(controller: c));
      await t.pumpAndSettle();
      Future<void> tap(String key) async {
        final button = find.byKey(Key(key));
        if (button.evaluate().isEmpty) {
          await t.scrollUntilVisible(
            button,
            210,
            scrollable: find.byType(Scrollable).first,
          );
        }
        await t.ensureVisible(button);
        await t.pumpAndSettle();
        await t.tap(button);
        await t.pumpAndSettle();
      }

      await tap('selectMedia');
      await tap('inspectFiles');
      expect(find.textContaining('Read only'), findsWidgets);
      await tap('inspect-compare');
      await t.enterText(find.byType(EditableText).first, 'IPTC');
      await t.pumpAndSettle();
      await t.scrollUntilVisible(
        find.textContaining('IPTC · Author'),
        170,
        scrollable: find.byType(Scrollable).first,
        maxScrolls: 10,
      );
      await t.pumpAndSettle();
      expect(find.textContaining('IPTC · Keywords'), findsNothing);
      expect(find.textContaining('IPTC · Author'), findsOneWidget);
      expect(find.textContaining('2. West'), findsOneWidget);
      await t.ensureVisible(find.text('IPTC · Author'));
      await t.pumpAndSettle();
      await t.tap(find.text('IPTC · Author'));
      await t.pumpAndSettle();
      expect(find.byTooltip('Copy A value'), findsNWidgets(2));
      expect(find.byTooltip('Copy B value'), findsOneWidget);
      await t.ensureVisible(find.text('Done'));
      await t.pumpAndSettle();
      await t.tap(find.text('Done'));
      await t.pumpAndSettle();
      await t.drag(find.byType(ListView).first, const Offset(0, 720));
      await t.pumpAndSettle();
      await tap('inspect-tags');
      expect(find.byKey(const Key('copyField-author')), findsNothing);
      expect(find.byKey(const Key('useTagValues')), findsNothing);
      await t.tap(find.byTooltip('Back'));
      await t.pumpAndSettle();
      expect(c.sessions, isEmpty);
      expect(find.byKey(const Key('selectMedia')), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
}
