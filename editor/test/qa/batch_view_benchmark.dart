// Dart · batch_view_benchmark.dart · Flutter host measurements for synthetic queues
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/workspace/batch_screen.dart';

import '../workspace_recovery_test.dart' as lab;

void main() {
  testWidgets('batch view scrolling and build wall time', (tester) async {
    tester.view.physicalSize = const Size(375, 667);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    for (final n in [1, 5, 10, 25, 50, 100]) {
      final b = lab.DurableLab(n);
      b.editorState = {
        'schemaVersion': 1,
        'queue': [
          for (int i = 1; i <= n; i++)
            QueueItem(
              lab.idFor(i),
              lab.patch,
              sourceDigest: lab.hashFor(i),
              planId: lab.idFor(i + 100),
              reservedName: 'IMG_${4000 + i}.HEIC',
              status: 'pending',
            ).toMap(),
        ],
      };
      final c = await lab.open(b);
      expect(c.ready, isTrue);
      final watch = Stopwatch()..start();
      await tester.pumpWidget(
        MaterialApp(
          key: ValueKey(n),
          home: BatchScreen(controller: c),
        ),
      );
      await tester.pumpAndSettle();
      watch.stop();
      final mounted = find
          .byType(BatchFileRow, skipOffstage: false)
          .evaluate()
          .length;
      final scroll = tester.state<ScrollableState>(
        find.byType(Scrollable).first,
      );
      final samples = <int>[];
      int maxRows = mounted;
      for (int i = 1; i <= 20; i++) {
        final timer = Stopwatch()..start();
        scroll.position.jumpTo(scroll.position.maxScrollExtent * i / 20);
        await tester.pump();
        timer.stop();
        samples.add(timer.elapsedMicroseconds);
        final rows = find
            .byType(BatchFileRow, skipOffstage: false)
            .evaluate()
            .length;
        if (rows > maxRows) maxRows = rows;
        expect(tester.takeException(), isNull);
      }
      samples.sort();
      stdout.writeln(
        'BATCH_VIEW ${jsonEncode({'count': n, 'initialUs': watch.elapsedMicroseconds, 'mounted': mounted, 'maxRows': maxRows, 'p50us': samples[9], 'p95us': samples[18]})}',
      );
      await tester.pumpWidget(const SizedBox());
    }
  });
}
