// Dart · save_selection_test.dart · Flutter · changing a handoff after per-output consent
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/components/controls.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/workspace/delivery.dart';
import 'package:metadata_editor/workspace/save_screen.dart';

import 'delivery_test.dart' show DeliveryLab;
import 'fake_media_bridge.dart';
import 'qa/filename_layout.dart';
import 'qa/matrix.dart' show configure, displays, frame, press;
import 'qa/visual_windows.dart' show prepareEditorAssets;
import 'workspace_recovery_test.dart' show idFor;

final normal = fixture(
  status: IntegrityStatus.verified,
  outputDisplayName: 'Studio.HEIC',
);
final limited = fixture(
  id: idFor(10),
  processingId: nextOutputId,
  kind: MediaKind.mov,
  status: IntegrityStatus.incomplete,
  outputDisplayName: 'Portrait.MOV',
);
final stamp = DateTime.utc(2026);

Future<(EditorController, GlobalKey)> mount(
  WidgetTester t,
  DeliveryLab api, {
  int index = 3,
  bool confirm = false,
  Destination? start,
}) async {
  configure(
    t,
    displays[index],
    dark: index.isEven,
    scale: index == 0 ? 1.5 : 1,
    reduce: index == 0,
    bold: index == 0,
    index: index,
  );
  final c = EditorController(api);
  addTearDown(c.dispose);
  await c.initialize();
  if (confirm) await c.changePreference('confirmSave', true);
  final key = GlobalKey();
  await t.pumpWidget(
    RepaintBoundary(
      key: key,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: index.isEven ? AppTheme.darkTheme() : AppTheme.lightTheme(),
        home: start != null
            ? SaveScreen(controller: c, copies: c.sessions, start: start)
            : Scaffold(
                body: Center(
                  child: SaveOptions(controller: c, items: c.sessions),
                ),
              ),
      ),
    ),
  );
  await t.pumpAndSettle();
  if (start == null) await press(t, 'saveOptions');
  return (c, key);
}

Future<void> capture(WidgetTester t, GlobalKey key, String name) async {
  if (Platform.isWindows &&
      Platform.environment.containsKey('EDITOR_QA_OUTPUT')) {
    await frame(t, key, name, folder: 'handoffs');
  }
}

Future<void> reach(WidgetTester t, Finder target, {bool up = false}) async {
  if (target.evaluate().isEmpty) {
    await t.scrollUntilVisible(
      target,
      up ? -124 : 124,
      scrollable: find
          .descendant(
            of: find.byType(ListView),
            matching: find.byType(Scrollable),
          )
          .first,
      maxScrolls: 28,
    );
  }
  await Scrollable.ensureVisible(t.element(target), alignment: .5);
  await t.pumpAndSettle();
  expect(target.hitTestable(), findsOneWidget);
}

Future<void> textAction(WidgetTester t, String name, {bool up = false}) async {
  final f = find.text(name);
  await reach(t, f, up: up);
  await t.tap(f);
  await t.pumpAndSettle();
}

Finder get accept => find.byKey(const Key('acceptOutput_$nextOutputId'));
MainAction button(WidgetTester t) =>
    t.widget<MainAction>(find.byKey(const Key('deliverSelection')));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  for (final index in [3, 0, 10]) {
    testWidgets(
      'Retrying only failures clears consent on omitted results · $index',
      (t) async {
        final b = DeliveryLab()
          ..sessions = [normal, limited]
          ..results.addAll([
            SaveReceipt(outputId, Destination.files, SaveOutcome.failed, stamp),
            SaveReceipt(
              nextOutputId,
              Destination.share,
              SaveOutcome.handedOff,
              stamp,
            ),
          ]);
        final (_, key) = await mount(t, b, index: index);
        expect(button(t).onPressed, isNull);
        await reach(t, accept);
        await press(t, 'acceptOutput_$nextOutputId');
        expect(button(t).onPressed, isNotNull);
        await textAction(t, 'Select failed saves', up: true);
        expect(button(t).onPressed, isNotNull);
        await textAction(t, 'Select all', up: true);
        await reach(t, accept);
        await capture(t, key, 'reselected-$index');
        expect(t.widget<CheckboxListTile>(accept).value, isFalse);
        expect(button(t).onPressed, isNull);
        expect(b.requested, isEmpty);
        await press(t, 'acceptOutput_$nextOutputId');
        await press(t, 'acceptOutput_$nextOutputId');
        expect(button(t).onPressed, isNull);
        await press(t, 'chooseOutput_$nextOutputId');
        expect(button(t).onPressed, isNotNull);
        await press(t, 'chooseOutput_$nextOutputId');
        expect(button(t).onPressed, isNull);
        await textAction(t, 'Clear selection', up: true);
        expect(button(t).onPressed, isNull);
        await textAction(t, 'Select all');
        expect(button(t).onPressed, isNull);
        expect(t.takeException(), isNull);
      },
    );
  }
  for (final d in Destination.values) {
    testWidgets(
      'Check later, mark missing and cancel an explicit retry · ${d.name}',
      (t) async {
        final b = DeliveryLab()
          ..sessions = [normal]
          ..results.add(SaveReceipt(outputId, d, SaveOutcome.pending, stamp));
        final (c, key) = await mount(t, b, confirm: true, start: d);
        final action = 'resolve_${outputId}_${d.name}';
        await reach(t, find.byKey(Key(action)));
        await press(t, action);
        await capture(t, key, 'check-${d.name}');
        await t.tap(find.text('Check later'));
        await t.pumpAndSettle();
        expect(c.unconfirmedSaves, hasLength(1));
        await press(t, action);
        await press(t, 'saveMissing');
        expect(c.receipts.single.outcome, SaveOutcome.missing);
        expect(c.unconfirmedSaves, isEmpty);
        expect(b.requested, isEmpty);
        await press(t, 'deliverSelection');
        expect(find.byKey(const Key('confirmDelivery')), findsOneWidget);
        await capture(t, key, 'retry-${d.name}');
        await t.tap(find.text('Cancel'));
        await t.pumpAndSettle();
        expect(b.requested, isEmpty);
        expect(c.receipts.single.outcome, SaveOutcome.missing);
        await press(t, 'deliverSelection');
        await press(t, 'confirmDelivery');
        final destination = d == Destination.automatic ? Destination.files : d;
        expect(b.requested, [destination]);
        expect(
          c.receipts
              .where((r) => r.destination == destination)
              .single
              .outcome
              .completed,
          isTrue,
        );
        expect(c.error, isNull);
        expect(t.takeException(), isNull);
      },
    );
  }
  testWidgets(
    'Cancel during delivery keeps controls locked until the journal is available',
    (t) async {
      final b = DeliveryLab()
        ..sessions = [normal]
        ..waiting = Completer<void>()
        ..cancelNext = true;
      final (c, k) = await mount(t, b);
      await t.tap(find.byKey(const Key('deliverSelection')));
      await t.pump(const Duration(milliseconds: 100));
      expect(b.requested, [Destination.files]);
      expect(button(t).onPressed, isNull);
      await capture(t, k, 'busy');
      await t.tap(find.text('Cancel'));
      await t.pump(const Duration(milliseconds: 160));
      expect(b.cancels, 1);
      expect(button(t).onPressed, isNull);
      b.waiting!.complete();
      await t.pumpAndSettle();
      expect(c.busy, isFalse);
      expect(b.requested, hasLength(1));
      expect(c.receipts.single.outcome, SaveOutcome.canceled);
      expect(c.unconfirmedSaves, isEmpty);
      await capture(t, k, 'stopped');
      b.cancelNext = false;
      await press(t, 'deliverSelection');
      expect(c.receipts.single.outcome, SaveOutcome.saved);
      expect(c.notice, contains('saved'));
      expect(t.takeException(), isNull);
    },
  );
  testWidgets('Keep the file type visible in the save picker', (t) async {
    const name = 'Preview_0142.HEIC';
    final api = DeliveryLab()
      ..sessions = [
        fixture(status: IntegrityStatus.verified, outputDisplayName: name),
      ];
    final (_, key) = await mount(t, api, index: 0, start: Destination.files);
    await reach(t, find.byKey(const Key('chooseOutput_$outputId')));
    await capture(t, key, 'filename-save');
    checkExtension(t, name);
    expect(api.requested, isEmpty);
  });
}
