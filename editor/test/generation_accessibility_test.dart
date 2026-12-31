// Dart · generation_accessibility_test.dart · Flutter · iPhone controls for randomized edits
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_form.dart';

import 'fake_media_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await loadCameraProfiles();
  });
  for (final dark in [true, false]) {
    testWidgets(
      'Generator toggles have one named action and respond to their label (dark=$dark)',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(375, 812);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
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
              body: MetadataForm(
                controller: c,
                session: c.sessions.single,
                fillAvailableSpace: true,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        Future<void> bring(Finder target) async {
          await Scrollable.ensureVisible(
            tester.element(target),
            alignment: .45,
          );
          await tester.pumpAndSettle();
        }

        Future<void> tap(Finder target) async {
          await bring(target);
          await tester.tap(target);
          await tester.pumpAndSettle();
        }

        await tap(find.byKey(const Key('randomizationSummary')));
        await tap(find.text('Advanced'));
        for (final label in [
          'Randomize dates',
          'Randomize ISO and shutter',
          'Use software choices',
        ]) {
          final target = find.text(label);
          await bring(target);
          await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
          final node = find.bySemanticsLabel(label);
          expect(node, findsOneWidget);
          final tile = find.ancestor(
            of: target,
            matching: find.byType(SwitchListTile),
          );
          expect(tester.getSize(tile).height, greaterThanOrEqualTo(44));
          final initial = tester.widget<SwitchListTile>(tile).value;
          void checkState(bool on) {
            expect(tester.widget<SwitchListTile>(tile).value, on);
            expect(
              tester.getSemantics(node),
              isSemantics(
                label: label,
                hasTapAction: true,
                hasToggledState: true,
                isToggled: on,
              ),
            );
          }

          checkState(initial);
          await tester.tap(target);
          await tester.pumpAndSettle();
          checkState(!initial);
          await tap(target);
          checkState(initial);
        }
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }
}
