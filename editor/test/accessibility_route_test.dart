// Dart · accessibility_route_test.dart · Native-style scroll actions and labels.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/editor_app.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/license_gate.dart';

import 'fake_media_bridge.dart';
import 'license_gate_test.dart' show FakeLicenseBridge, active;
import 'qa/matrix.dart' show configure, displays, frame, press;
import 'qa/visual_windows.dart' show prepareEditorAssets;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  final render =
      Platform.isWindows &&
      Platform.environment.containsKey('EDITOR_QA_OUTPUT');
  for (final (index, scale) in [(1, 1.6), (0, 2.0), (3, 1.0), (8, 1.9)]) {
    testWidgets(
      'Named scroll regions, discoverable controls and focus at ${displays[index].$1}',
      (t) async {
        final w = displays[index].$1;
        final key = GlobalKey();
        final bridge = FakeLicenseBridge();
        final controller = EditorController(FakeMediaBridge());
        addTearDown(controller.dispose);
        configure(
          t,
          displays[index],
          dark: index == 1 || index == 8,
          scale: scale,
          reduce: false,
          bold: index == 0,
          index: index,
        );
        final failures = <String>[];
        Future<void> inspect(String stage) async {
          if (render) await frame(t, key, '$w-$stage', folder: 'access');
          final root = t
              .binding
              .renderViews
              .single
              .owner!
              .semanticsOwner!
              .rootSemanticsNode!;
          var scrolls = 0;
          final region = switch (stage) {
            'activation' => 'License options',
            'sources' => 'Import options',
            'settings' => 'App settings',
            'options' => 'Editing & saving options',
            _ => throw StateError(stage),
          };
          var found = false;
          void visit(SemanticsNode node, bool named) {
            final info = node.getSemanticsData();
            if (info.role == SemanticsRole.region && info.label == region) {
              named = true;
              found = true;
            }
            if (info.hasAction(SemanticsAction.scrollDown) ||
                info.hasAction(SemanticsAction.scrollUp)) {
              scrolls++;
              if (!named && info.label.trim().isEmpty) {
                failures.add('$stage missing named region for scroll action');
              }
            }
            node.visitChildren((child) {
              visit(child, named);
              return true;
            });
          }

          visit(root, false);
          if (!found) failures.add('$stage missing $region');
          if (index == 0 && scrolls == 0) failures.add('$stage lost scrolling');
          await expectLater(t, meetsGuideline(labeledTapTargetGuideline));
          expect(t.takeException(), isNull);
        }

        await t.pumpWidget(
          RepaintBoundary(
            key: key,
            child: MetadataEditorApp(
              controller: controller,
              applicationBuilder: (_, child) =>
                  ZlarpLicenseGate(bridge: bridge, child: child!),
            ),
          ),
        );
        await t.pumpAndSettle();
        await inspect('activation');
        final button = find.byKey(const Key('activationChecks'));
        final size = t.getRect(button);
        final top = t.getTopLeft(find.byType(Scaffold).last).dy;
        final height = displays[index].$2 - displays[index].$5;
        final visible = size.intersect(
          Rect.fromLTRB(0, top, w.toDouble(), height.toDouble()),
        );
        if (index == 1 && visible.height < 44) {
          failures.add(
            'SE Diagnostics visible ${visible.height} of ${size.height}',
          );
        }
        await Scrollable.ensureVisible(t.element(button), alignment: .5);
        await t.pumpAndSettle();
        expect(t.getSize(button).shortestSide, greaterThanOrEqualTo(44));
        expect(button.hitTestable(), findsOneWidget);
        await t.enterText(find.byType(TextField), 'sample');
        await t.pumpAndSettle();
        bridge.access = active();
        await t.testTextInput.receiveAction(TextInputAction.done);
        await t.pumpAndSettle();
        expect(find.byKey(const Key('openSettings')), findsOneWidget);
        await press(t, 'selectMedia');
        await inspect('sources');
        final cancel = find.text('Cancel');
        await Scrollable.ensureVisible(t.element(cancel), alignment: .5);
        await t.pumpAndSettle();
        await t.tap(cancel);
        await t.pumpAndSettle();
        await press(t, 'openSettings');
        await inspect('settings');
        final pref = find.text('Editing & saving');
        if (pref.evaluate().isEmpty) {
          await t.scrollUntilVisible(
            pref,
            160,
            scrollable: find.byType(Scrollable).last,
            maxScrolls: 14,
          );
        }
        await Scrollable.ensureVisible(t.element(pref), alignment: .5);
        await t.pumpAndSettle();
        await t.tap(pref);
        await t.pumpAndSettle();
        await inspect('options');
        await t.pumpWidget(const SizedBox());
        expect(failures, isEmpty);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }
}
