// Dart · library_actions_test.dart · offline preset and per-file editor journeys.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/material.dart';

import 'qa/visual_windows.dart' as image_lab show loadAssets;

import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/workspace/documents.dart';
import 'package:metadata_editor/workspace/override_editor.dart';
import 'package:metadata_editor/workspace/preset_library.dart';
import 'package:metadata_editor/workspace/presets.dart';

import 'fake_media_bridge.dart';
import 'workspace_recovery_test.dart' show idFor;

class _Docs extends FakeMediaBridge
    implements DocumentExchange, DocumentSharing {
  Map<String, Object?>? file, shared;
  @override
  Future<List<InspectedTag>> inspectTags(String id) async => [];
  @override
  Future<Map<String, Object?>?> importDocument(DocumentKind kind) async => file;
  @override
  Future<bool> exportDocument(
    DocumentKind kind,
    Map<String, Object?> data,
  ) async {
    file = data;
    return true;
  }

  @override
  Future<bool> shareDocument(
    DocumentKind kind,
    Map<String, Object?> data,
  ) async {
    shared = data;
    return true;
  }
}

Finder _k(String value) => find.byKey(Key(value));

final _frame = GlobalKey();
final _screens = Platform.isWindows
    ? Platform.environment['EDITOR_QA_PRESETS']
    : null;

extension _Actions on WidgetTester {
  Future<void> captureItem(String state) async {
    if (_screens == null) return;
    await pumpAndSettle();
    expect(takeException(), isNull);
    final node =
        _frame.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    expect(
      await runAsync(() async {
        final pic = await node.toImage(pixelRatio: 2);
        final bytes = await pic.toByteData(format: ui.ImageByteFormat.png);
        Directory(_screens!).createSync(recursive: true);
        await File('$_screens/$state.png')
            .writeAsBytes(bytes!.buffer.asUint8List());
        pic.dispose();
        return true;
      }),
      true,
    );
  }

  Future<void> open(Widget child) async {
    view.devicePixelRatio = 1;
    view.physicalSize = const Size(375, 667);
    addTearDown(view.resetDevicePixelRatio);
    addTearDown(view.resetPhysicalSize);
    await pumpWidget(
      RepaintBoundary(
        key: _frame,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.darkTheme(),
          home: child,
        ),
      ),
    );
    await pumpAndSettle();
  }

  Future<void> showItem(Finder item, {bool up = false}) async {
    if (item.evaluate().isEmpty) {
      await scrollUntilVisible(
        item,
        up ? -255 : 255,
        scrollable: find
            .byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
            )
            .first,
        maxScrolls: 65,
      );
    }
    await ensureVisible(item);
    await pumpAndSettle();
  }

  Future<void> pressItem(Finder item, {bool up = false}) async {
    await showItem(item, up: up);
    expect(item.hitTestable(), findsOneWidget);
    await tap(item);
    await pumpAndSettle();
  }

  Future<void> option(SavedPreset p, String label, {bool up = false}) async {
    await pressItem(_k('settingsPresetMenu_${p.id}'), up: up);
    await pressItem(find.text(label));
  }

  Future<void> name(String value) async {
    await enterText(_k('presetPrompt'), value);
    await pumpAndSettle();
    await pressItem(_k('confirmPresetName'));
  }

  Future<void> filter(Finder item, String query) async {
    await showItem(item);
    await enterText(item, query);
    await pumpAndSettle();
    FocusManager.instance.primaryFocus?.unfocus();
    await pumpAndSettle();
  }
}

Future<EditorController> _setup({int count = 2}) async {
  final c = EditorController(_Docs());
  addTearDown(c.dispose);
  await c.initialize();
  await c.addPresets([
    for (var i = 0; i < count; i++)
      SavedPreset(
        idFor(i),
        'Studio $i',
        MetadataPatch(values: {i == 0 ? 'artist' : 'title': 'Value $i'}),
      ),
  ]);
  expect(c.presets, hasLength(count));
  c.dismissMessage();
  return c;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  if (_screens != null) setUpAll(image_lab.loadAssets);
  testWidgets(
    'Filtering presets retains the visible query across long scrolls',
    (t) async {
      final c = await _setup(count: 42);
      await t.open(PresetLibrary(controller: c));
      final field = _k('presetSearch');
      await t.filter(field, 'Studio');
      await t.showItem(_k('settingsPreset_${idFor(41)}'));
      await t.showItem(field, up: true);
      final text = t.widget<EditableText>(
        find.descendant(of: field, matching: find.byType(EditableText)),
      );
      await t.captureItem('preset-filter');
      expect(text.controller.text, 'Studio');
    },
  );
  testWidgets(
    'File override filter survives lazy remount and supports a targeted change',
    (t) async {
      final shared = MetadataPatch(
        values: {'iso': 70, 'title': 'Studio', 'model': 'Lab'},
      );
      FileOverride? result;
      await t.open(
        Scaffold(
          body: Builder(
            builder: (ctx) => TextButton(
              onPressed: () async {
                result = await Navigator.push<FileOverride>(
                  ctx,
                  MaterialPageRoute(
                    builder: (_) => OverrideEditor(
                      source: fixture(kind: MediaKind.jpeg),
                      allowed: metadataFields
                          .where((f) => !f.video)
                          .map((f) => f.key)
                          .toSet(),
                      shared: shared,
                      initial: null,
                      presets: const [],
                      resolvePreset: (p) async => p.patch,
                    ),
                  ),
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      );
      await t.pressItem(find.text('Open'));
      final field = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.hintText == 'Find a field',
      );
      await t.filter(field, 'a');
      await t.captureItem('override-start');
      await t.showItem(_k('exceptionMode-artist'));
      await t.showItem(field, up: true);
      await t.captureItem('override-filter');
      expect(
        t
            .widget<EditableText>(
              find.descendant(of: field, matching: find.byType(EditableText)),
            )
            .controller
            .text,
        'a',
      );
      await t.filter(field, 'ISO');
      await t.pressItem(_k('exceptionMode-iso'));
      await t.pressItem(find.text('Set value').last);
      await t.filter(_k('exceptionValue-iso'), '120');
      await t.pressItem(_k('useExceptions'));
      expect(result?.applyTo(shared, video: false).values, {
        'iso': 120,
        'title': 'Studio',
        'model': 'Lab',
      });
      expect(shared.values['iso'], 70);
    },
  );
  testWidgets('Rename cannot silently collide with another preset name', (
    t,
  ) async {
    final c = await _setup();
    await t.open(PresetLibrary(controller: c));
    await t.option(c.presets.first, 'Rename');
    await t.enterText(_k('presetPrompt'), ' studio 1 ');
    await t.pumpAndSettle();
    await t.captureItem('conflict');
    expect(find.textContaining('already in use'), findsOneWidget);
    expect(t.widget<TextButton>(_k('confirmPresetName')).onPressed, isNull);
    await t.pressItem(find.text('Cancel'));
    await c.changePreset(c.presets.first.revised(name: 'studio 1'));
    expect(c.presets.map((p) => p.name.toLowerCase()).toSet(), hasLength(2));
    expect(c.presets.first.name, 'Studio 0');
    expect(c.error, contains('name'));
    expect(c.presets.last.patch.values, {'title': 'Value 1'});
  });
  testWidgets('Preset operations keep existing entries and survive restart', (
    t,
  ) async {
    final c = await _setup();
    final original = c.presets.first;
    await t.open(PresetLibrary(controller: c));
    await t.option(original, 'Favorite');
    await t.option(original, 'Rename');
    await t.enterText(_k('presetPrompt'), ' ');
    await t.pumpAndSettle();
    expect(t.widget<TextButton>(_k('confirmPresetName')).onPressed, isNull);
    await t.name(' Portrait ');
    await t.option(original, 'Move to folder');
    await t.name('Faces');
    expect(c.presets.first.folder, 'Faces');
    await t.pressItem(find.text('Favorites'));
    expect(find.text('Studio 1'), findsNothing);
    await t.pressItem(find.text('Favorites'));
    final folder = find.widgetWithText(FilterChip, 'Faces');
    await t.pressItem(folder);
    expect(find.text('Studio 1'), findsNothing);
    await t.pressItem(folder);
    await t.option(original, 'Duplicate');
    expect(c.presets.last.name, 'Portrait (2)');
    expect(c.presets.last.favorite, isFalse);
    await t.option(original, 'Move down');
    expect(c.presets[1].id, original.id);
    await t.option(original, 'Move up');
    expect(c.presets[0].id, original.id);
    await t.option(original, 'Combine with…');
    await t.pressItem(find.widgetWithText(ListTile, 'Studio 1'));
    await t.name('Combined');
    await t.captureItem('combine');
    await t.pressItem(_k('acceptPresetFile'));
    final next = c.presets.last;
    expect(next.patch.values, {'artist': 'Value 0', 'title': 'Value 1'});
    expect(c.presets.first.patch.values, {'artist': 'Value 0'});
    await t.option(next, 'Share');
    await t.pressItem(_k('acceptPresetFile'));
    final docs = c.bridge as _Docs;
    expect(
      PresetBundle.read(docs.shared!).single.patch.values,
      next.patch.values,
    );
    await t.pressItem(find.text('Export all presets'), up: true);
    await t.pressItem(_k('acceptPresetFile'));
    expect(PresetBundle.read(docs.file!), hasLength(4));
    await t.pressItem(_k('importPresetFromSettings'), up: true);
    await t.captureItem('import');
    await t.pressItem(_k('acceptPresetFile'));
    expect(c.presets, hasLength(8));
    expect(c.presets.map((p) => p.id).toSet(), hasLength(8));
    final restored = EditorController(docs);
    addTearDown(restored.dispose);
    await restored.initialize();
    expect(
      restored.presets.map((p) => p.toMap()),
      c.presets.map((p) => p.toMap()),
    );
    await t.option(next, 'Delete preset');
    await t.pressItem(find.text('Cancel'));
    expect(c.presets, hasLength(8));
    await t.option(next, 'Delete preset');
    await t.pressItem(find.text('Delete preset'));
    expect(c.presets, hasLength(7));
    expect(c.presets.where((p) => p.id == next.id), isEmpty);
  });
  testWidgets(
    'Hidden workflows can be restored without discarding saved edits',
    (t) async {
      final c = await _setup();
      await t.open(PresetLibrary(controller: c, onOpenEditor: () {}));
      await t.pressItem(find.byTooltip('Hide Remove location'));
      expect(c.disabledWorkflows, {'location'});
      await t.pressItem(find.text('Restore built-in workflows'));
      expect(c.disabledWorkflows, isEmpty);
      expect(c.presets, hasLength(2));
    },
  );
}
