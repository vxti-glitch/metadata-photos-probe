// Dart · accessibility_route_test.dart · Native-style scroll actions and labels.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/editor_app.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/preferences_screen.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/license_gate.dart';

import 'fake_media_bridge.dart';
import 'license_gate_test.dart' show FakeLicenseBridge, active;
import 'qa/matrix.dart' show configure, displays, frame, press;
import 'qa/visual_windows.dart' show prepareEditorAssets;

class _SlowPreferences extends FakeMediaBridge {
  Completer<void>? write;
  @override
  Future<void> saveEditorState(Map<String, Object?> state) async {
    if (write != null) await write!.future;
    await super.saveEditorState(state);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  final render =
      Platform.isWindows &&
      Platform.environment.containsKey('EDITOR_QA_OUTPUT');
  for (final i in [1, 3]) {
    testWidgets(
      'Saving preferences does not move controls at ${displays[i].$1}',
      (t) async {
        final key = GlobalKey();
        final bridge = _SlowPreferences();
        final c = EditorController(bridge);
        addTearDown(c.dispose);
        await c.initialize();
        configure(
          t,
          displays[i],
          dark: i == 1,
          scale: i == 1 ? 1.6 : 1,
          reduce: false,
          bold: false,
          index: i,
        );
        await t.pumpWidget(
          RepaintBoundary(
            key: key,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: i == 1 ? AppTheme.darkTheme() : AppTheme.lightTheme(),
              home: EditorDefaults(controller: c),
            ),
          ),
        );
        await t.pumpAndSettle();
        final toggle = find.byKey(const Key('toggle_useLastRanges'));
        await Scrollable.ensureVisible(t.element(toggle), alignment: .5);
        await t.pumpAndSettle();
        Future<void> capture(String name) async {
          if (render) {
            await frame(t, key, '${displays[i].$1}-$name', folder: 'save');
          }
        }

        await capture('1-before');
        final before = t.getRect(toggle);
        final pending = Completer<void>();
        bridge.write = pending;
        await t.tap(toggle);
        await t.pump();
        await t.pump(const Duration(milliseconds: 400));
        expect(c.operation, EditorOperation.preferences);
        expect(t.widget<Switch>(toggle).onChanged, isNull);
        await capture('2-saving');
        final during = t.getRect(toggle);
        final progress = find
            .bySemanticsLabel('Saving preferences…')
            .evaluate()
            .isNotEmpty;
        pending.complete();
        await t.pumpAndSettle();
        await capture('3-after');
        expect(c.busy, isFalse);
        expect(c.preferences.useLastRanges, isTrue);
        expect(t.getRect(toggle), before);
        expect(
          progress,
          isTrue,
          reason: 'Save feedback missing for assistive technology',
        );
        expect(
          during,
          before,
          reason: 'A temporary status should not shift any setting or change scroll position.',
        );
        expect(t.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }
  for (final (index, scale) in [
    (1, 1.6),
    (0, 2.0),
    (3, 1.0),
    (8, 1.9),
    (2, 3.2),
  ]) {
    testWidgets(
      'Named scroll regions, discoverable controls and focus at ${displays[index].$1} scale $scale',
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
          if (render) await frame(t, key, '$w-$scale-$stage', folder: 'access');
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
        void checkTitle(String title) {
          final p = t.renderObject<RenderParagraph>(find.text(title));
          final index = title.indexOf('Metadata');
          final boxes = p.getBoxesForSelection(
            TextSelection(baseOffset: index, extentOffset: index + 8),
          );
          if (boxes.map((b) => b.top).toSet().length != 1) {
            failures.add('Brand name wraps inside a word: $title');
          }
        }

        checkTitle('Activate Metadata Editor');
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
        var checked = 0;
        for (final id in [
          'licenseRow',
          'appearanceRow',
          'savedPresetsRow',
          'errorGuideRow',
        ]) {
          final row = find.byKey(Key(id));
          if (row.evaluate().isEmpty || row.hitTestable().evaluate().isEmpty) {
            continue;
          }
          checked++;
          final semantics = t.getSemantics(row).getSemanticsData();
          if (!semantics.flagsCollection.isButton ||
              !semantics.hasAction(SemanticsAction.tap)) {
            failures.add('$id missing button semantics');
          }
          if (t.getSize(row).shortestSide < 44) {
            failures.add('$id below target size');
          }
        }
        if (scale == 1.0) expect(checked, 4);
        await expectLater(t, meetsGuideline(iOSTapTargetGuideline));
        checkTitle('Metadata Editor');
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
