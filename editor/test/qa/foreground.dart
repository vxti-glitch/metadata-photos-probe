// Dart · foreground.dart · Flutter test runner for the iOS activation screen
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/license_gate.dart';

import '../license_gate_test.dart' show FakeLicenseBridge, active;
import 'visual_windows.dart' show loadAssets;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final dark in [true, false]) {
    for (final (size, padding, scale) in [
      (const Size(375, 667), const FakeViewPadding(top: 20), 1.0),
      (const Size(375, 667), const FakeViewPadding(top: 20), 2.0),
      (const Size(393, 852), const FakeViewPadding(top: 54, bottom: 28), 1.0),
    ]) {
      testWidgets('Installation help at $size, scale $scale, dark $dark', (
        tester,
      ) async {
        await tester.runAsync(loadAssets);
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        tester.view.padding = padding;
        tester.view.viewPadding = padding;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetViewPadding);
        addTearDown(tester.view.resetPadding);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final bridge = FakeLicenseBridge();
        Future<void> launch() async {
          await tester.pumpWidget(
            MaterialApp(
              theme: dark ? AppTheme.darkTheme() : AppTheme.lightTheme(),
              builder: (context, child) =>
                  ZlarpLicenseGate(bridge: bridge, child: child!),
              home: const Scaffold(body: Text('Protected editor')),
            ),
          );
          await tester.pumpAndSettle();
        }

        final help = find.text('Installation help');
        final link = find.text('Open Zlarp updates');
        final form = find.text('Activate Metadata Editor');
        final hidden = find.text('Protected editor', skipOffstage: false);
        Future<void> phase(AppLifecycleState state) async {
          tester.binding.handleAppLifecycleStateChanged(state);
          await tester.pump();
          expect(hidden, findsNothing);
        }

        Future<void> background() async {
          for (final s in [
            AppLifecycleState.inactive,
            AppLifecycleState.hidden,
            AppLifecycleState.paused,
          ]) {
            await phase(s);
            expect(form, findsNothing);
            expect(link, findsNothing);
          }
        }

        Future<void> foreground() async {
          for (final s in [
            AppLifecycleState.hidden,
            AppLifecycleState.inactive,
            AppLifecycleState.resumed,
          ]) {
            await phase(s);
          }
        }

        await launch();
        expect(form, findsOneWidget);
        expect(link, findsNothing);
        expect(hidden, findsNothing);
        await tester.ensureVisible(help);
        await tester.pumpAndSettle();
        await tester.tap(help);
        await tester.pumpAndSettle();
        expect(link, findsOneWidget);
        for (var i = 1; i <= 3; i++) {
          await background();
          await foreground();
          await tester.pumpAndSettle();
          expect(bridge.refreshes, i + 1);
          expect(form, findsOneWidget);
          expect(link, findsOneWidget);
          expect(bridge.submittedKey, isNull);
        }
        // An interrupted refresh must never open the editor from a stale reply.
        await background();
        final stale = Completer<LicenseAccess>();
        bridge.pending = stale;
        await foreground();
        expect(form, findsNothing);
        expect(bridge.refreshes, 5);
        await background();
        bridge.pending = null;
        stale.complete(active());
        await tester.pump();
        expect(hidden, findsNothing);
        await foreground();
        await tester.pumpAndSettle();
        expect(bridge.refreshes, 6);
        expect(hidden, findsNothing);
        expect(link, findsOneWidget);
        expect(form, findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
        await launch();
        expect(bridge.refreshes, 7);
        expect(form, findsOneWidget);
        expect(link, findsNothing);
        expect(hidden, findsNothing);
        expect(find.text('Contact support'), findsOneWidget);
        expect(bridge.submittedKey, isNull);
        expect(tester.takeException(), isNull);
      });
    }
  }
}
