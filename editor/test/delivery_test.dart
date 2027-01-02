// Dart · delivery_test.dart · Flutter · per-copy consent, lost callbacks, full editor handoff
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/editor_app.dart';
import 'package:metadata_editor/media_bridge.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/workspace/save_screen.dart';
import 'package:metadata_editor/workspace/delivery.dart';
import 'package:metadata_editor/components/controls.dart';

import 'fake_media_bridge.dart';

import 'package:metadata_editor/workspace/recovery.dart' show newPlanId;

import 'workspace_recovery_test.dart' show DurableLab, idFor;

class DeliveryLab extends DurableLab implements DeliveryService {
  DeliveryLab() : super(0);
  final results = <SaveReceipt>[];
  final requested = <Destination>[];
  List<Map<String, Object?>> sent = [];
  bool drop = false, unavailable = false, cancelNext = false;
  Completer<void>? waiting;
  @override
  Future<List<SaveReceipt>> deliveryHistory() async {
    if (unavailable) throw const FormatException('No receipt service');
    return List.unmodifiable(results);
  }

  @override
  Future<List<SaveReceipt>> checkDestination(
    SaveReceipt receipt,
    bool found,
  ) async {
    results.remove(receipt);
    results.add(
      SaveReceipt(
        receipt.output,
        receipt.destination,
        found ? SaveOutcome.seen : SaveOutcome.missing,
        DateTime.utc(2026),
        earlier: receipt.earlier,
        receipt: receipt.receipt,
      ),
    );
    return deliveryHistory();
  }

  @override
  Future<DeliveryReply> deliver(
    Destination destination,
    List<Map<String, Object?>> targets,
  ) async {
    final receipt = newPlanId();
    requested.add(destination);
    sent = targets;
    if (waiting != null) await waiting!.future;
    for (final row in targets) {
      final id = row['processingId'] as String;
      final prior = results
          .where((r) => r.output == id && r.destination == destination)
          .singleOrNull;
      results.removeWhere(
        (r) => r.output == id && r.destination == destination,
      );
      results.add(
        SaveReceipt(
          id,
          destination,
          drop
              ? SaveOutcome.pending
              : cancelNext
              ? SaveOutcome.canceled
              : destination == Destination.share
              ? SaveOutcome.handedOff
              : SaveOutcome.saved,
          DateTime.utc(2026, 10, 12, 19, 8),
          receipt: receipt,
          earlier: prior != null && prior.outcome.completed
              ? prior.outcome
              : prior?.earlier,
        ),
      );
    }
    if (drop) {
      throw PlatformException(
        code: 'save_uncertain',
        message: 'Check the destination before saving again.',
      );
    }
    return (completed: !cancelNext, receipt: receipt);
  }
}

void main() {
  final normal = fixture(
    status: IntegrityStatus.verified,
    outputDisplayName: 'Studio.HEIC',
  );
  final limited = fixture(
    id: idFor(10),
    processingId: nextOutputId,
    kind: MediaKind.mov,
    status: IntegrityStatus.incomplete,
    outputDisplayName: 'Portrait.MOV',
  );
  final stamp = DateTime.utc(2026, 1, 1);
  Future<EditorController> launch(DeliveryLab api) async {
    final c = EditorController(api);
    addTearDown(c.dispose);
    await c.initialize();
    return c;
  }

  test('receipt reader rejects conflicting kinds, duplicate IDs and unknown status', () {
    final row = {
      'kind': 'share',
      'state': 'handedOff',
      'id': outputId,
      'time': stamp.toIso8601String(),
    };
    expect(
      SaveReceipt.list({
        'items': [row],
      }).single.description,
      'Share · Handed off',
    );
    expect(
      () => SaveReceipt.list({
        'items': [row, row],
      }),
      throwsFormatException,
    );
    for (final altered in [
      {'kind': 'files'},
      {'state': 'saved'},
      {'id': 'bad'},
      {'state': 'invalid'},
      {'earlier': 'pending'},
      {'time': 'tomorrow'},
    ]) {
      expect(
        () => SaveReceipt.decode({...row, ...altered}),
        throwsFormatException,
      );
    }
  });
  test('acknowledgment covers only exact IDs and cannot bless a mismatch', () {
    expect(
      () => deliveryTargets([normal, limited], {outputId}),
      throwsFormatException,
    );
    expect(() => deliveryTargets([normal, normal], {}), throwsFormatException);
    expect(
      () => deliveryTargets(
        [fixture(status: IntegrityStatus.mismatch)],
        {outputId},
      ),
      throwsFormatException,
    );
    expect(
      () => deliveryTargets(
        [fixture(status: IntegrityStatus.verified, failedCheck: true)],
        {outputId},
      ),
      throwsFormatException,
    );
    final batch = deliveryTargets([normal, limited], {nextOutputId});
    expect(batch.map((e) => e['acknowledgeIncomplete']), [false, true]);
  });
  test(
    'save, share and ZIP enforce a serialized lease and duplicate confirmation',
    () async {
      final api = DeliveryLab()
        ..sessions = [normal, limited]
        ..waiting = Completer<void>();
      final c = await launch(api);
      final first = c.deliverCopies(
        Destination.archive,
        c.sessions,
        acknowledgedIds: {nextOutputId},
      );
      await c.deliverCopies(Destination.share, [normal]);
      expect(api.requested, [Destination.archive]);
      api.waiting!.complete();
      await first;
      expect(c.receipts, hasLength(2));
      await c.deliverCopies(Destination.archive, [normal]);
      expect(api.requested, hasLength(1));
      await c.deliverCopies(Destination.archive, [normal], permitRepeat: true);
      await c.deliverCopies(Destination.share, [normal]);
      expect(api.requested, [
        Destination.archive,
        Destination.archive,
        Destination.share,
      ]);
      expect(c.notice, contains('handed off'));
      api.cancelNext = true;
      await c.deliverCopies(Destination.files, [normal]);
      expect(c.notice, contains('canceled'));
      expect(c.receiptsFor(outputId).last.outcome, SaveOutcome.canceled);
    },
  );
  test('unknown save blocks the same destination after restart, pending survives a blocked retry', () async {
    final api = DeliveryLab()
      ..sessions = [normal]
      ..drop = true;
    final c = await launch(api);
    await c.deliverCopies(Destination.photos, [normal]);
    expect(c.unconfirmedSaves.single.destination, Destination.photos);
    final restored = await launch(api);
    await restored.deliverCopies(Destination.photos, [
      normal,
    ], permitRepeat: true);
    expect(api.requested, hasLength(1));
    final update = restored.checkDestination(
      restored.unconfirmedSaves.single,
      false,
    );
    final during = restored.progressLabel;
    await update;
    expect(during, 'Updating save history…');
    expect(restored.progressLabel, isEmpty);
    expect(restored.unconfirmedSaves, isEmpty);
    expect(api.requested, hasLength(1));
    api.drop = false;
    await restored.deliverCopies(Destination.photos, [normal]);
    expect(api.requested, hasLength(2));
    expect(restored.receipts.single.outcome, SaveOutcome.saved);
  });
  test('missing journal does not block startup and stale copies never reach native', () async {
    final api = DeliveryLab()
      ..sessions = [normal]
      ..unavailable = true;
    final c = await launch(api);
    expect(c.ready, isTrue);
    expect(c.receiptIssue, isTrue);
    await c.deliverCopies(Destination.files, [normal]);
    expect(api.requested, isEmpty);
    api.unavailable = false;
    await c.refreshDeliveries();
    expect(c.receiptIssue, isFalse);
    await c.deliverCopies(Destination.files, [
      fixture(processingId: nextOutputId, status: IntegrityStatus.verified),
    ]);
    expect(api.requested, isEmpty);
  });
  testWidgets(
    'typed native delivery refuses a malformed success and sends no raw file paths',
    (t) async {
      const channel = MethodChannel('test.delivery');
      final handler = t.binding.defaultBinaryMessenger;
      final bridge = NativeMediaBridge(channel: channel);
      handler.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'workspace.deliver');
        expect(call.arguments, {
          'version': 2,
          'kind': 'photos',
          'selection': {
            'items': [
              {
                'sessionId': sourceId,
                'processingId': outputId,
                'acknowledgeIncomplete': false,
              },
            ],
          },
        });
        return {
          'version': 2,
          'result': {'completed': 'false'},
        };
      });
      addTearDown(() => handler.setMockMethodCallHandler(channel, null));
      await expectLater(
        bridge.deliver(Destination.photos, deliveryTargets([normal], {})),
        throwsFormatException,
      );
    },
  );
  Future<void> press(WidgetTester t, String key) async {
    final f = find.byKey(Key(key));
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
  }

  Future<void> size(WidgetTester t, {double scale = 1}) async {
    t.view.physicalSize = const Size(360, 780);
    t.view.devicePixelRatio = 1;
    t.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
  }

  testWidgets(
    'explicit Photos approval sends exactly the chosen result and never an unacknowledged one',
    (t) async {
      await size(t);
      final api = DeliveryLab()..sessions = [normal, limited];
      final c = await launch(api);
      await t.pumpWidget(
        MaterialApp(
          home: SaveScreen(controller: c, copies: c.sessions),
        ),
      );
      await t.pumpAndSettle();
      final button = find.byKey(const Key('deliverSelection'));
      expect(t.widget<MainAction>(button).onPressed, isNull);
      await press(t, 'chooseOutput_$outputId');
      await press(t, 'acceptOutput_$nextOutputId');
      await press(t, 'chooseDestination');
      await press(t, 'pick_photos');
      await press(t, 'deliverSelection');
      expect(api.requested, isEmpty);
      await press(t, 'confirmDelivery');
      expect(api.requested, [Destination.photos]);
      expect(api.sent.single['processingId'], nextOutputId);
      expect(api.sent.single['acknowledgeIncomplete'], isTrue);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'Home opens lost handoff and resolves it from owner observation without resending',
    (t) async {
      await size(t, scale: 1.7);
      final api = DeliveryLab()
        ..sessions = [normal]
        ..results.add(
          SaveReceipt(outputId, Destination.files, SaveOutcome.pending, stamp),
        );
      final c = EditorController(api);
      addTearDown(c.dispose);
      await t.pumpWidget(MetadataEditorApp(controller: c));
      await t.pumpAndSettle();
      await press(t, 'checkSaveHome');
      final review = find.byKey(const Key('resolve_${outputId}_files'));
      await t.scrollUntilVisible(
        review,
        200,
        scrollable: find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await press(t, 'resolve_${outputId}_files');
      await press(t, 'saveFound');
      expect(c.unconfirmedSaves, isEmpty);
      expect(api.requested, isEmpty);
      expect(c.receipts.single.outcome, SaveOutcome.seen);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets('Select failed saves keeps only missing or failed results', (
    t,
  ) async {
    await size(t);
    final api = DeliveryLab()
      ..sessions = [normal, limited]
      ..results.addAll([
        SaveReceipt(outputId, Destination.files, SaveOutcome.failed, stamp),
        SaveReceipt(nextOutputId, Destination.files, SaveOutcome.saved, stamp),
      ]);
    final c = await launch(api);
    await t.pumpWidget(
      MaterialApp(
        home: SaveScreen(controller: c, copies: c.sessions),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.text('Select failed saves'));
    await t.pumpAndSettle();
    await press(t, 'deliverSelection');
    expect(api.sent.single['processingId'], outputId);
    expect(t.takeException(), isNull);
  });
}
