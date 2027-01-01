// Dart · advanced_generation_test.dart · Flutter · actual generated patch commitments
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_form.dart';
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/workspace/generation.dart';
import 'package:metadata_editor/workspace/generator.dart';

import 'fake_media_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Map<String, CameraPair> options;
  late CameraPair apple;
  final now = DateTime.utc(2026, 1, 1);
  setUpAll(() async {
    options = cameraChoices(await loadCameraProfiles());
    apple = options['apple-iphone-15-pro-max/main']!;
  });
  test('generated dates and exposure are sampled within explicit ranges, only documented lens combinations', () {
    final window = CaptureWindow(
      DateTime(2024, 2, 28),
      DateTime(2024, 3, 1),
      firstMinute: 11 * 60,
      lastMinute: 12 * 60 - 1,
    );
    final config = RandomizationSettings(
      isoMin: 110,
      isoMax: 116,
      shutters: const [1 / 120, 1 / 60],
      sampling: SamplingOptions(
        window: window,
        lenses: [cameraKey(apple), 'xiaomi-15/ultra'],
        software: const ['My software'],
      ),
    );
    final engine = DraftGenerator(
      catalog: options,
      source: MediaKind.jpeg,
      writable: metadataFields.map((e) => e.key).toSet(),
      present: {},
      canRemove: true,
      hasTrack: false,
      manual: {},
    );
    final prior = GeneratedEdit(apple, MetadataPatch(), config, {});
    final seen = <String>{}, days = <String>{};
    for (var i = 0; i < 100; i++) {
      final sample = engine.roll(
        prior: prior,
        settings: RandomizationSettings.decode(config.toMap()),
        locks: {},
        random: Random(i),
        now: now,
      );
      final v = sample.values.values;
      expect(v['iso'], inInclusiveRange(110, 116));
      expect(v['software'], 'My software');
      expect(config.shutters, contains(v['exposureTime']));
      expect(v['fNumber'], sample.choice!.lens.fields['fNumber']);
      expect(
        v['focalLength35mm'],
        sample.choice!.lens.fields['focalLength35mm'],
      );
      seen.add(cameraKey(sample.choice!));
      final stamp = v['dateTimeOriginal']!.toString();
      expect(stamp.substring(11, 13), '11');
      days.add(stamp.substring(0, 10));
    }
    expect(days, {'2024:02:28', '2024:02:29', '2024:03:01'});
    expect(seen, config.sampling.lenses.toSet());
  });
  test('locking and rerolling one field preserves every other value, including manual removals', () {
    const settings = RandomizationSettings(
      isoMin: 420,
      isoMax: 420,
      sampling: SamplingOptions(lenses: ['xiaomi-15/ultra']),
    );
    final engine = DraftGenerator(
      catalog: options,
      source: MediaKind.jpeg,
      writable: metadataFields.map((e) => e.key).toSet(),
      present: {},
      canRemove: true,
      hasTrack: false,
      manual: {'software'},
    );
    final prior = GeneratedEdit(
      apple,
      MetadataPatch(
        values: {
          'iso': 91,
          'model': apple.model.model,
          'title': 'Test',
          'fNumber': 1.78,
        },
        removals: {'software'},
      ),
      settings,
      {},
    );
    final result = engine.roll(
      prior: prior,
      settings: settings,
      locks: {'iso', 'fNumber'},
      random: Random(1),
      now: now,
    );
    expect(result.values.values['iso'], 91);
    expect(result.choice, apple);
    expect(result.values.removals, contains('software'));
    final changed = engine.roll(
      prior: prior,
      settings: settings,
      locks: {},
      random: Random(2),
      now: now,
      only: 'iso',
    );
    expect(changed.values.values, {...prior.values.values, 'iso': 420});
    expect(changed.values.removals, prior.values.removals);
  });
  test('coordinates respect polar and antimeridian boundaries and retain exact auxiliary fields', () {
    for (final pole in [89.998, -89.998, 33.0]) {
      final opts = RandomizationSettings(
        latitude: pole,
        longitude: 179.999,
        altitude: 43.1,
        locationRadiusMeters: 750,
        sampling: const SamplingOptions(direction: 350),
      );
      for (var i = 0; i < 80; i++) {
        final fields = opts.independent(MediaKind.jpeg, Random(i), now).values;
        final x = (fields['latitude'] as num) * pi / 180;
        final longitude = (fields['longitude'] as num) * pi / 180;
        final distance =
            6371008.8 *
            2 *
            asin(
              sqrt(
                pow(sin((x - pole * pi / 180) / 2), 2) +
                    cos(x) *
                        cos(pole * pi / 180) *
                        pow(sin((longitude - 179.999 * pi / 180) / 2), 2),
              ),
            );
        expect(distance, lessThanOrEqualTo(750.01));
        expect(fields['altitude'], 43.1);
        expect(fields['imageDirection'], 350);
      }
      expect(
        opts
            .withoutLocation()
            .independent(MediaKind.jpeg, Random(1), now)
            .values
            .keys
            .any(linkedLocationFields.contains),
        isFalse,
      );
    }
  });
  test('relative corrections preserve fractions, calendar carry and original offsets', () {
    final first = fixture(
      additionalMetadata: {
        'dateTimeOriginal': '2024:02:29 23:10:28',
        'offsetTimeOriginal': '+03:30',
      },
    );
    final second = fixture(
      kind: MediaKind.mp4,
      additionalMetadata: {'movieCreateDate': '2024-12-31T23:52:29.123-06:30'},
    );
    expect(
      shiftOriginals(first, const Duration(hours: 1), linkedDateFields).values,
      {'dateTimeOriginal': '2024:03:01 00:10:28'},
    );
    expect(
      shiftOriginals(second, const Duration(hours: 1), linkedDateFields).values,
      {'movieCreateDate': '2025-01-01T00:52:29.123-06:30'},
    );
    expect(
      shiftOriginals(
        fixture(),
        const Duration(days: 1),
        linkedDateFields,
      ).values,
      isEmpty,
    );
    expect(
      () => shiftOriginals(
        fixture(
          additionalMetadata: {'dateTimeOriginal': '2025:02:29 12:22:00'},
        ),
        const Duration(days: 1),
        linkedDateFields,
      ),
      throwsFormatException,
    );
  });
  test('history is bounded and a new edit drops only the redo branch', () {
    final h = EditHistory<int>((s) => '$s', limit: 4);
    for (var i = 0; i <= 100; i++) {
      h.observe(i);
      h.observe(i);
    }
    for (var i = 99; i >= 96; i--) {
      expect(h.step(), i);
    }
    expect(h.step(), isNull);
    expect(h.step(redo: true), 97);
    h.observe(132);
    expect(h.canRedo, isFalse);
    expect(h.step(), 97);
  });
  test('reuse settings never persist GPS or direction', () async {
    final b = FakeMediaBridge();
    final c = EditorController(b);
    addTearDown(c.dispose);
    await c.initialize();
    await c.rememberGeneration(
      const RandomizationSettings(
        latitude: 49,
        longitude: 55,
        altitude: 7,
        isoMax: 450,
        sampling: SamplingOptions(direction: 180),
      ),
    );
    final other = EditorController(b);
    addTearDown(other.dispose);
    await other.initialize();
    expect(other.lastGeneration?.isoMax, 450);
    expect(other.lastGeneration?.latitude, isNull);
    expect(other.lastGeneration?.sampling.direction, isNull);
  });
  test('neither the live generation cache nor a later settings write may keep a pin', () async {
    final b = FakeMediaBridge();
    const location = RandomizationSettings(
      latitude: 49,
      longitude: -55,
      altitude: 7,
      locationRadiusMeters: 80,
      isoMax: 450,
      sampling: SamplingOptions(direction: 180),
    );
    final c = EditorController(b);
    addTearDown(c.dispose);
    await c.initialize();
    await c.rememberGeneration(location);
    void assertRedacted(RandomizationSettings value) {
      expect(value.latitude, isNull);
      expect(value.longitude, isNull);
      expect(value.altitude, isNull);
      expect(value.sampling.direction, isNull);
      expect(value.locationRadiusMeters, 50);
      expect(value.isoMax, 450);
    }

    assertRedacted(c.lastGeneration!);
    assertRedacted(RandomizationSettings.decode(b.editorState['generation']));
    // Emulate a future editor restoring an unfiltered value into the public cache.
    // Persistence must protect the stored preference independently of the UI.
    c.lastGeneration = location;
    await c.setAppearance('light');
    expect(b.editorState['appearance'], 'light');
    assertRedacted(RandomizationSettings.decode(b.editorState['generation']));
    b.editorState['generation'] = location.toMap();
    final restored = EditorController(b);
    addTearDown(restored.dispose);
    await restored.initialize();
    assertRedacted(restored.lastGeneration!);
  });
  test('legacy completed consumer names survive, active or unsafe values stay isolated', () {
    final row = QueueItem(
      sourceId,
      MetadataPatch(values: {'iso': 400}),
      status: 'completed',
      reservedName: 'IMG_1234.heic',
    );
    expect(QueueItem.decode(row.toMap()).reservedName, 'IMG_1234.heic');
    expect(
      () =>
          QueueItem.decode({...row.toMap(), 'reservedName': '../IMG_1234.jpg'}),
      throwsFormatException,
    );
    expect(
      () => QueueItem.decode({...row.toMap(), 'status': 'running'}),
      throwsFormatException,
    );
  });
  testWidgets('user sees exact ISO after preview, undo, redo and processing', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final b = FakeMediaBridge()..sessions = [fixture(kind: MediaKind.jpeg)];
    final c = EditorController(b);
    addTearDown(c.dispose);
    await c.initialize();
    c.select(c.sessions.single);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MetadataForm(
            controller: c,
            session: c.sessions.single,
            fillAvailableSpace: true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> tap(String key) async {
      final finder = find.byKey(Key(key));
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await tap('randomizationSummary');
    for (final k in ['low', 'high']) {
      final field = find.byKey(Key('generation-$k'));
      await tester.ensureVisible(field);
      await tester.pumpAndSettle();
      await tester.enterText(field, '1432');
    }
    await tap('rollAll');
    await tap('lock-iso');
    await tap('useGenerator');
    expect(find.textContaining('ISO 1432'), findsOneWidget);
    await tap('undoEdit');
    expect(find.textContaining('ISO 1432'), findsNothing);
    await tap('redoEdit');
    expect(find.textContaining('ISO 1432'), findsOneWidget);
    await tap('processCopy');
    expect(c.sessions.single.processing!.metadataPatch!.values['iso'], 1432);
    expect(tester.takeException(), isNull);
  });
}
