// Dart · repeated_failure_test.dart · Flutter on Windows · live editor with isolated platform responses
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/editor_app.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_patch.dart';

import 'qa/matrix.dart'
    show configure, displays, exampleInspection, frame, press;
import 'qa/precision_recovery.dart' show JsonJournal;
import 'qa/visual_windows.dart' show prepareEditorAssets;
import 'workspace_recovery_test.dart' as lab;

class _RetryJournal extends JsonJournal {
  _RetryJournal() : super(0, MediaKind.png);

  @override
  MediaInspection receiptInspection(
    MediaSession original,
    MetadataPatch edit,
  ) => exampleInspection(original, edit);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final render =
      Platform.isWindows &&
      Platform.environment.containsKey('EDITOR_QA_OUTPUT');
  setUpAll(prepareEditorAssets);
  for (final index in [0, 1, 8, 9]) {
    testWidgets(
      'Retry must show the current cause when a filename stays taken at ${displays[index].$1}',
      (t) async {
        configure(
          t,
          displays[index],
          dark: index != 1,
          scale: index == 0 ? 1.8 : 1,
          reduce: index == 0,
          bold: index == 0,
          index: index,
        );
        final item = lab.source(1, null, MediaKind.png);
        final b = _RetryJournal()
          ..batchImportResult = [item]
          ..reservedOutputNames[item.id] = 'latitude.PNG'
          ..reject.add(item.id)
          ..rejectedCode = 'name_in_use';
        final c = EditorController(b);
        addTearDown(c.dispose);
        final layer = GlobalKey();
        Future<void> shot(String stage) async {
          if (render) await frame(t, layer, '$index-$stage', folder: 'repeat');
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
        final row = c.queue.single;
        expect(row.canRetry, isTrue);
        expect(row.attempt, 1);
        expect(c.error, contains(row.reservedName!));
        expect(c.lastErrorCode, 'ERR_NAME_IN_USE');
        final plan = row.planId;
        await shot('initial');
        expect(find.text('Filename in use.'), findsOneWidget);
        expect(find.textContaining('latitude.PNG'), findsOneWidget);
        expect(find.textContaining('Location coordinates'), findsNothing);
        await press(t, 'retrySingleEdit');
        await shot('again');
        expect(c.canExport, isFalse);
        expect(c.queue.single.planId, plan);
        expect(c.queue.single.attempt, 2);
        expect(c.error, contains(row.reservedName!));
        expect(c.lastErrorCode, 'ERR_NAME_IN_USE');
        expect(find.byKey(const Key('viewSolutionButton')), findsOneWidget);
        b.rejectedCode = 'processing';
        await press(t, 'retrySingleEdit');
        await shot('changed');
        final summary = find.text('Edit failed.');
        expect(summary.hitTestable(), findsOneWidget);
        expect(
          t.renderObject<RenderParagraph>(summary).didExceedMaxLines,
          isFalse,
        );
        expect(c.queue.single.attempt, 3);
        expect(c.lastErrorCode, 'ERR_PROCESSING');
        expect(c.error, isNotNull);
        expect(c.error, isNot(contains(row.reservedName!)));
        expect(c.notice, isNull);
        expect(c.canExport, isFalse);
        expect(find.byKey(const Key('viewSolutionButton')), findsOneWidget);
        b.reject.clear();
        final lease = b.metadataLease = Completer<void>();
        final retry = find.byKey(const Key('retrySingleEdit'));
        await Scrollable.ensureVisible(t.element(retry), alignment: .5);
        await t.pumpAndSettle();
        await t.tap(retry.hitTestable());
        await t.pump();
        await t.pump(const Duration(milliseconds: 420));
        expect(c.operation, EditorOperation.processing);
        expect(c.queue.single.stage, WorkStage.running);
        expect(c.queue.single.attempt, 4);
        expect(c.canExport, isFalse);
        await shot('retrying');
        expect(find.text(c.progressLabel), findsOneWidget);
        expect(find.textContaining('You can retry'), findsNothing);
        expect(find.text('Review unfinished files'), findsNothing);
        expect(retry, findsNothing);
        expect(find.byKey(const Key('exportFiles')), findsNothing);
        expect(find.byKey(const Key('primaryresultAction')), findsNothing);
        final cancel = find.byKey(const Key('cancel'));
        expect(cancel.hitTestable(), findsOneWidget);
        expect(t.widget<TextButton>(cancel).onPressed, isNotNull);
        expect(t.getRect(cancel).bottom, lessThanOrEqualTo(displays[index].$2));
        lease.complete();
        await t.pumpAndSettle();
        await shot('ready');
        final receipt = find.text('Copy created').first;
        expect(Scrollable.of(t.element(receipt)).position.pixels, 0);
        expect(receipt.hitTestable(), findsOneWidget);
        expect(c.error, isNull);
        expect(c.canExport, isTrue);
        expect(c.queue.single.planId, plan);
        expect(c.queue.single.attempt, 4);
        expect(c.queueCompletedCount, 1);
        expect(find.byKey(const Key('cancel')), findsNothing);
        expect(find.byKey(const Key('exportFiles')), findsOneWidget);
        expect(find.byKey(const Key('primaryresultAction')), findsOneWidget);
        expect(find.byKey(const Key('viewSolutionButton')), findsNothing);
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox());
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
    testWidgets(
      'A changed working file needs its own recovery steps at ${displays[index].$1}',
      (t) async {
        configure(
          t,
          displays[index],
          dark: index != 1,
          scale: index == 0 ? 1.8 : 1,
          reduce: index == 0,
          bold: index == 0,
          index: index,
        );
        final item = lab.source(1, null, MediaKind.png);
        final b = _RetryJournal()
          ..batchImportResult = [item]
          ..reject.add(item.id)
          ..rejectedCode = 'source_changed';
        final c = EditorController(b);
        addTearDown(c.dispose);
        final layer = GlobalKey();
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
        final row = c.queue.single;
        final plan = row.planId;
        if (render) await frame(t, layer, '$index-source', folder: 'repeat');
        const help = 'Choose Skip in Recovery, then select the original again.';
        final summary = find.text('Working file changed.');
        expect(summary.hitTestable(), findsOneWidget);
        expect(
          t.renderObject<RenderParagraph>(summary).didExceedMaxLines,
          isFalse,
        );
        expect(find.text(help), findsOneWidget);
        expect(find.textContaining('You can retry'), findsNothing);
        expect(
          c.error,
          'The working file changed. Skip this edit and select the original again.',
        );
        expect(c.error, row.message);
        expect(find.byKey(const Key('exportFiles')), findsNothing);
        expect(find.byKey(const Key('shareFiles')), findsNothing);
        expect(find.byKey(const Key('primaryresultAction')), findsOneWidget);
        expect(
          find.byKey(const Key('openRecovery')).hitTestable(),
          findsOneWidget,
        );
        expect(c.lastErrorCode, 'ERR_PROCESSING');
        expect(c.canExport, isFalse);
        expect(c.receipts, isEmpty);
        expect(
          t.getRect(find.byKey(const Key('retrySingleEdit'))).bottom,
          lessThanOrEqualTo(
            t.getRect(find.byKey(const Key('primaryresultAction'))).top,
          ),
        );
        expect(row.canRetry, isTrue);
        expect(plan, isNotNull);
        await press(t, 'retrySingleEdit');
        expect(row.attempt, 2);
        expect(c.queue.single.planId, plan);
        expect(find.text(help), findsOneWidget);
        expect(c.canExport, isFalse);
        await press(t, 'openRecovery');
        expect(find.byKey(const Key('retryFailures')), findsNothing);
        final skip = 'skip-${row.sessionId}';
        final control = find.byKey(Key(skip));
        if (control.evaluate().isEmpty) {
          await t.scrollUntilVisible(
            control,
            110,
            scrollable: find.byType(Scrollable).first,
            maxScrolls: 20,
          );
          await t.pumpAndSettle();
        }
        expect(find.text(row.message!), findsOneWidget);
        await Scrollable.ensureVisible(
          t.element(find.byKey(Key(skip))),
          alignment: .8,
        );
        await t.pumpAndSettle();
        if (render) await frame(t, layer, '$index-explain', folder: 'repeat');
        expect(find.byKey(Key('retry-${row.sessionId}')), findsOneWidget);
        await press(t, skip);
        await t.tap(find.text('Cancel').last);
        await t.pumpAndSettle();
        expect(row.canRetry, isTrue);
        expect(c.canExport, isFalse);
        await press(t, skip);
        await t.tap(find.text('Skip file').last);
        await t.pumpAndSettle();
        expect(c.hasWorkToResume, isFalse);
        expect(c.receipts, isEmpty);
        expect(c.sessions.single.id, item.id);
        await press(t, 'closeQueue');
        expect(c.canExport, isFalse);
        expect(c.error, isNull);
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox());
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }
}
