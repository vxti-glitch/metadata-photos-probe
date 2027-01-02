// Dart · camera_continuity_test.dart · Flutter · profile and lens changes in an active editor
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/camera/library.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_form.dart';
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/workspace/generation.dart';
import 'package:metadata_editor/workspace/generator.dart';

import 'fake_media_bridge.dart';
import 'qa/matrix.dart' show frame;
import 'qa/visual_windows.dart' show prepareEditorAssets;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<CameraProfile> models;
  late CameraProfile iphone;
  late CameraProfile personal;
  late GlobalKey root;
  late FakeMediaBridge bridge;
  late EditorController c;
  const phone = 'iPhone 15 Pro Max';
  const second = '00000000-0000-4000-8000-000000000007';
  setUpAll(() async {
    await prepareEditorAssets();
    models = await loadCameraProfiles();
    iphone = models.singleWhere((e) => e.model == phone);
    personal = customCamera({
      ...iphone.portable(),
      'model': 'Workspace camera',
    });
  });
  Future<void> open(
    WidgetTester t, {
    bool compact = false,
    bool batch = false,
    bool savedPool = false,
    bool personalDefault = false,
    CameraProfile? extra,
  }) async {
    root = GlobalKey();
    t.view.physicalSize = compact ? const Size(320, 568) : const Size(390, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    bridge = FakeMediaBridge()
      ..sessions = [
        fixture(kind: MediaKind.png),
        if (batch)
          fixture(
            id: second,
            additionalMetadata: extra == null
                ? const {}
                : const {
                    'hostComputer': 'iPhone',
                    'fNumber': '1.4',
                    'software': 'First version',
                  },
          ),
      ];
    c = EditorController(bridge);
    addTearDown(c.dispose);
    await c.initialize();
    var library = c.cameras.add([personal, ?extra]);
    if (personalDefault) {
      library = library.setDefault(personal, personal.cameras.last);
    }
    expect(await c.saveCameras(library), isTrue);
    if (savedPool) {
      await c.savePreset(
        'Portraits',
        MetadataPatch(values: {'iso': 125}),
        recipe: ProfileRecipe(
          iphone.id,
          'main',
          RandomizationSettings(
            sampling: SamplingOptions(
              lenses: ['${iphone.id}/main', '${personal.id}/front'],
            ),
          ),
        ),
      );
    }
    if (batch) {
      c.batchSelection.addAll(c.sessions.map((e) => e.id));
      c.startBatchEditing();
    } else {
      c.select(c.sessions.single);
    }
    await t.pumpWidget(
      RepaintBoundary(
        key: root,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: compact ? AppTheme.lightTheme() : AppTheme.darkTheme(),
          home: Scaffold(
            body: MetadataForm(
              controller: c,
              session: c.selected!,
              batch: batch,
              fillAvailableSpace: true,
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> shot(WidgetTester t, String name) async {
    await t.pumpAndSettle();
    if (Platform.isWindows &&
        Platform.environment.containsKey('EDITOR_QA_OUTPUT')) {
      await frame(t, root, name, folder: 'lenses');
    }
    expect(t.takeException(), isNull);
  }

  Finder k(String key) => find.byKey(Key(key));
  Future<void> hit(WidgetTester t, Finder f) async {
    if (f.evaluate().isEmpty) {
      final view = find.byType(Scrollable).first;
      await t.scrollUntilVisible(f, 185, scrollable: view, maxScrolls: 16);
      await t.pumpAndSettle();
    }
    if (f.hitTestable().evaluate().isEmpty) {
      await Scrollable.ensureVisible(t.element(f), alignment: .45);
      await t.pumpAndSettle();
    }
    expect(f.hitTestable(), findsOneWidget);
    await t.tap(f);
    await t.pumpAndSettle();
  }

  Future<void> search(WidgetTester t, String query) async {
    await t.enterText(find.byType(TextField).first, query);
    await t.pumpAndSettle();
  }

  Future<void> process(WidgetTester t, String lens) async {
    await hit(t, k('primaryeditAction'));
    await hit(t, k('primaryreviewAction'));
    expect(bridge.processes, c.sessions.length, reason: c.error);
    for (final file in c.sessions) {
      final patch = file.processing!.metadataPatch!;
      expect(patch.values['model'], phone);
      expect(
        patch.values['lensModel'],
        iphone.cameras.firstWhere((e) => e.id == lens).fields['lensModel'],
      );
    }
  }

  testWidgets(
    'A personal profile with the same display name drops obsolete device tags in the batch',
    (t) async {
      final copy = customCamera({
        ...iphone.portable(),
        'cameras': [
          {
            'position': 'main',
            'name': 'Personal lens',
            'fields': {'lensModel': 'Local wide lens'},
          },
        ],
      });
      await open(t, batch: true, extra: copy);
      await hit(t, k('chooseHostProfile'));
      await search(t, phone);
      await hit(t, find.textContaining('Personal · 1 lens'));
      expect(c.selectedProfileId, copy.id);
      await hit(t, k('primaryeditAction'));
      await hit(t, k('primaryreviewAction'));
      expect(bridge.processes, 2, reason: c.error);
      for (final file in c.sessions) {
        final patch = file.processing!.metadataPatch!;
        expect(patch.values['model'], phone);
        expect(patch.values['lensModel'], 'Local wide lens');
        expect(patch.values, isNot(contains('hostComputer')));
        expect(patch.removals, containsAll(['hostComputer', 'fNumber']));
        expect(patch.values, isNot(contains('software')));
        expect(patch.removals, contains('software'));
      }
    },
  );

  testWidgets('A locked software value survives a same-name profile switch', (
    t,
  ) async {
    final copy = customCamera(iphone.portable());
    await open(t, extra: copy);
    await hit(t, k('randomizationSummary'));
    await hit(t, k('lock-software'));
    await hit(t, k('useGenerator'));
    await hit(t, k('chooseHostProfile'));
    await search(t, phone);
    await hit(
      t,
      find.byWidgetPredicate(
        (w) =>
            w is ListTile &&
            w.title is Text &&
            (w.title! as Text).data == phone &&
            w.subtitle is Text &&
            (w.subtitle! as Text).data!.startsWith('Personal ·'),
      ),
    );
    expect(c.selectedProfileId, copy.id);
    await process(t, 'main');
    final patch = c.sessions.single.processing!.metadataPatch!;
    expect(
      iphone.randomization['software'],
      contains(patch.values['software']),
    );
    expect(patch.removals, isNot(contains('software')));
  });

  testWidgets(
    'Single processed copy opens comparison with its saved receipt and returns',
    (t) async {
      await open(t);
      await process(t, 'main');
      final output = c.sessions.single.processing!;
      await hit(t, k('compare-${output.id}'));
      expect(find.text('Compare copies'), findsOneWidget);
      expect(find.text(output.outputDisplayName!), findsOneWidget);
      await t.scrollUntilVisible(
        find.text('Only saved inspection results are available.'),
        186,
        scrollable: find.byType(Scrollable).first,
      );
      await t.pumpAndSettle();
      expect(
        find.text('Only saved inspection results are available.'),
        findsOneWidget,
      );
      await t.pageBack();
      await t.pumpAndSettle();
      expect(k('compare-${output.id}'), findsOneWidget);
      expect(bridge.processes, 1);
    },
  );

  for (final compact in [true, false]) {
    final label = compact ? 'small' : 'regular';
    testWidgets(
      'Reselecting this phone keeps the chosen lens and lock $label',
      (t) async {
        await open(t, compact: compact, batch: !compact);
        await hit(t, k('chooseMainCamera'));
        await hit(t, k('lens-ultra'));
        await hit(t, k('useCamera'));
        await hit(t, k('randomizationSummary'));
        await hit(t, k('lock-model'));
        await hit(t, k('useGenerator'));
        await shot(t, '$label-locked');
        await hit(t, k('chooseHostProfile'));
        await search(t, phone);
        await hit(t, find.text(phone).last);
        await shot(t, '$label-same');
        expect(find.text('Ultra Wide'), findsOneWidget);
        expect(find.text('Auto-matched'), findsOneWidget);
        expect(c.selectedCameraId, 'ultra');
        await hit(t, k('randomizationSummary'));
        expect(find.byTooltip('Unlock Camera'), findsOneWidget);
        await hit(t, k('useGenerator'));
        await process(t, 'ultra');
      },
    );
    testWidgets(
      'Immediate default controls give accurate feedback and survive a restart $label',
      (t) async {
        await open(t, compact: compact);
        await hit(t, k('chooseMainCamera'));
        await hit(t, find.byTooltip('Add to favorites'));
        await hit(t, k('lens-front'));
        await hit(t, find.text('Use as default for future edits'));
        expect(c.cameras.lens, 'front');
        await shot(t, '$label-stored');
        await t.pump(const Duration(seconds: 5));
        await t.pumpAndSettle();
        if (compact) {
          await t.drag(find.byType(ListView).first, const Offset(0, 590));
          await t.pumpAndSettle();
        }
        await hit(t, find.text(phone).last);
        await t.pageBack();
        await t.pumpAndSettle();
        await shot(t, '$label-pinned');
        expect(find.textContaining(' · Default'), findsOneWidget);
        expect(find.textContaining('Auto-matched'), findsNothing);
        final again = EditorController(bridge);
        addTearDown(again.dispose);
        await again.initialize();
        expect(again.cameras.favorites, contains(iphone.id));
        expect(again.cameras.lens, 'front');
        await hit(t, find.text('Restore automatic matching'));
        await t.pump(const Duration(seconds: 5));
        await t.pumpAndSettle();
        expect(c.cameras.primary, isNull);
        await hit(t, find.byTooltip('Remove from favorites'));
        expect(c.cameras.favorites, isEmpty);
        await t.pageBack();
        await t.pumpAndSettle();
        await process(t, 'main');
      },
    );
  }
  testWidgets(
    'A sampled personal lens still in a saved preset cannot be removed',
    (t) async {
      await open(t, savedPool: true);
      await hit(t, k('chooseHostProfile'));
      await search(t, personal.model);
      await hit(t, find.byTooltip('Options for ${personal.model}'));
      await hit(t, find.text('Remove profile'));
      await shot(t, 'referenced');
      expect(
        find.textContaining('A saved preset uses this profile'),
        findsOneWidget,
      );
      expect(c.cameras.custom.single.id, personal.id);
      for (var i = 0; i < 10; i++) {
        expect(
          resolveProfileRecipe(
            c.presets.single.recipe!,
            cameraChoices(c.cameras.all(models)),
            Random(i),
          ).model.id,
          anyOf(iphone.id, personal.id),
        );
      }
    },
  );
  testWidgets(
    'Lens preview does not let a second model delete the active personal draft',
    (t) async {
      await open(t, personalDefault: true);
      expect(find.text('Front Camera'), findsOneWidget);
      await hit(t, k('chooseMainCamera'));
      await hit(t, find.text(personal.model).last);
      await search(t, phone);
      await hit(t, find.text(phone).last);
      await hit(t, find.text(phone).last);
      await search(t, personal.model);
      await hit(t, find.byTooltip('Options for ${personal.model}'));
      await shot(t, 'preview-protection');
      expect(find.text('Remove profile'), findsNothing);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      await t.pageBack();
      await t.pumpAndSettle();
      await t.pageBack();
      await t.pumpAndSettle();
      expect(find.text('Front Camera'), findsOneWidget);
      expect(c.cameras.primary, personal.id);
    },
  );
  testWidgets(
    'A different model remains selectable and an unlocked pool stays randomizable',
    (t) async {
      await open(t);
      await hit(t, k('randomizationSummary'));
      await hit(t, find.text('Advanced'));
      await hit(t, find.text('Choose lenses'));
      await search(t, personal.model);
      await hit(t, find.byType(CheckboxListTile).first);
      await hit(t, find.text('Use 1 selected'));
      await hit(t, k('useGenerator'));
      await hit(t, k('chooseHostProfile'));
      await search(t, phone);
      await hit(t, find.text(phone).last);
      await hit(t, k('chooseHostProfile'));
      await search(t, personal.model);
      await hit(t, find.byTooltip('Options for ${personal.model}'));
      expect(find.text('Remove profile'), findsNothing);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      await t.pageBack();
      await t.pumpAndSettle();
      await hit(t, k('manualEditing'));
      await hit(t, k('saveDraftPreset'));
      await t.enterText(
        find.byWidgetPredicate(
          (w) => w is TextField && w.decoration?.labelText == 'Name',
        ),
        'Roll',
      );
      await t.pumpAndSettle();
      await hit(t, find.text('Save').last);
      final recipe = c.presets.single.recipe!;
      expect(recipe.settings.sampling.lenses, ['${personal.id}/main']);
      expect(
        resolveProfileRecipe(
          recipe,
          cameraChoices(c.cameras.all(models)),
          Random(7),
        ).model.id,
        personal.id,
      );
      await process(t, 'main');
    },
  );

  testWidgets(
    'Selecting the current model in Change keeps the lens that is being previewed',
    (t) async {
      await open(t);
      await hit(t, k('chooseMainCamera'));
      await hit(t, k('lens-ultra'));
      await hit(t, find.text(phone));
      await search(t, phone);
      await hit(t, find.text(phone).last);
      expect(find.text('Use Ultra Wide'), findsOneWidget);
      await hit(t, k('useCamera'));
      await process(t, 'ultra');
    },
  );
  testWidgets(
    'A locked camera recipe cannot redraw from another phone and claim a different camera',
    (t) async {
      await open(t);
      await hit(t, k('randomizationSummary'));
      await hit(t, k('lock-model'));
      await hit(t, find.text('Advanced'));
      await hit(t, find.text('Choose lenses'));
      await search(t, personal.model);
      await hit(t, find.byType(CheckboxListTile).first);
      await hit(t, find.text('Use 1 selected'));
      await hit(t, k('useGenerator'));
      await hit(t, k('manualEditing'));
      await hit(t, k('saveDraftPreset'));
      await t.enterText(
        find.byWidgetPredicate(
          (w) => w is TextField && w.decoration?.labelText == 'Name',
        ),
        'Lock',
      );
      await t.pumpAndSettle();
      await hit(t, find.text('Save').last);
      final p = c.presets.single;
      expect(p.patch.values['model'], phone);
      final r = p.recipe!;
      final choice = resolveProfileRecipe(
        r,
        cameraChoices(c.cameras.all(models)),
        Random(17),
      );
      expect(choice.model.id, iphone.id);
      expect(choice.lens.id, 'main');
      expect(r.settings.sampling.lenses, isEmpty);
      c.stagePreset(preset: p);
      await t.pumpAndSettle();
      if (find.byType(AlertDialog).evaluate().isNotEmpty) {
        await hit(t, find.text('Apply').last);
      }
      await process(t, 'main');
    },
  );
  testWidgets(
    'Camera preview can change models, cancel, persist star and recover after failed default write',
    (t) async {
      await open(t);
      await hit(t, k('chooseMainCamera'));
      await hit(t, find.text(phone).last);
      await search(t, personal.model);
      await hit(t, find.text(personal.model).last);
      await hit(t, find.byTooltip('Add to favorites'));
      bridge.stateSaveError = const FormatException('Storage failed');
      await hit(t, find.text('Use as default for future edits'));
      await shot(t, 'failed-pin');
      expect(c.cameras.primary, isNull);
      expect(
        find.textContaining('Couldn’t save this preference.'),
        findsOneWidget,
      );
      bridge.stateSaveError = null;
      await hit(t, find.text('Use as default for future edits'));
      expect(c.cameras.primary, personal.id);
      await t.pageBack();
      await t.pumpAndSettle();
      expect(c.cameras.favorites, contains(personal.id));
      await process(t, 'main');
    },
  );
}
