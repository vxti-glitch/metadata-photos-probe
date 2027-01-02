import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/license_gate.dart';

class FakeLicenseBridge implements LicenseBridge {
  LicenseAccess access = const LicenseAccess(
    allowed: false,
    reason: 'missing_key',
  );
  Completer<LicenseAccess>? pending;
  LicenseAccess? statusAccess;
  Completer<void>? clearing;
  Completer<LicenseAccess>? statusWait;
  bool throws = false;
  int refreshes = 0;
  int statuses = 0;
  int clears = 0;
  String? submittedKey;

  @override
  Future<LicenseAccess> refresh({String? key}) async {
    refreshes++;
    submittedKey = key;
    if (throws) throw StateError('network unavailable');
    return pending == null ? access : await pending!.future;
  }

  @override
  Future<LicenseAccess> status() async {
    statuses++;
    if (throws) throw StateError('status unavailable');
    if (statusWait != null) return statusWait!.future;
    return statusAccess ?? access;
  }

  @override
  Future<void> clear() async {
    clears++;
    if (clearing != null) await clearing!.future;
    access = const LicenseAccess(allowed: false, reason: 'missing_key');
  }
}

LicenseAccess active({Duration duration = const Duration(hours: 8)}) =>
    LicenseAccess(
      allowed: true,
      reason: 'active',
      expiresAt: DateTime.now().add(duration),
    );

Future<void> showGate(WidgetTester tester, LicenseBridge bridge) async {
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) =>
          ZlarpLicenseGate(bridge: bridge, child: child!),
      home: const Scaffold(body: Text('Protected editor')),
    ),
  );
  await tester.pump();
}

class MountCounter extends StatefulWidget {
  const MountCounter({super.key, required this.onMount});
  final VoidCallback onMount;
  @override
  State<MountCounter> createState() => _MountCounterState();
}

class _MountCounterState extends State<MountCounter> {
  @override
  void initState() {
    super.initState();
    widget.onMount();
  }

  @override
  Widget build(BuildContext context) => const Text('Protected editor');
}

void main() {
  testWidgets(
    'expired native resume status refreshes online before reopening',
    (tester) async {
      final bridge = FakeLicenseBridge()..access = active();
      await showGate(tester, bridge);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      bridge.statusAccess = const LicenseAccess(
        allowed: false,
        reason: 'expired',
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(bridge.statuses, 1);
      expect(bridge.refreshes, 2);
      expect(find.text('Protected editor'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('child mounts after activation and survives temporary lock', (
    tester,
  ) async {
    final bridge = FakeLicenseBridge();
    var mounts = 0;
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) =>
            ZlarpLicenseGate(bridge: bridge, child: child!),
        home: MountCounter(onMount: () => mounts++),
      ),
    );
    await tester.pump();
    expect(mounts, 0);
    await tester.enterText(find.byType(TextField), 'sample');
    bridge.access = active();
    await tester.tap(find.text('Activate / retry'));
    await tester.pumpAndSettle();
    expect(mounts, 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(find.text('Protected editor'), findsNothing);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('Protected editor'), findsOneWidget);
    expect(mounts, 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('expiry timer covers editor while refreshing', (tester) async {
    final bridge = FakeLicenseBridge()
      ..access = active(duration: const Duration(seconds: 2));
    await showGate(tester, bridge);
    expect(find.text('Protected editor'), findsOneWidget);
    bridge.pending = Completer<LicenseAccess>();
    await tester.pump(const Duration(seconds: 3));
    expect(find.text('Protected editor'), findsNothing);
    expect(bridge.refreshes, 2);
    bridge.pending!.complete(
      const LicenseAccess(allowed: false, reason: 'expired'),
    );
    await tester.pumpAndSettle();
    expect(find.text('Protected editor'), findsNothing);
  });

  testWidgets('offline cached grant honors short native retry deadline', (
    tester,
  ) async {
    final bridge = FakeLicenseBridge()
      ..access = LicenseAccess(
        allowed: true,
        reason: 'offline',
        expiresAt: DateTime.now().add(const Duration(hours: 1)),
        retryAfterSeconds: 30,
      );
    await showGate(tester, bridge);
    bridge.pending = Completer<LicenseAccess>();
    await tester.pump(const Duration(seconds: 31));
    expect(bridge.refreshes, 2);
    expect(find.text('Protected editor'), findsNothing);
    bridge.pending!.complete(active());
    await tester.pumpAndSettle();
    expect(find.text('Protected editor'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('launch waits for refresh and only exposes a future grant', (
    tester,
  ) async {
    final bridge = FakeLicenseBridge()..pending = Completer<LicenseAccess>();
    await showGate(tester, bridge);
    expect(find.text('Protected editor'), findsNothing);
    expect(find.text('Checking your license…'), findsOneWidget);
    expect(bridge.refreshes, 1);
    bridge.pending!.complete(active());
    await tester.pumpAndSettle();
    expect(find.text('Protected editor'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('invalid activation stays locked and submits the entered key', (
    tester,
  ) async {
    final bridge = FakeLicenseBridge();
    await showGate(tester, bridge);
    await tester.enterText(find.byType(TextField), 'test-license');
    bridge.access = const LicenseAccess(allowed: false, reason: 'invalid_key');
    await tester.tap(find.text('Activate / retry'));
    await tester.pumpAndSettle();
    expect(bridge.submittedKey, 'test-license');
    expect(find.text('Protected editor'), findsNothing);
    expect(find.textContaining('not active'), findsOneWidget);
  });

  testWidgets('valid activation opens the editor; key reveal is accessible', (
    tester,
  ) async {
    final bridge = FakeLicenseBridge();
    await showGate(tester, bridge);
    expect(
      tester.widget<TextField>(find.byType(TextField)).obscureText,
      isTrue,
    );
    await tester.tap(find.byTooltip('Show license key'));
    await tester.pump();
    expect(
      tester.widget<TextField>(find.byType(TextField)).obscureText,
      isFalse,
    );
    await tester.enterText(find.byType(TextField), 'test-license');
    bridge.access = active();
    await tester.tap(find.text('Activate / retry'));
    await tester.pumpAndSettle();
    expect(find.text('Protected editor'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('allowed without expiry or with expired grant is locked', (
    tester,
  ) async {
    final bridge = FakeLicenseBridge()
      ..access = const LicenseAccess(allowed: true, reason: 'active');
    await showGate(tester, bridge);
    expect(find.text('Protected editor'), findsNothing);
    bridge.access = active(duration: const Duration(seconds: -1));
    await tester.tap(find.text('Activate / retry'));
    await tester.pumpAndSettle();
    expect(find.text('Protected editor'), findsNothing);
  });

  testWidgets('transport failure never bypasses activation', (tester) async {
    final bridge = FakeLicenseBridge()..throws = true;
    await showGate(tester, bridge);
    expect(find.text('Protected editor'), findsNothing);
    expect(find.textContaining('Unable to verify'), findsOneWidget);
  });

  testWidgets(
    'background hides editor; expired resume status cannot reopen it',
    (tester) async {
      final bridge = FakeLicenseBridge()..access = active();
      await showGate(tester, bridge);
      expect(find.text('Protected editor'), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(find.text('Protected editor'), findsNothing);
      bridge.access = active(duration: const Duration(seconds: -1));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('Protected editor'), findsNothing);
      expect(bridge.statuses, 1);
      expect(bridge.refreshes, 2);
    },
  );

  testWidgets('keyboard, button and lifecycle all honor server backoff', (
    tester,
  ) async {
    final bridge = FakeLicenseBridge()
      ..access = const LicenseAccess(
        allowed: false,
        reason: 'rate_limited',
        retryAfterSeconds: 5,
      );
    await showGate(tester, bridge);
    expect(find.text('Retry in 5s'), findsOneWidget);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
    await tester.enterText(find.byType(TextField), 'test-key');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('Retry in 3s'), findsOneWidget);
    expect(bridge.refreshes, 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(find.byType(TextField), findsNothing);
    bridge.statusAccess = const LicenseAccess(
      allowed: false,
      reason: 'rate_limited',
      retryAfterSeconds: 2,
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(bridge.refreshes, 1);
    expect(bridge.statuses, 1);
    await tester.pump(const Duration(seconds: 2));
    bridge.access = active();
    await tester.ensureVisible(find.text('Activate / retry'));
    await tester.tap(find.text('Activate / retry'));
    await tester.pumpAndSettle();
    expect(bridge.refreshes, 2);
    expect(find.text('Protected editor'), findsOneWidget);
  });

  for (final (reason, title, code) in [
    ('offline', 'You’re offline', 'NET-02'),
    ('unavailable', 'App unavailable', 'LIC-04'),
    ('bad_token', 'Invalid verification token', 'LIC-08'),
    ('verification_failed', 'Couldn’t verify the reply', 'LIC-09'),
    ('temporarily_unavailable', 'Service unavailable', 'NET-03'),
    ('timeout', 'Connection timed out', 'NET-04'),
    ('verification_timeout', 'Verification timed out', 'APP-06'),
    ('installation_identity', 'Check installation', 'APP-03'),
    ('protected_data', 'Unlock your iPhone', 'STO-01'),
    ('device_limit', 'Device limit reached', 'LIC-03'),
    ('not_entitled', 'Subscription inactive', 'LIC-02'),
  ]) {
    testWidgets('activation help isolates $reason', (tester) async {
      final bridge = FakeLicenseBridge()
        ..access = LicenseAccess(
          allowed: false,
          reason: reason,
          hasStoredKey: true,
        );
      await showGate(tester, bridge);
      expect(find.text(title), findsOneWidget);
      expect(find.text('Contact support'), findsOneWidget);
      expect(
        find.text(
          reason == 'verification_timeout'
              ? 'Retry verification'
              : 'Restore license',
        ),
        findsOneWidget,
      );
      expect(find.byType(TextField), findsNothing);
      await tester.ensureVisible(find.text('Show details'));
      await tester.tap(find.text('Show details'));
      await tester.pumpAndSettle();
      expect(find.textContaining(code), findsOneWidget);
      expect(find.text('Protected editor'), findsNothing);
    });
  }
  testWidgets(
    'support from a locked app sends no fields to the mail launcher',
    (tester) async {
      const media = MethodChannel('com.vxtiglitch.metadataeditor/media_v1');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final requests = <MethodCall>[];
      messenger.setMockMethodCallHandler(media, (call) async {
        requests.add(call);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(media, null));
      await showGate(tester, FakeLicenseBridge());
      await tester.enterText(find.byType(TextField), 'sensitive-test-value');
      await tester.tap(find.text('Contact support'));
      await tester.pumpAndSettle();
      expect(requests.single.method, 'openSupportEmail');
      expect(requests.single.arguments, isNull);
      expect(find.text('Protected editor'), findsNothing);
    },
  );

  testWidgets(
    'A missed offline retry on return checks online once, after the native delay',
    (tester) async {
      final bridge = FakeLicenseBridge()
        ..access = LicenseAccess(
          allowed: true,
          reason: 'offline',
          expiresAt: DateTime.now().add(const Duration(hours: 1)),
          retryAfterSeconds: 30,
        );
      await showGate(tester, bridge);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(bridge.statuses, 1);
      expect(bridge.refreshes, 1);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump(const Duration(seconds: 45));
      bridge.statusAccess = LicenseAccess(
        allowed: true,
        reason: 'offline',
        expiresAt: DateTime.now().add(const Duration(minutes: 50)),
      );
      bridge.access = active();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(bridge.statuses, 2);
      expect(bridge.refreshes, 2);
      expect(find.text('Protected editor'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'A lost activation reply ends loading and ignores a late grant until explicit retry',
    (tester) async {
      final held = Completer<LicenseAccess>();
      final bridge = FakeLicenseBridge()..pending = held;
      await showGate(tester, bridge);
      await tester.pump(const Duration(seconds: 31));
      await tester.pumpAndSettle();
      expect(find.text('Verification timed out'), findsOneWidget);
      held.complete(active());
      await tester.pump();
      expect(find.text('Protected editor'), findsNothing);
      bridge.pending = null;
      bridge.access = active();
      await tester.ensureVisible(find.text('Retry verification'));
      await tester.tap(find.text('Retry verification'));
      await tester.pumpAndSettle();
      expect(find.text('Protected editor'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'Overlong key is rejected locally without replacing a saved key or issuing a request',
    (tester) async {
      final bridge = FakeLicenseBridge();
      await showGate(tester, bridge);
      await tester.enterText(find.byType(TextField), 'ø' * 129);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.text('Request not accepted'), findsOneWidget);
      expect(bridge.refreshes, 1);
      expect(bridge.clears, 0);
      expect(bridge.submittedKey, isNull);
    },
  );

  testWidgets(
    'Interrupted change of key stays covered until clear finishes even on return',
    (tester) async {
      final bridge = FakeLicenseBridge()
        ..access = active()
        ..clearing = Completer<void>();
      await showGate(tester, bridge);
      final ctx = tester.element(find.text('Protected editor'));
      final done = ZlarpLicenseGate.changeKey(ctx);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(bridge.refreshes, 1);
      expect(bridge.statuses, 0);
      expect(bridge.clears, 1);
      expect(find.text('Protected editor'), findsNothing);
      bridge.clearing!.complete();
      await tester.pumpAndSettle();
      await done;
      expect(bridge.refreshes, 2);
      expect(find.text('Protected editor'), findsNothing);
      expect(find.text('Activate Metadata Editor'), findsOneWidget);
    },
  );

  testWidgets(
    'A missing local status reply cannot leave a hidden editor stuck forever',
    (tester) async {
      final bridge = FakeLicenseBridge()..access = active();
      await showGate(tester, bridge);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      bridge.statusWait = Completer<LicenseAccess>();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(seconds: 9));
      await tester.pumpAndSettle();
      expect(find.text('Verification timed out'), findsOneWidget);
      expect(find.text('Connection timed out'), findsNothing);
      bridge.statusWait!.complete(active());
      await tester.pump();
      expect(find.text('Protected editor'), findsNothing);
    },
  );
  testWidgets(
    'a late first key reply does not resubmit the key on retry or reopen a blocked account',
    (t) async {
      final delayed = Completer<LicenseAccess>();
      final bridge = FakeLicenseBridge();
      await showGate(t, bridge);
      bridge.pending = delayed;
      await t.enterText(find.byType(TextField), 'sample');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pump();
      expect(bridge.submittedKey, 'sample');
      await t.pump(const Duration(seconds: 31));
      await t.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
      expect(find.text('Retry verification').hitTestable(), findsOneWidget);
      bridge.pending = null;
      bridge.access = const LicenseAccess(
        allowed: false,
        reason: 'verification_in_progress',
        hasStoredKey: true,
      );
      await t.tap(find.text('Retry verification'));
      await t.pumpAndSettle();
      expect(bridge.submittedKey, isNull);
      expect(bridge.refreshes, 3);
      expect(find.text('Verification in progress'), findsOneWidget);
      delayed.complete(active());
      await t.pumpAndSettle();
      expect(find.text('Protected editor'), findsNothing);
      expect(bridge.refreshes, 3);
      bridge.access = const LicenseAccess(
        allowed: false,
        reason: 'not_entitled',
        hasStoredKey: true,
      );
      await t.ensureVisible(find.text('Restore license'));
      await t.tap(find.text('Restore license'));
      await t.pumpAndSettle();
      expect(bridge.refreshes, 4);
      expect(bridge.submittedKey, isNull);
      expect(find.text('Subscription inactive'), findsOneWidget);
      expect(find.text('Protected editor'), findsNothing);
      expect(bridge.clears, 0);
    },
  );

  testWidgets('concurrent activation taps coalesce into one refresh', (
    tester,
  ) async {
    final bridge = FakeLicenseBridge();
    await showGate(tester, bridge);
    await tester.enterText(find.byType(TextField), 'sample');
    bridge.pending = Completer<LicenseAccess>();
    await tester.tap(find.text('Activate / retry'));
    await tester.tap(find.text('Activate / retry'));
    expect(bridge.refreshes, 2);
    bridge.pending!.complete(active());
    await tester.pumpAndSettle();
    expect(find.text('Protected editor'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'native bridge parses response and never bypasses missing plugin',
    (tester) async {
      const channel = MethodChannel('com.vxtiglitch.metadataeditor/license_v1');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => {
          'allowed': true,
          'reason': 'active',
          'expiresAt':
              DateTime.now()
                  .add(const Duration(hours: 1))
                  .millisecondsSinceEpoch /
              1000,
        },
      );
      final result = await const NativeLicenseBridge().refresh(key: 'test');
      expect(result.validAt(DateTime.now()), isTrue);
      messenger.setMockMethodCallHandler(channel, (call) async {
        throw MissingPluginException('License plugin unavailable');
      });
      await showGate(tester, const NativeLicenseBridge());
      await tester.pumpAndSettle();
      expect(find.text('Protected editor'), findsNothing);
      expect(find.textContaining('Unable to verify'), findsOneWidget);
      messenger.setMockMethodCallHandler(channel, null);
    },
  );
}
