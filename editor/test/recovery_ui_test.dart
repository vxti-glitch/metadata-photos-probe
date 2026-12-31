// Dart · recovery_ui_test.dart · Flutter test
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/workspace/batch_screen.dart';

import 'workspace_recovery_test.dart' as lab;

void main() {
  Future<EditorController> mount(
    WidgetTester tester,
    lab.DurableLab b, {
    double scale = 1,
  }) async {
    final c = await lab.open(b);
    tester.view.physicalSize = Size(scale == 1 ? 393 : 320, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(MaterialApp(home: BatchScreen(controller: c)));
    await tester.pumpAndSettle();
    return c;
  }

  Future<void> tap(WidgetTester tester, String key) async {
    final f = find.byKey(Key(key));
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await tester.pumpAndSettle();
  }

  lab.DurableLab paused() {
    final b = lab.DurableLab(4);
    b.editorState['schemaVersion'] = 1;
    b.editorState['queue'] = [
      for (var i = 1; i <= 4; i++)
        QueueItem(
          lab.idFor(i),
          lab.patch,
          sourceDigest: lab.hashFor(i),
          planId: lab.idFor(i + 100),
          reservedName: 'IMG_400$i.HEIC',
          status: i <= 2
              ? 'failed'
              : i == 3
              ? 'pending'
              : 'running',
        ).toMap(),
    ];
    return b;
  }

  testWidgets(
    'A long queue builds only visible rows and still opens the last saved edit',
    (tester) async {
      final b = lab.DurableLab(100);
      b.editorState['schemaVersion'] = 1;
      b.editorState['queue'] = [
        for (var i = 1; i <= 100; i++)
          QueueItem(
            lab.idFor(i),
            lab.patch,
            sourceDigest: lab.hashFor(i),
            planId: lab.idFor(100 + i),
            reservedName: 'IMG_${4000 + i}.HEIC',
            status: 'pending',
          ).toMap(),
      ];
      final c = await mount(tester, b);
      expect(
        find.byType(BatchFileRow, skipOffstage: false).evaluate().length,
        lessThan(25),
      );
      final last = find.byKey(ValueKey(lab.idFor(100)));
      await tester.scrollUntilVisible(
        last,
        500,
        scrollable: find.byType(Scrollable).first,
        maxScrolls: 38,
      );
      await tester.pumpAndSettle();
      expect(last, findsOneWidget);
      await tester.tap(last);
      await tester.pumpAndSettle();
      expect(find.text('Saved edits'), findsOneWidget);
      expect(find.text('IMG_4100.HEIC'), findsOneWidget);
      expect(c.queueWaitingCount, 100);
    },
  );

  testWidgets(
    'Resume and retry are distinct, preserve successes and target one file at a time',
    (tester) async {
      final b = paused();
      final c = await mount(tester, b);
      expect(c.queueWaitingCount, 2);
      expect(c.queueFailedCount, 2);
      expect(find.text('Resume 2 files'), findsOneWidget);
      await tap(tester, 'resumeWaiting');
      expect(b.calls, [lab.idFor(3), lab.idFor(4)]);
      expect(find.text('2 of 4 ready'), findsOneWidget);
      await tap(tester, 'exportPartial');
      expect(b.exports, 1);
      expect(b.calls, hasLength(2));
      await tap(tester, 'retry-${lab.idFor(2)}');
      expect(c.queueCompletedCount, 3);
      expect(b.calls.last, lab.idFor(2));
      await tap(tester, 'retryFailures');
      expect(c.hasWorkToResume, isFalse);
      expect(b.calls, [lab.idFor(3), lab.idFor(4), lab.idFor(2), lab.idFor(1)]);
      expect(find.text('Export 4 copies'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('Skip requires a specific confirmation and survives relaunch', (
    tester,
  ) async {
    final b = paused();
    final c = await mount(tester, b);
    await tap(tester, 'skip-${lab.idFor(1)}');
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(c.queueFailedCount, 2);
    await tap(tester, 'skip-${lab.idFor(1)}');
    await tester.tap(find.text('Skip file'));
    await tester.pumpAndSettle();
    expect(c.queueFailedCount, 1);
    final second = await lab.open(b);
    expect(second.queueWaitingCount, 2);
    expect(second.queueFailedCount, 1);
    expect(second.queue.first.status, 'skipped');
    expect(b.calls, isEmpty);
  });
  testWidgets(
    'At large text sizes errors stay selectable and an absent original cannot be retried',
    (tester) async {
      final b = paused();
      b.sessions.removeWhere((s) => s.id == lab.idFor(1));
      final c = await mount(tester, b, scale: 2);
      expect(c.queueFailedCount, 1);
      expect(find.byKey(Key('retry-${lab.idFor(1)}')), findsNothing);
      await tester.scrollUntilVisible(
        find.byKey(Key('locate-${lab.idFor(1)}')),
        180,
        scrollable: find.byType(Scrollable).first,
      );
      await tap(tester, 'locate-${lab.idFor(1)}');
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(b.calls, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
}
