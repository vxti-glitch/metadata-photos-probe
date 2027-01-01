// Dart • reachable_generation.dart • Flutter on Windows • private iOS geometry and behavior checks
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_form.dart';

import '../fake_media_bridge.dart';
import 'visual_windows.dart' show loadAssets;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final dark in [true, false]) {
    for (final (size, safe, scale) in [
      (const Size(393, 852), const FakeViewPadding(top: 54, bottom: 28), 1.0),
      (const Size(320, 568), const FakeViewPadding(top: 20), 1.0),
      (const Size(375, 667), const FakeViewPadding(top: 20), 2.0),
      (const Size(393, 852), const FakeViewPadding(top: 54, bottom: 28), 2.0),
      (
        const Size(852, 393),
        const FakeViewPadding(left: 59, right: 59, bottom: 21),
        1.0,
      ),
      (const Size(667, 375), const FakeViewPadding(), 1.5),
    ]) {
      testWidgets('Reroll at $size scale=$scale dark=$dark', (tester) async {
        await tester.runAsync(loadAssets);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        tester.view.padding = safe;
        tester.view.viewPadding = safe;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetViewPadding);
        addTearDown(tester.view.resetPadding);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final c = EditorController(
          FakeMediaBridge()..sessions = [fixture(kind: MediaKind.jpeg)],
        );
        addTearDown(c.dispose);
        await c.initialize();
        c.select(c.sessions.single);
        await tester.pumpWidget(
          MaterialApp(
            theme: dark ? AppTheme.darkTheme() : AppTheme.lightTheme(),
            home: Scaffold(
              body: SafeArea(
                child: MetadataForm(
                  controller: c,
                  session: c.sessions.single,
                  fillAvailableSpace: true,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        Future<void> show(Finder target, [double alignment = .5]) async {
          await Scrollable.ensureVisible(
            tester.element(target),
            alignment: alignment,
          );
          await tester.pumpAndSettle();
          expect(target.hitTestable(), findsOneWidget);
        }

        Future<void> tap(String key) async {
          final f = find.byKey(Key(key));
          await show(f);
          await tester.tap(f);
          await tester.pumpAndSettle();
        }

        await tap('randomizationSummary');
        final dates = find.text('Randomize dates');
        final roll = find.byKey(const Key('rollAll'));
        const regen = 'Regenerate unlocked values';
        expect(find.text(regen), findsOneWidget);
        await show(dates, .25);
        final clip = tester.getRect(find.byType(SingleChildScrollView).first);
        final before = tester.getRect(roll);
        final h = before.intersect(clip);
        final visible = h.isEmpty ? 0.0 : h.height;
        // Move only with pointer drags until the entire target is visible.
        int drags = 0;
        bool fullyVisible(Rect r) =>
            r.top >= clip.top && r.bottom <= clip.bottom;
        while (!fullyVisible(tester.getRect(roll)) && drags < 8) {
          final distance = (clip.center.dy - tester.getCenter(roll).dy).clamp(
            -clip.height * .52,
            clip.height * .52,
          );
          final start = Offset(
            clip.center.dx,
            distance > 0 ? clip.top + 14 : clip.bottom - 14,
          );
          await tester.timedDragFrom(
            start,
            Offset(0, distance),
            const Duration(milliseconds: 600),
          );
          await tester.pumpAndSettle();
          drags++;
        }
        expect(drags, greaterThan(0));
        final box = tester.getRect(roll);
        expect(box.width, greaterThanOrEqualTo(44));
        expect(box.height, greaterThanOrEqualTo(44));
        expect(box.top, greaterThanOrEqualTo(clip.top - .01));
        expect(box.bottom, lessThanOrEqualTo(clip.bottom + .01));
        expect(box.left, greaterThanOrEqualTo(clip.left - .01));
        expect(box.right, lessThanOrEqualTo(clip.right + .01));
        expect(roll.hitTestable(), findsOneWidget);
        final label = find.bySemanticsLabel(regen);
        expect(label, findsOneWidget);
        final semantics = tester.getSemantics(label);
        expect(semantics, isSemantics(label: regen, hasTapAction: true));
        expect(semantics.rect.height, greaterThanOrEqualTo(44));
        expect(semantics.rect.width, greaterThanOrEqualTo(44));
        await tester.tap(roll);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        // Route through the same input and tap paths as the actual widget.
        for (final name in ['low', 'high']) {
          final input = find.byKey(Key('generation-$name'));
          await show(input);
          await tester.enterText(input, '1432');
          await tester.pumpAndSettle();
        }
        tester.testTextInput.hide();
        await tester.pumpAndSettle();
        expect(find.text('Update preview'), findsOneWidget);
        await tap('rollAll');
        expect(find.text(regen), findsOneWidget);
        expect(find.text('1432'), findsWidgets);
        await tap('lock-iso');
        await tap('rollAll');
        await tap('useGenerator');
        expect(find.textContaining('ISO 1432'), findsOneWidget);
        await tap('processCopy');
        expect(
          c.sessions.single.processing!.metadataPatch!.values['iso'],
          1432,
        );
        expect(tester.takeException(), isNull);
        debugPrint(
          'GEOMETRY $size scale=$scale dark=$dark visible=$visible drags=$drags full=$box ISO=1432',
        );
        await tester.pumpWidget(const SizedBox());
      }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
    }
  }
}
