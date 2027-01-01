// Dart · batch_resources_test.dart · Flutter widget tests for iOS resource signals
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/editor_app.dart';
import 'package:metadata_editor/editor_controller.dart';

import 'workspace_recovery_test.dart' as lab;

void main() {
  for (final pressure in [true, false]) {
    testWidgets(
      '${pressure ? 'Memory pressure' : 'Background'} finishes the active write, saves the queue and waits for explicit resume',
      (tester) async {
        final b = lab.DurableLab(4)..metadataLease = Completer<void>();
        final c = EditorController(b);
        addTearDown(c.dispose);
        await tester.pumpWidget(MetadataEditorApp(controller: c));
        await tester.pumpAndSettle();
        expect(c.ready, isTrue, reason: c.error);
        expect(c.busy, isFalse);
        expect(c.sessions, hasLength(4));
        expect(b.sessions, hasLength(4));
        final work = c.processBatch(lab.plan(b));
        expect(c.busy, isTrue, reason: c.error);
        await tester.pump();
        expect(b.calls, [lab.idFor(1)]);
        final names = c.queue.map((q) => q.reservedName).toList();
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        expect(c.pauseRequested, isFalse);
        if (pressure) {
          tester.binding.handleMemoryPressure();
        } else {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.hidden,
          );
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.paused,
          );
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.hidden,
          );
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
        }
        expect(c.pauseRequested, isTrue);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        b.metadataLease!.complete();
        await tester.pump();
        await work;
        await tester.pumpAndSettle();
        expect(c.queueCompletedCount, 1);
        expect(c.queueWaitingCount, 3);
        expect(c.notice, contains(pressure ? 'memory' : 'background'));
        expect(b.calls, [lab.idFor(1)]);
        await c.resumeWaiting();
        await tester.pumpAndSettle();
        expect(c.queueCompletedCount, 4);
        expect(c.queue.map((q) => q.reservedName), names);
        expect(b.calls, List.generate(4, (i) => lab.idFor(i + 1)));
        expect(tester.takeException(), isNull);
      },
    );
  }
  for (final earlyMemory in [true, false]) {
    test(
      'Background description survives concurrent resource pressure, memory first $earlyMemory',
      () async {
        final b = lab.DurableLab(3)..metadataLease = Completer<void>();
        final c = await lab.open(b);
        final work = c.processBatch(lab.plan(b));
        await Future<void>.delayed(Duration.zero);
        c.pauseForResources(memoryPressure: earlyMemory);
        c.pauseForResources(memoryPressure: !earlyMemory);
        b.metadataLease!.complete();
        await work;
        expect(c.notice, contains('background'));
        expect(c.queueCompletedCount, 1);
        expect(c.queueWaitingCount, 2);
        expect(c.queueFailedCount, 0);
      },
    );
  }
  test('A single operation still completes during a resource signal', () async {
    final b = lab.DurableLab(1)..metadataLease = Completer<void>();
    final c = await lab.open(b);
    final work = c.processBatch(lab.plan(b));
    await Future<void>.delayed(Duration.zero);
    c.pauseForResources(memoryPressure: true);
    expect(c.pauseRequested, isFalse);
    b.metadataLease!.complete();
    await work;
    expect(c.queueCompletedCount, 1);
    expect(b.calls, [lab.idFor(1)]);
  });
}
