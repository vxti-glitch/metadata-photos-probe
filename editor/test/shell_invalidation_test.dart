// Dart · shell_invalidation_test.dart · Flutter · full application rebuild probe
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/editor_app.dart';
import 'package:metadata_editor/editor_controller.dart';

import 'workspace_recovery_test.dart' as lab;

void main() {
  for (final size in [10, 50, 100]) {
    testWidgets(
      'Progress for $size writes updates work without rebuilding the license host',
      (t) async {
        final b = lab.DurableLab(size)..metadataLease = Completer<void>();
        final c = EditorController(b);
        addTearDown(c.dispose);
        var hosts = 0, changes = 0;
        c.addListener(() => changes++);
        await t.pumpWidget(
          MetadataEditorApp(
            controller: c,
            applicationBuilder: (_, child) {
              hosts++;
              return child!;
            },
          ),
        );
        await t.pumpAndSettle();
        expect(c.ready, isTrue);
        final first = hosts;
        final notified = changes;
        final samples = <int>[];
        final batch = c.processBatch(lab.plan(b));
        await t.pump();
        for (int i = 0; i < size; i++) {
          expect(b.calls.length, i + 1);
          final watch = Stopwatch()..start();
          final gate = b.metadataLease!;
          b.metadataLease = Completer<void>();
          gate.complete();
          await t.pump(const Duration(milliseconds: 16));
          watch.stop();
          samples.add(watch.elapsedMicroseconds);
          expect(c.queueCompletedCount, i + 1);
          expect(t.takeException(), isNull);
        }
        await batch;
        await t.pumpAndSettle();
        expect(c.error, isNull);
        expect(c.busy, isFalse);
        expect(c.queueCompleted, size);
        samples.sort();
        stdout.writeln(
          'SHELL_VIEW ${jsonEncode({'count': size, 'changes': changes - notified, 'rebuilds': hosts - first, 'p50us': samples[(size - 1) ~/ 2], 'p95us': samples[(size * .95).ceil() - 1]})}',
        );
        expect(changes - notified, greaterThan(size));
        expect(hosts, first);
      },
    );
  }
  testWidgets(
    'Theme and reduce motion still reach the root during preference changes',
    (t) async {
      final c = EditorController(lab.DurableLab(2));
      addTearDown(c.dispose);
      const probe = Key('motion-probe');
      await t.pumpWidget(
        MetadataEditorApp(
          controller: c,
          applicationBuilder: (_, child) =>
              KeyedSubtree(key: probe, child: child!),
        ),
      );
      await t.pumpAndSettle();
      for (final (appearance, motion) in [
        ('dark', true),
        ('light', false),
        ('dark', false),
        ('dark', true),
      ]) {
        await c.setAppearance(appearance);
        await t.pumpAndSettle();
        await c.changePreference('reduceMotion', motion);
        await t.pumpAndSettle();
        final context = t.element(find.byKey(probe));
        expect(Theme.of(context).brightness.name, appearance);
        expect(MediaQuery.disableAnimationsOf(context), motion);
        expect(t.takeException(), isNull);
      }
    },
  );
}
