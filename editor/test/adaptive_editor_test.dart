// Dart · adaptive_editor_test.dart · Flutter iOS metrics · accessible title, preview and handoff
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_brand.dart';
import 'package:metadata_editor/editor_app.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/workspace/selection_card.dart';
import 'package:metadata_editor/camera_profiles.dart';

import 'fake_media_bridge.dart';
import 'form_test_helpers.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Selection caption distinguishes a Photos edit and a mixed selection',
    (t) async {
      final item = fixture();
      final edited = MediaSession(
        id: item.id,
        displayName: item.displayName,
        origin: 'Photos edit',
        inspection: item.inspection,
        createdAt: item.createdAt,
        notes: item.notes,
      );
      for (final batch in [false, true]) {
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 375,
                height: 220,
                child: SelectionCard(
                  sources: [
                    edited,
                    if (batch) fixture(id: outputId),
                  ],
                  inspect: () {},
                  change: () {},
                  batch: batch,
                ),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        expect(
          find.text(batch ? '1 from Photos edits' : 'Photos edit · HEIC'),
          findsOneWidget,
        );
        expect(t.takeException(), isNull);
      }
    },
  );
  setUpAll(() async {
    final fonts =
        "${Platform.environment['FLUTTER_ROOT']!}/bin/cache/artifacts/material_fonts";
    for (final family in [
      'Roboto',
      'CupertinoSystemText',
      'CupertinoSystemDisplay',
      '.SF Pro Display',
      '.SF Pro Text',
      'AppleSystemUIFont',
    ]) {
      final loader = FontLoader(family);
      for (final weight in ['regular', 'medium', 'bold']) {
        loader.addFont(
          File('$fonts/roboto-$weight.ttf')
              .readAsBytes()
              .then(ByteData.sublistView),
        );
      }
      await loader.load();
    }
    await loadCameraProfiles();
  });
  Future<EditorController> start(
    WidgetTester t,
    Size size,
    double scale,
  ) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = size;
    t.platformDispatcher.textScaleFactorTestValue = scale;
    t.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(boldText: true);
    addTearDown(t.view.reset);
    addTearDown(t.platformDispatcher.clearAllTestValues);
    final b = FakeMediaBridge();
    final c = EditorController(b);
    addTearDown(c.dispose);
    await t.pumpWidget(MetadataEditorApp(controller: c));
    await t.pumpAndSettle();
    return c;
  }

  Future<void> edit(WidgetTester t) async {
    await openImportSource(t, 'importFiles');
    await t.tap(find.byKey(const Key('importFiles')));
    await t.pumpAndSettle();
  }

  testWidgets('narrow header never breaks the name within a word', (t) async {
    await start(t, const Size(320, 568), 2);
    final p = t.renderObject<RenderParagraph>(find.text(AppBrand.name));
    final boxes = p.getBoxesForSelection(
      const TextSelection(baseOffset: 0, extentOffset: 8),
    );
    expect(boxes.map((b) => b.top).toSet(), hasLength(1));
  });
  testWidgets('wrapped settings name stays centered', (t) async {
    await start(t, const Size(320, 568), 2);
    await t.tap(find.byKey(const Key('openSettings')));
    await t.pumpAndSettle();
    expect(
      t.renderObject<RenderParagraph>(find.text(AppBrand.name)).textAlign,
      TextAlign.center,
    );
  });
  testWidgets('preview fallback clears the long name at large type', (t) async {
    await start(t, const Size(320, 568), 2);
    await edit(t);
    final card = find.byType(SelectionCard);
    final symbol = find.descendant(
      of: card,
      matching: find.byIcon(Icons.photo_outlined),
    );
    final labels = find.descendant(of: card, matching: find.byType(Text));
    expect(labels, findsWidgets);
    expect(
      t.getBottomLeft(symbol).dy + 4,
      lessThanOrEqualTo(t.getTopLeft(labels.first).dy),
    );
  });
  for (final (size, scale) in [
    (const Size(320, 568), 2.0),
    (const Size(568, 320), 1.6),
    (const Size(667, 375), 2.0),
    (const Size(852, 393), 1.0),
  ]) {
    testWidgets('comfortable reach of footer at $size scale $scale', (t) async {
      await start(t, size, scale);
      await edit(t);
      void visible(String key) {
        final f = find.byKey(Key(key));
        final rect = t.getRect(f);
        expect(rect.bottom, lessThanOrEqualTo(size.height), reason: key);
        expect(rect.top, greaterThanOrEqualTo(0), reason: key);
        expect(f.hitTestable(), findsOneWidget, reason: key);
        expect(rect.height, greaterThanOrEqualTo(44), reason: key);
      }

      visible('primaryeditAction');
      visible('processCopy');
      final hint = find.text('Your original stays unchanged.');
      if (hint.evaluate().isNotEmpty) {
        expect(t.getBottomLeft(hint).dy, lessThanOrEqualTo(size.height));
      }
      await t.tap(find.byKey(const Key('primaryeditAction')));
      await t.pumpAndSettle();
      visible('primaryreviewAction');
      visible('returnToEdit');
      await t.tap(find.byKey(const Key('primaryreviewAction')));
      await t.pumpAndSettle();
      visible('exportFiles');
      visible('reviewChecks');
      await t.tap(find.byKey(const Key('reviewChecks')));
      await t.pumpAndSettle();
      final choice = find.byKey(const Key('acknowledge'));
      expect(choice.hitTestable(), findsOneWidget);
      expect(t.widget<CheckboxListTile>(choice).value, isFalse);
      await t.tap(choice);
      await t.pumpAndSettle();
      visible('shareFiles');
      visible('primaryresultAction');
      expect(find.text('Copy created'), findsOneWidget);
      final filename = find.textContaining(
        RegExp(r'^IMG_\d{4}\.\w{3,4}$', caseSensitive: false),
      );
      final label = t.renderObject<RenderParagraph>(filename.first);
      final boxes = label.getBoxesForSelection(
        TextSelection(
          baseOffset: 0,
          extentOffset: label.text.toPlainText().length,
        ),
      );
      expect(boxes.map((b) => b.top).toSet(), hasLength(1));
      expect(find.text('Processed copy ready.'), findsNothing);
      final compare = find.text('Compare original and copy');
      await t.ensureVisible(compare);
      await t.pumpAndSettle();
      await t.tap(compare);
      await t.pumpAndSettle();
      expect(find.text('Compare copies'), findsOneWidget);
      final changed = find.widgetWithText(FilterChip, 'Changes only');
      await t.scrollUntilVisible(
        changed,
        150,
        scrollable: find.byType(Scrollable).first,
        maxScrolls: 14,
      );
      await t.pumpAndSettle();
      expect(t.widget<FilterChip>(changed).selected, isTrue);
      await t.tap(changed);
      await t.pumpAndSettle();
      expect(t.widget<FilterChip>(changed).selected, isFalse);
      await t.pageBack();
      await t.pumpAndSettle();
      visible('shareFiles');
      expect(find.text('Copy created'), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }
}
