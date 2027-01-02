// Dart · batch_exception_flow_test.dart · Flutter · real plan and editor, synthetic platform
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_dates.dart';
import 'package:metadata_editor/metadata_form.dart';
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/workspace/generation.dart';
import 'package:metadata_editor/workspace/override_editor.dart';
import 'package:metadata_editor/workspace/selection_card.dart';

import 'fake_media_bridge.dart';
import 'qa/filename_layout.dart';
import 'qa/matrix.dart' show frame;
import 'qa/visual_windows.dart' show prepareEditorAssets;
import 'simulator_fields.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  late GlobalKey root;
  late FakeMediaBridge bridge;
  late EditorController c;
  const second = '00000000-0000-4000-8000-000000000007';
  final local = DateTime(2026, 3, 4, 10, 13);
  final offset = local.timeZoneOffset.inMinutes >= 0 ? '-09:00' : '+11:00';
  final offHours = offset.startsWith('-') ? -9 : 11;
  final fallback = MetadataPatch(values: {'iso': 102});
  final visual =
      Platform.isWindows &&
      Platform.environment.containsKey('EDITOR_QA_OUTPUT');
  Future<void> snap(WidgetTester t, String label) async {
    if (visual) await frame(t, root, label, folder: 'exceptions');
    expect(t.takeException(), isNull);
  }

  ProfileRecipe recipe(
    CameraProfile phone, {
    bool keep = true,
    MetadataPatch? extra,
  }) => ProfileRecipe(
    phone.id,
    phone.cameras.first.id,
    RandomizationSettings(
      isoMin: 125,
      isoMax: 125,
      sampling: SamplingOptions(
        window: CaptureWindow(local, local, firstMinute: 613, lastMinute: 613),
      ),
    ),
    keepFields: keep ? sharedDateOffsets.values.toSet() : {},
    overrides: extra,
  );
  MediaSession input(
    String id, {
    MediaKind kind = MediaKind.jpeg,
    String? zone,
    List<String> notes = const [],
    String? tracks,
    bool edited = false,
  }) {
    final s = fixture(id: id, kind: kind);
    return MediaSession(
      id: id,
      displayName: 'Source_${id.substring(id.length - 2)}.${kind.name}',
      origin: edited ? 'Photos edit' : s.origin,
      createdAt: s.createdAt,
      notes: s.notes,
      inspection: MediaInspection(
        kind: kind,
        byteCount: 4096,
        metadata: {
          ...s.inspection.metadata,
          if (zone != null)
            for (final field in sharedDateOffsets.values) field: zone,
        },
        structure: {...s.inspection.structure, 'trackTypes': ?tracks},
        notes: notes,
      ),
    );
  }

  Future<void> mount(
    WidgetTester t,
    List<MediaSession> sources, {
    int width = 390,
  }) async {
    t.view.physicalSize = Size(width.toDouble(), width < 370 ? 568 : 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    final models = await loadCameraProfiles();
    final phone = models.firstWhere((m) => m.model == 'iPhone 15 Pro Max');
    bridge = FakeMediaBridge()
      ..sessions = sources
      ..fieldsByFormat = {
        for (final kind in MediaKind.values)
          kind.name: (kind.isImage ? imageFields : videoFields).toList(),
      };
    c = EditorController(bridge);
    addTearDown(c.dispose);
    await c.initialize();
    await c.savePreset('Keep my time zone', fallback, recipe: recipe(phone));
    await c.savePreset('Only ISO 102', fallback);
    await c.savePreset(
      'Fixed original date',
      fallback,
      recipe: recipe(
        phone,
        extra: MetadataPatch(
          values: {'dateTimeOriginal': '2024:01:01 00:00:07'},
        ),
      ),
    );
    expect(c.presets, hasLength(3), reason: c.error);
    c.batchSelection.addAll(sources.map((s) => s.id));
    if (sources.length > 1) {
      c.startBatchEditing();
    } else {
      c.select(sources.first);
    }
    root = GlobalKey();
    await t.pumpWidget(
      RepaintBoundary(
        key: root,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: width == 320 ? AppTheme.lightTheme() : AppTheme.darkTheme(),
          home: Scaffold(
            body: MetadataForm(
              controller: c,
              session: c.selected!,
              batch: sources.length > 1,
              fillAvailableSpace: true,
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  Finder by(String key) => find.byKey(Key(key));
  Future<void> show(WidgetTester t, Finder f) async {
    expect(f, findsOneWidget);
    if (f.hitTestable().evaluate().isEmpty) {
      await Scrollable.ensureVisible(t.element(f), alignment: .4);
      await t.pumpAndSettle();
    }
    expect(f.hitTestable(), findsOneWidget);
  }

  Future<void> touch(WidgetTester t, Finder f) async {
    await show(t, f);
    await t.tap(f);
    await t.pumpAndSettle();
  }

  Future<void> key(WidgetTester t, String k) => touch(t, by(k));
  Future<void> edit(WidgetTester t, String id) async {
    await key(t, 'reviewFile-$id');
    await key(t, 'editFile-$id');
    expect(find.byType(OverrideEditor), findsOneWidget);
  }

  Future<void> choose(WidgetTester t, String label) async {
    await touch(t, find.text('Use a different preset'));
    await touch(t, find.text(label).last);
  }

  MetadataPatch output(String id) =>
      c.sessions.singleWhere((s) => s.id == id).processing!.metadataPatch!;

  Future<void> space(WidgetTester t) async {
    await key(t, 'batchTimestampStagger');
    await touch(t, find.text('+10s').last);
  }

  Future<void> removeDate(
    WidgetTester t,
    String field, {
    bool only = false,
  }) async {
    await key(t, 'privacyScrubFromManual');
    await touch(t, find.text('Dates and time zones'));
    await key(t, 'remove-$field');
    if (only) {
      await touch(t, find.text('Dates and time zones'));
      await t.scrollUntilVisible(
        by('removalOnly'),
        240,
        scrollable: find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await t.pumpAndSettle();
      await key(t, 'removalOnly');
    }
    await key(t, 'applyPrivacyScrub');
  }

  Future<void> saveBoth(WidgetTester t) async {
    await key(t, 'primaryeditAction');
    await key(t, 'primaryreviewAction');
    expect(bridge.processes, 2, reason: c.error);
  }

  Finder getNameField() => find.byWidgetPredicate(
    (w) => w is TextField && w.decoration?.labelText == 'Name',
  );
  Future<void> namePreset(
    WidgetTester t,
    String title, {
    bool exact = false,
  }) async {
    expect(find.byType(AlertDialog), findsOneWidget);
    if (exact) await touch(t, find.text('Save camera & randomization recipe'));
    await t.enterText(getNameField(), title);
    await t.pumpAndSettle();
    await touch(t, find.text('Save').last);
    expect(c.error, isNull);
    expect(c.presets.last.name, title);
  }

  for (final path in ['draft', 'review']) {
    for (final fixed in [true, false]) {
      testWidgets('Capture corrected values from $path fixed=$fixed', (
        t,
      ) async {
        await mount(t, [
          fixture(
            kind: MediaKind.png,
            additionalMetadata: {
              'dateTimeOriginal': '2024:02:29 23:12:55',
              'modifyDate': '2024:03:30 23:42:11',
              'offsetTimeOriginal': '+06:00',
            },
          ),
        ], width: fixed ? 320 : 390);
        await key(t, 'manualEditing');
        await key(t, 'shiftTime');
        await touch(t, find.text('Apply shift'));
        await key(t, 'quickRemoveSoftware');
        if (path == 'review') await key(t, 'primaryeditAction');
        await key(t, path == 'draft' ? 'saveDraftPreset' : 'reviewSavePreset');
        await snap(t, 'scope-$path-$fixed');
        expect(find.textContaining('fixed dates'), findsOneWidget);
        await namePreset(t, 'Adjusted', exact: fixed);
        final p = SavedPreset.decode(c.presets.last.toMap());
        expect(p.patch.values['dateTimeOriginal'], '2024:03:01 00:12:55');
        expect(p.patch.values['modifyDate'], '2024:03:31 00:42:11');
        expect(p.patch.values, isNot(contains('createDate')));
        expect(p.patch.removals, contains('software'));
        expect(p.recipe == null, fixed);
        if (!fixed) {
          expect(
            p.recipe!.overrides!.values['modifyDate'],
            '2024:03:31 00:42:11',
          );
          expect(p.recipe!.overrides!.removals, contains('software'));
        }
        expect(find.textContaining('fixed dates'), findsNothing);
        if (path == 'draft') await key(t, 'primaryeditAction');
        await key(t, 'primaryreviewAction');
        expect(bridge.processes, 1, reason: c.error);
        expect(output(sourceId).equivalent(p.patch), isTrue);
      });
    }
  }

  for (final width in [320, 430]) {
    testWidgets('Undo a per-file skip when reserving a name fails at $width', (
      t,
    ) async {
      await mount(t, [input(sourceId), input(second)], width: width);
      await key(t, 'primaryeditAction');
      final names = {...bridge.reservedOutputNames};
      await edit(t, second);
      await choose(t, 'Only ISO 102');
      await key(t, 'useExceptions');
      await key(t, 'restore-$second-iso');
      expect(find.text('1 copy planned · 1 skipped'), findsOneWidget);
      expect(find.text('No supported changes — skipped'), findsOneWidget);
      bridge.reservationError = const FormatException(
        'Another copy uses that name.',
      );
      await key(t, 'resetFile-$second');
      expect(find.text('1 copy planned · 1 skipped'), findsOneWidget);
      expect(bridge.processes, 0);
      await snap(t, 'retry-name-$width');
      expect(find.textContaining('output names').hitTestable(), findsOneWidget);
      expect(
        t.widget<FilledButton>(by('primaryreviewAction')).onPressed,
        isNull,
      );
      bridge.reservationError = null;
      await key(t, 'resetFile-$second');
      expect(find.text('2 copies planned · 0 skipped'), findsOneWidget);
      expect(find.textContaining('output names'), findsNothing);
      await key(t, 'primaryreviewAction');
      expect(bridge.processes, 2);
      expect(output(sourceId).equivalent(output(second)), isTrue);
      expect(bridge.reservedOutputNames, isEmpty);
      expect(
        c.sessions.every((s) => s.processing!.outputDisplayName == names[s.id]),
        isTrue,
      );
    });
  }

  for (final onlySpacing in [true, false]) {
    testWidgets(
      'Only shared values enter a saved batch preset with ${onlySpacing ? "spacing" : "one exception"}',
      (t) async {
        await mount(t, [
          input(sourceId),
          input(second),
        ], width: onlySpacing ? 320 : 390);
        await key(t, 'manualEditing');
        if (onlySpacing) await space(t);
        await key(t, 'primaryeditAction');
        if (!onlySpacing) {
          await key(t, 'reviewFile-$second');
          await key(t, 'restore-$second-iso');
        }
        await key(t, 'reviewSavePreset');
        expect(find.textContaining('shared edits only'), findsOneWidget);
        await snap(t, onlySpacing ? 'preset-spacing' : 'preset-exception');
        await namePreset(t, 'Shared only', exact: true);
        final saved = c.presets.last;
        expect(saved.recipe, isNull);
        expect(saved.patch.values, contains('iso'));
        await key(t, 'primaryreviewAction');
        expect(bridge.processes, 2, reason: c.error);
        expect(saved.patch.values, output(sourceId).values);
        final other = output(second);
        if (onlySpacing) {
          expect(
            other.values['dateTimeOriginal'],
            offsetDateStamp(
              saved.patch.values['dateTimeOriginal']! as String,
              const Duration(seconds: 10),
            ),
          );
        } else {
          expect(other.values, isNot(contains('iso')));
          expect(other.removals, isNot(contains('iso')));
        }
      },
    );
  }
  testWidgets(
    'Removing the only exception returns the whole batch to one plan',
    (t) async {
      await mount(t, [input(sourceId), input(second)], width: 320);
      await key(t, 'primaryeditAction');
      await key(t, 'reviewFile-$second');
      await key(t, 'restore-$second-iso');
      await key(t, 'returnToEdit');
      expect(find.text('1 file customized'), findsOneWidget);
      await key(t, 'manualEditing');
      await key(t, 'privacyScrubFromManual');
      await key(t, 'category-Exposure and optics');
      await key(t, 'applyPrivacyScrub');
      await show(t, by('mediaInfo'));
      expect(find.text('One shared metadata plan'), findsOneWidget);
      await snap(t, 'last-exception');
      await key(t, 'primaryeditAction');
      await key(t, 'reviewSavePreset');
      expect(find.textContaining('shared edits only'), findsNothing);
      await touch(t, find.text('Cancel'));
      await key(t, 'primaryreviewAction');
      expect(bridge.processes, 2, reason: c.error);
      for (final id in [sourceId, second]) {
        expect(output(id).values, isNot(contains('iso')));
        expect(output(id).removals, contains('iso'));
      }
      expect(output(sourceId).values, output(second).values);
      expect(output(sourceId).removals, output(second).removals);
    },
  );
  testWidgets('Capture shared scope with per-file edits and timing', (t) async {
    await mount(t, [
      for (final id in [sourceId, second])
        fixture(
          id: id,
          additionalMetadata: {'dateTimeOriginal': '2023:10:10 15:11:00'},
        ),
    ], width: 320);
    await key(t, 'manualEditing');
    await key(t, 'shiftTime');
    await touch(t, find.text('Apply shift'));
    await space(t);
    await key(t, 'primaryeditAction');
    await edit(t, second);
    await choose(t, 'Only ISO 102');
    await key(t, 'useExceptions');
    await key(t, 'reviewSavePreset');
    await snap(t, 'scope-shared');
    expect(find.textContaining('shared edits only'), findsOneWidget);
    await touch(t, find.text('Cancel'));
    expect(c.presets.length, 3);
    await key(t, 'reviewSavePreset');
    await namePreset(t, 'Shared');
    expect(c.presets.last.patch.values, isNot(contains('dateTimeOriginal')));
    await key(t, 'primaryreviewAction');
    expect(output(sourceId).values['dateTimeOriginal'], '2023:10:10 16:11:00');
    expect(output(second).values, {'iso': 102});
  });

  testWidgets(
    'Capture regenerated dates as a reusable recipe after Keep then Randomize',
    (t) async {
      await mount(t, [input(sourceId)]);
      await key(t, 'manualEditing');
      await touch(t, find.text('Keep original'));
      await touch(t, find.text('Randomize').last);
      await key(t, 'saveDraftPreset');
      await namePreset(t, 'Refresh');
      final recipe = c.presets.last.recipe!;
      expect(recipe.settings.randomizeDates, isTrue);
      expect(c.presets.last.patch.values, contains('dateTimeOriginal'));
      for (final k in linkedDateFields) {
        expect(
          recipe.overrides?.values.containsKey(k) ?? false,
          isFalse,
          reason: k,
        );
        expect(recipe.keepFields, isNot(contains(k)));
      }
    },
  );

  for (final edit in ['restore', 'remove']) {
    testWidgets('Capture explicit $edit after an unrelated reroll', (t) async {
      await mount(t, [input(sourceId)]);
      await key(t, 'manualEditing');
      if (edit == 'restore') {
        await key(t, 'advancedMetadata');
        await key(t, 'restore-software');
      } else {
        await key(t, 'quickRemoveSoftware');
      }
      await key(t, 'randomizationSummary');
      await key(t, 'rollAll');
      await key(t, 'useGenerator');
      await key(t, 'saveDraftPreset');
      await namePreset(t, 'Manual choice');
      final recipe = c.presets.last.recipe!;
      if (edit == 'restore') {
        expect(recipe.keepFields, contains('software'));
      } else {
        expect(recipe.overrides?.removals, contains('software'));
      }
      c.stagePreset(preset: c.presets.last);
      await t.pumpAndSettle();
      if (find.byType(AlertDialog).evaluate().isNotEmpty) {
        await touch(t, find.text('Apply').last);
      }
      await key(t, 'primaryeditAction');
      await key(t, 'primaryreviewAction');
      expect(output(sourceId).values, isNot(contains('software')));
      expect(output(sourceId).removals.contains('software'), edit == 'remove');
    });
  }

  testWidgets(
    'Capture Keep GPS after reconfiguring an unused randomization area',
    (t) async {
      await mount(t, [input(sourceId)]);
      await key(t, 'manualEditing');
      await key(t, 'advancedMetadata');
      await touch(t, find.text('Location').last);
      await key(t, 'restore-latitude');
      await key(t, 'randomizationSummary');
      await touch(t, find.text('Advanced'));
      for (final e in {'lat': '1.23', 'lon': '-4.56'}.entries) {
        await show(t, by('generation-${e.key}'));
        await t.enterText(by('generation-${e.key}'), e.value);
        await t.pumpAndSettle();
      }
      await key(t, 'useGenerator');
      await key(t, 'saveDraftPreset');
      await namePreset(t, 'No point');
      final preset = c.presets.last;
      expect(preset.patch.values, isNot(contains('latitude')));
      expect(preset.recipe!.settings.latitude, isNull);
      expect(preset.recipe!.settings.longitude, isNull);
      expect(preset.recipe!.keepFields, containsAll(['latitude', 'longitude']));
      final encoded = preset.toMap().toString();
      expect(encoded, isNot(contains('-4.56')));
      c.stagePreset(preset: SavedPreset.decode(preset.toMap()));
      await t.pumpAndSettle();
      if (find.byType(AlertDialog).evaluate().isNotEmpty) {
        await touch(t, find.text('Apply').last);
      }
      await key(t, 'primaryeditAction');
      await key(t, 'primaryreviewAction');
      expect(bridge.processes, 1, reason: c.error);
      for (final k in linkedLocationFields) {
        expect(output(sourceId).values, isNot(contains(k)));
        expect(output(sourceId).removals, isNot(contains(k)));
      }
    },
  );

  testWidgets(
    'Capture shift before rolling shows the staged correction and applies it once',
    (t) async {
      await mount(t, [
        fixture(
          kind: MediaKind.png,
          additionalMetadata: {'dateTimeOriginal': '2020:01:01 23:32:05'},
        ),
      ]);
      await key(t, 'manualEditing');
      await key(t, 'shiftTime');
      await touch(t, find.text('Apply shift'));
      await key(t, 'randomizationSummary');
      await snap(t, 'configure-shift');
      final visible = find.textContaining('Shift').evaluate().isNotEmpty;
      await key(t, 'rollAll');
      await key(t, 'useGenerator');
      await key(t, 'primaryeditAction');
      await key(t, 'primaryreviewAction');
      expect(
        output(sourceId).values['dateTimeOriginal'],
        '2020:01:02 00:32:05',
      );
      expect(visible, isTrue);
    },
  );

  for (final lock in [false, true]) {
    testWidgets('Capture deliberate GPS in a recipe with lock=$lock', (
      t,
    ) async {
      await mount(t, [input(sourceId)]);
      await key(t, 'randomizationSummary');
      await touch(t, find.text('Advanced'));
      for (final e in {
        'lat': '1.23',
        'lon': '-4.56',
        'alt': '-11.5',
        'radius': '0',
        'bearing': '179.99',
      }.entries) {
        await show(t, by('generation-${e.key}'));
        await t.enterText(by('generation-${e.key}'), e.value);
        await t.pumpAndSettle();
      }
      await key(t, 'rollAll');
      if (lock) await key(t, 'lock-latitude');
      await key(t, 'useGenerator');
      await key(t, 'manualEditing');
      await key(t, 'saveDraftPreset');
      await namePreset(t, 'Intentional');
      final p = SavedPreset.decode(c.presets.last.toMap());
      expect(p.recipe!.settings.latitude, lock ? null : 1.23);
      if (lock) {
        expect(p.recipe!.overrides!.values['latitude'], 1.23);
      }
      c.stagePreset(preset: p);
      await t.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.textContaining('location').evaluate(), isNotEmpty);
      await touch(t, find.text('Apply').last);
      await key(t, 'primaryeditAction');
      await key(t, 'primaryreviewAction');
      expect(bridge.processes, 1, reason: c.error);
      for (final e in {
        'latitude': 1.23,
        'longitude': -4.56,
        'altitude': -11.5,
        'imageDirection': 179.99,
      }.entries) {
        expect(output(sourceId).values[e.key], e.value);
      }
    });
  }

  testWidgets('Capture a valid preset after an invalid name at narrow width', (
    t,
  ) async {
    await mount(t, [input(sourceId)], width: 320);
    await key(t, 'manualEditing');
    await key(t, 'saveDraftPreset');
    await t.enterText(getNameField(), 'Å' * 65);
    await t.pumpAndSettle();
    expect(
      t
          .widget<TextButton>(find.widgetWithText(TextButton, 'Save').last)
          .onPressed,
      isNull,
    );
    await snap(t, 'scope-oversize');
    await namePreset(t, 'Å' * 64);
    expect(c.presets.length, 4);
  });
  for (final action in ['Remove', 'Restore', 'Set']) {
    testWidgets(
      'Spacing preserves the other timestamps after $action in Advanced',
      (t) async {
        await mount(t, [
          for (final id in [sourceId, second])
            fixture(
              id: id,
              kind: MediaKind.jpeg,
              additionalMetadata: {
                'dateTimeOriginal': '2025:01:02 00:30:00',
                'createDate': '2025:01:02 00:30:01',
                'modifyDate': '2025:01:02 00:30:02',
              },
            ),
        ]);
        await key(t, 'manualEditing');
        await key(t, 'shiftTime');
        await touch(t, find.text('Apply shift'));
        await space(t);
        await key(t, 'advancedMetadata');
        await touch(t, find.text('Dates'));
        await show(t, by('createDateMode'));
        await snap(t, 'advanced-$action-before');
        expect(
          t.widget<DropdownButton<String>>(by('createDateMode')).value,
          'shift',
        );
        if (action == 'Restore') {
          await key(t, 'restore-createDate');
        } else {
          await key(t, 'createDateMode');
          await touch(t, find.text(action).last);
          if (action == 'Set') {
            await t.enterText(by('createDate'), '2024:04:01 01:01:01');
            await t.pumpAndSettle();
          }
        }
        await snap(t, 'advanced-$action-after');
        expect(
          t.widget<DropdownButton<String>>(by('dateTimeOriginalMode')).value,
          'shift',
        );
        expect(
          t.widget<DropdownButton<String>>(by('createDateMode')).value,
          action == 'Restore' ? 'keep' : action.toLowerCase(),
        );
        await key(t, 'undoEdit');
        await key(t, 'redoEdit');
        await saveBoth(t);
        expect(
          output(second).values['dateTimeOriginal'],
          '2025:01:02 01:30:10',
        );
        expect(output(sourceId).values['modifyDate'], '2025:01:02 01:30:02');
        if (action == 'Set') {
          expect(output(second).values['createDate'], '2024:04:01 01:01:11');
        } else {
          expect(output(second).values, isNot(contains('createDate')));
          expect(
            output(second).removals.contains('createDate'),
            action == 'Remove',
          );
        }
      },
    );
  }

  for (final width in [320, 390]) {
    testWidgets(
      'Spacing still applies when removing a single field at width $width',
      (t) async {
        await mount(t, [input(sourceId), input(second)], width: width);
        await key(t, 'manualEditing');
        await space(t);
        await removeDate(t, 'modifyDate');
        await show(t, by('batchTimestampStagger'));
        await snap(t, '$width-spacing');
        await saveBoth(t);
        for (final id in [sourceId, second]) {
          expect(output(id).removals, contains('modifyDate'));
          expect(output(id).values, isNot(contains('modifyDate')));
        }
        final first = output(sourceId).values['dateTimeOriginal']! as String;
        expect(
          output(second).values['dateTimeOriginal'],
          offsetDateStamp(first, const Duration(seconds: 10)),
        );
      },
    );
    for (final field in [
      'createDate',
      'offsetTimeOriginal',
      'dateTimeOriginal',
    ]) {
      testWidgets(
        'Spacing and per-source corrections survive removing $field at width $width',
        (t) async {
          await mount(t, [
            fixture(
              id: sourceId,
              kind: MediaKind.png,
              additionalMetadata: {
                'dateTimeOriginal': '2024:02:29 23:00:11',
                'createDate': '2024:02:29 23:00:19',
                'offsetTimeOriginal': '+05:45',
                'modifyDate': '2024:02:29 23:01:16',
              },
            ),
            fixture(
              id: second,
              kind: MediaKind.mov,
              additionalMetadata: {
                'dateTimeOriginal': '2025-01-01T23:00:22.095-03:30',
                'createDate': '2025-01-01T23:00:07Z',
                'movieCreateDate': '2025-01-01T23:00:07Z',
                'trackModifyDate': '2025-01-01T23:00:15Z',
              },
            ),
          ], width: width);
          await key(t, 'manualEditing');
          await key(t, 'shiftTime');
          await touch(t, find.text('Apply shift'));
          await space(t);
          await removeDate(t, field);
          await show(t, by('shiftTime'));
          await snap(t, '$width-shift-$field');
          await saveBoth(t);
          final photo = output(sourceId);
          final movie = output(second);
          expect(photo.removals, contains(field));
          expect(photo.values, isNot(contains(field)));
          expect(photo.values['modifyDate'], '2024:03:01 00:01:16');
          expect(movie.values['trackModifyDate'], '2025-01-02T00:00:25Z');
          expect(movie.values, isNot(contains('modifyDate')));
          if (field == 'createDate') {
            expect(
              movie.removals,
              containsAll(['createDate', 'movieCreateDate']),
            );
            expect(movie.values, isNot(contains('movieCreateDate')));
          } else {
            expect(movie.values['movieCreateDate'], '2025-01-02T00:00:17Z');
          }
          if (field == 'dateTimeOriginal') {
            expect(movie.removals, contains(field));
            expect(movie.values, isNot(contains(field)));
          } else {
            expect(
              movie.values['dateTimeOriginal'],
              '2025-01-02T00:00:32.095-03:30',
            );
          }
        },
      );
    }
    testWidgets(
      'Spacing and correction are reset for Remove only at width $width',
      (t) async {
        await mount(t, [
          for (final id in [sourceId, second])
            fixture(
              id: id,
              additionalMetadata: {
                'dateTimeOriginal': '2025:01:02 00:30:00',
                'createDate': '2025:01:02 00:30:01',
              },
            ),
        ], width: width);
        await key(t, 'manualEditing');
        await key(t, 'shiftTime');
        await touch(t, find.text('Apply shift'));
        await space(t);
        await removeDate(t, 'createDate', only: true);
        await saveBoth(t);
        for (final id in [sourceId, second]) {
          expect(output(id).removals, {'createDate'});
          expect(output(id).values, isEmpty);
        }
      },
    );
  }

  for (final width in [320, 390]) {
    testWidgets(
      'Individual generated photo preset retains the capture instant at width $width',
      (t) async {
        await mount(t, [
          input(sourceId, kind: MediaKind.mp4),
          input(second, zone: offset),
        ], width: width);
        await key(t, 'primaryeditAction');
        final names = {...bridge.reservedOutputNames};
        await edit(t, second);
        await choose(t, 'Keep my time zone');
        await snap(t, '$width-zone');
        await key(t, 'useExceptions');
        await show(t, by('editFile-$second'));
        await snap(t, '$width-review');
        await key(t, 'primaryreviewAction');
        expect(bridge.processes, 2, reason: c.error);
        final edited = output(second);
        expect(edited.values['iso'], 125);
        expect(output(sourceId).values['movieCreateDate'], isNotNull);
        expect(
          c.sessions.every(
            (s) => s.processing?.outputDisplayName == names[s.id],
          ),
          isTrue,
        );
        final expected = local.toUtc().add(Duration(hours: offHours));
        final wall = captureDatePatch(expected, image: true);
        for (final entry in sharedDateOffsets.entries) {
          expect(edited.values, isNot(contains(entry.value)));
          expect(edited.removals, isNot(contains(entry.value)));
          expect(
            edited.values[entry.key],
            startsWith((wall.values[entry.key] as String).substring(0, 16)),
          );
        }
      },
    );
    testWidgets(
      'A generated exception cannot keep an absent photo zone at width $width',
      (t) async {
        await mount(t, [
          input(sourceId),
          input(second, kind: MediaKind.png),
        ], width: width);
        await key(t, 'primaryeditAction');
        await edit(t, second);
        await choose(t, 'Keep my time zone');
        await snap(t, '$width-missing');
        expect(find.textContaining('missing photo time zone'), findsOneWidget);
        await choose(t, 'Only ISO 102');
        await key(t, 'useExceptions');
        await key(t, 'primaryreviewAction');
        expect(bridge.processes, 2, reason: c.error);
        expect(output(second).values, {'iso': 102});
        expect(output(sourceId).values.containsKey('dateTimeOriginal'), isTrue);
      },
    );
    testWidgets(
      'Undoing a file-specific preset restores the exact shared changes at width $width',
      (t) async {
        await mount(t, [input(sourceId), input(second)], width: width);
        await key(t, 'primaryeditAction');
        await edit(t, second);
        await choose(t, 'Only ISO 102');
        await key(t, 'useExceptions');
        await show(t, by('resetFile-$second'));
        await snap(t, '$width-custom');
        await key(t, 'resetFile-$second');
        await key(t, 'primaryreviewAction');
        expect(bridge.processes, 2);
        expect(output(sourceId).equivalent(output(second)), isTrue);
      },
    );
  }

  testWidgets(
    'A fixed wall time in an individual recipe remains local while generated dates convert',
    (t) async {
      await mount(t, [input(sourceId), input(second, zone: offset)]);
      await key(t, 'primaryeditAction');
      await edit(t, second);
      await choose(t, 'Fixed original date');
      await key(t, 'useExceptions');
      await key(t, 'primaryreviewAction');
      expect(bridge.processes, 2, reason: c.error);
      final edited = output(second);
      expect(edited.values['dateTimeOriginal'], '2024:01:01 00:00:07');
      expect(edited.values, isNot(contains('offsetTimeOriginal')));
      final expected = local.toUtc().add(Duration(hours: offHours));
      final wall = captureDatePatch(expected, image: true);
      expect(
        edited.values['modifyDate'],
        startsWith((wall.values['modifyDate'] as String).substring(0, 16)),
      );
    },
  );

  testWidgets(
    'Show more than ten files and single preset override on last source only',
    (t) async {
      final files = [
        for (var i = 11; i <= 33; i++)
          input('00000000-0000-4000-8000-0000000000$i'),
      ];
      await mount(t, files, width: 320);
      await key(t, 'primaryeditAction');
      expect(find.textContaining('13 remaining'), findsOneWidget);
      await key(t, 'moreReviews');
      expect(find.textContaining('3 remaining'), findsOneWidget);
      await key(t, 'moreReviews');
      expect(by('moreReviews'), findsNothing);
      await edit(t, files.last.id);
      await choose(t, 'Only ISO 102');
      await key(t, 'useExceptions');
      await key(t, 'primaryreviewAction');
      expect(bridge.processes, files.length, reason: c.error);
      expect(output(files.last.id).values, {'iso': 102});
      final shared = output(files.first.id);
      for (final s in files.take(22)) {
        expect(output(s.id).equivalent(shared), isTrue);
      }
    },
  );
  for (final width in [320, 390]) {
    for (final strategy in ['apply', 'undo', 'redo', 'clear', 'only']) {
      testWidgets('Privacy over saved file exceptions $strategy at $width', (
        t,
      ) async {
        await mount(t, [
          input(sourceId),
          input(second, kind: MediaKind.png),
        ], width: width);
        await c.savePreset(
          'Photo credit',
          MetadataPatch(
            values: {
              'latitude': 1.25,
              'longitude': -5.25,
              'iso': 119,
              'dateTimeOriginal': '2023:05:12 10:26:00',
            },
          ),
        );
        expect(c.presets.last.name, 'Photo credit');
        await t.pumpAndSettle();
        await key(t, 'manualEditing');
        await space(t);
        await key(t, 'primaryeditAction');
        final names = {...bridge.reservedOutputNames};
        await edit(t, second);
        await choose(t, 'Photo credit');
        await key(t, 'useExceptions');
        await key(t, 'returnToEdit');
        if (by('privacyScrubFromManual').evaluate().isEmpty) {
          await key(t, 'manualEditing');
        }
        Future<void> scrub() async {
          await key(t, 'privacyScrubFromManual');
          for (final group in ['Location', 'Dates and time zones']) {
            final item = by('category-$group');
            final scroll = find
                .descendant(
                  of: find.byType(ListView),
                  matching: find.byType(Scrollable),
                )
                .first;
            if (item.evaluate().isEmpty) {
              await t.scrollUntilVisible(item, 160, scrollable: scroll);
            }
            await key(t, 'category-$group');
          }
          if (strategy == 'only') {
            if (by('removalOnly').evaluate().isEmpty) {
              await t.scrollUntilVisible(
                by('removalOnly'),
                160,
                scrollable: find
                    .descendant(
                      of: find.byType(ListView),
                      matching: find.byType(Scrollable),
                    )
                    .first,
              );
            }
            await key(t, 'removalOnly');
          }
          await key(t, 'applyPrivacyScrub');
        }

        await scrub();
        if (strategy == 'clear') await scrub();
        if (strategy == 'undo' || strategy == 'redo') {
          await key(t, 'undoEdit');
          if (strategy == 'redo') await key(t, 'redoEdit');
        }
        await key(t, 'primaryeditAction');
        expect(bridge.reservedOutputNames, names);
        await snap(t, 'privacy-$strategy-$width');
        await key(t, 'primaryreviewAction');
        expect(bridge.processes, 2, reason: c.error);
        final sensitive = {
          ...linkedDateFields,
          ...linkedLocationFields,
        }.intersection(imageFields.toSet());
        if (strategy == 'undo') {
          expect(output(second).values, c.presets.last.patch.values);
          expect(output(second).removals, isEmpty);
        } else {
          for (final id in [sourceId, second]) {
            expect(
              output(id).values.keys.toSet().intersection(sensitive),
              isEmpty,
            );
            expect(
              output(id).removals,
              strategy == 'clear' ? isEmpty : containsAll(sensitive),
            );
            if (strategy == 'only') expect(output(id).values, isEmpty);
          }
          if (strategy != 'only') expect(output(second).values, {'iso': 119});
        }
        expect(c.error, isNull);
        expect(t.takeException(), isNull);
      });
    }
  }
  for (final width in [320, 390, 430]) {
    for (final kind in ['override', 'spacing']) {
      testWidgets(
        'Batch cover reports $kind after returning from review at $width',
        (t) async {
          t.platformDispatcher.textScaleFactorTestValue = width == 320 ? 2 : 1;
          addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
          await mount(t, [input(sourceId), input(second)], width: width);
          expect(find.text('One shared metadata plan'), findsOneWidget);
          if (kind == 'spacing') {
            await key(t, 'manualEditing');
            await space(t);
          }
          await key(t, 'primaryeditAction');
          if (kind == 'override') {
            await edit(t, second);
            await choose(t, 'Only ISO 102');
            await key(t, 'useExceptions');
          }
          await key(t, 'returnToEdit');
          await show(t, by('mediaInfo'));
          await snap(t, 'plan-$width-$kind');
          expect(find.text('One shared metadata plan'), findsNothing);
          expect(
            find.text(
              kind == 'override' ? '1 file customized' : 'Time spacing · 10s',
            ),
            findsOneWidget,
          );
          expect(bridge.processes, 0);
          if (kind == 'override') {
            await key(t, 'primaryeditAction');
            await show(t, by('resetFile-$second'));
            await key(t, 'resetFile-$second');
            await key(t, 'returnToEdit');
            expect(find.text('One shared metadata plan'), findsOneWidget);
          }
        },
      );
    }
    testWidgets('Keep the day period with the displayed clock at $width', (
      t,
    ) async {
      t.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      await mount(t, [input(sourceId), input(second)], width: width);
      await show(t, by('randomizationSummary'));
      await snap(t, 'clock-$width');
      final label = t
          .widgetList<Text>(
            find.descendant(
              of: by('randomizationSummary'),
              matching: find.byType(Text),
            ),
          )
          .map((v) => v.data)
          .whereType<String>()
          .firstWhere((s) => s.contains('filenames'));
      expect(label, matches(RegExp(r'\d{1,2}:\d{2}[\u00a0\u202f](?:AM|PM)')));
      expect(label.split('\n').last, isNot(contains('·')));
    });
  }

  for (final (width, large) in [
    (320, false),
    (390, false),
    (320, true),
    (430, true),
  ]) {
    testWidgets(
      'Mixed Photos batch keeps its scope at $width and large text $large',
      (t) async {
        t.platformDispatcher.textScaleFactorTestValue = large ? 2 : 1;
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        await mount(t, [
          input(sourceId, edited: true),
          input(second),
        ], width: width);
        final spacing = width != 320;
        if (spacing) {
          await key(t, 'manualEditing');
          await space(t);
        }
        await key(t, 'primaryeditAction');
        if (!spacing) {
          await key(t, 'reviewFile-$second');
          await key(t, 'restore-$second-iso');
        }
        await key(t, 'returnToEdit');
        await show(t, by('mediaInfo'));
        await snap(t, 'edited-$width-$large');
        final origin = find.text('1 edited in Photos');
        final plan = find.text(
          spacing ? 'Time spacing · 10s' : '1 file customized',
        );
        expect(origin, findsOneWidget);
        expect(plan, findsOneWidget);
        expect(find.text('One shared metadata plan'), findsNothing);
        expect(t.getRect(origin).overlaps(t.getRect(plan)), isFalse);
        for (final part in [origin, plan]) {
          expect(part.hitTestable(), findsOneWidget);
          expect(t.getRect(part).right, lessThan(width.toDouble()));
        }
        expect(bridge.processes, 0);
      },
    );
  }
  testWidgets('Thumbnail divider stops behind batch controls and caption', (
    t,
  ) async {
    await mount(t, [input(sourceId), input(second)], width: 320);
    final cover = t.getRect(find.byType(SelectionCard));
    final change = t.getRect(by('changeSources'));
    final seam = cover.center.dx.floor();
    final top = change.top.ceil() + 7;
    final bottom = cover.bottom.floor() - 6;
    expect(
      change.deflate(6).contains(Offset(seam + 8, top.toDouble())),
      isTrue,
    );
    expect(
      change.deflate(6).contains(Offset(seam - 8, top.toDouble())),
      isTrue,
    );
    final layer =
        root.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final levels = await t.runAsync(() async {
      final pic = await layer.toImage();
      try {
        final pixels = (await pic.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        // Sample an unlettered strip, avoiding curved edges, glyphs and shadows.
        int red(int x, int y) => pixels.getUint8(4 * (y * pic.width + x));
        return [
          for (final y in [top, change.bottom.ceil() + 3, bottom])
            (red(seam - 8, y) - red(seam, y)).abs(),
        ];
      } finally {
        pic.dispose();
      }
    });
    expect(levels, isNotNull);
    expect(
      levels![1],
      greaterThan(40),
      reason: 'Positive control between thumbnails',
    );
    expect(
      levels[0],
      lessThanOrEqualTo(3),
      reason: 'Divider under change selection',
    );
    expect(levels[2], lessThanOrEqualTo(3), reason: 'Divider under caption');
  });
  for (final w in [320, 390, 430]) {
    for (final n in [2, 3]) {
      testWidgets('Batch preview symbols clear controls at $w and $n items', (
        t,
      ) async {
        t.platformDispatcher.textScaleFactorTestValue = w == 320
            ? 2
            : (w == 430 ? 1.25 : 1);
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        await mount(t, [
          input(sourceId),
          input(second, kind: MediaKind.mov),
          if (n == 3)
            input('00000000-0000-4000-8000-000000000008', kind: MediaKind.png),
        ], width: w);
        await snap(t, '$w-$n-preview');
        final symbols = find.byWidgetPredicate(
          (w) =>
              w is Icon &&
              [Icons.videocam_outlined, Icons.photo_outlined].contains(w.icon),
        );
        expect(symbols, findsNWidgets(n));
        for (int i = 0; i < n; i++) {
          final r = t.getRect(symbols.at(i)).inflate(2);
          for (final other in [
            by('changeSources'),
            by('mediaInfo'),
            find.text('$n files selected'),
            find.text('One shared metadata plan'),
          ]) {
            expect(
              t.getRect(other).overlaps(r),
              isFalse,
              reason: 'overlap on preview $i with $other',
            );
          }
        }
      });
    }
  }
  for (final n in [1, 2]) {
    for (final track in ['meta', 'mdta', 'notes']) {
      testWidgets(
        'Location disabled before processing for $track in $n files',
        (t) async {
          await mount(t, [
            if (n == 2) input(sourceId),
            input(
              second,
              kind: MediaKind.mov,
              tracks: 'vide, soun, $track',
              notes: track == 'notes' ? ['Timed metadata in recording.'] : [],
            ),
          ]);
          await snap(t, '$n-$track-home');
          expect(find.text('Keep · timed track'), findsOneWidget);
          final enabled = by('locationOptions').evaluate().isNotEmpty;
          await key(t, 'primaryeditAction');
          await snap(t, '$n-$track');
          expect(enabled, isFalse);
          expect(find.textContaining('Timed tracks stay'), findsOneWidget);
          expect(bridge.processes, 0);
        },
      );
    }
    for (final note in [
      'Additional XMP',
      'Additional PNG text',
      'Competing metadata store',
    ]) {
      testWidgets('Conflicting metadata warning for $note in $n files', (
        t,
      ) async {
        await mount(t, [
          if (n == 2) input(sourceId),
          input(second, notes: [note]),
        ]);
        await key(t, 'primaryeditAction');
        if (note.startsWith('Competing')) await snap(t, '$n-duplicate');
        expect(find.textContaining('Other metadata stores'), findsOneWidget);
        expect(bridge.processes, 0);
      });
    }
  }
  testWidgets('Keep the file type visible in the batch review', (t) async {
    t.platformDispatcher.textScaleFactorTestValue = 1.4;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await mount(t, [input(sourceId), input(second)], width: 320);
    await key(t, 'primaryeditAction');
    await show(t, by('reviewFile-$sourceId'));
    await snap(t, 'filename-batch-review');
    checkExtension(t, 'Source_01.jpeg');
    expect(bridge.processes, 0);
  });
  testWidgets('Keep the file type visible while replacing an original', (
    t,
  ) async {
    t.platformDispatcher.textScaleFactorTestValue = 2.9;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await mount(t, [input(sourceId)], width: 320);
    await key(t, 'changeSources');
    expect(find.text('Current file'), findsOneWidget);
    await snap(t, 'filename-replace');
    checkExtension(t, 'Source_01.jpeg', within: find.byType(BottomSheet));
    expect(bridge.processes, 0);
  });
}
