// Dart · mixed_receipts_test.dart · Flutter · individual checks, partial exports and resolution.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/editor_app.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/workspace/batch_screen.dart';
import 'package:metadata_editor/workspace/delivery.dart';
import 'package:metadata_editor/workspace/history_screen.dart';
import 'package:metadata_editor/workspace/save_screen.dart';

import 'delivery_test.dart' show DeliveryLab;
import 'qa/matrix.dart' show configure, displays, frame, press;
import 'qa/visual_windows.dart' show prepareEditorAssets;
import 'workspace_recovery_test.dart' as lab;

class _Mixed extends DeliveryLab {
  @override
  MediaSession receiptSource(int index, Processing? output) {
    if (output == null) return super.receiptSource(index, null);
    final limited = index == 1, warning = index == 2;
    return super.receiptSource(
      index,
      Processing(
        id: output.id,
        createdAt: output.createdAt,
        patch: output.patch,
        metadataPatch: output.metadataPatch,
        inspection: output.inspection,
        outputDisplayName: output.outputDisplayName,
        planId: output.planId,
        outputDigest: output.outputDigest,
        integrity: IntegrityReport(
          limited
              ? IntegrityStatus.incomplete
              : warning
              ? IntegrityStatus.warning
              : IntegrityStatus.verified,
          [
            const IntegrityCheck(
              'Compressed media',
              'passed',
              'Encoded image verified.',
            ),
            if (limited)
              const IntegrityCheck(
                'Embedded preview',
                'notChecked',
                'Preview could not be checked.',
              ),
            if (warning)
              const IntegrityCheck(
                'retained embedded metadata',
                'warning',
                'Additional fields differed.',
              ),
          ],
          const [],
        ),
      ),
    );
  }

  @override
  MediaInspection receiptInspection(
    MediaSession original,
    MetadataPatch edit,
  ) => MediaInspection(
    kind: kind,
    byteCount: original.inspection.byteCount,
    structure: original.inspection.structure,
    metadata: {for (final e in edit.values.entries) e.key: e.value.toString()},
    location: const {'state': 'notFound'},
    notes: const [],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  test('same-second destinations are stable in both orders and later supersede prior saves', () {
    final time = DateTime.utc(2026, 1, 1);
    final files = SaveReceipt(
      lab.idFor(1),
      Destination.files,
      SaveOutcome.saved,
      time,
    );
    final share = SaveReceipt(
      lab.idFor(1),
      Destination.share,
      SaveOutcome.handedOff,
      time.toLocal(),
    );
    final canceled = SaveReceipt(
      lab.idFor(1),
      Destination.photos,
      SaveOutcome.canceled,
      time.add(const Duration(seconds: 1)),
    );
    expect(latestReceipts([]), isEmpty);
    expect(latestReceipts([files, share]), [files, share]);
    expect(latestReceipts([share, files]), [files, share]);
    expect(latestReceipts([share, files, canceled]), [canceled]);
    expect(latestReceipts([canceled, share, files]), [canceled]);
  });
  for (final (display, count) in [(0, 3), (5, 1), (1, 9), (2, 4)]) {
    testWidgets(
      'scope of a mixed result and next delivery after checking $count files',
      (t) async {
        configure(
          t,
          displays[display],
          dark: display.isEven,
          scale: display == 0 ? 1.6 : 1,
          reduce: true,
          bold: display == 0,
          index: display,
        );
        final b = _Mixed()
          ..batchImportResult = List.generate(count, (i) => lab.source(i + 1));
        final fail = lab.idFor(count);
        if (count != 1) b.reject.add(fail);
        final c = EditorController(b);
        addTearDown(c.dispose);
        final layer = GlobalKey();
        Future<void> shot(String step) async {
          expect(t.takeException(), isNull);
          if (Platform.isWindows &&
              Platform.environment.containsKey('EDITOR_QA_OUTPUT')) {
            await frame(t, layer, '$count-$step', folder: 'mixed');
          }
        }

        Future<void> see(Finder target) async {
          if (target.evaluate().isEmpty) {
            await t.scrollUntilVisible(
              target,
              145,
              scrollable: find.byType(Scrollable).first,
              maxScrolls: 60,
            );
          }
          await Scrollable.ensureVisible(
            t.element(target.first),
            alignment: .4,
          );
          await t.pumpAndSettle();
        }

        Future<void> button(String key) async {
          await see(find.byKey(Key(key)));
          await press(t, key);
        }

        Future<void> goBack() async {
          Navigator.of(t.element(find.byType(Scaffold).last)).pop();
          await t.pumpAndSettle();
        }

        Future<void> visit(Widget page) async {
          final nav = t.state<NavigatorState>(find.byType(Navigator).first);
          nav.push<void>(MaterialPageRoute(builder: (_) => page));
          await t.pumpAndSettle();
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
        await shot('initial');
        var reviewIcons = 0;
        final batch = count > 1;
        final duplicated =
            batch &&
            find
                .text('${count - 1} of $count ready. 1 needs attention.')
                .evaluate()
                .isNotEmpty;
        expect(c.queueCompletedCount, batch ? count - 1 : 1, reason: c.error);
        final id = c.sessions
            .firstWhere((s) => s.id == lab.idFor(1))
            .processing!
            .id;
        final ready = c.completedCopies.map((s) => s.processing!.id).toSet();
        final send = batch ? 'exportReadyBatchCopies' : 'exportFiles';
        final agree = batch ? 'acknowledgeBatchExport' : 'acknowledge';
        bool canSend() =>
            t.widget<FilledButton>(find.byKey(Key(send))).onPressed != null;
        expect(canSend(), isFalse);
        if (batch) {
          expect(
            find.byKey(const Key('batchAdditionalDetailsWarning')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('batchVerificationNotice')),
            findsOneWidget,
          );
        } else {
          expect(
            find.textContaining('Review the details before saving.'),
            findsOneWidget,
          );
        }
        await button(agree);
        expect(canSend(), isTrue);
        if (batch) {
          await button('openRecovery');
          await shot('recovery');
          expect(find.byType(BatchScreen), findsOneWidget);
          expect(c.queueFailedCount, 1);
          b.reject.clear();
          if (count == 4) {
            await button('skip-$fail');
            await t.tap(find.text('Skip file').last);
            await t.pumpAndSettle();
            expect(c.queue.last.stage, WorkStage.skipped);
            await see(find.text('Skipped. Original unchanged.'));
            expect(find.text('Skipped. Original unchanged.'), findsOneWidget);
          } else {
            await button('retryFailures');
            expect(c.queueCompletedCount, count);
            expect(b.calls, [
              ...List.generate(count, (i) => lab.idFor(i + 1)),
              fail,
            ]);
          }
          await shot('resolved');
          reviewIcons = find
              .byWidgetPredicate(
                (w) =>
                    w is Icon &&
                    (w.semanticLabel == 'Check limitations' ||
                        w.semanticLabel == 'Review details'),
              )
              .evaluate()
              .length;
          await goBack();
          if (count != 4) {
            expect(
              canSend(),
              isFalse,
              reason: 'New copy invalidates the older approval.',
            );
            await button(agree);
          }
          expect(
            c.completedCopies.map((s) => s.processing!.id),
            containsAll(ready),
          );
        }
        expect(canSend(), isTrue);
        await press(t, send);
        expect(b.requested, [Destination.files], reason: c.error);
        expect(
          b.sent.map((e) => e['processingId']),
          unorderedEquals(c.completedCopies.map((s) => s.processing!.id)),
        );
        expect(
          b.sent.singleWhere(
            (e) => e['processingId'] == id,
          )['acknowledgeIncomplete'],
          isTrue,
        );
        if (batch) {
          await press(t, 'shareReadyBatchCopies');
          expect(b.requested, [Destination.files, Destination.share]);
          await press(t, 'shareReadyBatchCopies');
          expect(find.byType(SaveScreen), findsOneWidget);
          expect(b.requested, hasLength(2));
          await see(find.text('Other details may also have changed.'));
          await shot('warning');
          await button('chooseOutput_$id');
          await button('chooseOutput_$id');
          await see(find.byKey(Key('acceptOutput_$id')));
          expect(
            t
                .widget<CheckboxListTile>(find.byKey(Key('acceptOutput_$id')))
                .value,
            isFalse,
          );
          await shot('unaccepted');
          await goBack();
          expect(b.requested, hasLength(2));
          await visit(BatchScreen(controller: c));
          await see(find.textContaining('Other details may have changed'));
          await shot('handoffs');
          if (display == 0) {
            final name = find.text('2 · controlled.heic');
            await see(name);
            await shot('filename');
            final paragraph = t.renderObject<RenderParagraph>(name);
            final length = paragraph.text.toPlainText().length;
            final end = paragraph.getBoxesForSelection(
              TextSelection(baseOffset: length - 5, extentOffset: length),
            );
            expect(
              end.map((b) => b.top).toSet(),
              hasLength(1),
              reason: 'The extension fits together at enlarged text.',
            );
          }
          expect(
            find.textContaining('Share · Handed off'),
            findsWidgets,
            reason: 'Same-second share must stay visible beside Files.',
          );
          expect(find.textContaining('Files · Saved'), findsWidgets);
          if (count == 4) {
            expect(
              reviewIcons,
              2,
              reason: 'Icons must distinguish incomplete and warning reports.',
            );
          }
          await goBack();
        }
        await visit(HistoryScreen(controller: c));
        final run = c.activity.active!;
        await button('run_$run');
        await see(find.textContaining('Files · Saved'));
        await shot('history');
        expect(find.textContaining('Files · Saved'), findsWidgets);
        if (batch) {
          expect(find.textContaining('Share · Handed off'), findsWidgets);
        }
        expect(b.sent, hasLength(count == 4 ? 3 : count));
        expect(
          duplicated,
          isFalse,
          reason: 'The result already shows ready and attention totals.',
        );
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox());
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }
}
