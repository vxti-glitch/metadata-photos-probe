// Dart · batch_receipts_test.dart · Flutter · batch results after a manual handoff
import 'dart:io';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/workspace/batch_screen.dart';
import 'package:metadata_editor/workspace/delivery.dart';
import 'package:metadata_editor/workspace/save_screen.dart';

import 'delivery_test.dart' show DeliveryLab;
import 'qa/filename_layout.dart' show checkExtension;
import 'qa/matrix.dart' show configure, displays, frame;
import 'qa/visual_windows.dart' show prepareEditorAssets;
import 'workspace_recovery_test.dart' as lab;

MediaSession _finished(
  int n,
  MediaKind kind, {
  bool partial = false,
  bool verify = false,
}) {
  final photo = kind.isImage;
  final update = MetadataPatch(
    values: {'make': 'Apple', if (photo) 'iso': 320},
  );
  final session = lab.source(n, null, kind);
  return lab.source(
    n,
    Processing(
      id: lab.idFor(n + 10),
      outputDisplayName:
          'Lab_004$n.${kind == MediaKind.jpeg ? 'JPG' : kind.label}',
      createdAt: DateTime.utc(2026),
      patch: const CameraPatch(make: 'Apple', model: 'Test'),
      metadataPatch: update,
      inspection: session.inspection,
      integrity: IntegrityReport(
        partial ? IntegrityStatus.incomplete : IntegrityStatus.verified,
        [
          const IntegrityCheck('Media', 'passed', 'Same bytes.'),
          if (partial)
            const IntegrityCheck(
              'Container',
              'notChecked',
              'Some details not confirmed.',
            ),
        ],
        const [],
      ),
      outputDigest: lab.hashFor(n + 90),
      planId: lab.idFor(n + 30),
      needsRecheck: verify,
    ),
    kind,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  late EditorController c;
  late DeliveryLab api;
  final when = DateTime.utc(2026, 11, 5);
  final key = GlobalKey();
  Future<void> open(
    WidgetTester t, {
    int index = 4,
    bool check = false,
    List<SaveReceipt> earlier = const [],
  }) async {
    configure(
      t,
      displays[index],
      dark: index != 1,
      scale: index == 0 ? 1.8 : 1,
      reduce: index == 0,
      bold: index == 0,
      index: index,
    );
    api = DeliveryLab()
      ..sessions = [
        _finished(1, MediaKind.png),
        _finished(2, MediaKind.mp4, partial: true, verify: check),
      ]
      ..results.addAll(earlier);
    c = await lab.open(api);
    c.queue = [
      for (final s in c.sessions)
        QueueItem(
          s.id,
          s.processing!.metadataPatch!,
          planId: s.processing!.planId,
        )..complete(s.processing!),
    ];
    expect(c.completedCopies, hasLength(2));
    await t.pumpWidget(
      RepaintBoundary(
        key: key,
        child: MaterialApp(
          theme: AppTheme.lightTheme(),
          darkTheme: AppTheme.darkTheme(),
          debugShowCheckedModeBanner: false,
          home: BatchScreen(controller: c),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  }

  Future<void> shot(WidgetTester t, String name) async {
    if (Platform.isWindows &&
        Platform.environment.containsKey('EDITOR_QA_OUTPUT')) {
      await frame(t, key, name, folder: 'sent');
    }
  }

  Future<void> save(
    WidgetTester t,
    Destination destination, {
    bool one = false,
    bool repeat = false,
  }) async {
    await c.deliverCopies(
      destination,
      one ? [c.sessions.last] : c.sessions,
      acknowledgedIds: {lab.idFor(12)},
      permitRepeat: repeat,
    );
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  }

  Future<void> reveal(WidgetTester t) async {
    final last = find.text('controlled.mp4');
    if (last.evaluate().isEmpty) {
      await t.scrollUntilVisible(
        last,
        125,
        scrollable: find.byType(Scrollable).first,
      );
    }
    await Scrollable.ensureVisible(t.element(last), alignment: .3);
    await t.pumpAndSettle();
  }

  Finder badge(IconData icon) => find.descendant(
    of: find.byType(BatchFileRow),
    matching: find.byIcon(icon),
  );
  for (final index in [1, 4, 0]) {
    testWidgets('A failed save never shows a successful badge at size $index', (
      t,
    ) async {
      await open(
        t,
        index: index,
        earlier: [
          for (final i in [11, 12])
            SaveReceipt(
              lab.idFor(i),
              Destination.files,
              SaveOutcome.failed,
              when,
            ),
        ],
      );
      await shot(t, 'failed-$index');
      expect(find.text('Review saves'), findsOneWidget);
      expect(find.text('2 of 2 processed'), findsOneWidget);
      expect(find.text('2 saves failed'), findsOneWidget);
      await reveal(t);
      await shot(t, 'failed-rows-$index');
      expect(find.textContaining('Files · Save failed'), findsWidgets);
      expect(badge(CupertinoIcons.checkmark_circle), findsNothing);
      expect(badge(CupertinoIcons.exclamationmark_circle), findsWidgets);
      expect(
        find.byWidgetPredicate((w) => w is Icon && w.semanticLabel == 'Ready'),
        findsNothing,
      );
      expect(find.text('Export 2 copies'), findsOneWidget);
      expect(find.textContaining('Partially verified'), findsOneWidget);
      expect(c.queueFailedCount, 0);
      expect(c.completedCopies, hasLength(2));
      expect(api.requested, isEmpty);
    });
  }
  testWidgets(
    'Same second failed and saved destinations need attention until a later success',
    (t) async {
      final id = lab.idFor(11);
      await open(
        t,
        earlier: [
          SaveReceipt(
            id,
            Destination.files,
            SaveOutcome.failed,
            when,
            earlier: SaveOutcome.saved,
          ),
          SaveReceipt(id, Destination.photos, SaveOutcome.saved, when),
        ],
      );
      await shot(t, 'tied');
      expect(find.textContaining('Files · Save failed'), findsOneWidget);
      expect(find.textContaining('Photos · Saved'), findsOneWidget);
      expect(badge(CupertinoIcons.checkmark_circle), findsNothing);
      expect(find.textContaining('1 save failed'), findsOneWidget);
      expect(badge(CupertinoIcons.exclamationmark_circle), findsOneWidget);
      final theme = AppTheme.of(t.element(find.byType(BatchScreen)));
      final dots = find.byKey(const Key('batchProgress'));
      expect(
        dots,
        paints
          ..rrect(color: theme.warning)
          ..rrect(color: theme.warning),
      );
      api.results.add(
        SaveReceipt(
          id,
          Destination.share,
          SaveOutcome.handedOff,
          when.add(const Duration(seconds: 1)),
        ),
      );
      await c.refreshDeliveries();
      await t.pumpAndSettle();
      await shot(t, 'later');
      expect(find.textContaining('Files · Save failed'), findsNothing);
      expect(find.textContaining('Share · Handed off'), findsOneWidget);
      expect(find.textContaining('1 save failed'), findsNothing);
      expect(badge(CupertinoIcons.checkmark_circle), findsOneWidget);
      expect(
        dots,
        paints
          ..rrect(color: theme.success)
          ..rrect(color: theme.warning),
      );
    },
  );
  for (final outcome in [SaveOutcome.missing, SaveOutcome.canceled]) {
    testWidgets(
      'A $outcome receipt preserves prior success without a fresh check mark',
      (t) async {
        await open(
          t,
          earlier: [
            SaveReceipt(
              lab.idFor(11),
              Destination.files,
              outcome,
              when,
              earlier: SaveOutcome.saved,
            ),
          ],
        );
        await shot(t, 'prior-${outcome.name}');
        expect(badge(CupertinoIcons.checkmark_circle), findsNothing);
        expect(
          find.textContaining('Earlier handoff confirmed'),
          findsOneWidget,
        );
        expect(find.textContaining(outcome.label), findsOneWidget);
        expect(
          badge(
            outcome == SaveOutcome.canceled
                ? CupertinoIcons.minus_circle
                : CupertinoIcons.exclamationmark_circle,
          ),
          findsOneWidget,
        );
        final theme = AppTheme.of(t.element(find.byType(BatchScreen)));
        expect(
          find.byKey(const Key('batchProgress')),
          paints
            ..rrect(
              color: outcome == SaveOutcome.canceled
                  ? theme.muted
                  : theme.warning,
            )
            ..rrect(color: theme.warning),
        );
      },
    );
  }
  testWidgets(
    'A storage failure after export names the next action without replacing other errors',
    (t) async {
      await open(
        t,
        index: 1,
        earlier: [
          SaveReceipt(
            lab.idFor(11),
            Destination.files,
            SaveOutcome.failed,
            when,
          ),
        ],
      );
      const raw =
          'The local media copy or session journal could not be accessed safely.';
      c.error = raw;
      await t.pumpWidget(
        RepaintBoundary(
          key: key,
          child: MaterialApp(
            theme: AppTheme.lightTheme(),
            debugShowCheckedModeBanner: false,
            home: BatchScreen(controller: c),
          ),
        ),
      );
      await t.pumpAndSettle();
      await shot(t, 'trouble');
      expect(
        find.textContaining('Check storage and try saving again.'),
        findsOneWidget,
      );
      expect(find.textContaining('session journal'), findsNothing);
      expect(c.error, raw);
      c.statePersistenceError = 'Pending work could not be stored.';
      c.dismissMessage();
      await t.pumpAndSettle();
      expect(find.text(c.statePersistenceError!), findsOneWidget);
      expect(c.completedCopies, hasLength(2));
    },
  );
  final video = lab.idFor(12);
  for (final index in [0, 1, 4, 8]) {
    testWidgets(
      'Verified archive receipts stay distinct from outstanding review at size $index',
      (t) async {
        await open(t, index: index);
        await shot(t, '$index-queued');
        await save(t, Destination.archive);
        expect(c.error, isNull);
        expect(c.notice, contains('ZIP saved to Files'));
        await shot(t, '$index-sent');
        await reveal(t);
        await shot(t, '$index-files');
        expect(
          find.textContaining('Review unchecked details before saving'),
          findsNothing,
        );
        expect(find.textContaining('ZIP archive · Saved'), findsWidgets);
        expect(find.textContaining('Partially verified'), findsOneWidget);
        expect(find.text('Save options'), findsOneWidget);
        await t.tap(find.byKey(const Key('saveReady')));
        await t.pumpAndSettle();
        expect(find.byType(SaveScreen), findsOneWidget);
        expect(api.requested, [Destination.archive]);
      },
    );
  }
  testWidgets(
    'The mixed plan summary does not suggest per-file overrides from different format support',
    (t) async {
      await open(t);
      expect(find.text('Batch edits'), findsOneWidget);
      expect(find.text('Per-file edits'), findsNothing);
      expect(find.text('Original files kept'), findsOneWidget);
    },
  );
  for (final route in [
    Destination.files,
    Destination.photos,
    Destination.share,
    Destination.archive,
  ]) {
    testWidgets('Partial $route uses only the matching confirmed row', (
      t,
    ) async {
      await open(t);
      await save(t, route, one: true);
      expect(c.error, isNull);
      await reveal(t);
      await shot(t, 'one-${route.name}');
      final status = route == Destination.share ? 'Handed off' : 'Saved';
      expect(find.textContaining('${route.label} · $status'), findsOneWidget);
      expect(find.textContaining('Partially verified'), findsOneWidget);
      expect(find.textContaining('Lab_0041.PNG'), findsOneWidget);
      expect(find.text('Export 2 copies'), findsOneWidget);
    });
  }
  testWidgets('Pending and stale handoffs cannot look completed', (t) async {
    await open(
      t,
      earlier: [
        SaveReceipt(lab.idFor(33), Destination.files, SaveOutcome.saved, when),
      ],
    );
    api.drop = true;
    await save(t, Destination.archive, one: true);
    expect(c.error, isNotNull);
    await reveal(t);
    await shot(t, 'pending');
    expect(find.textContaining('Check destination'), findsOneWidget);
    expect(find.textContaining('· Saved'), findsNothing);
    expect(find.text('Save options'), findsNothing);
  });
  testWidgets('A confirmed share is different from the next canceled attempt', (
    t,
  ) async {
    await open(
      t,
      earlier: [
        SaveReceipt(video, Destination.share, SaveOutcome.handedOff, when),
      ],
    );
    api.cancelNext = true;
    await save(t, Destination.share, one: true, repeat: true);
    expect(c.error, isNull);
    await reveal(t);
    await shot(t, 'repeat-canceled');
    expect(find.textContaining('Share · Canceled'), findsOneWidget);
    expect(find.textContaining('Earlier handoff confirmed'), findsOneWidget);
    expect(find.textContaining('· Saved'), findsNothing);
  });
  testWidgets(
    'A fresh check is required again if the copy was restored from disk',
    (t) async {
      await open(
        t,
        check: true,
        earlier: [
          SaveReceipt(video, Destination.files, SaveOutcome.saved, when),
        ],
      );
      await reveal(t);
      await shot(t, 'recheck');
      expect(find.textContaining('Check before saving again'), findsOneWidget);
      expect(find.textContaining('Files · Saved'), findsOneWidget);
    },
  );
  testWidgets(
    'Missing fresh history cannot inherit old saves after a delivery reply',
    (t) async {
      await open(
        t,
        earlier: [
          SaveReceipt(video, Destination.files, SaveOutcome.saved, when),
        ],
      );
      api.unavailable = true;
      await save(t, Destination.photos, one: true);
      expect(c.receiptIssue, isTrue);
      await reveal(t);
      await shot(t, 'no-history');
      expect(find.textContaining('Check destination'), findsWidgets);
      expect(find.textContaining('· Saved'), findsNothing);
    },
  );
  testWidgets(
    'Pending automatic receipt cannot be hidden behind an explicit success',
    (t) async {
      await open(
        t,
        earlier: [
          SaveReceipt(video, Destination.automatic, SaveOutcome.pending, when),
          SaveReceipt(video, Destination.files, SaveOutcome.saved, when),
        ],
      );
      await reveal(t);
      await shot(t, 'auto-pending');
      expect(find.textContaining('Check destination'), findsOneWidget);
      expect(find.text('Review save history'), findsOneWidget);
      expect(find.textContaining('· Saved'), findsNothing);
    },
  );
  testWidgets('Recovery keeps the extension with a multiline receipt', (
    t,
  ) async {
    await open(
      t,
      index: 0,
      earlier: [
        SaveReceipt(video, Destination.share, SaveOutcome.handedOff, when),
      ],
    );
    await reveal(t);
    final title = find.textContaining('Lab_0042.MP4');
    expect(title, findsOneWidget);
    final text = t.widget<Text>(title);
    final receipt = text.data ?? text.textSpan!.toPlainText();
    expect(receipt, startsWith('Lab_0042.MP4\nShare · Handed off'));
    checkExtension(t, receipt);
    expect(t.getSemantics(title).getSemanticsData().label, contains(receipt));
    await shot(t, 'wrapped-handoff');
  });
  testWidgets(
    'Latest receipt wins across destinations and output names remain visible',
    (t) async {
      await open(
        t,
        earlier: [
          SaveReceipt(video, Destination.archive, SaveOutcome.saved, when),
          SaveReceipt(
            video,
            Destination.share,
            SaveOutcome.handedOff,
            when.add(const Duration(minutes: 5)),
          ),
        ],
      );
      await reveal(t);
      await shot(t, 'named');
      expect(find.textContaining('Share · Handed off'), findsOneWidget);
      expect(find.textContaining('ZIP archive · Saved'), findsNothing);
      expect(find.textContaining('Lab_0042.MP4'), findsOneWidget);
    },
  );
  for (final route in [
    Destination.share,
    Destination.files,
    Destination.archive,
    Destination.photos,
  ]) {
    testWidgets(
      'Canceled $route describes all remaining copies and records no success',
      (t) async {
        await open(t);
        api.cancelNext = true;
        await save(t, route);
        await shot(t, 'cancel-${route.name}');
        expect(c.notice, contains('copies are still available'));
        expect(find.text('Export 2 copies'), findsOneWidget);
        expect(find.textContaining('· Saved'), findsNothing);
        expect(
          c.receipts.map((e) => e.outcome),
          everyElement(SaveOutcome.canceled),
        );
      },
    );
  }
  testWidgets('Stale and mismatched receipt identities are ignored', (t) async {
    await open(
      t,
      earlier: [
        SaveReceipt(video, Destination.photos, SaveOutcome.saved, when),
      ],
    );
    c.queue.last.processingId = lab.idFor(100);
    await c.refreshDeliveries();
    await t.pumpAndSettle();
    await reveal(t);
    expect(find.textContaining('· Saved'), findsNothing);
  });
  testWidgets(
    'Automatic saves do not replace manual export and acknowledgment',
    (t) async {
      await open(
        t,
        earlier: [
          for (final i in [11, 12])
            SaveReceipt(
              lab.idFor(i),
              Destination.automatic,
              SaveOutcome.saved,
              when,
            ),
        ],
      );
      await reveal(t);
      expect(
        find.textContaining('Review unchecked details before saving'),
        findsOneWidget,
      );
      expect(find.text('Export 2 copies'), findsOneWidget);
      expect(find.text('Save options'), findsNothing);
    },
  );
}
