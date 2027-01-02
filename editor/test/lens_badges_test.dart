// Dart · lens_badges_test.dart · Flutter · zoom labels in the actual camera picker
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/camera/lens_picker.dart';
import 'package:metadata_editor/camera/library.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/editor_app.dart';
import 'package:metadata_editor/editor_controller.dart';

import 'fake_media_bridge.dart';
import 'qa/matrix.dart' show configure, displays, frame;
import 'qa/visual_windows.dart' show prepareEditorAssets;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  testWidgets('The fixed camera has its own guide and no phone illustration', (
    t,
  ) async {
    configure(
      t,
      displays[3],
      dark: true,
      scale: 1.1,
      reduce: true,
      bold: false,
      index: 3,
    );
    final c = EditorController(FakeMediaBridge());
    addTearDown(c.dispose);
    await c.initialize();
    final models = await loadCameraProfiles();
    final p = models.firstWhere((item) => item.model == 'DSC-RX1RM3');
    final root = GlobalKey();
    await t.pumpWidget(
      RepaintBoundary(
        key: root,
        child: MaterialApp(
          theme: AppTheme.darkTheme(),
          debugShowCheckedModeBanner: false,
          home: LensPicker(
            controller: c,
            initial: (profile: p, camera: p.cameras.single),
            matched: false,
            catalog: models,
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('Fixed'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
    await t.tap(find.byKey(const Key('lensGuide')));
    await t.pumpAndSettle();
    expect(
      find.textContaining('This profile describes a fixed lens.'),
      findsOneWidget,
    );
    expect(find.byType(Image), findsNothing);
    if (Platform.isWindows &&
        Platform.environment.containsKey('EDITOR_QA_OUTPUT')) {
      await frame(t, root, '3-fixed', folder: 'badges');
    }
    await t.pageBack();
    await t.pumpAndSettle();
    expect(find.text('Use Fixed lens'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
  for (final index in [0, 1]) {
    testWidgets(
      'Default lens survives a filtered profile visit on display $index',
      (t) async {
        configure(
          t,
          displays[index],
          dark: index == 1,
          scale: index == 1 ? 1 : 1.6,
          reduce: index == 0,
          bold: false,
          index: index,
        );
        final root = GlobalKey();
        final c = EditorController(FakeMediaBridge());
        addTearDown(c.dispose);
        await t.pumpWidget(
          RepaintBoundary(
            key: root,
            child: MetadataEditorApp(controller: c),
          ),
        );
        await t.pumpAndSettle();
        Finder key(String name) => find.byKey(Key(name));
        Future<void> click(Finder item) async {
          await t.ensureVisible(item);
          await t.pumpAndSettle();
          expect(item.hitTestable(), findsOneWidget);
          await t.tap(item);
          await t.pumpAndSettle();
          expect(t.takeException(), isNull);
        }

        Future<void> capture(String label) async {
          if (Platform.isWindows &&
              Platform.environment.containsKey('EDITOR_QA_OUTPUT')) {
            await frame(t, root, '$index-$label', folder: 'badges');
          }
        }

        final sample = customCamera({
          'brand': 'Lab',
          'make': 'Lab',
          'model': 'Travel camera',
          'lensMake': 'Lab',
          'cameras': [
            for (final (position, label) in [
              ('main', 'Main Camera'),
              ('ultra', 'Wide 0.5x'),
              ('tele', 'Telephoto 2.5x'),
            ])
              {
                'position': position,
                'name': label,
                'fields': {'lensModel': label},
              },
          ],
        });

        expect(
          await c.saveCameras(
            CameraLibrary(
              custom: [sample],
              favorites: {sample.id},
              recent: [sample.id],
              primary: sample.id,
              lens: 'main',
            ),
          ),
          isTrue,
        );
        for (final name in [
          'openSettings',
          'editingDefaults',
          'defaultCamera',
        ]) {
          await click(key(name));
        }
        expect(key('lensGuide').hitTestable(), findsOneWidget);
        await click(find.text('Travel camera'));
        final recent = find.widgetWithText(ChoiceChip, 'Recent');
        await click(recent);
        await capture('favorite');
        final chip = t.getRect(recent);
        final page = t.getRect(find.byType(Scaffold).last);
        expect(t.widget<ChoiceChip>(recent).selected, isTrue);
        expect(chip.left, greaterThanOrEqualTo(page.left));
        expect(chip.right, lessThanOrEqualTo(page.right));
        expect(
          find.text('Favorite · Personal · Default · 3 lenses').hitTestable(),
          findsOneWidget,
        );
        await click(find.widgetWithText(ListTile, 'Travel camera'));
        await t.scrollUntilVisible(
          key('lens-tele'),
          120,
          scrollable: find.byType(Scrollable).first,
          maxScrolls: 16,
        );
        await click(key('lens-tele'));
        await capture('chosen');
        expect(find.text('2.5×'), findsOneWidget);
        await click(key('useCamera'));
        final saved = CameraLibrary.restore(
          (await c.bridge.loadEditorState())['cameras'],
        );
        expect(saved.primary, sample.id);
        expect(saved.favorites, contains(sample.id));
        expect(saved.lens, 'tele');
        expect(saved.custom.single.cameras.last.name, 'Telephoto 2.5x');
        await capture('saved');
        await click(key('settingsDestinationBack'));
        await click(key('settingsBackButton'));
        expect(key('browseFiles'), findsOneWidget);
      },
    );
  }
  for (final index in [0, 3]) {
    for (final (tag, wide, far, zoom, long) in [
      ('fraction', 'Wide 0.5x', 'Telephoto 2.5x', '0.5×', '2.5×'),
      ('decimal', 'Wide 0,6×', 'Telephoto 3X', '0.6×', '3×'),
      ('nominal', 'Ultra wide', 'Telephoto 3x', 'Wide', '3×'),
      ('descriptions', 'Camera 0x', 'Portrait 4x6', 'Wide', 'Tele'),
      ('measured', 'Wide 0.7x', 'Telephoto 2x', '0.5×', '5×'),
      ('ambiguous', 'Wide 0.5x (0.7x)', 'Telephoto -3x', 'Wide', 'Tele'),
      ('spaced', 'Wide (.5 ×)', 'Telephoto (3.0x)', '0.5×', '3×'),
      ('bounds', 'Wide 0.00x', 'Telephoto 999.9x', 'Wide', 'Tele'),
      ('rounded', 'Wide', 'Telephoto', 'Wide', '2×'),
    ]) {
      testWidgets(
        'Lens badge uses the full label or focal ratio · $tag $index',
        (t) async {
          final c = EditorController(FakeMediaBridge());
          addTearDown(c.dispose);
          await c.initialize();
          final p = customCamera({
            'brand': 'Lab',
            'make': 'Lab',
            'model': 'Travel camera',
            'lensMake': 'Lab',
            'cameras': [
              for (final (position, title, mm) in [
                ('main', 'Main Camera', tag == 'rounded' ? 100 : 24),
                ('ultra', wide, tag == 'rounded' ? 1 : 12),
                ('tele', far, tag == 'rounded' ? 199 : 120),
              ])
                {
                  'position': position,
                  'name': title,
                  'fields': {
                    'lensModel': title,
                    if (tag == 'measured' || tag == 'rounded')
                      'focalLength35mm': mm,
                  },
                },
            ],
          });
          configure(
            t,
            displays[index],
            dark: index != 0,
            scale: index == 0 ? 1.25 : 1,
            reduce: true,
            bold: index == 0,
            index: index,
          );
          final root = GlobalKey();
          await t.pumpWidget(
            RepaintBoundary(
              key: root,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: index == 0
                    ? AppTheme.lightTheme()
                    : AppTheme.darkTheme(),
                home: LensPicker(
                  controller: c,
                  initial: (profile: p, camera: p.cameras.first),
                  matched: false,
                  catalog: [p],
                ),
              ),
            ),
          );
          await t.pumpAndSettle();
          Finder row(String id) => find.byKey(Key('lens-$id'));
          await t.scrollUntilVisible(
            row('tele'),
            120,
            scrollable: find.byType(Scrollable).first,
            maxScrolls: 12,
          );
          await t.pumpAndSettle();
          String label(String id) => t
              .widget<Text>(
                find.descendant(
                  of: find.descendant(
                    of: row(id),
                    matching: find.byType(CircleAvatar),
                  ),
                  matching: find.byType(Text),
                ),
              )
              .data!;
          if (Platform.isWindows &&
              Platform.environment.containsKey('EDITOR_QA_OUTPUT')) {
            await frame(t, root, '$index-$tag', folder: 'badges');
          }
          expect([label('ultra'), label('tele')], [zoom, long]);
          expect(t.takeException(), isNull);
        },
      );
    }
  }
}
