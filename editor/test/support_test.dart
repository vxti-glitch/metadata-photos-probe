// Dart · support_test.dart · Flutter · privacy, delivery, connection and restore
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/license_gate.dart';
import 'package:metadata_editor/support/diagnostics.dart';
import 'package:metadata_editor/support/diagnostics_screen.dart';
import 'package:metadata_editor/workspace/documents.dart';
import 'package:metadata_editor/workspace/home.dart';

import 'history_test.dart' show HistoryLab;
import 'license_gate_test.dart' show FakeLicenseBridge, active, showGate;

final sample = <String, Object?>{
  'connection': 'reachable',
  'app': '2.0.0',
  'build': '25',
  'model': 'iPhone 15 Pro Max',
  'ios': '27.4',
  'storage': 'ready',
  'ledger': 'ready',
  'engine': 'ready',
  'available': 1234000000,
  'formats': ['jpeg', 'heic', 'png', 'mp4', 'mov', 'unwanted'],
  'photos': 'limited',
  'additions': 'allowed',
  'location': 'denied',
  'filename': 'private-photo.heic',
  'trace': {'lat': '-12.31242', 'phone': 'secret', 'name': 'birthday.mov'},
};

class SupportLab extends HistoryLab
    implements SupportService, DocumentExchange, DocumentSharing {
  SupportLab() : super(0);
  int probes = 0, requests = 0, updateOpens = 0;
  bool broken = false;
  final reports = <Map<String, Object?>>[];
  @override
  Future<DiagnosticChecks> runDiagnostics() async {
    probes++;
    if (broken) throw const FormatException('secret');
    return DiagnosticChecks.read(sample);
  }

  @override
  Future<bool> openUpdate() async {
    updateOpens++;
    return true;
  }

  @override
  Future<PublishedBuild> checkUpdates() async {
    requests++;
    return PublishedBuild.read({'state': 'published', 'tag': '2.0.1+30'});
  }

  @override
  Future<bool> exportDocument(
    DocumentKind kind,
    Map<String, Object?> document,
  ) async {
    expect(kind, DocumentKind.diagnostics);
    reports.add(document);
    return true;
  }

  @override
  Future<bool> shareDocument(
    DocumentKind kind,
    Map<String, Object?> document,
  ) => exportDocument(kind, document);
  @override
  Future<Map<String, Object?>?> importDocument(DocumentKind kind) =>
      throw UnimplementedError();
  @override
  Future<List<InspectedTag>> inspectTags(String id) =>
      throw UnimplementedError();
}

Future<void> tap(WidgetTester tester, String key) async {
  final target = find.byKey(Key(key));
  await tester.scrollUntilVisible(
    target,
    200,
    scrollable: find.byType(Scrollable).first,
    maxScrolls: 65,
  );
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  test(
    'The Air model label is supported without admitting custom device names',
    () {
      String device(String name) =>
          DiagnosticChecks.read({...sample, 'model': name}).rows['Device']!;
      expect(device('iPhone Air'), 'iPhone Air');
      expect(device('iPhone 17e'), 'iPhone 17e');
      expect(device('iPhone Air private'), 'Unknown');
      expect(device('iPhone Air\n'), 'Unknown');
      expect(device('iPhone My Name'), 'Unknown');
    },
  );
  test(
    'report rejects injected paths, unknown details and disk statistics',
    () {
      final checks = DiagnosticChecks.read({
        ...sample,
        'model': 'secret',
        'app': '2.0.0 private',
        'ios': '/private/forbidden',
        'connection': 'secret',
        'ledger': 'secret',
        'location': 'secret',
      });
      final report = DiagnosticReport(
        checks: checks,
        startup: true,
        activated: false,
        reason: 'secret',
        recent: const ['secret', 'ERR_MEDIA_INTEGRITY', 'private.heic'],
        batch: true,
        recovery: true,
      );
      expect(checks.localAvailable, 1234000000);
      expect(report.preview, contains('BAT-01, REC-01, VER-01'));
      for (final term in [
        '1234000000',
        'private',
        'unwanted',
        'secret',
        'forbidden',
        '-12.31242',
        'birthday.mov',
        'available',
      ]) {
        expect(report.preview, isNot(contains(term)));
      }
      expect(jsonDecode(report.preview), report.document);
      expect(supportCodes.values.toSet(), hasLength(supportCodes.length));
    },
  );

  test(
    'update comparison accepts only numerical published versions and builds',
    () {
      PublishedBuild read(String tag) => PublishedBuild.read({
        'state': 'published',
        'tag': tag,
        'url': 'https://example.invalid',
      });
      expect(read('1.9.9+999').newer, isFalse);
      expect(read('2.0.0+24').newer, isFalse);
      expect(read(PublishedBuild.installed).newer, isFalse);
      expect(read('2.0.0+150').newer, isTrue);
      expect(read('2.0.11+26').newer, isTrue);
      expect(read('2.0.11-rc').tag, isNull);
      expect(read('2.0.11+27/private').tag, isNull);
      expect(
        PublishedBuild.read({'state': 'missing'}).summary,
        contains('No published'),
      );
      expect(PublishedBuild.read({'state': 'limited'}).newer, isFalse);
    },
  );

  test('optional update checks stay off and throttle after relaunch', () async {
    final bridge = SupportLab();
    final c = EditorController(bridge);
    await c.initialize();
    expect(bridge.requests, 0);
    await c.updateNotifications(true);
    expect(bridge.requests, 1);
    expect(c.showUpdate, isTrue);
    await c.hideUpdate();
    expect(c.showUpdate, isFalse);
    c.dispose();
    final d = EditorController(bridge);
    await d.initialize();
    expect(d.checkForUpdates, isTrue);
    expect(bridge.requests, 1);
    await d.findUpdates();
    expect(bridge.requests, 2);
    expect(d.showUpdate, isFalse);
    d.dispose();
  });

  test(
    'support codes persist only last five known failures and clear together',
    () async {
      final bridge = SupportLab();
      final c = EditorController(bridge);
      await c.initialize();
      for (final code in supportCodes.keys) {
        c.recordError('unrelated filename', code: code);
      }
      await c.setAutomaticSave(false);
      c.dispose();
      final d = EditorController(bridge);
      await d.initialize();
      expect(d.recentFailures, supportCodes.keys.toList().reversed.take(5));
      d.clearLastError();
      await d.setAutomaticSave(true);
      expect(bridge.editorState.containsKey('recentFailures'), isFalse);
      d.dispose();
    },
  );

  testWidgets(
    'diagnostics retry, preview exact export and require explicit tap even at large type',
    (tester) async {
      final bridge = SupportLab()..broken = true;
      final c = EditorController(bridge);
      addTearDown(c.dispose);
      await c.initialize();
      c.recordError('private-photo.heic', code: 'ERR_PHOTOS_ACCESS');
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData.fromView(tester.view)
                .copyWith(textScaler: const TextScaler.linear(1.6)),
            child: DiagnosticsSettingsPage(controller: c),
          ),
        ),
      );
      expect(bridge.probes, 0);
      await tap(tester, 'runDiagnostics');
      expect(find.textContaining('APP-05'), findsOneWidget);
      expect(find.textContaining('secret'), findsNothing);
      bridge.broken = false;
      await tap(tester, 'runDiagnostics');
      expect(bridge.probes, 2);
      expect(find.byKey(const Key('exportDiagnostic')), findsNothing);
      await tap(tester, 'reviewDiagnostic');
      final preview = tester
          .widget<SelectableText>(find.byKey(const Key('diagnosticPreview')))
          .data!;
      expect(preview, contains('Public key matches'));
      expect(preview, contains('IMP-01'));
      expect(preview, isNot(contains('private-photo')));
      expect(bridge.reports, isEmpty);
      await tap(tester, 'exportDiagnostic');
      expect(bridge.reports.single, jsonDecode(preview));
      await tap(tester, 'shareDiagnostic');
      expect(bridge.reports.last, jsonDecode(preview));
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('access expires when restore receives a provider refusal', (
    tester,
  ) async {
    final bridge = SupportLab();
    final c = EditorController(bridge);
    addTearDown(c.dispose);
    await c.initialize();
    final license = FakeLicenseBridge()..access = active();
    await tester.pumpWidget(
      MaterialApp(
        builder: (ctx, child) =>
            ZlarpLicenseGate(bridge: license, child: child!),
        home: LicenseDetails(controller: c),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Activated on this iPhone'), findsOneWidget);
    license.access = const LicenseAccess(
      allowed: false,
      reason: 'not_entitled',
      hasStoredKey: true,
    );
    await tap(tester, 'restoreHere');
    expect(license.refreshes, 2);
    expect(find.text('Subscription inactive'), findsOneWidget);
    expect(find.text('Activated on this iPhone'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets(
    'locked diagnostics send no typed key and do not restore access',
    (tester) async {
      const media = MethodChannel('com.vxtiglitch.metadataeditor/media_v1');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(media, (call) async {
        calls.add(call);
        return {
          'version': 2,
          'result': {...sample, 'ledger': 'locked', 'engine': 'skipped'},
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(media, null));
      await showGate(tester, FakeLicenseBridge());
      await tester.enterText(find.byType(TextField), 'private-activation');
      await tap(tester, 'activationChecks');
      await tap(tester, 'runDiagnostics');
      expect(calls.single.method, 'workspace.runDiagnostics');
      expect(calls.single.arguments, {'version': 2});
      expect(find.text('Protected editor'), findsNothing);
      await tap(tester, 'reviewDiagnostic');
      final preview = tester
          .widget<SelectableText>(find.byKey(const Key('diagnosticPreview')))
          .data!;
      expect(preview, isNot(contains('private-activation')));
      expect(preview, contains('Needs activation'));
      expect(find.byKey(const Key('exportDiagnostic')), findsNothing);
    },
  );
  testWidgets(
    'in-app notice leads to version and opens official destination only on tap',
    (tester) async {
      final bridge = SupportLab();
      final c = EditorController(bridge);
      addTearDown(c.dispose);
      await c.initialize();
      await c.updateNotifications(true);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(child: ImportHome(controller: c)),
          ),
        ),
      );
      await tester.tap(find.text('An update is available'));
      await tester.pumpAndSettle();
      expect(bridge.updateOpens, 0);
      await tap(tester, 'officialUpdate');
      expect(bridge.updateOpens, 1);
    },
  );
}
