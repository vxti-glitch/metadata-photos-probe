// Dart · save_journal_outcomes_test.dart · Flutter iOS · save history and revalidation
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/workspace/delivery.dart';

import 'delivery_test.dart' show DeliveryLab;
import 'recovered_delivery_test.dart' show RestoredDelivery;
import 'workspace_recovery_test.dart' as lab;

void main() {
  for (final canceled in [false, true]) {
    test(
      'A local activity write failure preserves the Files outcome canceled $canceled',
      () async {
        final b = DeliveryLab()..sessions = [lab.source(1)];
        final c = await lab.open(b);
        await c.processBatch(lab.plan(b));
        expect(c.activity.entries, isNotEmpty);
        final copy = c.completedCopies.single;
        b.cancelNext = canceled;
        b.stateSaveError = const FormatException('Local activity unavailable.');
        await c.deliverCopies(Destination.files, [copy]);
        expect(b.requested, [Destination.files]);
        expect(c.statePersistenceError, isNotNull);
        expect(
          c.receipts.single.outcome,
          canceled ? SaveOutcome.canceled : SaveOutcome.saved,
        );
        expect(c.notice, contains('Activity could not be saved.'));
        expect(
          c.notice,
          contains(canceled ? 'Export canceled' : 'Copy saved to Files.'),
        );
        b.stateSaveError = null;
        final again = await lab.open(b);
        await again.deliverCopies(Destination.files, again.sessions);
        expect(b.requested, hasLength(canceled ? 2 : 1));
        if (!canceled) expect(again.error, isNotNull);
      },
    );
  }
  test('Warn again if the same recovered copy acquires a limitation', () async {
    final b = RestoredDelivery(1)..limited = 1;
    final c = await lab.open(b);
    c.select(c.sessions.single);
    c.acknowledge(true);
    await c.checkRecoveredCopies(c.sessions);
    expect(c.acknowledged, isFalse);
    expect(c.canExport, isFalse);
    expect(c.selected!.processing!.integrity.needsAcknowledgment, isTrue);
    expect(b.requested, isEmpty);
    c.acknowledge(true);
    expect(c.canExport, isTrue);
  });
}
