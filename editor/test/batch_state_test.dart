// Dart · batch_state_test.dart · Flutter iOS · each batch state appears with the right action
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/editor_app.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';

import 'qa/filename_layout.dart' show checkExtension;
import 'qa/matrix.dart' show configure, displays, frame, press;
import 'qa/precision_recovery.dart';
import 'qa/visual_windows.dart' show prepareEditorAssets;
import 'workspace_recovery_test.dart' as lab;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  final render =
      Platform.isWindows &&
      Platform.environment.containsKey('EDITOR_QA_OUTPUT');

  for (final (mode, index) in [
    ('background', 1),
    ('skipped', 8),
    ('error', 3),
    ('complete', 0),
    ('paused', 10),
  ]) {
    testWidgets('Result status and recovery for $mode', (t) async {
      configure(
        t,
        displays[index],
        dark: index == 8 || index == 1,
        scale: index == 0 ? 1.8 : 1.0,
        reduce: index == 0,
        bold: index == 0,
        index: index,
      );
      final size = mode == 'background' ? 50 : 5;
      final b = JsonJournal(0, MediaKind.png)
        ..batchImportResult = List.generate(
          size,
          (i) => lab.source(i + 1, null, MediaKind.png),
        )
        ..metadataLease = Completer<void>();
      if (mode == 'error') b.reject.add(lab.idFor(2));
      final c = EditorController(b);
      addTearDown(c.dispose);
      final layer = GlobalKey();
      Future<void> shot(String state) async {
        if (render) await frame(t, layer, '$mode-$state', folder: 'states');
      }

      await t.pumpWidget(
        RepaintBoundary(
          key: layer,
          child: MetadataEditorApp(controller: c),
        ),
      );
      await t.pumpAndSettle();
      await c.changePreference('pauseOnError', true);
      await t.pumpAndSettle();
      await press(t, 'browseFiles');
      await press(t, 'primaryeditAction');
      await t.tap(find.byKey(const Key('primaryreviewAction')));
      await t.pump();
      await t.pump(const Duration(milliseconds: 450));
      await t.pump();
      expect(b.calls, hasLength(1));
      if (mode == 'background') {
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        expect(c.pauseRequested, isTrue);
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      } else if (mode == 'skipped' || mode == 'paused') {
        c.pauseAfterCurrent();
      }
      b.metadataLease!.complete();
      await t.pumpAndSettle();
      if (mode == 'skipped') {
        await c.skipRemaining();
        await t.pumpAndSettle();
      }
      expect(
        c.queueCompletedCount,
        mode == 'complete' ? size : 1,
        reason: c.error,
      );
      expect(c.queueFailedCount, mode == 'error' ? 1 : 0);
      final waiting = c.queueWaitingCount;
      expect(waiting, switch (mode) {
        'error' => 3,
        'skipped' || 'complete' => 0,
        _ => size - 1,
      });
      await shot('first');
      if (mode == 'complete') {
        checkExtension(t, '1 · controlled.png');
        final copy = c.queue.first.reservedName!;
        final result = t.widget<Text>(find.textContaining('$copy\n'));
        checkExtension(t, result.data ?? result.textSpan!.toPlainText());
      }
      final retry = find.byKey(const Key('retryUnfinishedBatch'));
      final hadRetry = retry.evaluate().isNotEmpty;
      // Check all paused cards, including lazily built entries.
      final waitingNames = <Key>{};
      if (size > 8 && waiting > 0) {
        final position = Scrollable.of(t.element(retry)).position;
        for (var i = 0; i < size * 3; i++) {
          for (final text in find.text('Waiting to resume').evaluate()) {
            waitingNames.add(text.findAncestorWidgetOfExactType<Card>()!.key!);
          }
          if (position.extentAfter < .1) break;
          position.jumpTo(
            (position.pixels + position.viewportDimension * .6)
                .clamp(0, position.maxScrollExtent)
                .toDouble(),
          );
          await t.pumpAndSettle();
        }
        position.jumpTo(0);
        await t.pumpAndSettle();
      }
      final firstFlag = find.byIcon(Icons.error_outline).evaluate().length;
      final before = find
          .byType(Text)
          .evaluate()
          .map((el) => (el.widget as Text).data)
          .whereType<String>()
          .toList();
      if (hadRetry) {
        await Scrollable.ensureVisible(t.element(retry), alignment: .45);
        await t.pumpAndSettle();
        await shot('action');
        await press(t, 'retryUnfinishedBatch');
        if (mode == 'error') {
          expect(c.queueCompletedCount, 4);
          expect(c.queueFailedCount, 1);
          await shot('retry');
          b.reject.clear();
          await press(t, 'retryUnfinishedBatch');
        }
        expect(c.queueCompletedCount, size);
        expect(c.queueWaitingCount, 0);
        await shot('resumed');
      }
      expect(b.calls.toSet().length, mode == 'skipped' ? 1 : size);
      expect(
        b.calls.length,
        mode == 'skipped'
            ? 1
            : mode == 'error'
            ? size + 1
            : size,
      );
      expect(t.takeException(), isNull);
      expect(hadRetry, waiting > 0);
      expect(
        before.any((s) => s.contains('attempted files need attention')),
        isFalse,
        reason: '$mode summary',
      );
      if (waiting > 0) {
        expect(before.any((s) => s.contains('$waiting waiting')), isTrue);
        expect(
          size > 8
              ? waitingNames
              : before.where((s) => s == 'Waiting to resume'),
          hasLength(waiting),
        );
      }
      if (mode == 'skipped') {
        expect(before.where((s) => s == 'Skipped'), hasLength(4));
      }
      if (mode == 'error') {
        expect(before.any((s) => s.contains('1 needs attention')), isTrue);
      }
      expect(firstFlag, mode == 'error' ? 1 : 0);
      expect(find.textContaining('need attention'), findsNothing);
      expect(find.byKey(const Key('retryUnfinishedBatch')), findsNothing);
      await t.pumpWidget(const SizedBox());
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  }
}
