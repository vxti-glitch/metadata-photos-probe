// Dart · startup_recovery_test.dart · Flutter Windows test · synthetic launch and save receipts
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/editor_app.dart';
import 'package:metadata_editor/editor_controller.dart';

import 'package:metadata_editor/license_gate.dart';

import 'license_gate_test.dart' show FakeLicenseBridge;
import 'delivery_test.dart' show DeliveryLab;
import 'qa/matrix.dart' show configure, displays, frame;
import 'qa/visual_windows.dart' show prepareEditorAssets;

class _Store extends DeliveryLab {
  Completer<void>? hold;
  bool brokenWrite = false;
  String? readError;
  int loads = 0;
  @override
  Future<Map<String, Object?>> loadEditorState() async {
    loads++;
    await hold?.future;
    if (readError != null) {
      throw PlatformException(
        code: readError!,
        message: 'Private storage location',
      );
    }
    return super.loadEditorState();
  }

  @override
  Future<void> saveEditorState(Map<String, Object?> state) async {
    if (brokenWrite) {
      throw PlatformException(
        code: 'storage',
        message: 'Synthetic history failure',
      );
    }
    await super.saveEditorState(state);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  late GlobalKey boundary;
  Finder key(String k) => find.byKey(Key(k));
  Finder getWarning() =>
      find.textContaining('Local history could not be saved.');
  Future<EditorController> show(
    WidgetTester t,
    _Store s, {
    bool small = false,
    bool hold = false,
    int? display,
    double? scale,
  }) async {
    configure(
      t,
      displays[display ?? (small ? 0 : 3)],
      dark: small,
      scale: scale ?? (small ? 1.55 : 1),
      bold: small,
      reduce: true,
      index: 0,
    );
    final c = EditorController(s);
    addTearDown(c.dispose);
    boundary = GlobalKey();
    await t.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MetadataEditorApp(controller: c),
      ),
    );
    await t.pump();
    if (!hold) await t.pumpAndSettle();
    return c;
  }

  Future<void> focus(WidgetTester t, Finder f) async {
    expect(f, findsOneWidget);
    if (f.hitTestable().evaluate().isEmpty) {
      await Scrollable.ensureVisible(t.element(f), alignment: .5);
      await t.pump(const Duration(milliseconds: 420));
    }
    expect(f.hitTestable(), findsOneWidget);
  }

  Future<void> shot(WidgetTester t, String n) async {
    expect(t.takeException(), isNull);
    if (Platform.isWindows &&
        Platform.environment.containsKey('EDITOR_QA_OUTPUT')) {
      await frame(t, boundary, n, folder: 'startup');
    }
  }

  for (final small in [false, true]) {
    testWidgets(
      'a delayed local check offers a clear retry at ${small ? 320 : 390} points',
      (t) async {
        configure(
          t,
          displays[small ? 0 : 3],
          dark: small,
          scale: small ? 1.55 : 1,
          bold: small,
          reduce: true,
          index: 0,
        );
        final reply = Completer<LicenseAccess>();
        final gate = FakeLicenseBridge()..pending = reply;
        boundary = GlobalKey();
        await t.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MetadataEditorApp(
              applicationBuilder: (_, child) =>
                  ZlarpLicenseGate(bridge: gate, child: child!),
            ),
          ),
        );
        await t.pump();
        await t.pump(const Duration(seconds: 31));
        await t.pumpAndSettle();
        await shot(t, 'verification-$small');
        expect(find.text('Verification timed out'), findsOneWidget);
        expect(find.byType(TextField), findsNothing);
        final retry = find.text('Retry verification');
        expect(retry.hitTestable(), findsOneWidget);
        await t.tap(retry);
        gate.pending = null;
        reply.complete(gate.access);
        await t.pumpAndSettle();
        expect(gate.refreshes, 2);
        expect(find.text('Activate Metadata Editor'), findsOneWidget);
        expect(find.byType(TextField), findsOneWidget);
        expect(key('selectMedia'), findsNothing);
      },
    );
  }
  Future<void> waitPaint(WidgetTester t) async {
    for (int i = 0; i < 5; i++) {
      await t.pump(const Duration(milliseconds: 140));
    }
  }

  for (final small in [false, true]) {
    testWidgets('Recover without write while read blocked on small=$small', (
      t,
    ) async {
      final s = _Store()
        ..readError = 'workspace_read'
        ..editorState = {
          'schemaVersion': 1,
          'appearance': 'dark',
          'marker': 13,
        };
      final c = await show(t, s, small: small);
      expect(c.ready, isFalse);
      expect(c.busy, isFalse);
      expect(c.statePersistenceError, isNull);
      expect(getWarning(), findsNothing);
      expect(s.writes, 0);
      expect(s.editorState['marker'], 13);
      expect(key('selectMedia'), findsNothing);
      final retry = find.text('Retry startup');
      await shot(t, 'read-$small');
      expect(find.textContaining('Private storage'), findsNothing);
      expect(
        find.textContaining('Couldn’t read local projects.'),
        findsOneWidget,
      );
      expect(retry.hitTestable(), findsOneWidget);
      expect(
        find.byKey(const Key('viewSolutionButton')).hitTestable(),
        findsOneWidget,
      );
      s.readError = null;
      await t.tap(retry);
      await t.pumpAndSettle();
      expect(c.ready, isTrue);
      expect(c.appearance, 'dark');
      expect(c.startupIssue, isNull);
      expect(c.error, isNull);
      expect(s.loads, 3);
      expect(s.writes, 0);
      expect(key('selectMedia'), findsOneWidget);
      expect(getWarning(), findsNothing);
      await shot(t, 'read-recovered-$small');
    });
    testWidgets(
      'Engine error combined with history write error on small=$small',
      (t) async {
        final s = _Store()
          ..brokenWrite = true
          ..startupError = PlatformException(code: 'storage')
          ..editorState = {'schemaVersion': 1, 'appearance': 'light'};
        final c = await show(t, s, small: small);
        expect(c.ready, isFalse);
        expect(c.statePersistenceError, isNotNull);
        expect(getWarning(), findsOneWidget);
        final retry = find.text('Retry startup');
        await shot(t, 'double-$small');
        expect(retry.hitTestable(), findsOneWidget);
        expect(find.textContaining('free space'), findsNothing);
        expect(
          find.textContaining('The editor couldn’t start.'),
          findsOneWidget,
        );
        expect(
          t.getRect(retry).bottom,
          lessThan(t.view.physicalSize.height / t.view.devicePixelRatio),
        );
        s.brokenWrite = false;
        s.startupError = null;
        await t.tap(retry);
        await t.pumpAndSettle();
        expect(c.ready, isTrue);
        expect(c.statePersistenceError, isNull);
        expect(c.error, isNull);
        expect(getWarning(), findsNothing);
        expect(key('selectMedia'), findsOneWidget);
        expect(s.writes, 0);
        await shot(t, 'double-recovered-$small');
      },
    );
  }
  for (final issue in {
    'workspace_open': 'Couldn’t open local projects.',
    'disk_full': 'Free up space on your iPhone.',
    'read_timeout': 'Opening projects took too long.',
    'storage': 'The editor couldn’t start.',
    'busy': 'The editor is still busy.',
  }.entries) {
    testWidgets(
      'Explain ${issue.key} and retain a reachable retry at large text',
      (t) async {
        final s = _Store()..readError = issue.key;
        final c = await show(t, s, small: true, scale: 2);
        expect(c.ready, isFalse);
        expect(find.textContaining('Private storage'), findsNothing);
        expect(find.text(issue.value), findsOneWidget);
        expect(
          find.textContaining('Free up space'),
          issue.key == 'disk_full' ? findsOneWidget : findsNothing,
        );
        expect(find.text('Retry startup').hitTestable(), findsOneWidget);
        expect(key('openSettings').hitTestable(), findsOneWidget);
        await shot(t, 'large-${issue.key}');
        final details = key('viewSolutionButton');
        await focus(t, details);
        await t.tap(details);
        await t.pumpAndSettle();
        expect(key('latestIssueCard'), findsOneWidget);
        expect(key('retryStartupFromGuide'), findsOneWidget);
        expect(s.writes, 0);
      },
    );
  }
  testWidgets(
    'In landscape the error, retry action and explanation scroll together',
    (t) async {
      final s = _Store()..readError = 'workspace_read';
      final c = await show(t, s, small: true, display: 9, scale: 2.4);
      expect(c.ready, isFalse);
      final retry = find.text('Retry startup');
      final title = find.text('Couldn’t read local projects.');
      await shot(t, 'landscape');
      expect(
        Scrollable.of(t.element(retry)),
        same(Scrollable.of(t.element(title))),
      );
      final action = find.widgetWithText(FilledButton, 'Retry startup');
      await Scrollable.ensureVisible(t.element(action), alignment: .5);
      await t.pumpAndSettle();
      await focus(t, retry);
      final rect = t.getRect(action);
      expect(rect.top, greaterThanOrEqualTo(0));
      expect(
        rect.bottom,
        lessThanOrEqualTo(t.view.physicalSize.height / t.view.devicePixelRatio),
      );
      await shot(t, 'landscape-retry');
      s.readError = null;
      await t.tap(retry);
      await t.pumpAndSettle();
      expect(c.ready, isTrue);
      expect(s.writes, 0);
    },
  );
  testWidgets(
    'Keep the original error and details if project refresh fails after editing',
    (t) async {
      final s = _Store();
      final c = await show(t, s);
      expect(c.ready, isTrue);
      c.capabilities = null;
      c.error = 'Couldn’t save the copy.';
      c.notice = 'Local history could not be refreshed.';
      c.recordError(c.error!, code: 'ERR_EXPORT_UNREADY');
      await t.pumpAndSettle();
      expect(find.text('Reopen local projects to continue.'), findsOneWidget);
      expect(key('diagnosticErrorBanner'), findsOneWidget);
      expect(find.text(c.error!), findsOneWidget);
      expect(find.text(c.notice!), findsOneWidget);
      expect(find.text('The editor couldn’t start.'), findsNothing);
      expect(key('viewSolutionButton'), findsOneWidget);
      await shot(t, 'failed-refresh');
      await t.tap(find.text('Retry startup'));
      await t.pumpAndSettle();
      expect(c.ready, isTrue);
      expect(c.error, isNull);
      expect(key('diagnosticErrorBanner'), findsNothing);
      expect(key('selectMedia'), findsOneWidget);
    },
  );
  testWidgets(
    'Before the first preference read, Settings opens and returns to Home',
    (t) async {
      final s = _Store()
        ..hold = Completer<void>()
        ..editorState = {'schemaVersion': 1, 'appearance': 'light'};
      final c = await show(t, s, hold: true);
      await waitPaint(t);
      expect(c.awaitingAppearance, isTrue);
      expect(c.busy, isTrue);
      await shot(t, 'slow-cover');
      await focus(t, key('openSettings'));
      await t.tap(key('openSettings'));
      await waitPaint(t);
      expect(s.writes, 0);
      expect(key('settingsBackButton'), findsOneWidget);
      await shot(t, 'slow-settings');
      await t.tap(key('settingsBackButton'));
      await waitPaint(t);
      expect(c.awaitingAppearance, isTrue);
      await shot(t, 'slow-back');
      s.hold!.complete();
      await t.pumpAndSettle();
      expect(c.ready, isTrue);
      expect(c.appearance, 'light');
      expect(key('selectMedia'), findsOneWidget);
      await shot(t, 'slow-ready');
    },
  );
  testWidgets(
    'Recover a failed deferred preference save without losing the selected appearance',
    (t) async {
      final s = _Store()
        ..hold = Completer<void>()
        ..brokenWrite = true
        ..editorState = {'schemaVersion': 1, 'appearance': 'light'};
      final c = await show(t, s, hold: true);
      expect(c.busy, isTrue);
      await c.setAppearance('dark');
      s.hold!.complete();
      await t.pumpAndSettle();
      expect(c.ready, isTrue);
      expect(c.appearance, 'dark');
      expect(c.statePersistenceError, isNotNull);
      expect(getWarning(), findsOneWidget);
      expect(key('selectMedia'), findsOneWidget);
      expect(s.editorState['appearance'], 'light');
      await shot(t, 'deferred');
      s.brokenWrite = false;
      await c.setAppearance('dark');
      await t.pumpAndSettle();
      expect(s.editorState['appearance'], 'dark');
      expect(getWarning(), findsNothing);
      await shot(t, 'deferred-ready');
    },
  );
  for (final (scenario, message, expected) in [
    (
      'collision',
      'The output copy already exists. Retry processing to create a new copy.',
      'Copy already exists. Check your results.',
    ),
    (
      'access',
      'The local media copy or session journal could not be accessed safely.',
      'Couldn’t open local files.',
    ),
    (
      'photos',
      'Photos could not add the selected copies. Check storage and access or use Files.',
      'Photos couldn’t save. Try Files.',
    ),
    (
      'storage',
      'The local file could not be read or written. Check available storage and try again.',
      'Check storage and file access.',
    ),
  ]) {
    testWidgets('Actionable banner for $scenario after startup', (t) async {
      final s = _Store();
      final c = await show(t, s, small: scenario == 'access');
      expect(c.ready, isTrue);
      // Exercise the same compact banner used by the native failure path.
      final failure = PlatformException(
        code: scenario == 'photos' ? 'photo_save' : 'storage',
        message: message,
      );
      c.error = message;
      c.recordError(
        message,
        code: EditorController.classifyFailureCode(failure, message),
      );
      await t.pumpAndSettle();
      await shot(t, 'guidance-$scenario');
      final label = find.text(expected);
      expect(label, findsOneWidget);
      expect(t.renderObject<RenderParagraph>(label).didExceedMaxLines, isFalse);
      expect(find.textContaining('sufficient free space'), findsNothing);
      expect(
        c.lastErrorCode,
        scenario == 'photos' ? 'ERR_EXPORT_UNREADY' : 'ERR_STORAGE_FULL',
      );
      expect(key('viewSolutionButton').hitTestable(), findsOneWidget);
    });
  }
  testWidgets('Retry history twice without showing an invented save result', (
    t,
  ) async {
    final s = _Store()..unavailable = true;
    final c = await show(t, s);
    expect(c.ready, isTrue);
    expect(c.receiptIssue, isTrue);
    final row = key('checkSaveHome');
    await focus(t, row);
    await shot(t, 'no-service');
    await t.tap(row);
    await t.pumpAndSettle();
    expect(c.ready, isTrue);
    expect(c.receiptIssue, isTrue);
    expect(c.error, isNotNull);
    expect(s.requested, isEmpty);
    await focus(t, row);
    await shot(t, 'no-service-twice');
    s.unavailable = false;
    await t.tap(row);
    await t.pumpAndSettle();
    expect(c.error, isNull);
    expect(c.receiptIssue, isFalse);
    expect(c.ready, isTrue);
    expect(row, findsNothing);
    expect(s.requested, isEmpty);
    await shot(t, 'service-restored');
  });
}
