// Dart · handoff_consistency_test.dart · Flutter · delivery state after inconsistent replies.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/workspace/delivery.dart';
import 'package:metadata_editor/workspace/save_screen.dart';

import 'package:metadata_editor/app_theme.dart';

import 'qa/visual_windows.dart' show prepareEditorAssets;
import 'delivery_test.dart' show DeliveryLab;
import 'fake_media_bridge.dart';
import 'qa/matrix.dart' show frame;
import 'workspace_recovery_test.dart' show idFor;

enum Loss { none, read, partial, other, pending, canceled, stale, failed }

class _Handoff extends DeliveryLab {
  Loss loss = Loss.none;
  bool wrongResolution = false;
  int resolutions = 0;
  @override
  Future<List<SaveReceipt>> checkDestination(SaveReceipt r, bool found) async {
    resolutions++;
    if (wrongResolution) return [r];
    return super.checkDestination(r, found);
  }

  @override
  Future<DeliveryReply> deliver(
    Destination d,
    List<Map<String, Object?>> items,
  ) async {
    final prior = List<SaveReceipt>.of(results);
    final done = await super.deliver(d, items);
    final row = results.removeLast();
    switch (loss) {
      case Loss.none:
        results.add(row);
      case Loss.partial:
        break;
      case Loss.read:
        results.add(row);
        unavailable = true;
      case Loss.stale:
        results
          ..clear()
          ..addAll(prior);
      default:
        results.add(
          SaveReceipt(
            row.output,
            loss == Loss.other ? Destination.photos : row.destination,
            switch (loss) {
              Loss.pending => SaveOutcome.pending,
              Loss.canceled => SaveOutcome.canceled,
              Loss.failed => SaveOutcome.failed,
              _ => row.outcome,
            },
            row.time,
            receipt: row.receipt,
          ),
        );
    }
    return done;
  }
}

void main() {
  setUpAll(prepareEditorAssets);
  TestWidgetsFlutterBinding.ensureInitialized();
  final now = DateTime.utc(2026, 12, 31);
  late _Handoff api;
  late EditorController c;
  final inputs = [
    for (final i in [1, 2])
      fixture(
        id: idFor(i),
        processingId: i == 1 ? outputId : nextOutputId,
        status: IntegrityStatus.verified,
        outputDisplayName: 'Studio-$i.HEIC',
      ),
  ];
  Future<void> start([List<SaveReceipt> earlier = const []]) async {
    api = _Handoff()
      ..sessions = inputs
      ..results.addAll(earlier);
    c = EditorController(api);
    addTearDown(c.dispose);
    await c.initialize();
  }

  for (final route in [
    Destination.files,
    Destination.share,
    Destination.photos,
    Destination.archive,
  ]) {
    test(
      'Valid new $route confirmations stay distinct from a cancel',
      () async {
        await start();
        api.cancelNext = true;
        await c.deliverCopies(route, c.sessions);
        expect(c.error, isNull);
        expect(c.notice, contains('canceled'));
        expect(
          c.receipts.every((r) => r.outcome == SaveOutcome.canceled),
          isTrue,
        );
        api.cancelNext = false;
        await c.deliverCopies(route, c.sessions);
        expect(c.error, isNull);
        expect(
          c.notice,
          contains(switch (route) {
            Destination.files => '2 copies saved to Files',
            Destination.share => '2 copies handed off',
            Destination.photos => '2 copies added to Photos',
            _ => 'ZIP saved',
          }),
        );
        expect(c.receipts.length, 2);
        expect(
          c.receipts.every(
            (r) =>
                r.outcome ==
                (route == Destination.share
                    ? SaveOutcome.handedOff
                    : SaveOutcome.saved),
          ),
          isTrue,
        );
      },
    );
    test(
      'An incomplete $route record must survive implicit reads and explicit empty reload',
      () async {
        await start();
        api.loss = Loss.partial;
        for (int tap = 0; tap < 3; tap++) {
          await c.deliverCopies(route, [c.sessions.first]);
        }
        expect(api.requested, [route]);
        await c.refreshDeliveries();
        await c.deliverCopies(route, [c.sessions.first]);
        expect(api.requested, [route]);
        api.loss = Loss.none;
        await c.deliverCopies(route, [c.sessions.first], permitRepeat: true);
        expect(api.requested, [route, route]);
        expect(c.error, isNull);
        expect(c.receipts.single.destination, route);
      },
    );
    test(
      'A previous $route success cannot be reused as the repeat result',
      () async {
        await start([
          SaveReceipt(
            outputId,
            route,
            route == Destination.share
                ? SaveOutcome.handedOff
                : SaveOutcome.saved,
            now,
          ),
        ]);
        api.loss = Loss.stale;
        await c.deliverCopies(route, [c.sessions.first], permitRepeat: true);
        expect(c.error, isNotNull);
        expect(c.notice, isNull);
      },
    );
  }
  for (final route in [
    Destination.files,
    Destination.photos,
    Destination.share,
    Destination.archive,
  ]) {
    test(
      'A missing $route result survives a full cold restart with history disabled',
      () async {
        await start();
        await c.preferencesForHistory(keep: 0);
        api.loss = Loss.partial;
        await c.deliverCopies(route, c.sessions);
        expect(c.receiptIssue, isTrue);
        final again = EditorController(api);
        addTearDown(again.dispose);
        await again.initialize();
        expect(again.activity.limit, 0);
        expect(again.checkRepeat(nextOutputId, route), isTrue);
        expect(again.checkRepeat(outputId, route), isFalse);
        for (final d in Destination.values.where((d) => d != route)) {
          expect(again.checkRepeat(nextOutputId, d), isFalse);
        }
        final lost = again.sessions.last;
        await again.deliverCopies(route, [lost]);
        expect(api.requested, [route]);
        expect(again.notice, isNull);
        api.loss = Loss.none;
        await again.deliverCopies(route, [lost], permitRepeat: true);
        expect(api.requested, [route, route]);
        expect(again.error, isNull);
        final durable = EditorController(api);
        addTearDown(durable.dispose);
        await durable.initialize();
        expect(durable.checkRepeat(nextOutputId, route), isFalse);
        await durable.deliverCopies(route, [lost]);
        expect(api.requested, [route, route]);
      },
    );
    test('A later $route handoff cannot cite the last success', () async {
      await start();
      for (int n = 1; n <= 3; n++) {
        await c.deliverCopies(route, [c.sessions.first], permitRepeat: n > 1);
        expect(c.error, isNull);
      }
      expect(api.requested, hasLength(3));
      api.loss = Loss.stale;
      await c.deliverCopies(route, [c.sessions.first], permitRepeat: true);
      expect(api.requested, hasLength(4));
      expect(c.notice, isNull);
      expect(c.error, isNotNull);
    });
    test(
      'Cancel on an ambiguous repeat does not undo an unconfirmed earlier $route save',
      () async {
        await start();
        api.loss = Loss.partial;
        await c.deliverCopies(route, [c.sessions.first]);
        await c.refreshDeliveries();
        api.loss = Loss.none;
        api.cancelNext = true;
        await c.deliverCopies(route, [c.sessions.first], permitRepeat: true);
        expect(c.notice, contains('canceled'));
        expect(c.checkRepeat(outputId, route), isTrue);
        await c.deliverCopies(route, [c.sessions.first]);
        expect(api.requested, hasLength(2));
      },
    );
  }
  test('A missing Files result stays protected after the same output is restored from versions', () async {
    await start();
    final s = c.sessions.first;
    api.loss = Loss.partial;
    await c.deliverCopies(Destination.files, [s]);
    final old = StoredVersion(outputId, now);
    api.sessions = [
      MediaSession(
        id: s.id,
        displayName: s.displayName,
        origin: s.origin,
        createdAt: s.createdAt,
        inspection: s.inspection,
        notes: s.notes,
        previous: [old],
      ),
    ];
    final older = EditorController(api);
    addTearDown(older.dispose);
    await older.initialize();
    await older.setAppearance('dark');
    api.sessions = [s];
    final later = EditorController(api);
    addTearDown(later.dispose);
    await later.initialize();
    expect(later.checkRepeat(outputId, Destination.files), isTrue);
  });
  for (final loss in Loss.values) {
    test(
      'A batch confirmation requires a Files receipt for every item ($loss)',
      () async {
        await start();
        api.loss = loss;
        await c.deliverCopies(Destination.files, c.sessions);
        expect(api.requested, [Destination.files]);
        if (loss == Loss.none) {
          expect(c.notice, contains('2 copies saved'));
          expect(c.error, isNull);
          expect(c.receipts, hasLength(2));
        } else {
          expect(c.notice ?? '', isNot(contains('saved to Files')));
          expect(c.error, isNotNull);
          if (loss == Loss.pending) {
            expect(c.unconfirmedSaves, hasLength(1));
          }
          await c.deliverCopies(Destination.files, c.sessions);
          expect(api.requested, hasLength(1));
          if (loss == Loss.read) {
            api.unavailable = false;
            await c.refreshDeliveries();
            expect(c.receiptIssue, isFalse);
            expect(c.receipts, hasLength(2));
          }
        }
      },
    );
  }
  test(
    'Missing single history prevents a silent second export until checked',
    () async {
      await start();
      api.loss = Loss.partial;
      await c.deliverCopies(Destination.files, [c.sessions.first]);
      await c.deliverCopies(Destination.files, [c.sessions.first]);
      expect(api.requested, hasLength(1));
      await c.deliverCopies(Destination.files, [c.sessions.first]);
      expect(api.requested, hasLength(1));
      expect(c.receiptIssue, isTrue);
      api.results.add(
        SaveReceipt(outputId, Destination.files, SaveOutcome.saved, now),
      );
      await c.refreshDeliveries();
      expect(c.receiptIssue, isFalse);
      await c.deliverCopies(Destination.files, [c.sessions.first]);
      expect(api.requested, hasLength(1));
    },
  );
  test(
    'A canceled attempt cannot be mistaken for a repeated saved copy',
    () async {
      await start([
        SaveReceipt(outputId, Destination.files, SaveOutcome.canceled, now),
      ]);
      api.loss = Loss.stale;
      await c.deliverCopies(Destination.files, [c.sessions.first]);
      expect(c.notice ?? '', isNot(contains('saved to Files')));
      expect(c.error, isNotNull);
    },
  );
  test(
    'Check destination verifies that the pending record is still current',
    () async {
      await start([
        SaveReceipt(outputId, Destination.files, SaveOutcome.pending, now),
      ]);
      final old = SaveReceipt(
        outputId,
        Destination.files,
        SaveOutcome.pending,
        now.subtract(const Duration(seconds: 1)),
      );
      await c.checkDestination(old, true);
      expect(api.resolutions, 0);
      expect(c.error, isNotNull);
      expect(c.unconfirmedSaves, hasLength(1));
      await c.checkDestination(c.unconfirmedSaves.single, true);
      expect(api.resolutions, 1);
      expect(c.receipts.single.outcome, SaveOutcome.seen);
    },
  );
  test('Unchanged pending outcome cannot show found or missing', () async {
    await start([
      SaveReceipt(outputId, Destination.photos, SaveOutcome.pending, now),
    ]);
    api.wrongResolution = true;
    for (final found in [false, true]) {
      await c.checkDestination(c.unconfirmedSaves.single, found);
      expect(c.notice, isNull);
      expect(c.error, isNotNull);
      expect(c.unconfirmedSaves, hasLength(1));
    }
  });
  test(
    'The destination result cannot certify a save after cancellation',
    () async {
      await start();
      api.waiting = Completer<void>();
      final pending = c.deliverCopies(Destination.files, c.sessions);
      await c.cancel();
      api.waiting!.complete();
      await pending;
      expect(c.busy, isFalse);
      expect(c.notice ?? '', isNot(contains('saved to Files')));
      expect(c.receipts.length, 2);
      await c.deliverCopies(Destination.files, c.sessions);
      expect(api.requested, hasLength(1));
    },
  );
  for (final mode in [
    Loss.partial,
    Loss.failed,
    Loss.other,
    Loss.read,
    Loss.stale,
    Loss.pending,
  ]) {
    test(
      'A late delivery must reconcile $mode even after cancellation',
      () async {
        await start();
        api.loss = mode;
        api.waiting = Completer<void>();
        final pending = c.deliverCopies(Destination.files, c.sessions);
        expect(api.requested, hasLength(1));
        await c.cancel();
        api.waiting!.complete();
        await pending;
        expect(c.busy, isFalse);
        expect(c.notice ?? '', isNot(contains('saved to Files')));
        expect(c.notice ?? '', isNot(contains('recovered copy')));
        api.unavailable = false;
        await c.refreshDeliveries();
        for (final editor in [c, EditorController(api)]) {
          if (editor != c) {
            addTearDown(editor.dispose);
            await editor.initialize();
          }
          expect(editor.receiptIssue, isFalse);
          if (mode == Loss.pending) {
            expect(editor.unconfirmedSaves.single.output, nextOutputId);
          } else {
            expect(editor.checkRepeat(nextOutputId, Destination.files), isTrue);
            expect(
              editor.checkRepeat(nextOutputId, Destination.photos),
              isFalse,
            );
          }
          expect(
            editor.checkRepeat(outputId, Destination.files),
            mode == Loss.read || mode == Loss.stale,
          );
          await editor.deliverCopies(Destination.files, [editor.sessions.last]);
          expect(api.requested, hasLength(1));
          expect(editor.error, isNotNull);
        }
      },
    );
  }
  testWidgets(
    'A missing history result leads to explicit duplicate consent even after reload',
    (t) async {
      await start();
      api.loss = Loss.partial;
      t.view.physicalSize = const Size(320, 568);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final key = GlobalKey();
      await t.pumpWidget(
        RepaintBoundary(
          key: key,
          child: MaterialApp(
            theme: AppTheme.darkTheme(),
            debugShowCheckedModeBanner: false,
            home: SaveScreen(controller: c, copies: [c.sessions.first]),
          ),
        ),
      );
      await t.pumpAndSettle();
      Future<void> press(Finder item) async {
        await t.ensureVisible(item);
        await t.tap(item);
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
      }

      Future<void> shot(String name) async {
        if (Platform.isWindows &&
            Platform.environment.containsKey('EDITOR_QA_OUTPUT')) {
          await frame(t, key, name, folder: 'handoff');
        }
      }

      final action = find.byKey(const Key('deliverSelection'));
      await press(action);
      expect(c.receiptIssue, isTrue);
      await shot('missing');
      await press(find.text('Reload save history'));
      expect(c.receiptIssue, isFalse);
      await shot('reloaded');
      await press(action);
      expect(
        find.textContaining('Trying again can create duplicates.'),
        findsOneWidget,
      );
      expect(api.requested, [Destination.files]);
      await shot('duplicate');
      await press(find.text('Cancel'));
      expect(api.requested, [Destination.files]);
      await press(action);
      api.loss = Loss.none;
      await press(find.byKey(const Key('confirmDelivery')));
      expect(c.notice, contains('saved to Files'));
      expect(api.requested.length, 2);
      await shot('saved');
    },
  );
  testWidgets('The save sheet never presents a pending save as completed', (
    t,
  ) async {
    await start();
    api.loss = Loss.pending;
    t.view.physicalSize = const Size(390, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final key = GlobalKey();
    await t.pumpWidget(
      RepaintBoundary(
        key: key,
        child: MaterialApp(
          theme: AppTheme.lightTheme(),
          debugShowCheckedModeBanner: false,
          home: SaveScreen(controller: c, copies: c.sessions),
        ),
      ),
    );
    await t.pumpAndSettle();
    final action = find.byKey(const Key('deliverSelection'));
    await t.ensureVisible(action);
    await t.tap(action);
    await t.pumpAndSettle();
    if (Platform.isWindows &&
        Platform.environment.containsKey('EDITOR_QA_OUTPUT')) {
      await frame(t, key, 'pending', folder: 'handoff');
    }
    expect(api.requested, [Destination.files]);
    expect(find.textContaining('copies saved to Files'), findsNothing);
    expect(c.error, isNotNull);
    expect(c.unconfirmedSaves, hasLength(1));
    expect(t.takeException(), isNull);
  });
}
