// Dart · appearance_flow_test.dart · iOS layout, focus and startup transitions.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/editor_app.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/license_gate.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/settings_destinations.dart';

import 'package:metadata_editor/support/diagnostics_screen.dart';

import 'fake_media_bridge.dart';
import 'license_gate_test.dart' show FakeLicenseBridge, active;
import 'qa/matrix.dart' show frame, configure, displays, press;
import 'qa/visual_windows.dart' show loadAssets;

final capture =
    Platform.isWindows && Platform.environment.containsKey('EDITOR_QA_OUTPUT');

class _Slow extends FakeMediaBridge {
  final read = Completer<void>();
  final engine = Completer<void>();
  @override
  Future<Map<String, Object?>> loadEditorState() async {
    await read.future;
    return super.loadEditorState();
  }

  @override
  Future<MediaCapabilities> capabilities() async {
    await engine.future;
    return super.capabilities();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  if (capture) setUpAll(loadAssets);
  final ios = TargetPlatformVariant.only(TargetPlatform.iOS);
  for (final dark in [false, true]) {
    testWidgets(
      'Activation restores status bar contrast after the launch cover (dark=$dark)',
      (t) async {
        configure(
          t,
          displays[3],
          dark: dark,
          scale: 1.3,
          reduce: false,
          bold: false,
          index: 3,
        );
        final bridge = FakeLicenseBridge()
          ..pending = Completer<LicenseAccess>();
        final c = EditorController(FakeMediaBridge());
        addTearDown(c.dispose);
        await t.pumpWidget(
          MetadataEditorApp(
            controller: c,
            applicationBuilder: (_, child) =>
                ZlarpLicenseGate(bridge: bridge, child: child!),
          ),
        );
        await t.pump(const Duration(milliseconds: 32));
        Brightness? top() => t.binding.renderViews.single.debugLayer
            ?.find<SystemUiOverlayStyle>(
              Offset(t.view.physicalSize.width / 2, 4),
            )
            ?.statusBarBrightness;
        expect(top(), Brightness.dark);
        bridge.pending!.complete(bridge.access);
        await t.pumpAndSettle();
        expect(find.text('Activate Metadata Editor'), findsOneWidget);
        expect(top(), dark ? Brightness.dark : Brightness.light);
        await t.tap(find.byType(TextField).first);
        await t.pumpAndSettle();
        expect(top(), dark ? Brightness.dark : Brightness.light);
      },
      variant: ios,
    );
  }
  for (final dark in [false, true]) {
    testWidgets(
      'Submit, retry and first project load keep the visible activation palette (dark=$dark)',
      (t) async {
        configure(
          t,
          displays[3],
          dark: dark,
          scale: 1.1,
          reduce: false,
          bold: false,
          index: 3,
        );
        final lab = _Slow();
        final bridge = FakeLicenseBridge();
        final c = EditorController(lab);
        addTearDown(c.dispose);
        final key = GlobalKey();
        final palette = dark ? 'dark' : 'light';
        Future<void> snap(String stage) async {
          if (capture) await frame(t, key, '$palette-$stage', folder: 'submit');
        }

        final panels = <Color>[], tops = <Brightness?>[];
        void observe() {
          final layer = find
              .descendant(
                of: find.byType(LaunchCover),
                matching: find.byType(ColoredBox),
              )
              .first;
          panels.add(t.widget<ColoredBox>(layer).color);
          tops.add(
            t.binding.renderViews.single.debugLayer
                ?.find<SystemUiOverlayStyle>(
                  Offset(t.view.physicalSize.width / 2, 4),
                )
                ?.statusBarBrightness,
          );
          expect(find.byType(TextField), findsNothing);
        }

        await t.pumpWidget(
          RepaintBoundary(
            key: key,
            child: MetadataEditorApp(
              controller: c,
              applicationBuilder: (_, child) =>
                  ZlarpLicenseGate(bridge: bridge, child: child!),
            ),
          ),
        );
        await t.pumpAndSettle();
        await snap('a-activate');
        Future<Offset> submit(String stage) async {
          final field = find.byType(TextField).first;
          await t.enterText(field, 'sample');
          bridge.pending = Completer<LicenseAccess>();
          t.view.viewInsets = const FakeViewPadding(bottom: 292);
          await t.pump();
          await t.testTextInput.receiveAction(TextInputAction.done);
          await t.pump();
          await t.pump(const Duration(milliseconds: 100));
          observe();
          final position = t.getCenter(find.byType(MetadataMark));
          await snap(stage);
          t.view.resetViewInsets();
          await t.pump();
          await t.pump(const Duration(milliseconds: 166));
          return position;
        }

        final withKeyboard = await submit('b-check');
        final withoutKeyboard = t.getCenter(find.byType(MetadataMark));
        await snap('c-hidden');
        bridge.pending!.complete(
          const LicenseAccess(allowed: false, reason: 'invalid_key'),
        );
        await t.pumpAndSettle();
        await submit('d-retry');
        bridge.pending!.complete(active());
        await t.pump();
        await t.pump();
        await t.pump(const Duration(milliseconds: 70));
        observe();
        await snap('e-opening');
        lab.read.complete();
        lab.engine.complete();
        await t.pumpAndSettle();
        expect(find.text('Select photos or videos'), findsOneWidget);
        await snap('f-ready');
        await t.pumpWidget(const SizedBox());
        expect(tops, everyElement(dark ? Brightness.dark : Brightness.light));
        expect(
          panels,
          everyElement((dark ? AppTheme.dark : AppTheme.light).background),
        );
        expect(withKeyboard, withoutKeyboard);
      },
      variant: ios,
    );
  }

  for (final (index, scale) in [(0, 2.0), (1, 1.0), (3, 1.7), (8, 2.0)]) {
    testWidgets(
      'Diagnostics protects the error label and copy action at ${displays[index].$1} x $scale',
      (t) async {
        configure(
          t,
          displays[index],
          dark: index.isOdd,
          scale: scale,
          reduce: true,
          bold: true,
          index: index,
        );
        final c = EditorController(FakeMediaBridge());
        addTearDown(c.dispose);
        await c.initialize();
        c.recordError('Integrity verification mismatch');
        c.dismissMessage();
        final key = GlobalKey();
        await t.pumpWidget(
          RepaintBoundary(
            key: key,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: AppTheme.lightTheme(),
              darkTheme: AppTheme.darkTheme(),
              home: DiagnosticsSettingsPage(controller: c),
            ),
          ),
        );
        await t.pumpAndSettle();
        final action = find.widgetWithText(TextButton, 'Copy error');
        await Scrollable.ensureVisible(t.element(action), alignment: .6);
        await t.pumpAndSettle();
        final error = t.takeException();
        if (capture) {
          await frame(
            t,
            key,
            'error-${displays[index].$1}',
            folder: 'diagnostics',
          );
        }
        final title = t.getRect(find.text('Recent errors'));
        final copy = t.getRect(action);
        expect(copy.right, lessThanOrEqualTo(displays[index].$1 - 24));
        expect(title.width, greaterThanOrEqualTo(70 * scale));
        expect(copy.overlaps(title), isFalse);
        expect(error, isNull);
        expect(action.hitTestable(), findsOneWidget);
      },
      variant: ios,
    );
  }

  for (final (index, scale) in [
    (1, 1.0),
    (0, 1.0),
    (3, 1.0),
    (0, 2.0),
    (8, 1.7),
  ]) {
    final width = displays[index].$1;
    for (final dark in [false, true]) {
      final prefix = '$width-$scale-${dark ? "night" : "day"}';
      testWidgets(
        'Appearance settings align and announce switches on $prefix',
        (t) async {
          configure(
            t,
            displays[index],
            dark: dark,
            scale: scale,
            reduce: scale > 1,
            bold: scale > 1,
            index: index,
          );
          final c = EditorController(FakeMediaBridge());
          addTearDown(c.dispose);
          final key = GlobalKey();
          Future<void> snap(String name) async {
            if (capture) {
              await frame(t, key, '$prefix-$name', folder: 'appearance');
            }
          }

          await t.pumpWidget(
            RepaintBoundary(
              key: key,
              child: MetadataEditorApp(controller: c),
            ),
          );
          await t.pumpAndSettle();
          await press(t, 'openSettings');
          final row = find.byKey(const Key('appearanceRow'));
          if (row.evaluate().isEmpty) {
            await t.scrollUntilVisible(
              row,
              120,
              scrollable: find.byType(Scrollable).last,
            );
          }
          await Scrollable.ensureVisible(t.element(row), alignment: .4);
          await t.pumpAndSettle();
          await snap('main');
          final appearanceBox = t.getRect(row);
          final detail = t.getRect(
            find.descendant(of: row, matching: find.text('System')),
          );
          await press(t, 'appearanceRow');
          await snap('mode');
          final selected = find.byKey(const Key('appearance_system'));
          final selectedMark = find.descendant(
            of: selected,
            matching: find.byIcon(Icons.check_rounded),
          );
          final distance =
              t.getRect(selected).right - t.getCenter(selectedMark).dx;
          await press(t, 'appearance_dark');
          expect(c.appearance, 'dark');
          await press(t, 'appearance_light');
          expect(c.appearance, 'light');
          await press(t, 'appearance_system');
          expect(c.appearance, 'system');
          final toggle = find.byKey(const Key('haptics'));
          if (toggle.evaluate().isEmpty) {
            await t.scrollUntilVisible(
              toggle,
              112,
              scrollable: find.byType(Scrollable).last,
            );
            await t.pumpAndSettle();
          }
          await Scrollable.ensureVisible(t.element(toggle), alignment: .5);
          await t.pumpAndSettle();
          await snap('switches');
          expect(t.takeException(), isNull);
          expect(distance, lessThan(48), reason: 'check belongs to its choice');
          if (scale == 1 && width >= 375) {
            expect(
              appearanceBox.right - detail.right,
              lessThan(66),
              reason: 'current appearance on the right',
            );
            expect(
              t.getCenter(toggle).dx,
              greaterThan(width * .67),
              reason: 'toggle in the trailing column',
            );
          }
          final tile = find.ancestor(
            of: toggle,
            matching: find.byType(SettingsItem),
          );
          expect(t.getSize(tile).height, greaterThanOrEqualTo(44));
          final previous = c.preferences.haptics;
          void named(bool expected) {
            final target = find.bySemanticsLabel(RegExp('Haptics'));
            expect(target, findsOneWidget);
            expect(
              t.getSemantics(target),
              isSemantics(
                label: 'Haptics\nLight feedback when processing finishes.',
                hasTapAction: true,
                hasToggledState: true,
                isToggled: expected,
              ),
            );
          }

          named(previous);
          await t.tap(find.text("Haptics"));
          await t.pumpAndSettle();
          expect(c.preferences.haptics, !previous);
          named(!previous);
          await t.tap(toggle);
          await t.pumpAndSettle();
          expect(c.preferences.haptics, previous);
          await expectLater(t, meetsGuideline(labeledTapTargetGuideline));
          await press(t, 'settingsDestinationBack');
          await press(t, 'settingsBackButton');
          expect(find.byKey(const Key('openSettings')), findsOneWidget);
        },
        variant: ios,
      );
    }
  }
  testWidgets(
    'Cold launch and inactive switcher never flash a white or empty screen before a stored dark preference',
    (t) async {
      configure(
        t,
        displays[1],
        dark: false,
        scale: 1,
        reduce: false,
        bold: false,
        index: 1,
      );
      final lab = _Slow()
        ..editorState = {'schemaVersion': 1, 'appearance': 'dark'};
      final bridge = FakeLicenseBridge()..pending = Completer<LicenseAccess>();
      final c = EditorController(lab);
      addTearDown(c.dispose);
      final key = GlobalKey();
      Future<void> snap(String name) async {
        if (capture) await frame(t, key, name, folder: 'cold');
      }

      await t.pumpWidget(
        RepaintBoundary(
          key: key,
          child: MetadataEditorApp(
            controller: c,
            applicationBuilder: (_, child) =>
                ZlarpLicenseGate(bridge: bridge, child: child!),
          ),
        ),
      );
      await t.pump(const Duration(milliseconds: 30));
      await snap('a-check');
      final darkGate = find.byType(MetadataMark).evaluate().isNotEmpty;
      bridge.pending!.complete(active());
      await t.pump();
      await t.pump();
      await t.pump(const Duration(milliseconds: 45));
      await snap('b-prefs');
      final before = find.byType(LaunchCover).evaluate().isNotEmpty;
      lab.read.complete();
      await t.pump();
      await t.pump(const Duration(milliseconds: 16));
      await snap('c-open');
      final after = Theme.of(t.element(find.byKey(const Key('homeGlow'))))
          .brightness;
      lab.engine.complete();
      await t.pumpAndSettle();
      await snap('d-ready');
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await t.pump();
      expect(find.text('Select photos or videos'), findsNothing);
      await snap('e-covered');
      final covered = find.byType(MetadataMark).evaluate().isNotEmpty;
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpAndSettle();
      await snap('f-resumed');
      expect(find.text('Select photos or videos'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      expect(
        [darkGate, before, after, covered],
        [true, true, Brightness.dark, true],
      );
    },
    variant: ios,
  );
}
