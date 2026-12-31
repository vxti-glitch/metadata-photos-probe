// Dart · preferences_test.dart · Flutter · defaults affect new drafts, never receipts
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/editor_app.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/metadata_form.dart';
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/preferences.dart';
import 'package:metadata_editor/preferences_screen.dart';
import 'package:metadata_editor/workspace/generation.dart';
import 'package:metadata_editor/workspace/filenames.dart';
import 'package:metadata_editor/workspace/delivery.dart';
import 'package:metadata_editor/workspace/places.dart';

import 'fake_media_bridge.dart' show fixture;
import 'history_test.dart' show HistoryLab;
import 'workspace_recovery_test.dart' show idFor, plan, open, patch;
import 'support_test.dart' show tap;

class PreferredLab extends HistoryLab implements NamedCopies {
  PreferredLab(super.n);
  @override
  Future<Map<String, String>> reserveFilenames(
    Map<String, String> stems,
  ) async {
    reservedOutputNames.addAll({
      for (final e in stems.entries) e.key: '${e.value}.HEIC',
    });
    return {for (final id in stems.keys) id: reservedOutputNames[id]!};
  }
}

Future<void> edit(WidgetTester t, EditorController c) async {
  await t.runAsync(loadCameraProfiles);
  c.select(c.sessions.first);
  await t.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: MetadataForm(
          controller: c,
          session: c.sessions.first,
          fillAvailableSpace: true,
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
}

void main() {
  test('both settings themes distinguish switch states and primary labels', () {
    double ratio(Color x, Color y) {
      final a = x.computeLuminance() + .05, b = y.computeLuminance() + .05;
      return a > b ? a / b : b / a;
    }

    for (final theme in [AppTheme.lightTheme(), AppTheme.darkTheme()]) {
      expect(
        ratio(theme.colorScheme.onPrimary, theme.colorScheme.primary),
        greaterThanOrEqualTo(4.5),
      );
      final control = theme.switchTheme;
      for (final state in [
        <WidgetState>{},
        {WidgetState.selected},
      ]) {
        final track = control.trackColor!.resolve(state)!;
        expect(
          ratio(track, control.thumbColor!.resolve(state)!),
          greaterThanOrEqualTo(3),
        );
        expect(
          ratio(track, theme.colorScheme.surface),
          greaterThanOrEqualTo(3),
        );
      }
    }
  });
  testWidgets(
    'an incompatible default never silently falls back to processing',
    (t) async {
      final b = PreferredLab(1)
        ..fieldsByFormat = {
          'heic': [
            'make',
            'model',
            'iso',
            'dateTimeOriginal',
            'createDate',
            'modifyDate',
            'offsetTime',
            'offsetTimeOriginal',
            'offsetTimeDigitized',
          ],
        };
      final c = await open(b);
      await c.savePreset(
        'Byline',
        MetadataPatch(values: {'artist': 'Creator'}),
      );
      await c.changePreference('preset', c.presets.single.id);
      await edit(t, c);
      expect(
        find.textContaining('Your default preset couldn’t be applied'),
        findsOneWidget,
      );
      await t.tap(find.byKey(const Key('processCopy')));
      await t.pumpAndSettle();
      expect(b.calls, isEmpty);
      expect(find.byKey(const Key('primaryreviewAction')), findsOneWidget);
      expect(
        find.textContaining('Your default preset couldn’t be applied'),
        findsOneWidget,
      );
    },
  );
  testWidgets('a skipped location removal stays visible in review', (t) async {
    final b = PreferredLab(1)
      ..sessions = [
        fixture(additionalStructure: const {'competingMetadata': 'true'}),
      ];
    final c = await open(b);
    await c.changePreference('removeLocation', true);
    await edit(t, c);
    expect(
      find.textContaining('Location could not be removed'),
      findsOneWidget,
    );
    await t.tap(find.byKey(const Key('processCopy')));
    await t.pumpAndSettle();
    expect(b.calls, isEmpty);
    expect(find.byKey(const Key('primaryreviewAction')), findsOneWidget);
    expect(
      find.textContaining('Location could not be removed'),
      findsOneWidget,
    );
  });
  test(
    'a malformed preference can’t select a path, direct Photos or location',
    () {
      final p = EditorPreferences.from({
        'v': 1,
        'destination': 'automatic',
        'preset': 34,
        'names': {'style': 'path'},
        'removeLocation': 'true',
        'useLastRanges': 1,
      });
      expect(p.destination, Destination.files);
      expect(p.names.style, NamingStyle.camera);
      expect(p.removeLocation, isFalse);
      expect(p.useLastRanges, isFalse);
      expect(p.preset, isNull);
      expect(EditorPreferences.from(p.toMap()).toMap(), p.toMap());
    },
  );

  test(
    'pause on first error, change defaults, resume, and retry the original job',
    () async {
      final b = PreferredLab(4)..reject.add(idFor(2));
      final c = await open(b);
      await c.changePreference('pauseOnError', true);
      await c.setAutomaticSave(false);
      await c.processBatch(plan(b));
      expect(c.queueFailedCount, 1);
      expect(c.queueCompletedCount, 1);
      expect(c.queueWaitingCount, 2);
      final ids = c.queue.map((e) => e.planId).toList();
      final names = c.queue.map((e) => e.reservedName).toList();
      final next = await open(b);
      expect(next.preferences.pauseOnError, isTrue);
      await next.resetPreferences();
      expect(next.automaticSave, isTrue);
      expect(next.preferences.pauseOnError, isFalse);
      await next.resumeWaiting();
      expect(next.queueCompletedCount, 3);
      b.reject.clear();
      await next.retryFailures();
      expect(next.queueCompletedCount, 4);
      expect(next.queue.map((e) => e.planId), ids);
      expect(next.queue.map((e) => e.reservedName), names);
      expect(next.queue.every((e) => !e.automaticSave), isTrue);
      expect(b.calls, [idFor(1), idFor(2), idFor(3), idFor(4), idFor(2)]);
    },
  );

  test('reset keeps personal data and rolls back if storage fails', () async {
    final b = PreferredLab(1);
    final c = await open(b);
    await c.preferencesForHistory(keep: 50, versions: 3);
    await c.savePreset('Studio', patch);
    await c.changePreference('preset', c.presets.single.id);
    await c.changePreference('haptics', false);
    await c.setAppearance('dark');
    await c.setAutomaticSave(false);
    await c.rememberGeneration(const RandomizationSettings(isoMin: 200));
    await c.savePlaces(c.places.star(const Place(5, 6, name: 'Example')));
    final camera = (await loadCameraProfiles()).first;
    await c.saveCameras(
      c.cameras.star(camera.id).setDefault(camera, camera.cameras.first),
    );
    await c.processBatch(plan(b));
    final previous = c.activity.entries.first.id;
    b.stateSaveError = const FormatException('No space');
    await c.resetPreferences();
    expect(c.error, isNotNull);
    expect(c.preferences.haptics, isFalse);
    expect(c.cameras.primary, camera.id);
    expect(c.defaultPreset?.name, 'Studio');
    expect(c.appearance, 'dark');
    expect(c.automaticSave, isFalse);
    b.stateSaveError = null;
    await c.resetPreferences();
    final restored = await open(b);
    expect(restored.activity.limit, 50);
    expect(restored.activity.versions, 3);
    expect(restored.activity.entries.first.id, previous);
    expect(restored.appearance, 'system');
    expect(restored.automaticSave, isTrue);
    expect(restored.cameras.favorites, contains(camera.id));
    expect(restored.cameras.primary, isNull);
    expect(restored.defaultPreset, isNull);
    expect(restored.presets.single.name, 'Studio');
    expect(restored.places.saved.single.name, 'Example');
    expect(restored.lastGeneration, isNull);
    expect(restored.sessions.single.processing, isNotNull);
  });

  test(
    'presets containing GPS cannot become a silent default, even on restore',
    () async {
      final b = PreferredLab(1);
      final c = await open(b);
      await c.savePreset(
        'Point',
        MetadataPatch(values: {'latitude': 5.1, 'longitude': 6.5}),
      );
      final id = c.presets.single.id;
      await c.changePreference('preset', id);
      expect(c.error, contains('without saved coordinates'));
      expect(c.defaultPreset, isNull);
      b.editorState['preferences'] = {'v': 1, 'preset': id};
      final restored = await open(b);
      expect(restored.defaultPreset, isNull);
      expect(restored.preferences.preset, isNull);
    },
  );

  testWidgets(
    'date, removal, verification, save and name defaults reach a real draft and save action',
    (t) async {
      final bridge = PreferredLab(1);
      final c = await open(bridge);
      await c.changePreference('removeLocation', true);
      await c.changePreference('randomDates', false);
      await c.changePreference('reviewFirst', true);
      await c.changePreference('expandChecks', true);
      await c.changePreference('destination', 'photos');
      await c.changePreference(
        'names',
        const NameOptions(style: NamingStyle.counter, prefix: 'Trip_').toMap(),
      );
      final next = await open(bridge);
      await edit(t, next);
      expect(bridge.reservedOutputNames.values, contains('Trip_0001.HEIC'));
      await t.tap(find.byKey(const Key('processCopy')));
      await t.pumpAndSettle();
      expect(bridge.calls, isEmpty);
      expect(find.byKey(const Key('primaryreviewAction')), findsOneWidget);
      await t.tap(find.byKey(const Key('primaryreviewAction')));
      await t.pumpAndSettle();
      final q = next.queue.single;
      expect(q.patch.values.containsKey('dateTimeOriginal'), isFalse);
      expect(q.patch.values['model'], 'iPhone 15 Pro Max');
      expect(q.patch.removals, containsAll(['latitude', 'longitude']));
      expect(q.reservedName, 'Trip_0001.HEIC');
      await t.tap(find.byKey(const Key('exportFiles')));
      await t.pumpAndSettle();
      expect(find.text('Save to Photos'), findsWidgets);
      expect(bridge.requested, isEmpty);
      await t.tap(find.byKey(const Key('deliverSelection')));
      await t.pumpAndSettle();
      expect(find.text('Add to Photos?'), findsOneWidget);
      expect(bridge.requested, isEmpty);
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(bridge.requested, isEmpty);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'default preset requires review without deadlocking the catalog',
    (t) async {
      final b = PreferredLab(1);
      final c = await open(b);
      await c.savePreset('Profile', patch);
      await c.changePreference('preset', c.presets.single.id);
      await edit(t, c);
      expect(find.textContaining('Default preset · Profile'), findsOneWidget);
      await t.tap(find.byKey(const Key('processCopy')));
      await t.pumpAndSettle();
      expect(b.calls, isEmpty);
      await t.tap(find.byKey(const Key('primaryreviewAction')));
      await t.pumpAndSettle();
      expect(c.queue.single.patch.equivalent(patch), isTrue);
    },
  );

  testWidgets(
    'reduce motion routes survive toggling, system mode and in-place navigation',
    (t) async {
      final b = PreferredLab(0);
      final c = EditorController(b);
      addTearDown(c.dispose);
      await t.pumpWidget(MetadataEditorApp(controller: c));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('openSettings')));
      await t.pumpAndSettle();
      await tap(t, 'appearanceRow');
      await tap(t, 'reduceMotion');
      expect(c.preferences.reduceMotion, isTrue);
      expect(
        MediaQuery.disableAnimationsOf(
          t.element(find.byKey(const Key('reduceMotion'))),
        ),
        isTrue,
      );
      await t.tap(find.byKey(const Key('settingsDestinationBack')));
      await t.pumpAndSettle();
      await tap(t, 'editingDefaults');
      await tap(t, 'setting_compass');
      await t.tap(find.text('Compass directions'));
      await t.pumpAndSettle();
      expect(c.preferences.compass, isTrue);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'settings sample previews never reserve names, reset needs confirmation',
    (t) async {
      await t.runAsync(loadCameraProfiles);
      final b = PreferredLab(0);
      final c = await open(b);
      await t.pumpWidget(MaterialApp(home: EditorDefaults(controller: c)));
      await t.pumpAndSettle();
      await tap(t, 'defaultNames');
      expect(find.text('Example names'), findsOneWidget);
      await t.tap(find.byKey(const Key('saveNames')));
      await t.pumpAndSettle();
      expect(b.reservedOutputNames, isEmpty);
      await tap(t, 'toggle_confirmSave');
      expect(c.preferences.confirmSave, isTrue);
      await tap(t, 'resetPreferences');
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(c.preferences.confirmSave, isTrue);
      await tap(t, 'resetPreferences');
      await t.tap(find.byKey(const Key('confirmResetPreferences')));
      await t.pumpAndSettle();
      expect(c.preferences.confirmSave, isFalse);
    },
  );

  testWidgets(
    'unusable saved clock-change window keeps the draft editable with dates off',
    (t) async {
      final day = DateTime(2026, 3, 8);
      // CI runs this test in US Eastern time. Other local runs use their host zone.
      final transitions =
          DateTime(2026, 3, 8, 1).timeZoneOffset -
                  DateTime(2026, 3, 8, 3).timeZoneOffset ==
              const Duration(hours: -1) &&
          DateTime(2026, 11, 1).timeZoneOffset -
                  DateTime(2026, 11, 1, 2).timeZoneOffset ==
              const Duration(hours: 1);
      if (!transitions) {
        expect(
          const bool.fromEnvironment('REQUIRE_DST'),
          isFalse,
          reason: 'Expected a US clock-change test zone.',
        );
        return;
      }
      expect(checkedLocalTime(day, 2, 15), isNull);
      expect(checkedLocalTime(DateTime(2026, 11, 1), 1, 30), isNull);
      expect(checkedLocalTime(day, 3, 15), DateTime(2026, 3, 8, 3, 15));
      final b = PreferredLab(1);
      final c = await open(b);
      await c.changePreference('useLastRanges', true);
      await c.rememberGeneration(
        RandomizationSettings(
          isoMin: 387,
          isoMax: 387,
          sampling: SamplingOptions(
            window: CaptureWindow(day, day, firstMinute: 135, lastMinute: 135),
          ),
        ),
      );
      final restored = await open(b);
      await edit(t, restored);
      expect(t.takeException(), isNull);
      expect(find.textContaining('clock change'), findsWidgets);
      await tap(t, 'processCopy');
      expect(find.byKey(const Key('primaryreviewAction')), findsOneWidget);
      await tap(t, 'primaryreviewAction');
      final values = restored.queue.single.patch.values;
      expect(values['dateTimeOriginal'], isNull);
      expect(values['iso'], 387);
      expect(values['model'], 'iPhone 15 Pro Max');
    },
  );
  testWidgets(
    'reuse the chosen camera set on the first draft without saved GPS',
    (t) async {
      final b = PreferredLab(1);
      final c = await open(b);
      await c.changePreference('useLastRanges', true);
      await c.rememberGeneration(
        const RandomizationSettings(
          latitude: 10,
          longitude: 30,
          sampling: SamplingOptions(lenses: ['xiaomi-15/ultra'], direction: 40),
        ),
      );
      final restored = await open(b);
      await edit(t, restored);
      expect(find.text('Auto-matched'), findsNothing);
      await tap(t, 'primaryeditAction');
      await tap(t, 'primaryreviewAction');
      final values = restored.queue.single.patch.values;
      final expected = (await loadCameraProfiles()).singleWhere(
        (p) => p.id == 'xiaomi-15',
      );
      final ultra = expected.cameras.singleWhere((lens) => lens.id == 'ultra');
      expect(values['model'], expected.model);
      expect(values['lensModel'], ultra.fields['lensModel']);
      expect(values['focalLength35mm'], ultra.fields['focalLength35mm']);
      expect(values.keys.toSet().intersection(linkedLocationFields), isEmpty);
    },
  );

  testWidgets(
    'missing reused camera requests review and never claims that choice',
    (t) async {
      final b = PreferredLab(1);
      final c = await open(b);
      await c.changePreference('useLastRanges', true);
      await c.rememberGeneration(
        const RandomizationSettings(
          sampling: SamplingOptions(lenses: ['custom-retired/ultra']),
        ),
      );
      final restored = await open(b);
      await edit(t, restored);
      expect(find.textContaining('saved camera'), findsWidgets);
      await tap(t, 'processCopy');
      expect(find.byKey(const Key('primaryreviewAction')), findsOneWidget);
      expect(b.calls, isEmpty);
      expect(t.takeException(), isNull);
    },
  );
}
