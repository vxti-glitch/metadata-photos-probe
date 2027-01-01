// Dart · receipt_isolation_test.dart · Flutter · untrusted replies across recovery and delivery
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/workspace/delivery.dart';

import 'fake_media_bridge.dart';
import 'workspace_recovery_test.dart' as lab;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> blocked(EditorController c, FakeMediaBridge b) async {
    final file = c.sessions.firstWhere((s) => s.id == lab.idFor(1));
    c.select(file);
    c.acknowledge(true);
    expect(c.canExport, isFalse);
    await c.exportFiles();
    await c.shareFiles();
    c.toggleBatch(file, true);
    await c.exportSelectedBatch(acknowledgeIncomplete: true);
    await c.shareSelectedBatch(acknowledgeIncomplete: true);
    await c.deliverCopies(Destination.files, [file], permitRepeat: true);
    await c.deliverCopies(Destination.share, [file], permitRepeat: true);
    expect(b.exports, 0);
    expect(b.shares, 0);
  }

  for (final bad in ['wrong operation', 'wrong changes', 'failed recheck']) {
    for (final when in ['immediately', 'relaunch', 'skip', 'another job']) {
      test('$bad cannot be handed off $when', () async {
        final b = lab.DurableLab(2)
          ..badPlan = bad == 'wrong operation'
          ..returnedPatch = bad == 'wrong changes'
              ? MetadataPatch(values: {'make': 'Other'})
              : null;
        final id = lab.idFor(1);
        final c = await lab.open(b);
        c.select(c.sessions.first);
        await c.processMetadata(lab.patch);
        if (bad == 'failed recheck') b.rejectedReceipts.add(id);
        final d = bad == 'failed recheck' || when == 'relaunch'
            ? await lab.open(b)
            : c;
        expect(d.completedCopies, isEmpty);
        if (when == 'skip' || when == 'another job') {
          await d.skipJob(id);
          expect(d.queue.single.stage, WorkStage.skipped);
        }
        if (when == 'another job') {
          b.badPlan = false;
          b.returnedPatch = null;
          final other = lab.idFor(2);
          await d.processBatch({other: lab.patch});
          expect(d.completedCopies.single.id, other);
        }
        await blocked(d, b);
        if (when == 'another job' || when == 'skip') {
          await blocked(await lab.open(b), b);
        }
      });
    }
  }

  test(
    'a legitimate pre-existing receipt survives a failed later edit',
    () async {
      final b = lab.DurableLab(1);
      final c = await lab.open(b);
      c.select(c.sessions.single);
      await c.processMetadata(lab.patch);
      final original = c.selected!.processing!;
      b.reject.add(c.selected!.id);
      await c.processMetadata(MetadataPatch(values: {'make': 'Second'}));
      expect(c.error, isNotNull);
      expect(c.selected!.processing!.id, original.id);
      await c.skipRemaining();
      final after = await lab.open(b);
      after.select(after.sessions.single);
      expect(after.canExport, isTrue);
      await after.exportFiles();
      expect(b.exportedProcessingId, original.id);
    },
  );

  test('a deliberate retry can deliver the new matching receipt', () async {
    final b = lab.DurableLab(1)..badPlan = true;
    final c = await lab.open(b);
    c.select(c.sessions.single);
    await c.processMetadata(lab.patch);
    final foreign = b.sessions.single.processing!.id;
    b.badPlan = false;
    await c.retryFile(lab.idFor(1));
    expect(c.queueCompletedCount, 1);
    expect(c.canExport, isTrue);
    await c.exportFiles();
    expect(b.exportedProcessingId, isNot(foreign));
    expect(b.exportedProcessingId, c.sessions.single.processing!.id);
  });

  test('missing digest from legacy response cannot be exported after reconciliation', () async {
    final b = FakeMediaBridge()
      ..sessions = [lab.source(1)]
      ..nextStatus = IntegrityStatus.verified;
    final c = await lab.open(b);
    c.select(c.sessions.single);
    await c.processMetadata(lab.patch);
    expect(c.error, contains('differs'));
    await blocked(c, b);
  });
}
