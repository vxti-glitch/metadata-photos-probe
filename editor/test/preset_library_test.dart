// Dart · preset_library_test.dart · Flutter · migration, porting, recovery and live draft actions
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/editor_app.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/workspace/presets.dart';

import 'fake_media_bridge.dart';
import 'form_test_helpers.dart';

void main() {
  test('a compact 500-item file under the portable limit is valid', () {
    List<SavedPreset> collection(int bytes) {
      final text = 'A' * bytes;
      return List.generate(
        500,
        (i) => SavedPreset(
          '43296DBC-6FB1-4EF4-820F-${(i + 1).toString().padLeft(12, '0')}',
          'Studio ${i + 1}',
          MetadataPatch(values: {'artist': text, 'copyright': text}),
        ),
      );
    }

    final document = PresetBundle.write(collection(935));
    expect(
      utf8.encode(jsonEncode(document)).length,
      lessThan(PresetBundle.maxBytes),
    );
    expect(
      utf8.encode(const JsonEncoder.withIndent('  ').convert(document)).length,
      greaterThan(PresetBundle.maxBytes),
    );
    expect(PresetBundle.read(document), hasLength(500));
    expect(() => PresetBundle.write(collection(1024)), throwsFormatException);
  });

  final a = SavedPreset(
    sourceId,
    'Studio',
    MetadataPatch(values: {'make': 'Studio maker'}),
  );
  final b = SavedPreset(
    outputId,
    'Credit',
    MetadataPatch(values: {'copyright': 'Artist'}),
    folder: 'Event',
    favorite: true,
  );
  final r = SavedPreset(
    nextOutputId,
    'Recipe',
    a.patch,
    recipe: ProfileRecipe('iphone-15', 'main', const RandomizationSettings()),
  );

  test(
    'single legacy record and collection keep edit intents and settings',
    () {
      final legacy = {...a.toMap()};
      expect(PresetBundle.read(legacy).single.toMap(), legacy);
      final document = PresetBundle.write([a, b, r]);
      final items = PresetBundle.read(
        jsonDecode(jsonEncode(document)) as Map<String, Object?>,
      );
      expect(items.map((p) => p.toMap()), [a.toMap(), b.toMap(), r.toMap()]);
      expect(
        PresetBundle.filter(
          items,
          'even',
          folder: 'Event',
          favorites: true,
        ).single.id,
        b.id,
      );
      expect(PresetBundle.includesLocation(a), isFalse);
      expect(
        PresetBundle.includesLocation(
          SavedPreset(
            nextOutputId,
            'Gps',
            MetadataPatch(values: {'latitude': 0, 'longitude': 0}),
          ),
        ),
        isTrue,
      );
    },
  );
  test(
    'reject actions, paths, unsupported schemas and duplicate rows at import',
    () {
      for (final bad in <Map<String, Object?>>[
        {...a.toMap(), 'action': 'Open'},
        {...a.toMap(), 'id': '../temp'},
        {...a.toMap(), 'schemaVersion': 2},
        {...a.toMap(), 'name': 'x\ny'},
        {
          ...a.toMap(),
          'patch': {...a.patch.toMap(), 'path': 'relative.jpg'},
        },
        {
          ...a.toMap(),
          'patch': {
            'values': {'decode': 'unknown'},
            'removals': [],
          },
        },
        {
          ...r.toMap(),
          'recipe': {...r.recipe!.toMap(), 'profileId': '../../camera'},
        },
        {
          ...r.toMap(),
          'recipe': {
            ...r.recipe!.toMap(),
            'settings': {...r.recipe!.settings.toMap(), 'command': 'no'},
          },
        },
        {
          'document': 'presets',
          'version': 1,
          'items': [a.toMap(), a.toMap()],
        },
        {
          'document': 'presets',
          'version': 1,
          'items': [
            a.toMap(),
            {'unknown': true},
          ],
        },
        {
          'document': 'presets',
          'version': 1,
          'items': [a.toMap()],
          'path': 'example.json',
        },
      ]) {
        expect(() => PresetBundle.read(bad), throwsFormatException);
      }
    },
  );
  test(
    'compatible fields combine and incompatible overrides stay separate',
    () {
      final copy = PresetBundle.merge(a, b, 'Together');
      expect(copy.patch.values, {
        'make': 'Studio maker',
        'copyright': 'Artist',
      });
      final recipe = PresetBundle.merge(b, r, 'Credit on capture');
      expect(recipe.recipe!.overrides!.values, b.patch.values);
      expect(
        () => PresetBundle.merge(r, r.revised(id: sourceId), 'A'),
        throwsFormatException,
      );
      final conflict = SavedPreset(
        outputId,
        'Clear',
        MetadataPatch(removals: {'make'}),
      );
      expect(() => PresetBundle.merge(a, conflict, 'A'), throwsFormatException);
      expect(a.patch.values, {'make': 'Studio maker'});
    },
  );
  test(
    'duplicate ID never replaces existing item, including UTF-8 boundary names',
    () {
      final long = a.revised(name: '灯' * 42);
      final all = PresetBundle.append([long], [long, long]);
      expect(all.map((e) => e.id).toSet(), hasLength(3));
      expect(all.first.toMap(), long.toMap());
      expect(all.last.name, endsWith('(3)'));
      expect(all.every((e) => validatePresetName(e.name) == null), isTrue);
    },
  );
  test('folders, favorites, order and hidden workflows survive a relaunch and failed write', () async {
    final api = FakeMediaBridge();
    final c = EditorController(api);
    await c.initialize();
    await c.addPresets([a, b]);
    await c.changePreset(
      a.revised(name: 'New', favorite: true, folder: 'Folder'),
    );
    await c.movePreset(a.id, 1);
    await c.workflows({Workflow.camera.name});
    expect(c.error, isNull);
    c.dispose();
    final next = EditorController(api);
    addTearDown(next.dispose);
    await next.initialize();
    expect(next.presets.map((e) => e.name), ['Credit', 'New']);
    expect(next.presets.last.favorite, isTrue);
    expect(next.presets.last.folder, 'Folder');
    expect(next.disabledWorkflows, {'camera'});
    api.stateSaveError = const FormatException('No space');
    await next.deletePreset(next.presets.last);
    expect(next.presets.map((e) => e.name), ['Credit', 'New']);
    api.stateSaveError = null;
    await next.workflows({});
    expect(next.disabledWorkflows, isEmpty);
  });
  test('repair one damaged recipe without dropping a second damaged record or a working preset', () async {
    final api = FakeMediaBridge()
      ..editorState = {
        'schemaVersion': 1,
        'presets': [
          a.toMap(),
          {
            ...b.toMap(),
            'recipe': {'broken': true},
          },
          'invalid',
        ],
      };
    final c = EditorController(api);
    await c.initialize();
    expect(c.presets.single.id, a.id);
    expect(c.damagedPresets, 2);
    expect(c.repairPreview(1), isNull);
    final recovery = c.repairPreview(0)!;
    expect(recovery.recipe, isNull);
    expect(recovery.patch.values, b.patch.values);
    api.stateSaveError = const FormatException('Not available');
    await c.resolvePreset(0, recovery);
    expect(c.damagedPresets, 2);
    expect(c.presets, hasLength(1));
    api.stateSaveError = null;
    await c.resolvePreset(0, recovery);
    c.dispose();
    final next = EditorController(api);
    addTearDown(next.dispose);
    await next.initialize();
    expect(next.damagedPresets, 1);
    expect(next.presets, hasLength(2));
    expect(next.presets.first.toMap(), a.toMap());
    expect(next.presets.last.patch.values, b.patch.values);
    await next.resolvePreset(0, null);
    expect(next.damagedPresets, 0);
  });

  Future<void> press(WidgetTester t, String key) async {
    final f = find.byKey(Key(key));
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
  }

  Future<EditorController> launch(WidgetTester t, FakeMediaBridge api) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(390, 844);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.runAsync(loadCameraProfiles);
    final c = EditorController(api);
    addTearDown(c.dispose);
    await t.pumpWidget(MetadataEditorApp(controller: c));
    await t.pumpAndSettle();
    return c;
  }

  testWidgets(
    'from Settings a saved preset imports files, applies once and can be undone',
    (t) async {
      final api = FakeMediaBridge()
        ..editorState = {
          'schemaVersion': 1,
          'presets': [a.toMap()],
        };
      final c = await launch(t, api);
      await press(t, 'openSettings');
      await press(t, 'savedPresetsRow');
      await press(t, 'settingsPreset_${a.id}');
      await press(t, 'usePreset');
      await t.tap(find.text('Browse Files').last);
      await t.pumpAndSettle();
      expect(api.imports, 1);
      expect(api.processes, 0);
      expect(c.pendingPreset, isNull);
      expect(find.byKey(const Key('manualEditing')), findsOneWidget);
      await press(t, 'undoEdit');
      await press(t, 'redoEdit');
      await press(t, 'primaryeditAction');
      await press(t, 'primaryreviewAction');
      expect(api.processes, 1);
      expect(c.selected!.processing!.metadataPatch!.values, a.patch.values);
    },
  );
  testWidgets(
    'built-in copyright workflow edits only a draft and remains reversible',
    (t) async {
      final api = FakeMediaBridge()..sessions = [fixture()];
      final c = await launch(t, api);
      c.select(c.sessions.single);
      await t.pumpAndSettle();
      await expandManualEditing(t);
      await press(t, 'presetLibrary');
      await t.enterText(find.byKey(const Key('presetSearch')), 'copyright');
      await t.pumpAndSettle();
      await press(t, 'workflow_credit');
      await t.enterText(find.byKey(const Key('workflowInput')), 'New credit');
      await press(t, 'applyWorkflowInput');
      expect(api.processes, 0);
      await press(t, 'undoEdit');
      await press(t, 'redoEdit');
      await press(t, 'primaryeditAction');
      await press(t, 'primaryreviewAction');
      expect(
        c.selected!.processing!.metadataPatch!.values['copyright'],
        'New credit',
      );
      expect(t.takeException(), isNull);
    },
  );
}
