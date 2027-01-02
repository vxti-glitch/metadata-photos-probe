// Dart · issue_history_test.dart · Flutter · distinguish recorded issues from current processing
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/settings_screen.dart';
import 'package:metadata_editor/workspace/history.dart';
import 'package:metadata_editor/workspace/history_screen.dart';

import 'history_test.dart' show HistoryLab;
import 'qa/matrix.dart' show configure, displays, frame;
import 'qa/visual_windows.dart' show prepareEditorAssets;
import 'workspace_recovery_test.dart' show open, plan, patch, idFor;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  final recorded = DateTime(2027, 1, 2, 11, 38);

  for (final (display, dark, scale, hour24) in [
    (1, true, 1.0, false),
    (0, false, 1.7, false),
    (5, false, 1.0, true),
  ]) {
    final localClock = hour24 ? '11:38' : '11:38\u00a0AM';
    final root = GlobalKey();
    Future<void> mount(WidgetTester t, Widget screen) async {
      configure(
        t,
        displays[display],
        dark: dark,
        scale: scale,
        reduce: false,
        bold: scale > 1,
        index: hour24 ? 1 : 0,
      );
      await t.pumpWidget(
        RepaintBoundary(
          key: root,
          child: MaterialApp(
            theme: dark ? AppTheme.darkTheme() : AppTheme.lightTheme(),
            debugShowCheckedModeBanner: false,
            home: screen,
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(
        MediaQuery.alwaysUse24HourFormatOf(t.element(find.byKey(root))),
        hour24,
      );
    }

    Future<void> reveal(WidgetTester t, String key, String filename) async {
      final target = find.byKey(Key(key));
      if (target.evaluate().isEmpty) {
        await t.scrollUntilVisible(
          target,
          160,
          scrollable: find.byType(Scrollable).first,
        );
      }
      await Scrollable.ensureVisible(t.element(target), alignment: .35);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      if (Platform.isWindows &&
          Platform.environment.containsKey('EDITOR_QA_OUTPUT')) {
        await frame(t, root, '$filename-$display', folder: 'dated');
      }
    }

    testWidgets(
      'last failure is dated after successful work on display $display',
      (t) async {
        final b = HistoryLab(2);
        final c = await open(b);
        c.recordError('Private media detail', code: 'ERR_PROCESSING');
        c.lastErrorTime = recorded.toUtc();
        await c.processBatch(plan(b));
        expect(c.error, isNull);
        expect(c.completedCopies, hasLength(2));
        expect(c.lastErrorCode, 'ERR_PROCESSING');
        await mount(t, SettingsScreen(controller: c));
        await reveal(t, 'recentErrorBanner', 'after-success');
        expect(find.text('Last recorded issue'), findsOneWidget);
        expect(find.text('Processing could not finish'), findsOneWidget);
        expect(find.text('Private media detail'), findsNothing);
        expect(find.textContaining(localClock), findsOneWidget);
        expect(find.textContaining('Jan 2, 2027'), findsOneWidget);
        expect(
          find.byKey(const Key('viewRecentErrorFixButton')),
          findsOneWidget,
        );
        await t.ensureVisible(
          find.byKey(const Key('dismissRecentErrorButton')),
        );
        await t.pumpAndSettle();
        await t.tap(find.byKey(const Key('dismissRecentErrorButton')));
        await t.pumpAndSettle();
        expect(find.byKey(const Key('recentErrorBanner')), findsNothing);
        expect(c.completedCopies, hasLength(2));
        expect(t.takeException(), isNull);
      },
    );

    testWidgets('archived issues can lack a timestamp on display $display', (
      t,
    ) async {
      final c = await open(HistoryLab(1));
      c.recordError('Private detail', code: 'ERR_PROCESSING');
      c.lastErrorTime = null;
      await mount(t, SettingsScreen(controller: c));
      final badge = find.byKey(const Key('recentErrorBanner'));
      await t.scrollUntilVisible(
        badge,
        140,
        scrollable: find.byType(Scrollable).first,
      );
      await t.pumpAndSettle();
      expect(find.text('Last recorded issue'), findsOneWidget);
      expect(find.textContaining('Private detail'), findsNothing);
      expect(
        find.descendant(
          of: badge,
          matching: find.textContaining(RegExp('[0-9]{1,2}:[0-9]{2}')),
        ),
        findsNothing,
      );
      c.recordError('Second issue', code: 'ERR_PROCESSING');
      c.lastErrorTime = DateTime(2027, 1, 3, 0, 6).toUtc();
      await t.pumpAndSettle();
      expect(find.textContaining('Jan 3, 2027'), findsOneWidget);
      expect(
        find.textContaining(hour24 ? '00:06' : '12:06\u00a0AM'),
        findsOneWidget,
      );
      c.clearLastError();
      await t.pumpAndSettle();
      expect(badge, findsNothing);
      expect(t.takeException(), isNull);
    });

    testWidgets('history keeps the time together on display $display', (
      t,
    ) async {
      final c = await open(HistoryLab(2));
      final run = ProcessingRun.capture([
        QueueItem(idFor(1), patch),
        QueueItem(idFor(2), patch),
      ], time: recorded);
      c.activity = ActivityLog(entries: [run]);
      await mount(t, HistoryScreen(controller: c));
      await reveal(t, 'run_${run.id}', 'history');
      final title = find.textContaining('11:38');
      final paragraph = t.renderObject<RenderParagraph>(title);
      final str = paragraph.text.toPlainText();
      final start = str.indexOf('11:38');
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: start, extentOffset: str.length),
      );
      expect(boxes.map((b) => b.top).toSet(), hasLength(1));
      expect(str, endsWith(localClock));
      expect(str, contains('Jan 2, 2027'));
      final dateBoxes = paragraph.getBoxesForSelection(
        TextSelection(
          baseOffset: str.indexOf('Jan'),
          extentOffset: str.indexOf('2027') + 4,
        ),
      );
      expect(dateBoxes.map((b) => b.top).toSet(), hasLength(1));
      await t.tap(find.byKey(Key('run_${run.id}')));
      await t.pumpAndSettle();
      expect(find.text('Edit details'), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }
}
