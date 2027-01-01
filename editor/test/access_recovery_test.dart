// Dart · access_recovery_test.dart · Flutter · license UI and structured channel data
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/license_gate.dart';

import 'license_gate_test.dart' show FakeLicenseBridge, active;
import 'qa/matrix.dart' show frame;
import 'qa/visual_windows.dart' show prepareEditorAssets;

const _license = MethodChannel('com.vxtiglitch.metadataeditor/license_v1');
const _media = MethodChannel('com.vxtiglitch.metadataeditor/media_v1');
final _shots =
    Platform.isWindows && Platform.environment.containsKey('EDITOR_QA_OUTPUT');

void main() {
  setUpAll(prepareEditorAssets);
  late FakeLicenseBridge bridge;
  late GlobalKey root;
  final requests = <MethodCall>[];
  final copies = <String>[];
  var mailFails = false;
  var copyFails = false;
  var updateFails = false;
  Completer<void>? copyHold;
  Future<void> start(
    WidgetTester t,
    String reason, {
    bool dark = false,
    bool stored = true,
  }) async {
    root = GlobalKey();
    requests.clear();
    copies.clear();
    mailFails = false;
    updateFails = false;
    copyFails = false;
    copyHold = null;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_media, (call) async {
      requests.add(call);
      if (call.method == 'openSupportEmail') {
        if (mailFails) throw PlatformException(code: 'mail');
        return null;
      }
      if (call.method == 'workspace.openUpdate') {
        return {
          'version': 2,
          'result': {'opened': !updateFails},
        };
      }
      throw StateError('Unexpected media invocation');
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copies.add(call.arguments['text'] as String);
        if (copyHold != null) await copyHold!.future;
        if (copyFails) throw PlatformException(code: 'clipboard_unavailable');
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      messenger.setMockMethodCallHandler(_media, null);
    });
    bridge = FakeLicenseBridge()
      ..access = LicenseAccess(
        allowed: false,
        reason: reason,
        hasStoredKey: stored,
      );
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = dark ? const Size(390, 844) : const Size(320, 568);
    addTearDown(t.view.reset);
    await t.pumpWidget(
      RepaintBoundary(
        key: root,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dark ? AppTheme.darkTheme() : AppTheme.lightTheme(),
          builder: (ctx, child) => MediaQuery(
            data: MediaQuery.of(ctx)
                .copyWith(textScaler: TextScaler.linear(dark ? 1 : 1.35)),
            child: ZlarpLicenseGate(bridge: bridge, child: child!),
          ),
          home: const Scaffold(body: Text('Workspace')),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('Workspace'), findsNothing);
  }

  Future<void> see(WidgetTester t, Finder f) async {
    expect(f, findsOneWidget);
    await Scrollable.ensureVisible(t.element(f), alignment: .5);
    await t.pumpAndSettle();
    expect(f.hitTestable(), findsOneWidget);
  }

  Future<void> touch(WidgetTester t, String label) async {
    final f = find.text(label);
    await see(t, f);
    await t.tap(f);
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  }

  Future<void> shot(WidgetTester t, String label) async {
    if (_shots) await frame(t, root, label, folder: 'activation-help');
  }

  for (final dark in [false, true]) {
    final mode = dark ? 'dark' : 'light';
    testWidgets(
      'A fresh activation prompts for a missing key and clears advice while typing $mode',
      (t) async {
        await start(t, 'activation_required', stored: false, dark: dark);
        await touch(t, 'Activate / retry');
        await see(t, find.byType(TextField));
        await shot(t, '$mode-blank');
        expect(bridge.refreshes, 1);
        expect(
          find.textContaining('Enter your key to activate'),
          findsOneWidget,
        );
        await t.enterText(find.byType(TextField), 'example');
        await t.pumpAndSettle();
        expect(find.textContaining('Enter your key to activate'), findsNothing);
        bridge.access = active();
        await t.testTextInput.receiveAction(TextInputAction.done);
        await t.pumpAndSettle();
        expect(bridge.submittedKey, 'example');
        expect(find.text('Workspace'), findsOneWidget);
      },
    );

    testWidgets(
      'Restore stays near an invalid input and a drag dismisses the keyboard $mode',
      (t) async {
        await start(t, 'not_entitled', dark: dark);
        await touch(t, 'Use a different key');
        await touch(t, 'Activate / retry');
        expect(t.testTextInput.isVisible, isTrue);
        t.view.viewInsets = FakeViewPadding(bottom: dark ? 320 : 260);
        await t.pumpAndSettle();
        final input = find.byType(TextField);
        await see(t, input);
        final restore = find.text('Restore saved license');
        await shot(t, '$mode-keyboard');
        final gap = t.getTopLeft(restore).dy - t.getBottomLeft(input).dy;
        expect(gap, inInclusiveRange(0, 40));
        await t.dragFrom(
          t.getCenter(input) + const Offset(0, 30),
          const Offset(0, -90),
        );
        await t.pumpAndSettle();
        expect(t.testTextInput.isVisible, isFalse);
        t.view.resetViewInsets();
        await t.pumpAndSettle();
        await shot(t, '$mode-recovered-controls');
        bridge.access = active();
        await touch(t, 'Restore saved license');
        expect(bridge.refreshes, 2);
        expect(bridge.submittedKey, isNull);
        expect(find.text('Workspace'), findsOneWidget);
      },
    );

    testWidgets('An empty replacement never retries the stored license $mode', (
      t,
    ) async {
      await start(t, 'expired', dark: dark);
      await touch(t, 'Use a different key');
      await t.enterText(find.byType(TextField), '  ');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pumpAndSettle();
      await shot(t, '$mode-empty');
      expect(bridge.refreshes, 1);
      expect(find.byType(TextField), findsOneWidget);
      expect(find.textContaining('Enter a different key'), findsOneWidget);
      expect(find.text('Workspace'), findsNothing);
      bridge.access = active();
      await touch(t, 'Restore saved license');
      expect(bridge.refreshes, 2);
      expect(bridge.submittedKey, isNull);
      expect(find.text('Workspace'), findsOneWidget);
    });
    testWidgets(
      'A typed replacement has one clear edit path and a separate saved action $mode',
      (t) async {
        await start(t, 'invalid_key', dark: dark);
        await t.enterText(find.byType(TextField), '  example  ');
        await t.pumpAndSettle();
        await see(t, find.text('Installation help'));
        await shot(t, '$mode-replace');
        expect(find.text('Use a different key'), findsNothing);
        expect(find.text('Restore saved license'), findsOneWidget);
        bridge.access = active();
        await touch(t, 'Activate / retry');
        expect(bridge.submittedKey, 'example');
        expect(find.text('Workspace'), findsOneWidget);
      },
    );
    testWidgets(
      'Successful support handoff removes the failed-mail fallback $mode',
      (t) async {
        await start(t, 'not_entitled', dark: dark);
        mailFails = true;
        await touch(t, 'Contact support');
        final email = find.textContaining(
          'Email vxti.dev@',
          findRichText: true,
        );
        await see(t, email);
        await shot(t, '$mode-mail-failed');
        mailFails = false;
        await touch(t, 'Contact support');
        await shot(t, '$mode-mail-retry');
        expect(requests.map((r) => r.method), [
          'openSupportEmail',
          'openSupportEmail',
        ]);
        expect(requests.every((r) => r.arguments == null), isTrue);
        expect(email, findsNothing);
      },
    );
    testWidgets(
      'Successful copy followed by a refused copy reports only the latest result $mode',
      (t) async {
        await start(t, 'invalid_key', dark: dark);
        await t.enterText(find.byType(TextField), 'sample-only');
        await touch(t, 'Show details');
        await touch(t, 'Copy error');
        copyFails = true;
        await touch(t, 'Error copied');
        await shot(t, '$mode-copy-retry');
        expect(copies, ['LIC-01 · Check your key', 'LIC-01 · Check your key']);
        expect(find.text('Select and copy the code above.'), findsOneWidget);
        expect(find.text('Error copied'), findsNothing);
        expect(find.text('Copy error'), findsOneWidget);
      },
    );
    testWidgets(
      'Installation help recovers without keeping old update failures $mode',
      (t) async {
        await start(t, 'expired', dark: dark);
        await touch(t, 'Installation help');
        updateFails = true;
        await touch(t, 'Open Zlarp updates');
        final url = find.textContaining(
          'https://zlarp.com/',
          findRichText: true,
        );
        await see(t, url);
        await shot(t, '$mode-update-failed');
        expect(requests.single.method, 'workspace.openUpdate');
        expect(requests.single.arguments, {'version': 2});
        updateFails = false;
        await touch(t, 'Open Zlarp updates');
        expect(url, findsNothing);
        expect(bridge.refreshes, 1);
      },
    );
    testWidgets(
      'Late clipboard success cannot label another refusal as copied $mode',
      (t) async {
        await start(t, 'expired', dark: dark);
        await touch(t, 'Show details');
        copyHold = Completer<void>();
        await touch(t, 'Copy error');
        expect(copies.single, 'LIC-05 · Verification due');
        bridge.access = const LicenseAccess(
          allowed: false,
          reason: 'device_limit',
          hasStoredKey: true,
        );
        await touch(t, 'Restore license');
        copyHold!.complete();
        await t.pumpAndSettle();
        if (find.text('Show details').evaluate().isNotEmpty) {
          await touch(t, 'Show details');
        }
        await see(t, find.textContaining('LIC-03'));
        await shot(t, '$mode-changed');
        expect(find.text('Error copied'), findsNothing);
        expect(find.text('Copy error'), findsOneWidget);
      },
    );
  }
  testWidgets(
    'Backoff condition, retry rounding, UTC instants and clear confirmation are checked',
    (t) async {
      const api = NativeLicenseBridge();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(_license, null));
      final names = <String>[];
      final reply = <String, Object?>{
        'allowed': true,
        'hasStoredKey': true,
        'condition': 'temporarily_unavailable',
        'reason': 'offline',
        'expiresAt': 2100000000.125,
        'verifiedAt': 1700000000.875,
        'retryAfterSeconds': 2.1,
      };
      messenger.setMockMethodCallHandler(_license, (call) async {
        names.add(call.method);
        return reply;
      });
      final saved = await api.status();
      expect(saved.verifiedAt?.isUtc, isTrue);
      expect(saved.verifiedAt?.millisecondsSinceEpoch, 1700000000875);
      expect(saved.expiresAt?.millisecondsSinceEpoch, 2100000000125);
      expect(saved.hasStoredKey, isTrue);
      expect(saved.condition, 'temporarily_unavailable');
      expect(saved.retryAfterSeconds, 3);
      expect(saved.validAt(saved.expiresAt!), isFalse);
      await expectLater(api.clear(), throwsFormatException);
      reply
        ..clear()
        ..addAll({
          'allowed': false,
          'reason': 'activation_required',
          'hasStoredKey': false,
        });
      await api.clear();
      expect(names, ['status', 'clear', 'clear']);
    },
  );
  testWidgets('Clear refuses contradictory persistent output', (t) async {
    const api = NativeLicenseBridge();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(_license, null));
    messenger.setMockMethodCallHandler(
      _license,
      (call) async => {
        'allowed': false,
        'reason': 'activation_required',
        'hasStoredKey': true,
      },
    );
    await expectLater(api.clear(), throwsFormatException);
  });
  for (final value in <Object?>[
    null,
    0,
    -2,
    double.nan,
    double.infinity,
    8640000000000,
    'bad',
    true,
  ]) {
    testWidgets('Invalid service clock or type cannot open the editor $value', (
      t,
    ) async {
      const api = NativeLicenseBridge();
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(_license, null));
      messenger.setMockMethodCallHandler(
        _license,
        (call) async => {
          'allowed': true,
          'reason': 'active',
          'expiresAt': value,
          'verifiedAt': value,
          'retryAfterSeconds': value,
        },
      );
      final status = await api.status();
      expect(status.validAt(DateTime.utc(2027)), isFalse);
      expect(status.expiresAt, isNull);
      expect(status.retryAfterSeconds, isNull);
      expect(status.verifiedAt, isNull);
    });
  }
}
