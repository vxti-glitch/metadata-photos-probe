// Dart · location_editor_test.dart · Flutter · offline coordinates and one shared bounded pin
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/metadata_form.dart';
import 'package:metadata_editor/workspace/places.dart';

import 'fake_media_bridge.dart';

void main() {
  test('signed and compass points round trip and reject ambiguous or partial input', () {
    for (final s in [
      '-1.5, -28.2',
      '1.5°S, 28.2°W',
      '−1.5 −28.2',
      '1.5S;28.2W',
    ]) {
      final p = Place.parse(s);
      expect(p.latitude, -1.5);
      expect(p.longitude, -28.2);
      expect(Place.parse(p.cardinal).pair, p.pair);
    }
    expect(Place.parse('90,180').latitude, 90);
    for (final bad in [
      '-3S 2W',
      '+3N, +2E',
      '91, -97',
      '1,181',
      'null',
      '1',
      '2,34,5',
      'NaN,2',
      '1, 2W extra',
      '1000,0',
    ]) {
      expect(() => Place.parse(bad), throwsFormatException, reason: bad);
    }
  });
  test(
    'area at antimeridian, validation and isolation of damaged favorites',
    () {
      for (final invalid in [
        const Place(0, 1, radius: -1),
        const Place(0, 1, direction: 360),
        const Place(0, 1, radius: double.nan),
        const Place(0, 1, altitude: 100001),
      ]) {
        expect(
          () => invalid.sample(Random(0), {'latitude', 'longitude'}),
          throwsFormatException,
        );
      }
      const p = Place(
        40,
        179.999,
        altitude: -13.4,
        direction: 318,
        radius: 200,
        name: 'Sample',
      );
      final random = Random(0);
      for (var i = 0; i < 100; i++) {
        final values = p.sample(random, {
          'latitude',
          'longitude',
          'altitude',
          'imageDirection',
        }).values;
        expect(values['altitude'], -13.4);
        final dx =
            (((values['longitude'] as num) - 179.999 + 540) % 360 - 180) *
            cos(40 * pi / 180) *
            111195;
        final dy = ((values['latitude'] as num) - 40) * 111195;
        expect(sqrt(dx * dx + dy * dy), lessThan(200.1));
      }
      var places = const PlaceBook().star(p).star(p.named('New'));
      for (var i = 0; i < 21; i++) {
        places = places.visit(Place(i.toDouble(), 1));
      }
      final profile = PlaceBook.read({
        ...places.toMap(),
        'saved': [null, places.saved.single.toMap()],
      });
      expect(profile.rejected, hasLength(1));
      expect(profile.saved.single.name, 'New');
      expect(profile.recent, hasLength(10));
      expect(profile.recent.first.latitude, 20);
      expect(profile.clearRecent().saved.single.radius, 200);
      expect(PlaceBook.read(profile.clearRecent().toMap()).recent, isEmpty);
    },
  );
  testWidgets(
    'Switching a point on the main map retains explicitly chosen altitude and direction for both copies',
    (tester) async {
      await tester.runAsync(loadCameraProfiles);
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final b = FakeMediaBridge()
        ..sessions = [fixture(), fixture(id: nextOutputId)];
      final c = EditorController(b);
      addTearDown(c.dispose);
      await c.initialize();
      c.batchSelection.addAll(c.sessions.map((e) => e.id));
      c.startBatchEditing();
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme(),
          home: Scaffold(
            body: MetadataForm(
              session: c.sessions.first,
              controller: c,
              batch: true,
              fillAvailableSpace: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(String k) async {
        final f = find.byKey(Key(k));
        await tester.ensureVisible(f);
        await tester.pumpAndSettle();
        await tester.tap(f);
        await tester.pumpAndSettle();
      }

      await tap('locationOptions');
      for (final pair in {
        'latitude': '1',
        'longitude': '2',
        'altitude': '-1.5',
        'direction': '340',
      }.entries) {
        final field = find.byKey(Key('pin-${pair.key}'));
        await tester.ensureVisible(field);
        await tester.pumpAndSettle();
        await tester.enterText(field, pair.value);
        await tester.pumpAndSettle();
      }
      await tap('applyPin');
      b.nextLocationPickerResult = {'latitude': 3, 'longitude': 4};
      await tap('pickLocationMap');
      await tap('primaryeditAction');
      await tap('primaryreviewAction');
      for (final s in c.sessions) {
        final patch = s.processing!.metadataPatch!;
        expect(patch.values['latitude'], 3);
        expect(patch.values['longitude'], 4);
        expect(patch.values['altitude'], -1.5);
        expect(patch.values['imageDirection'], 340);
      }
    },
  );
  for (final action in LocationAction.values) {
    testWidgets(
      'location options apply $action to both files without changing the shared camera',
      (tester) async {
        await tester.runAsync(loadCameraProfiles);
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final b = FakeMediaBridge()
          ..sessions = [fixture(), fixture(id: nextOutputId)];
        final c = EditorController(b);
        addTearDown(c.dispose);
        await c.initialize();
        c.batchSelection.addAll(c.sessions.map((e) => e.id));
        c.startBatchEditing();
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.darkTheme(),
            home: Scaffold(
              body: MetadataForm(
                session: c.sessions.first,
                controller: c,
                batch: true,
                fillAvailableSpace: true,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        Future<void> tap(String k) async {
          final f = find.byKey(Key(k));
          await tester.ensureVisible(f);
          await tester.pumpAndSettle();
          await tester.tap(f);
          await tester.pumpAndSettle();
        }

        await tap('locationOptions');
        for (final e in {
          'latitude': '-10.3',
          'longitude': '-2.7',
          'radius': '50',
        }.entries) {
          final f = find.byKey(Key('pin-${e.key}'));
          await tester.ensureVisible(f);
          await tester.pumpAndSettle();
          await tester.enterText(f, e.value);
          await tester.pumpAndSettle();
        }
        await tap('applyPin');
        expect(c.places.recent.single.latitude, -10.3);
        if (action != LocationAction.set) {
          await tap('locationOptions');
          await tap(action == LocationAction.remove ? 'removePin' : 'keepPin');
        }
        await tap('primaryeditAction');
        await tap('primaryreviewAction');
        final patches = c.sessions
            .map((s) => s.processing!.metadataPatch!)
            .toList();
        for (final patch in patches) {
          expect(patch.values['model'], 'iPhone 15 Pro Max');
          expect(patch.values['latitude'], patches.first.values['latitude']);
          expect(
            patch.values.containsKey('longitude'),
            action == LocationAction.set,
          );
          expect(
            patch.removals.contains('latitude'),
            action == LocationAction.remove,
          );
          expect(
            patch.removals.contains('longitude'),
            action == LocationAction.remove,
          );
        }
        expect(tester.takeException(), isNull);
      },
    );
  }
}
