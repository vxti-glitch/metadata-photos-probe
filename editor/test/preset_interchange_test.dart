// Dart · preset_interchange_test.dart · Flutter · real controller, disposable document picker.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/editor_app.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/workspace/acquisition.dart';
import 'package:metadata_editor/workspace/documents.dart';
import 'package:metadata_editor/workspace/presets.dart';

import 'fake_media_bridge.dart';
import 'qa/matrix.dart' show frame, captureTextTheme;
import 'qa/visual_windows.dart' show prepareEditorAssets;

class _Deferred extends FakeMediaBridge {
  final chosen = Completer<Map<String, Object?>?>();
  @override
  Future<Map<String, Object?>?> importPreset() {
    presetImports++;
    return chosen.future;
  }
}

class _Documents extends _Deferred
    implements DocumentExchange, DocumentSharing {
  final delivered = <Map<String, Object?>>[];
  final shared = <Map<String, Object?>>[];
  bool allow = true;
  final replies = <BatchImport>[];
  Completer<BatchImport>? defer;
  Completer<void>? sending;
  @override
  Future<BatchImport> importBatch({required bool photos}) async {
    final result = defer == null ? replies.removeAt(0) : await defer!.future;
    sessions = [...result.sessions, ...sessions];
    return result;
  }

  @override
  Future<List<InspectedTag>> inspectTags(String id) =>
      throw StateError('Preset handoff must not read a project');
  @override
  Future<Map<String, Object?>?> importDocument(DocumentKind kind) {
    expect(kind, DocumentKind.presets);
    return importPreset();
  }

  @override
  Future<bool> exportDocument(
    DocumentKind kind,
    Map<String, Object?> document,
  ) async {
    expect(kind, DocumentKind.presets);
    if (sending != null) await sending!.future;
    if (allow) delivered.add(document);
    return allow;
  }

  @override
  Future<bool> shareDocument(
    DocumentKind kind,
    Map<String, Object?> document,
  ) async {
    expect(kind, DocumentKind.presets);
    if (sending != null) await sending!.future;
    if (allow) shared.add(document);
    return allow;
  }
}

final _item = SavedPreset(
  sourceId,
  'Studio',
  MetadataPatch(values: {'make': 'Sample camera'}),
);
final _rights = SavedPreset(
  outputId,
  'Credit',
  MetadataPatch(values: {'copyright': 'Example'}),
);
final _recipe = SavedPreset(
  nextOutputId,
  'Event',
  _item.patch,
  recipe: ProfileRecipe(
    'iphone-15',
    'main',
    const RandomizationSettings(),
    overrides: MetadataPatch(
      values: {
        'copyright': 'New author',
        'latitude': -12.75,
        'longitude': 7.25,
      },
      removals: {'artist'},
    ),
    keepFields: {'software'},
  ),
);
final _capture =
    Platform.isWindows && Platform.environment.containsKey('EDITOR_QA_OUTPUT');

class _Shelf {
  _Shelf(this.t, this.api);
  final WidgetTester t;
  final _Documents api;
  final key = GlobalKey();
  late final c = EditorController(api);
  Future<void> start({List<Object?>? records, bool compact = false}) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = compact ? const Size(320, 568) : const Size(390, 844);
    if (compact) t.platformDispatcher.textScaleFactorTestValue = 1.75;
    addTearDown(t.view.reset);
    addTearDown(t.platformDispatcher.clearAllTestValues);
    addTearDown(c.dispose);
    api.editorState = {
      'schemaVersion': 1,
      'presets': records ?? [_item.toMap(), _rights.toMap()],
    };
    await t.pumpWidget(
      RepaintBoundary(
        key: key,
        child: MetadataEditorApp(
          controller: c,
          applicationBuilder: _capture ? captureTextTheme : null,
        ),
      ),
    );
    await t.pumpAndSettle();
    await press('openSettings');
    await press('savedPresetsRow');
  }

  Future<void> show(Finder f) async {
    if (f.hitTestable().evaluate().isEmpty) {
      await Scrollable.ensureVisible(t.element(f), alignment: .45);
      await t.pumpAndSettle();
    }
    expect(f.hitTestable(), findsOneWidget);
  }

  Future<void> hit(Finder f) async {
    await show(f);
    await t.tap(f);
    await t.pumpAndSettle();
  }

  Future<void> press(String name) => hit(find.byKey(Key(name)));
  Future<void> text(String label) => hit(find.text(label).last);
  Future<void> edit(String id, String action) async {
    await press('settingsPresetMenu_$id');
    await text(action);
  }

  Future<void> name(String value) async {
    await t.enterText(find.byKey(const Key('presetPrompt')), value);
    await t.pumpAndSettle();
    await press('confirmPresetName');
  }

  Future<void> snap(String name) async {
    if (_capture) await frame(t, key, name, folder: 'shelf');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  for (final (action, expected) in [
    ('open', 'Choose a preset file…'),
    ('save', 'Choose where to save the preset file…'),
    ('share', 'Choose how to share the preset file…'),
  ]) {
    testWidgets(
      'Preset $action identifies the document while the picker is open',
      (t) async {
        final shelf = _Shelf(t, _Documents());
        await shelf.start(compact: action == 'share');
        shelf.api.sending = Completer<void>();
        shelf.api.allow = false;
        if (action != 'open') {
          await shelf.edit(
            sourceId,
            action == 'save' ? 'Export to Files' : 'Share',
          );
        }
        final target = find.byKey(
          Key(
            action == 'open' ? 'importPresetFromSettings' : 'acceptPresetFile',
          ),
        );
        await shelf.show(target);
        await t.tap(target);
        await t.pump();
        await t.pump(const Duration(milliseconds: 500));
        await t.pump(const Duration(milliseconds: 400));
        final during = shelf.c.progressLabel;
        await shelf.snap('transfer-$action');
        final visible = find.text(expected).hitTestable().evaluate().length;
        // A second request while the platform dialog is up must leave the label alone.
        await shelf.c.exportPreset(_rights);
        final afterTap = shelf.c.progressLabel;
        shelf.api.chosen.complete(null);
        shelf.api.sending!.complete();
        await t.pumpAndSettle();
        expect(during, expected);
        expect(afterTap, expected);
        expect(visible, 1);
        expect(shelf.c.progressLabel, isEmpty);
        expect(shelf.c.error, isNull);
        expect(shelf.api.presetExports, 0);
        expect(shelf.api.delivered, isEmpty);
        expect(shelf.api.shared, isEmpty);
        expect(shelf.c.presets, hasLength(2));
      },
    );
  }

  testWidgets(
    'delayed successful retry keeps the preset after the progress rebuild',
    (t) async {
      final api = _Documents();
      final shelf = _Shelf(t, api);
      await shelf.start();
      final seen = <String>{};
      shelf.c.addListener(() {
        if (shelf.c.pendingPreset case final p?) seen.add(p.id);
      });
      api.replies.add(
        BatchImport([fixture(id: nextOutputId)], ['Try again'], false),
      );
      await shelf.press('settingsPreset_$sourceId');
      await shelf.press('usePreset');
      await shelf.text('Choose from Photos');
      api.defer = Completer<BatchImport>();
      await shelf.press('incompleteImport');
      await shelf.show(find.byKey(const Key('retryAsFiles')));
      await t.tap(find.byKey(const Key('retryAsFiles')));
      await t.pump();
      await t.pump(const Duration(seconds: 1));
      expect(shelf.c.busy, isTrue);
      await shelf.snap('during-late-retry');
      api.defer!.complete(BatchImport([fixture(id: outputId)], [], false));
      await t.pumpAndSettle();
      await shelf.snap('after-late-retry');
      expect(shelf.c.pendingImport, isNull);
      expect(seen, {sourceId});
      expect(shelf.c.presetRevision, 1);
    },
  );
  for (final hide in [true, false]) {
    testWidgets(
      'partial workflow import honors current visibility hide=$hide',
      (t) async {
        final api = _Documents();
        final shelf = _Shelf(t, api);
        await shelf.start();
        if (hide) {
          t.platformDispatcher.accessibilityFeaturesTestValue =
              const FakeAccessibilityFeatures(disableAnimations: true);
          addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
          await t.pumpAndSettle();
        }
        final seen = <Workflow>{};
        shelf.c.addListener(() {
          if (shelf.c.pendingWorkflow case final flow?) seen.add(flow);
        });
        api.replies.add(
          BatchImport([fixture(id: nextOutputId)], ['Try again'], false),
        );
        await shelf.press('workflow_credit');
        await shelf.text('Choose from Photos');
        final prepared = shelf.c.pendingImport!;
        await shelf.snap('workflow-$hide');
        expect(
          find.byKey(const Key('incompleteImport')).hitTestable(),
          findsOneWidget,
        );
        if (hide) {
          await shelf.c.workflows({'credit'});
          await t.pumpAndSettle();
          expect(find.byKey(const Key('incompleteImport')), findsNothing);
          expect(shelf.c.selected, isNull);
          expect(seen, isEmpty);
          expect(shelf.c.pendingImport, same(prepared));
          await shelf.c.workflows({});
          await t.pumpAndSettle();
        }
        await shelf.press('incompleteImport');
        await shelf.press('openPrepared');
        expect(seen, {Workflow.credit});
        expect(shelf.c.pendingImport, isNull);
      },
    );
  }
  for (final route in ['cancel', 'original', 'retry', 'removed']) {
    testWidgets(
      'preset partial selection stays bound to the first choice after $route',
      (t) async {
        final api = _Documents();
        final shelf = _Shelf(t, api);
        await shelf.start();
        final seen = <String>{};
        shelf.c.addListener(() {
          if (shelf.c.pendingPreset case final p?) seen.add(p.id);
        });
        api.replies.add(
          BatchImport([fixture(id: nextOutputId)], ['Try again'], false),
        );
        Future<void> choose(String id) async {
          await shelf.press('settingsPreset_$id');
          await shelf.press('usePreset');
          await shelf.text('Choose from Photos');
        }

        await choose(sourceId);
        final old = shelf.c.pendingImport;
        expect(old?.ids, [nextOutputId]);
        if (route == 'cancel') {
          api.replies.add(const BatchImport([], [], true));
          await choose(outputId);
          expect(shelf.c.pendingImport, same(old));
        }
        if (route == 'retry') {
          api.replies.add(
            BatchImport([fixture(id: outputId)], ['Check again'], false),
          );
          await shelf.press('incompleteImport');
          await shelf.press('retryAsFiles');
        }
        if (route == 'removed') {
          await shelf.c.deletePreset(
            shelf.c.presets.firstWhere((p) => p.id == sourceId),
          );
          await t.pumpAndSettle();
          expect(shelf.c.presets.where((p) => p.id == sourceId), isEmpty);
        }
        await shelf.snap('before-open-$route');
        if (route == 'removed') {
          expect(find.byKey(const Key('incompleteImport')), findsNothing);
          expect(shelf.c.selected, isNull);
          expect(seen, isEmpty);
          return;
        }
        await shelf.press('incompleteImport');
        await shelf.press('openPrepared');
        await shelf.snap('opened-$route');
        expect(shelf.c.pendingImport, isNull);
        expect(shelf.c.batchSelection, {
          nextOutputId,
          if (route == 'retry') outputId,
        });
        expect(seen, {sourceId});
        expect(shelf.c.presetRevision, 1);
      },
    );
  }
  for (final action in ['open', 'share', 'save']) {
    test(
      'Cancel preset $action during a project history outage keeps editing available',
      () async {
        final api = _Documents()..sending = Completer<void>();
        final c = EditorController(api);
        addTearDown(c.dispose);
        await c.initialize();
        api.historyError = const FormatException('Unrelated project read');
        final done = action == 'open'
            ? c.readPresetFile().then<void>((_) {})
            : c.sendPresets([_item], share: action == 'share');
        await c.cancel();
        api.chosen.complete(_item.toMap());
        api.sending!.complete();
        await done;
        expect(c.ready, isTrue);
        expect(c.error, isNull);
        expect(c.notice, contains('cancel'));
        expect(c.progressLabel, isEmpty);
        expect(c.presets, isEmpty);
      },
    );
  }
  for (final action in ['import', 'preview', 'collection']) {
    for (final reason in ['cancel', 'dispose']) {
      test(
        '$reason dismisses a pending $action even on a late document reply',
        () async {
          final api = action == 'collection' ? _Documents() : _Deferred();
          final c = EditorController(api);
          await c.initialize();
          final Future<Object?> pending = action == 'import'
              ? c.importPreset().then<Object?>((_) => null)
              : c.readPresetFile();
          expect(c.busy, isTrue);
          expect(api.presetImports, 1);
          if (reason == 'cancel') {
            await c.cancel();
            expect(api.cancels, 1);
          } else {
            c.dispose();
          }
          api.chosen.complete(
            action == 'collection'
                ? PresetBundle.write([_item, _rights])
                : _item.toMap(),
          );
          final dynamic value = await pending;
          if (action != 'import') expect(value, isEmpty);
          expect(c.presets, isEmpty);
          expect(api.editorState['presets'] ?? [], isEmpty);
          if (reason == 'cancel') {
            expect(c.busy, isFalse);
            expect(c.notice, contains('canceled'));
            c.dispose();
          }
        },
      );
    }
  }
  test('a dismissed document reply cannot turn into a late preview after cancellation during reconciliation', () async {
    final api = _Documents();
    final c = EditorController(api);
    addTearDown(c.dispose);
    await c.initialize();
    final preview = c.readPresetFile();
    api.chosen.complete(_rights.toMap());
    await c.cancel();
    expect(await preview, isEmpty);
    expect(c.notice, contains('canceled'));
  });
  test(
    'preview and saved imported name agree after whitespace normalization',
    () async {
      final api = _Documents();
      final c = EditorController(api);
      addTearDown(c.dispose);
      await c.initialize();
      final raw = {..._item.toMap(), 'name': '  Studio  '};
      api.chosen.complete(raw);
      final preview = (await c.readPresetFile()).single;
      await c.addPresets([preview]);
      expect(preview.name, c.presets.single.name);
      expect(c.presets.single.name, 'Studio');
    },
  );
  test(
    'old spaced names reserve the visible name on duplicate and rename',
    () async {
      final api = _Documents()
        ..editorState = {
          'schemaVersion': 1,
          'presets': [
            {..._item.toMap(), 'name': ' Studio '},
            _rights.toMap(),
          ],
        };
      final c = EditorController(api);
      addTearDown(c.dispose);
      await c.initialize();
      expect(c.renameIssue(outputId, 'Studio'), isNotNull);
      await c.addPresets([_item]);
      expect(c.presets.last.name, 'Studio (2)');
      expect(c.presets.first.name, 'Studio');
      expect(c.renameIssue(sourceId, 'Studio'), isNull);
    },
  );
  test('combining a literal cannot replace a recipe override hidden from the example', () {
    for (final value in [
      _rights,
      SavedPreset(
        outputId,
        'Creator',
        MetadataPatch(values: {'artist': 'Other'}),
      ),
      SavedPreset(
        outputId,
        'Pin',
        MetadataPatch(values: {'latitude': 10, 'longitude': 12}),
      ),
      SavedPreset(
        outputId,
        'Heading',
        MetadataPatch(values: {'imageDirection': 42}),
      ),
    ]) {
      for (final order in [true, false]) {
        expect(
          () => PresetBundle.merge(
            order ? _recipe : value,
            order ? value : _recipe,
            'Together',
          ),
          throwsFormatException,
        );
      }
    }
  });
  test('a camera recipe with a sampling area protects it when merging an extra location', () {
    final rotating = SavedPreset(
      nextOutputId,
      'Range',
      _item.patch,
      recipe: ProfileRecipe(
        'iphone-15',
        'main',
        const RandomizationSettings(latitude: 0, longitude: 1),
      ),
    );
    final literal = SavedPreset(
      outputId,
      'Pin',
      MetadataPatch(values: {'latitude': 12, 'longitude': 17}),
    );
    expect(
      () => PresetBundle.merge(rotating, literal, 'Somewhere'),
      throwsFormatException,
    );
    expect(
      PresetBundle.merge(rotating, _rights, 'Rights').recipe!.overrides!.values,
      _rights.patch.values,
    );
  });
  testWidgets(
    'collection cancellation through the visible transfer button closes a late preview',
    (t) async {
      final shelf = _Shelf(t, _Documents());
      await shelf.start();
      await shelf.show(find.byKey(const Key('importPresetFromSettings')));
      await t.tap(find.byKey(const Key('importPresetFromSettings')));
      await t.pump();
      await t.pump(const Duration(milliseconds: 160));
      expect(find.byKey(const Key('cancel')), findsOneWidget);
      await t.tap(find.byKey(const Key('cancel')));
      await t.pump();
      shelf.api.chosen.complete(PresetBundle.write([_item, _rights]));
      await t.pumpAndSettle();
      await shelf.snap('late-preview');
      expect(find.byKey(const Key('acceptPresetFile')), findsNothing);
      expect(shelf.api.cancels, 1);
      expect(shelf.c.presets, hasLength(2));
      expect(find.textContaining('Import canceled.'), findsOneWidget);
    },
  );
  testWidgets('conflicting presets explain why there is no combined copy', (
    t,
  ) async {
    final shelf = _Shelf(t, _Documents());
    await shelf.start(
      records: [
        _item.toMap(),
        SavedPreset(
          outputId,
          'Alternate',
          MetadataPatch(values: {'make': 'Different'}),
        ).toMap(),
      ],
    );
    await shelf.edit(sourceId, 'Combine with…');
    await shelf.text('Alternate');
    await shelf.name('Incompatible');
    await shelf.snap('conflict');
    expect(shelf.c.presets, hasLength(2));
    expect(find.textContaining('same field'), findsOneWidget);
    expect(shelf.c.lastErrorMessage, shelf.c.error);
  });
  testWidgets(
    'import review exposes fixed overrides, removals and coordinates absent from the saved example',
    (t) async {
      final shelf = _Shelf(t, _Documents()..chosen.complete(_recipe.toMap()));
      await shelf.start();
      await shelf.press('importPresetFromSettings');
      await shelf.snap('recipe');
      expect(find.textContaining('Includes a location'), findsOneWidget);
      await shelf.show(find.textContaining('New author'));
      await shelf.snap('recipe-overrides');
      expect(find.textContaining('New author'), findsOneWidget);
      expect(find.textContaining('-12.75'), findsOneWidget);
      expect(find.textContaining('7.25'), findsOneWidget);
      expect(find.textContaining('Artist'), findsOneWidget);
      await shelf.text('Cancel');
      expect(shelf.c.presets, hasLength(2));
      expect(shelf.api.processes, 0);
    },
  );
  testWidgets(
    'long allowed preset name still leaves import details and both choices reachable at larger text',
    (t) async {
      final name = 'Wide' * 32;
      final shelf = _Shelf(
        t,
        _Documents()..chosen.complete(_item.revised(name: name).toMap()),
      );
      await shelf.start(compact: true);
      await shelf.press('importPresetFromSettings');
      await shelf.snap('long');
      expect(t.takeException(), isNull);
      final fields = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(Scrollable),
      );
      await t.scrollUntilVisible(
        find.text('Sample camera'),
        155,
        scrollable: fields.first,
        maxScrolls: 14,
      );
      await t.pumpAndSettle();
      await shelf.show(find.text('Sample camera'));
      await shelf.snap('long-end');
      expect(find.text('Cancel').hitTestable(), findsOneWidget);
      expect(
        find.byKey(const Key('acceptPresetFile')).hitTestable(),
        findsOneWidget,
      );
      await shelf.press('acceptPresetFile');
      expect(shelf.c.presets.last.name, name);
    },
  );
  testWidgets(
    'recover only the chosen damaged entry then remove the second one',
    (t) async {
      final shelf = _Shelf(t, _Documents());
      await shelf.start(
        records: [
          {..._item.toMap(), 'recipe': 17},
          null,
          _rights.toMap(),
        ],
      );
      expect(shelf.c.damagedPresets, 2);
      await shelf.press('damagedPreset_0');
      await shelf.snap('repair-options');
      await shelf.press('repairPreset_0');
      await shelf.snap('repair-review');
      await shelf.press('acceptPresetFile');
      expect(shelf.c.damagedPresets, 1);
      expect(shelf.c.presets.last.patch.values, _item.patch.values);
      if (find.text('Remove damaged preset').hitTestable().evaluate().isEmpty) {
        await shelf.press('damagedPreset_0');
      }
      await shelf.text('Remove damaged preset');
      await shelf.text('Remove');
      expect(shelf.c.damagedPresets, 0);
      expect(shelf.c.presets, hasLength(2));
      expect(shelf.api.editorState['rejectedPresets'], isEmpty);
    },
  );
  testWidgets(
    'keep one damaged record and reject collection replacement without erasing the record',
    (t) async {
      final shelf = _Shelf(
        t,
        _Documents()..chosen.complete(PresetBundle.write([_rights, _item])),
      );
      await shelf.start(
        records: [
          {'bad': true},
          _rights.toMap(),
        ],
      );
      await shelf.press('damagedPreset_0');
      await shelf.text('Recover from a file');
      expect(shelf.c.damagedPresets, 1);
      await shelf.snap('replace-error');
      expect(
        find.textContaining('Choose a single saved preset'),
        findsOneWidget,
      );
      expect(shelf.c.error, contains('single'));
      expect(shelf.c.presets, hasLength(1));
      expect(find.byKey(const Key('acceptPresetFile')), findsNothing);
    },
  );
  testWidgets('replace an isolated preset from an external single document', (
    t,
  ) async {
    final shelf = _Shelf(t, _Documents()..chosen.complete(_item.toMap()));
    await shelf.start(
      records: [
        {'bad': true},
        _rights.toMap(),
      ],
    );
    await shelf.press('damagedPreset_0');
    await shelf.text('Recover from a file');
    await shelf.press('acceptPresetFile');
    expect(shelf.c.damagedPresets, 0);
    expect(shelf.c.presets.last.toMap(), _item.toMap());
  });
  testWidgets(
    'folder search, favorite filter, sort and clear survive menu interactions',
    (t) async {
      final shelf = _Shelf(t, _Documents());
      await shelf.start();
      await shelf.edit(sourceId, 'Move to folder');
      await shelf.name('イベント');
      await shelf.edit(sourceId, 'Favorite');
      await shelf.hit(find.widgetWithText(FilterChip, 'イベント'));
      expect(find.byKey(const Key('settingsPreset_$outputId')), findsNothing);
      if (_capture) {
        final label = find.descendant(
          of: find.byType(FilterChip),
          matching: find.text('イベント'),
        );
        expect(
          Theme.of(t.element(label)).textTheme.bodyMedium?.fontFamilyFallback,
          contains('Microsoft YaHei'),
        );
      }
      await shelf.snap('folder');
      await shelf.hit(find.widgetWithText(FilterChip, 'イベント'));
      await shelf.text('Favorites');
      expect(find.byKey(const Key('settingsPreset_$outputId')), findsNothing);
      await shelf.edit(sourceId, 'Remove favorite');
      expect(find.text('No matching presets'), findsOneWidget);
      await shelf.text('Favorites');
      await shelf.edit(sourceId, 'Move down');
      expect(shelf.c.presets.last.id, sourceId);
      await shelf.edit(sourceId, 'Move up');
      expect(shelf.c.presets.first.id, sourceId);
      await shelf.edit(sourceId, 'Move to folder');
      await shelf.name('');
      expect(shelf.c.presets.first.folder, isEmpty);
      await t.enterText(find.byKey(const Key('presetSearch')), 'copyright');
      await t.pumpAndSettle();
      expect(find.byKey(const Key('settingsPreset_$outputId')), findsOneWidget);
      expect(find.byKey(const Key('settingsPreset_$sourceId')), findsNothing);
      await shelf.edit(outputId, 'Rename');
      await shelf.name('Evening');
      await shelf.edit(outputId, 'Duplicate');
      expect(shelf.c.presets.last.name, 'Evening (2)');
      await shelf.edit(shelf.c.presets.last.id, 'Delete preset');
      await shelf.text('Delete preset');
      expect(shelf.c.presets.map((p) => p.name), ['Studio', 'Evening']);
    },
  );
  testWidgets(
    'combine two compatible edits, confirm export, share and cancellation',
    (t) async {
      final shelf = _Shelf(t, _Documents());
      await shelf.start();
      await shelf.edit(sourceId, 'Combine with…');
      await shelf.text('Credit');
      await shelf.name('Studio plus');
      await shelf.snap('combine');
      await shelf.press('acceptPresetFile');
      final created = shelf.c.presets.last;
      expect(created.patch.values, {
        ..._item.patch.values,
        ..._rights.patch.values,
      });
      await shelf.edit(created.id, 'Share');
      await shelf.text('Cancel');
      expect(shelf.api.shared, isEmpty);
      await shelf.edit(created.id, 'Share');
      await shelf.press('acceptPresetFile');
      expect(
        PresetBundle.read(shelf.api.shared.single).single.toMap(),
        created.toMap(),
      );
      await shelf.edit(created.id, 'Export to Files');
      await shelf.press('acceptPresetFile');
      expect(shelf.api.delivered, hasLength(1));
      await shelf.text('Export all presets');
      await shelf.text('Credit');
      await shelf.snap('bundle');
      await shelf.press('acceptPresetFile');
      expect(
        PresetBundle.read(shelf.api.delivered.last).map((p) => p.toMap()),
        shelf.c.presets.map((p) => p.toMap()),
      );
      shelf.api.allow = false;
      await shelf.edit(created.id, 'Share');
      await shelf.press('acceptPresetFile');
      expect(shelf.c.notice, contains('canceled'));
      expect(shelf.api.shared, hasLength(1));
      expect(shelf.api.processes, 0);
    },
  );
}
