// Dart · result_receipts_test.dart · Flutter iOS · completed, interrupted and repeated saves
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/editor_app.dart';
import 'package:metadata_editor/media_bridge.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/workspace/delivery.dart';
import 'package:metadata_editor/workspace/save_screen.dart';

import 'delivery_test.dart' show DeliveryLab;
import 'qa/matrix.dart' show configure, displays, frame, press;
import 'qa/visual_windows.dart' show prepareEditorAssets;
import 'workspace_recovery_test.dart' as lab;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'Receipt, naming and workflow guidance never becomes a missing copy error',
    () {
      for (final hint in [
        'You already saved or shared this copy. Use Save options to make another copy.',
        'A name is already in use. Review the adjusted filenames before continuing.',
        'Selected files contain unprocessed copies or checks that still need review.',
        'No processed copies are ready. Review the results and any unchecked items first.',
      ]) {
        expect(simplifyUserError(hint), hint);
      }
    },
  );
  final render =
      Platform.isWindows &&
      Platform.environment.containsKey('EDITOR_QA_OUTPUT');
  setUpAll(prepareEditorAssets);
  for (final (i, count, result) in [
    (1, 1, 'saved'),
    (8, 1, 'sent'),
    (3, 1, 'missing'),
    (4, 1, 'cancel'),
    (0, 1, 'lost'),
    (1, 2, 'batch'),
  ]) {
    testWidgets(
      'Only offer another handoff through the appropriate path ($result)',
      (t) async {
        configure(
          t,
          displays[i],
          dark: i == 1 || i == 4,
          scale: i == 0 ? 1.7 : 1,
          reduce: i == 0,
          bold: i == 0,
          index: i,
        );
        final bridge = DeliveryLab()
          ..batchImportResult = List.generate(
            count,
            (index) => lab.source(index + 1),
          );
        final c = EditorController(bridge);
        addTearDown(c.dispose);
        final layer = GlobalKey();
        Future<void> shot(String state) async {
          if (render) {
            await frame(t, layer, '$result-$state', folder: 'results');
          }
        }

        await t.pumpWidget(
          RepaintBoundary(
            key: layer,
            child: MetadataEditorApp(controller: c),
          ),
        );
        await t.pumpAndSettle();
        await press(t, 'browseFiles');
        await press(t, 'primaryeditAction');
        await press(t, 'primaryreviewAction');
        expect(c.queueCompletedCount, count, reason: c.error);
        final hint = find.textContaining('Held in the app.');
        if (count == 1) expect(hint, findsOneWidget);
        final destination = result == 'sent'
            ? Destination.share
            : Destination.files;
        final key = count == 2
            ? 'exportReadyBatchCopies'
            : result == 'sent'
            ? 'shareFiles'
            : 'exportFiles';
        bridge.drop = result == 'lost';
        bridge.cancelNext = result == 'cancel';
        bridge.unavailable = result == 'missing';
        await press(t, key);
        await shot('1-response');
        expect(bridge.requested, [destination]);
        if (result == 'lost') {
          expect(find.text('Check your last save.'), findsOneWidget);
        }
        if (result == 'missing') {
          expect(c.receiptIssue, isTrue);
        } else {
          expect(c.receipts, hasLength(count));
        }
        final stale = hint.evaluate().isNotEmpty;
        if (result == 'cancel') {
          bridge.cancelNext = false;
          await press(t, key);
          expect(bridge.requested, [destination, destination]);
          expect(c.receipts.single.outcome, SaveOutcome.saved);
          expect(hint, findsNothing);
          return;
        }
        if (result == 'lost' || result == 'missing') {
          expect(find.text('Check destination'), findsOneWidget);
        }
        await press(t, key);
        await shot('2-repeat');
        expect(bridge.requested, [destination]);
        expect(
          stale,
          isFalse,
          reason: 'No export instructions when a receipt or a pending check exists.',
        );
        expect(find.byType(SaveScreen), findsOneWidget);
        if (result == 'lost' || result == 'missing') return;
        await press(t, 'deliverSelection');
        await shot('3-confirm');
        expect(find.text('Send another copy?'), findsOneWidget);
        expect(bridge.requested, [destination]);
        await t.tap(find.text('Cancel').last);
        await t.pumpAndSettle();
        expect(bridge.requested, [destination]);
        await press(t, 'deliverSelection');
        await press(t, 'confirmDelivery');
        expect(bridge.requested, [destination, destination]);
        expect(t.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }
}
