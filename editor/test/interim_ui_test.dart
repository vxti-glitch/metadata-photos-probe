// Dart · interim_ui_test.dart · Flutter iOS · state during delayed activation and phone matching
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/editor_app.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/license_gate.dart';

import 'fake_media_bridge.dart';
import 'license_gate_test.dart' show FakeLicenseBridge, active;
import 'qa/matrix.dart' show frame, configure, displays;
import 'qa/visual_windows.dart' show prepareEditorAssets;
import 'workspace_recovery_test.dart' as lab;

class _SlowPhone extends FakeMediaBridge {
  final wait = Completer<void>();
  @override
  Future<Map<String, String>?> getHostDevice() async {
    await wait.future;
    return super.getHostDevice();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final render =
      Platform.isWindows &&
      Platform.environment.containsKey('EDITOR_QA_OUTPUT');
  setUpAll(prepareEditorAssets);
  for (final i in [1, 8]) {
    testWidgets(
      'Activation uses the same cover as initialization on device $i',
      (t) async {
        configure(
          t,
          displays[i],
          dark: i == 8,
          scale: 1,
          reduce: false,
          bold: false,
          index: i,
        );
        final api = FakeLicenseBridge();
        final controller = EditorController(FakeMediaBridge());
        addTearDown(controller.dispose);
        final key = GlobalKey();
        await t.pumpWidget(
          RepaintBoundary(
            key: key,
            child: MetadataEditorApp(
              controller: controller,
              applicationBuilder: (_, child) =>
                  ZlarpLicenseGate(bridge: api, child: child!),
            ),
          ),
        );
        await t.pumpAndSettle();
        api.pending = Completer<LicenseAccess>();
        await t.enterText(find.byType(TextField), 'sample');
        await t.tap(find.text('Activate / retry'));
        await t.pump();
        await t.pump(const Duration(milliseconds: 150));
        if (render) await frame(t, key, '$i-working', folder: 'transitions');
        final waiting = find.byType(LaunchCover).evaluate().length;
        expect(find.byType(TextField), findsNothing);
        expect(find.text('Select photos or videos'), findsNothing);
        api.pending!.complete(active());
        await t.pumpAndSettle();
        expect(find.text('Select photos or videos'), findsOneWidget);
        await t.pumpWidget(const SizedBox());
        expect(waiting, 1);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
    testWidgets(
      'Camera controls avoid stale values before a device match on device $i',
      (t) async {
        configure(
          t,
          displays[i],
          dark: i == 8,
          scale: 1,
          reduce: false,
          bold: false,
          index: i,
        );
        final bridge = _SlowPhone()..batchImportResult = [lab.source(1)];
        final c = EditorController(bridge);
        addTearDown(c.dispose);
        final key = GlobalKey();
        await t.pumpWidget(
          RepaintBoundary(
            key: key,
            child: MetadataEditorApp(controller: c),
          ),
        );
        await t.pumpAndSettle();
        await t.tap(find.byKey(const Key('browseFiles')));
        for (var n = 0; n < 12; n++) {
          await t.pump(const Duration(milliseconds: 40));
        }
        expect(find.text('Checking supported fields…'), findsOneWidget);
        if (render) await frame(t, key, '$i-pending', folder: 'transitions');
        final choices = find.textContaining('Choose a model').evaluate().length;
        final action = find.text('Edit settings').evaluate().length;
        bridge.wait.complete();
        await t.pumpAndSettle();
        if (render) await frame(t, key, '$i-matched', folder: 'transitions');
        expect(find.text('Auto-matched'), findsOneWidget);
        expect(find.textContaining('iPhone 15 Pro Max'), findsOneWidget);
        expect(find.text('Main Camera'), findsOneWidget);
        expect([choices, action], [0, 0]);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }
}
