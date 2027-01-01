import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_form.dart';
import 'package:metadata_editor/metadata_dates.dart';

import 'fake_media_bridge.dart';
import 'form_test_helpers.dart';

void main() {
  Future<void> tap(WidgetTester tester, String key) async {
    final target = find.byKey(Key(key));
    await tester.ensureVisible(target);
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  Future<EditorController> mountBatch(
    WidgetTester tester,
    FakeMediaBridge bridge,
  ) async {
    tester.view.physicalSize = const Size(430, 932);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(loadCameraProfiles);
    final controller = EditorController(bridge);
    addTearDown(controller.dispose);
    await controller.initialize();
    controller.batchSelection.addAll(controller.sessions.map((s) => s.id));
    controller.startBatchEditing();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MetadataForm(
            controller: controller,
            session: controller.selected!,
            batch: true,
            fillAvailableSpace: true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return controller;
  }

  testWidgets(
    'five PNG screenshots receive shared randomized exposure and dates',
    (tester) async {
      final bridge = FakeMediaBridge()
        ..sessions = List.generate(
          5,
          (index) => fixture(
            id: '00000000-0000-4000-8000-${(index + 10).toString().padLeft(12, '0')}',
            kind: MediaKind.png,
            additionalMetadata: {
              'iso': '65535',
              'dateTimeOriginal': '2001:01:01 00:00:00',
              'createDate': '2001:01:01 00:00:00',
              'modifyDate': '2001:01:01 00:00:00',
              'offsetTimeOriginal': index.isEven ? '-04:00' : '+09:00',
            },
          ),
        );
      final controller = await mountBatch(tester, bridge);
      await tap(tester, 'primaryeditAction');
      final names = Map<String, String>.of(bridge.reservedOutputNames);
      await tap(tester, 'primaryreviewAction');
      expect(bridge.processes, 5);
      expect(
        controller.queue.every((item) => item.status == 'completed'),
        isTrue,
      );
      expect(names.values.toSet(), hasLength(5));
      final first = controller.sessions.first.processing!.metadataPatch!;
      expect(first.values['make'], 'Apple');
      expect(first.values['model'], 'iPhone 15 Pro Max');
      expect(first.values['iso'], inInclusiveRange(40, 1000));
      expect(first.values['exposureTime'], greaterThan(0));
      expect(first.values['dateTimeOriginal'], isNot('2001:01:01 00:00:00'));
      expect(first.values['createDate'], first.values['dateTimeOriginal']);
      expect(first.values['modifyDate'], first.values['dateTimeOriginal']);
      for (final source in controller.sessions) {
        expect(source.processing!.metadataPatch!.equivalent(first), isTrue);
        expect(source.processing!.outputDisplayName, names[source.id]);
        expect(
          source.processing!.outputDisplayName,
          matches(r'^IMG_\d{4}\.PNG$'),
        );
        expect(source.inspection.metadata['iso'], '65535');
        expect(
          source.inspection.metadata['dateTimeOriginal'],
          '2001:01:01 00:00:00',
        );
      }
      expect(tester.takeException(), isNull);
    },
  );

  for (final matchedPhone in [true, false]) {
    testWidgets(
      'video-first automatic batch replaces source photo zones consistently matched=$matchedPhone',
      (tester) async {
        final bridge = FakeMediaBridge()
          ..sessions = [
            fixture(kind: MediaKind.mov),
            fixture(
              id: nextOutputId,
              kind: MediaKind.png,
              additionalMetadata: {'offsetTimeOriginal': '-04:00'},
            ),
            fixture(
              id: '00000000-0000-4000-8000-000000000004',
              kind: MediaKind.png,
              additionalMetadata: {'offsetTimeOriginal': '+09:00'},
            ),
          ];
        if (!matchedPhone) {
          bridge.nextHostDevice = {
            'hardware': 'Unknown99,1',
            'model': 'Unknown phone',
          };
        }
        final controller = await mountBatch(tester, bridge);
        await tap(tester, 'primaryeditAction');
        await tap(tester, 'primaryreviewAction');
        expect(bridge.processes, 3);
        final photos = controller.sessions
            .where((source) => source.inspection.kind.isImage)
            .map((source) => source.processing!.metadataPatch!)
            .toList();
        expect(photos.last.equivalent(photos.first), isTrue);
        final movie = controller.sessions
            .firstWhere((source) => !source.inspection.kind.isImage)
            .processing!
            .metadataPatch!;
        final photoInstant = datesForMedia(photos.first, image: false);
        expect(
          DateTime.parse(photoInstant.values['dateTimeOriginal'] as String)
              .difference(
                DateTime.parse(movie.values['dateTimeOriginal'] as String),
              )
              .inMicroseconds
              .abs(),
          lessThan(Duration.microsecondsPerSecond),
          reason: 'EXIF dates support whole seconds; ISO dates may retain fractions.',
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('video-first batch honors explicit per-photo Keep timezones', (
    tester,
  ) async {
    final bridge = FakeMediaBridge()
      ..sessions = [
        fixture(kind: MediaKind.mov),
        fixture(
          id: nextOutputId,
          kind: MediaKind.png,
          additionalMetadata: {'offsetTimeOriginal': '-04:00'},
        ),
        fixture(
          id: '00000000-0000-4000-8000-000000000004',
          kind: MediaKind.png,
          additionalMetadata: {'offsetTimeOriginal': '+09:00'},
        ),
      ];
    final controller = await mountBatch(tester, bridge);
    await expandManualEditing(tester);
    await tap(tester, 'advancedMetadata');
    await tester.ensureVisible(find.text('Dates'));
    await tester.tap(find.text('Dates'));
    await tester.pumpAndSettle();
    await tap(tester, 'offsetTimeOriginalMode');
    await tester.tap(find.text('Keep').last);
    await tester.pumpAndSettle();
    await tap(tester, 'primaryeditAction');
    await tap(tester, 'primaryreviewAction');
    expect(bridge.processes, 3);
    final movie = controller.sessions
        .firstWhere((source) => !source.inspection.kind.isImage)
        .processing!
        .metadataPatch!;
    for (final photo in controller.sessions.where(
      (source) => source.inspection.kind.isImage,
    )) {
      final patch = photo.processing!.metadataPatch!;
      expect(patch.values.containsKey('offsetTimeOriginal'), isFalse);
      expect(patch.removals.contains('offsetTimeOriginal'), isFalse);
      final instant = datesForMedia(
        patch,
        image: false,
        keptOffsets: photo.inspection.metadata,
      );
      expect(
        DateTime.parse(instant.values['dateTimeOriginal'] as String),
        DateTime.parse(movie.values['dateTimeOriginal'] as String),
      );
    }
    expect(tester.takeException(), isNull);
  });

  for (final recognized in [true, false]) {
    for (final date in sharedDateOffsets.entries) {
      testWidgets(
        'shared instant survives Keep ${date.value} with an image first, matched=$recognized',
        (tester) async {
          final bridge = FakeMediaBridge()
            ..sessions = [
              fixture(
                kind: MediaKind.jpeg,
                additionalMetadata: {date.value: '+05:45'},
              ),
              fixture(
                kind: MediaKind.heic,
                id: nextOutputId,
                additionalMetadata: {date.value: '-03:30'},
              ),
              fixture(
                kind: MediaKind.mov,
                id: '00000000-0000-4000-8000-000000000004',
              ),
            ];
          if (!recognized) {
            bridge.nextHostDevice = {
              'hardware': 'Unknown99,1',
              'model': 'Unknown phone',
            };
          }
          final controller = await mountBatch(tester, bridge);
          await expandManualEditing(tester);
          await tap(tester, 'advancedMetadata');
          await tester.ensureVisible(find.text('Dates'));
          await tester.tap(find.text('Dates'));
          await tester.pumpAndSettle();
          await tap(tester, '${date.value}Mode');
          await tester.tap(find.text('Keep').last);
          await tester.pumpAndSettle();
          await tap(tester, 'primaryeditAction');
          expect(
            find.byKey(const Key('primaryreviewAction')),
            findsOneWidget,
            reason: controller.error,
          );
          await tap(tester, 'primaryreviewAction');
          expect(bridge.processes, 3, reason: controller.error);
          final stamps = <DateTime>{};
          for (final file in controller.sessions) {
            final patch = file.processing!.metadataPatch!;
            expect(patch.values, isNot(contains(date.value)));
            expect(patch.removals, isNot(contains(date.value)));
            final values = datesForMedia(
              patch,
              image: false,
              keptOffsets: file.inspection.metadata,
            ).values;
            if (!recognized) expect(patch.values, isNot(contains('model')));
            for (final key in sharedDateOffsets.keys) {
              stamps.add(DateTime.parse(values[key] as String).toUtc());
            }
            if (!file.inspection.kind.isImage) {
              for (final key in movieDateKeys) {
                expect(values[key], isNotNull, reason: key);
                stamps.add(DateTime.parse(values[key] as String).toUtc());
              }
            }
          }
          expect(stamps, hasLength(1));
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  Future<void> pickWall(
    WidgetTester t,
    DateTime wall, {
    bool again = false,
  }) async {
    await expandManualEditing(t);
    if (again) {
      await tap(t, 'changeCaptureDate');
    } else {
      final set = find.descendant(
        of: find.byKey(const Key('dateIntentSegment')),
        matching: find.text('Set'),
      );
      await t.ensureVisible(set);
      await t.pumpAndSettle();
      await t.tap(set);
      await t.pumpAndSettle();
    }
    Navigator.of(t.element(find.byType(DatePickerDialog)))
        .pop(DateTime(wall.year, wall.month, wall.day));
    await t.pumpAndSettle();
    Navigator.of(t.element(find.byType(TimePickerDialog)))
        .pop(TimeOfDay.fromDateTime(wall));
    await t.pumpAndSettle();
  }

  for (final photoFirst in [false, true]) {
    testWidgets(
      'changing calendar twice reanchors mixed copies photoFirst=$photoFirst',
      (t) async {
        final photo = fixture(
          id: nextOutputId,
          kind: MediaKind.png,
          additionalMetadata: {
            'offsetTimeOriginal': '+12:45',
            'offsetTime': '-08:00',
          },
        );
        final video = fixture(kind: MediaKind.mov);
        final files = photoFirst ? [photo, video] : [video, photo];
        final b = FakeMediaBridge()
          ..sessions = files
          ..fieldsByFormat = {
            'png': [
              'make',
              'model',
              ...sharedDateOffsets.keys,
              ...sharedDateOffsets.values,
            ],
            'mov': [
              'make',
              'model',
              ...sharedDateOffsets.keys,
              ...movieDateKeys,
            ],
          };
        final c = await mountBatch(t, b);
        await pickWall(t, DateTime(2026, 1, 17, 10, 16));
        final wall = DateTime(2026, 7, 17, 10, 16);
        await pickWall(t, wall, again: true);
        await tap(t, 'primaryeditAction');
        await tap(t, 'primaryreviewAction');
        expect(b.processes, 2, reason: c.error);
        final photos = c.sessions
            .singleWhere((s) => s.id == photo.id)
            .processing!
            .metadataPatch!;
        final movies = c.sessions
            .singleWhere((s) => s.id == video.id)
            .processing!
            .metadataPatch!;
        final expected = captureDatePatch(wall, image: true);
        for (final key in expected.values.keys) {
          expect(photos.values[key], expected.values[key], reason: key);
        }
        for (final key in {...movieDateKeys, ...sharedDateOffsets.keys}) {
          expect(
            DateTime.parse(movies.values[key]! as String),
            wall.toUtc(),
            reason: key,
          );
        }
        expect(t.takeException(), isNull);
      },
    );
  }
  testWidgets(
    'a zone typed by hand survives a later calendar change and undo',
    (t) async {
      final b = FakeMediaBridge()
        ..sessions = [fixture(), fixture(id: nextOutputId)];
      final c = await mountBatch(t, b);
      await pickWall(t, DateTime(2026, 1, 17, 10, 16));
      await tap(t, 'advancedMetadata');
      await t.ensureVisible(find.text('Dates'));
      await t.tap(find.text('Dates'));
      await t.pumpAndSettle();
      final zone = find.byKey(const Key('offsetTimeOriginal'));
      await t.ensureVisible(zone);
      await t.enterText(zone, '+07:45');
      await t.pumpAndSettle();
      await pickWall(t, DateTime(2026, 7, 17, 10, 16));
      await tap(t, 'undoEdit');
      await tap(t, 'redoEdit');
      await tap(t, 'primaryeditAction');
      await tap(t, 'primaryreviewAction');
      expect(b.processes, 2, reason: c.error);
      for (final s in c.sessions) {
        final v = s.processing!.metadataPatch!.values;
        expect(v['offsetTimeOriginal'], '+07:45');
        expect(
          v['offsetTime'],
          captureDatePatch(
            DateTime(2026, 7, 17),
            image: true,
          ).values['offsetTime'],
        );
        expect(v['dateTimeOriginal'], '2026:07:17 10:16:00');
      }
    },
  );

  testWidgets(
    'restoring one movie header never moves its date through an alias',
    (t) async {
      final files = [fixture(kind: MediaKind.mp4), fixture(id: nextOutputId)];
      final b = FakeMediaBridge()
        ..sessions = files
        ..fieldsByFormat = {
          'heic': [
            'make',
            'model',
            ...sharedDateOffsets.keys,
            ...sharedDateOffsets.values,
          ],
          'mp4': ['make', 'model', ...sharedDateOffsets.keys, ...movieDateKeys],
        };
      final c = await mountBatch(t, b);
      await pickWall(t, DateTime(2026, 2, 5, 11, 25));
      await tap(t, 'primaryeditAction');
      await tap(t, 'reviewFile-$sourceId');
      await tap(t, 'restore-$sourceId-movieCreateDate');
      await tap(t, 'primaryreviewAction');
      expect(b.processes, 2, reason: c.error);
      final movie = c.sessions
          .singleWhere((s) => s.id == sourceId)
          .processing!
          .metadataPatch!;
      final photo = c.sessions
          .singleWhere((s) => s.id == nextOutputId)
          .processing!
          .metadataPatch!;
      expect(movie.values, isNot(contains('movieCreateDate')));
      expect(movie.values, isNot(contains('createDate')));
      expect(movie.values, contains('trackCreateDate'));
      expect(movie.values, contains('movieModifyDate'));
      expect(photo.values['createDate'], '2026:02:05 11:25:00');
    },
  );
}
