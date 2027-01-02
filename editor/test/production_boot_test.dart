// Dart · production_boot_test.dart · Flutter · start the shipping entry point with isolated native replies.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_brand.dart';
import 'package:metadata_editor/main.dart' as production;

const _license = MethodChannel('com.vxtiglitch.metadataeditor/license_v1');
const _media = MethodChannel(AppBrand.bridgeChannel);

Map<String, dynamic> _grant({String reason = 'active'}) => {
  'allowed': true,
  'reason': reason,
  'expiresAt': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 1800,
  'hasStoredKey': true,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late List<String> calls;
  late List<String> unexpected;
  late List<MethodCall> requests;
  bool unavailable = false;
  setUp(() {
    calls = [];
    unexpected = [];
    requests = [];
    unavailable = false;
    messenger.setMockMethodCallHandler(_media, (call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'loadEditorState':
          if (unavailable) throw PlatformException(code: 'workspace_open');
          return {
            'schemaVersion': 1,
            'appearance': 'light',
            'lastErrorCode': 'ERR_MEDIA_INTEGRITY',
          };
        case 'capabilities':
          return {
            'protocolVersion': 1,
            'formats': ['jpeg', 'png'],
            'editableFields': ['make', 'model'],
            'videoStatus': 'device-validation-required',
          };
        case 'listSessions':
          return [];
        case 'workspace.deliveryHistory':
          return {
            'version': 2,
            'result': {'items': []},
          };
        case 'saveEditorState':
          return null;
        default:
          unexpected.add(call.method);
          throw StateError(call.method);
      }
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(_license, null);
    messenger.setMockMethodCallHandler(_media, null);
    expect(unexpected, isEmpty);
  });
  void license(Future<Object?> Function(MethodCall) reply) {
    messenger.setMockMethodCallHandler(_license, (call) {
      requests.add(call);
      return reply(call);
    });
  }

  final home = find.byKey(const Key('selectMedia'));
  Future<void> boot(WidgetTester t) async {
    // Align the warmup frame with this test's new fake clock.
    await t.pumpWidget(const SizedBox.shrink());
    production.main();
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox.shrink());
    await t.pump();
    expect(t.takeException(), isNull);
  }

  for (final reason in ['unknown', 'active', 'activation_required']) {
    testWidgets(
      'production route never touches the media store on a denied or stale $reason reply',
      (t) async {
        license(
          (call) async => {
            ..._grant(reason: reason),
            if (reason == 'active') 'expiresAt': 1,
            'hasStoredKey': false,
            if (reason == 'activation_required') 'allowed': false,
          },
        );
        await boot(t);
        await t.pumpAndSettle();
        expect(requests.single.method, 'refresh');
        expect(home, findsNothing);
        expect(find.text('Activate / retry'), findsOneWidget);
        expect(calls, isEmpty);
        await close(t);
      },
    );
  }
  testWidgets(
    'an overdue first reply requires a fresh check before asking for a key',
    (t) async {
      final late = Completer<Object?>();
      license(
        (call) async => switch (requests.length) {
          1 => await late.future,
          2 => {
            'allowed': false,
            'reason': 'activation_required',
            'hasStoredKey': false,
          },
          _ => _grant(),
        },
      );
      await boot(t);
      await t.pumpAndSettle();
      expect(requests.single.method, 'refresh');
      await t.pump(const Duration(seconds: 31));
      await t.pumpAndSettle();
      expect(find.text('Verification timed out'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(find.textContaining('connection'), findsNothing);
      expect(calls, isEmpty);
      late.complete(_grant());
      await t.pumpAndSettle();
      expect(requests, hasLength(1));
      expect(calls, isEmpty);
      final retry = find.text('Retry verification');
      await t.ensureVisible(retry);
      await t.tap(retry);
      await t.pumpAndSettle();
      expect(requests, hasLength(2));
      expect(
        requests.every((r) => r.method == 'refresh' && r.arguments == null),
        isTrue,
      );
      expect(find.text('Activate Metadata Editor'), findsOneWidget);
      expect(home, findsNothing);
      expect(calls, isEmpty);
      await t.enterText(find.byType(TextField), 'qa-fixture');
      final go = find.text('Activate / retry');
      await t.ensureVisible(go);
      await t.tap(go);
      await t.pumpAndSettle();
      expect(requests, hasLength(3));
      expect(requests.last.arguments, {'key': 'qa-fixture'});
      expect(calls.where((m) => m == 'listSessions'), hasLength(1));
      expect(home, findsOneWidget);
      await close(t);
    },
  );
  testWidgets(
    'cold activation opens once, survives memory pressure and hides the workspace during revalidation',
    (t) async {
      final response = Completer<Object?>();
      license(
        (call) async => switch (requests.length) {
          1 => {
            'allowed': false,
            'reason': 'activation_required',
            'hasStoredKey': false,
          },
          2 => _grant(),
          _ => await response.future,
        },
      );
      await boot(t);
      await t.pumpAndSettle();
      expect(calls, isEmpty);
      await t.enterText(find.byType(TextField), 'qa-fixture');
      final go = find.text('Activate / retry');
      await t.ensureVisible(go);
      await t.tap(go);
      await t.pumpAndSettle();
      expect(requests.last.arguments, {'key': 'qa-fixture'});
      expect(home, findsOneWidget);
      expect(calls.take(5), [
        'loadEditorState',
        'capabilities',
        'listSessions',
        'loadEditorState',
        'workspace.deliveryHistory',
      ]);
      t.binding.handleMemoryPressure();
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await t.pump();
      expect(home, findsNothing);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pump();
      expect(home, findsNothing);
      response.complete(_grant());
      await t.pump();
      await t.pumpAndSettle();
      expect(
        home,
        findsOneWidget,
        reason: [
          requests.map((c) => c.method),
          calls,
          t.widgetList<Text>(find.byType(Text)).map((e) => e.data).toList(),
        ].toString(),
      );
      expect(requests.map((m) => m.method), ['refresh', 'refresh', 'status']);
      expect(calls.where((m) => m == 'listSessions'), hasLength(1));
      await close(t);
    },
  );
  testWidgets(
    'offline startup recovers after a transient open failure without a second warning or lost access',
    (t) async {
      unavailable = true;
      license((call) async => _grant(reason: 'offline'));
      await boot(t);
      await t.pumpAndSettle();
      expect(home, findsNothing);
      expect(calls, ['loadEditorState']);
      expect(find.textContaining('Local history could not'), findsNothing);
      expect(find.textContaining('free space'), findsNothing);
      unavailable = false;
      await t.tap(find.text('Retry startup'));
      await t.pumpAndSettle();
      expect(home, findsOneWidget);
      expect(find.text('Retry startup'), findsNothing);
      expect(find.byKey(const Key('diagnosticErrorBanner')), findsNothing);
      expect(requests, hasLength(1));
      expect(calls.where((m) => m == 'saveEditorState'), isEmpty);
      await close(t);
    },
  );
}
