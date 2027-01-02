// Dart · completion_state_test.dart · Flutter iOS · receipts delayed after the write commits
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/editor_app.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/workspace/delivery.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/workspace/batch_screen.dart';

import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_patch.dart';

import 'fake_media_bridge.dart' show fixture;
import 'delivery_test.dart' show DeliveryLab;
import 'workspace_recovery_test.dart' as lab;
import 'qa/visual_windows.dart' show prepareEditorAssets;
import 'qa/matrix.dart'
    show frame, configure, displays, press, exampleInspection;

class _FinalRead extends DeliveryLab {
  @override
  MediaInspection receiptInspection(
    MediaSession original,
    MetadataPatch edit,
  ) => exampleInspection(original, edit);
  final hold = Completer<void>();
  final reached = Completer<void>();
  @override
  Future<List<SaveReceipt>> deliveryHistory() async {
    if ((calls.isNotEmpty || requested.isNotEmpty) && !reached.isCompleted) {
      reached.complete();
      await hold.future;
    }
    return super.deliveryHistory();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  test('Preset handoffs stay independent of the media save journal', () async {
    final api = DeliveryLab();
    final c = await lab.open(api);
    final labels = <String>[];
    c.addListener(() {
      if (c.busy) labels.add(c.progressLabel);
    });
    api.unavailable = true;
    final preset = SavedPreset(
      '00000000-0000-4000-8000-000000000012',
      'Work',
      lab.patch,
    );
    await c.exportPreset(preset);
    await c.sendPresets([preset], share: false);
    expect(api.presetExports, 2);
    expect(c.receiptIssue, isFalse);
    expect(c.error, isNull);
    expect(labels.toSet(), {'Choose where to save the preset file…'});
    labels.clear();
    api.nextImportedPreset = preset.toMap();
    await c.importPreset();
    expect(labels.toSet(), {'Choose a preset file…', 'Saving presets…'});
    expect(c.presets.single.name, 'Work');
    expect(c.progressLabel, isEmpty);
  });
  for (final (route, label) in [
    (Destination.files, 'Choose where to save in Files…'),
    (Destination.share, 'Choose how to share…'),
    (Destination.photos, 'Saving to Photos…'),
    (Destination.archive, 'Choose where to save the ZIP file…'),
  ]) {
    test(
      'Show $route progress only for its own handoff and clear it on cancel',
      () async {
        final api = DeliveryLab()
          ..sessions = [
            fixture(
              processingId: '00000000-0000-4000-8000-000000000012',
              status: IntegrityStatus.verified,
              outputDisplayName: 'Result.heic',
            ),
          ]
          ..waiting = Completer<void>()
          ..cancelNext = true;
        final c = await lab.open(api);
        final job = c.deliverCopies(route, c.sessions);
        final pending = c.progressLabel;
        api.waiting!.complete();
        await job;
        expect(pending, label);
        expect(c.progressLabel, isEmpty);
        expect(api.requested, [route]);
        expect(c.error, isNull);
        expect(c.receipts.single.outcome, SaveOutcome.canceled);
      },
    );
  }
  for (final index in [1, 4]) {
    testWidgets(
      'Share opens a chooser with action-specific feedback on display $index',
      (t) async {
        final key = GlobalKey();
        configure(
          t,
          displays[index],
          dark: index == 1,
          scale: 1,
          reduce: true,
          bold: false,
          index: index,
        );
        final api = _FinalRead()..batchImportResult = [lab.source(1)];
        final c = EditorController(api);
        addTearDown(c.dispose);
        api.hold.complete();
        await t.pumpWidget(
          RepaintBoundary(
            key: key,
            child: MetadataEditorApp(controller: c),
          ),
        );
        await t.pumpAndSettle();
        await press(t, 'browseFiles');
        await press(t, 'primaryeditAction');
        await press(t, 'primaryreviewAction');
        api.waiting = Completer<void>();
        await t.tap(find.byKey(const Key('shareFiles')));
        await t.pump();
        await t.pump(const Duration(milliseconds: 450));
        if (Platform.isWindows &&
            Platform.environment.containsKey('EDITOR_QA_OUTPUT')) {
          await frame(t, key, 'sharing-$index', folder: 'commit');
        }
        final shown = find
            .text('Choose how to share…')
            .hitTestable()
            .evaluate()
            .length;
        api.waiting!.complete();
        await t.pumpAndSettle();
        expect(api.requested, [Destination.share]);
        expect(c.error, isNull);
        expect(c.progressLabel, isEmpty);
        expect(shown, 1);
        expect(c.receipts.single.outcome, SaveOutcome.handedOff);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }

  for (final route in [
    Destination.files,
    Destination.photos,
    Destination.share,
    Destination.archive,
  ]) {
    test(
      'keep the completed $route handoff while reading its receipt',
      () async {
        final api = _FinalRead()
          ..sessions = [
            fixture(
              processingId: '00000000-0000-4000-8000-000000000012',
              status: IntegrityStatus.verified,
              outputDisplayName: 'Result.heic',
            ),
          ];
        final c = await lab.open(api);
        final done = c.deliverCopies(route, c.sessions);
        await api.reached.future;
        final progress = c.progressLabel;
        await c.cancel();
        api.hold.complete();
        await done;
        expect(api.cancels, 0);
        expect(c.error, isNull);
        expect(c.receipts.single.outcome.completed, isTrue);
        expect(c.notice, isNot(contains('cancel')));
        expect(progress, 'Checking save history…');
      },
    );
  }
  for (final count in [1, 3]) {
    test(
      'a cancel arriving during the last receipt read cannot cancel a committed edit ($count)',
      () async {
        final api = _FinalRead()
          ..sessions = List.generate(count, (i) => lab.source(i + 1));
        final c = await lab.open(api);
        c.select(c.sessions.first);
        final events = <String>[];
        c.addListener(() {
          if (c.notice != null) events.add(c.notice!);
        });
        final done = count == 1
            ? c.processMetadata(lab.patch)
            : c.processBatch(lab.plan(api));
        await api.reached.future;
        expect(c.queueCompletedCount, count);
        await c.cancel();
        api.hold.complete();
        await done;
        expect(api.cancels, 0);
        expect(c.error, isNull);
        expect(c.queueCompletedCount, count);
        expect(c.completedCopies, hasLength(count));
        if (count == 1) {
          expect(c.notice, EditorController.copyReadyNotice);
          expect(events.where((n) => n.contains('Batch')), isEmpty);
        } else {
          expect(c.notice, contains('3/3 ready'));
        }
      },
    );
  }
  for (final (count, index) in [
    (1, 0),
    (1, 4),
    (1, 8),
    (3, 1),
    (3, 4),
    (3, 8),
  ]) {
    testWidgets(
      'hold the final receipt after $count committed writes on display $index',
      (t) async {
        final key = GlobalKey();
        configure(
          t,
          displays[index],
          dark: index != 4,
          scale: index == 0 ? 1.6 : 1,
          reduce: true,
          bold: index == 0,
          index: index,
        );
        final api = _FinalRead()
          ..batchImportResult = List.generate(count, (i) => lab.source(i + 1));
        final c = EditorController(api);
        addTearDown(c.dispose);
        await t.pumpWidget(
          RepaintBoundary(
            key: key,
            child: MetadataEditorApp(controller: c),
          ),
        );
        await t.pumpAndSettle();
        await press(t, 'browseFiles');
        await press(t, 'primaryeditAction');
        final button = find.byKey(const Key('primaryreviewAction'));
        await t.ensureVisible(button);
        await t.pumpAndSettle();
        await t.tap(button);
        for (int i = 0; i < 20 && !api.reached.isCompleted; i++) {
          await t.pump(const Duration(milliseconds: 80));
        }
        expect(api.reached.isCompleted, isTrue, reason: c.error);
        // The same delayed reply can span a platform rebuild or keyboard change.
        t.binding.scheduleForcedFrame();
        await t.pump(const Duration(milliseconds: 340));
        final cancel = find.byKey(const Key('cancel')).evaluate().length;
        final premature = find
            .textContaining('Batch finished')
            .evaluate()
            .length;
        final progress = c.progressLabel;
        Future<void> snap(String name) async {
          if (Platform.isWindows &&
              Platform.environment.containsKey('EDITOR_QA_OUTPUT')) {
            await frame(t, key, '$count-$index-$name', folder: 'commit');
          }
        }

        await snap('waiting');
        api.hold.complete();
        await t.pumpAndSettle();
        await snap('ready');
        for (final copy in c.completedCopies) {
          final result = copy.processing!;
          for (final field in result.metadataPatch!.values.entries) {
            expect(
              result.inspection.metadata[field.key],
              field.value.toString(),
              reason: field.key,
            );
          }
        }
        expect(c.error, isNull);
        expect(c.queueCompletedCount, count);
        expect(c.busy, isFalse);
        expect(cancel, 0);
        expect(premature, 0);
        expect(
          progress,
          count == 1 ? 'Finishing your copy…' : 'Finishing batch…',
        );
        if (count == 1) expect(find.text('Copy created'), findsOneWidget);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );
  }
  testWidgets(
    'the recovered queue cannot offer pause or interrupt on the last receipt',
    (t) async {
      final api = _FinalRead()
        ..sessions = List.generate(2, (i) => lab.source(i + 1));
      final c = await lab.open(api);
      await t.pumpWidget(MaterialApp(home: BatchScreen(controller: c)));
      final done = c.processBatch(lab.plan(api));
      await t.pump();
      expect(api.reached.isCompleted, isTrue);
      await t.tap(find.byTooltip('Batch options'));
      await t.pump(const Duration(milliseconds: 350));
      await t.pump();
      final interrupt = find.text('Interrupt current file').evaluate().length;
      final pause = find.text('Pause after this file').evaluate().length;
      api.hold.complete();
      await done;
      await t.pumpAndSettle();
      expect(interrupt, 0);
      expect(pause, 0);
      expect(c.completedCopies, hasLength(2));
    },
  );
}
