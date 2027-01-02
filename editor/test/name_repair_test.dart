// Dart · name_repair_test.dart · Flutter · recover an incompatible default without changing later projects
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/editor_app.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/workspace/filenames.dart';

import 'preferences_test.dart' show PreferredLab;
import 'qa/matrix.dart' show frame;
import 'qa/visual_windows.dart' show prepareEditorAssets;

class _NameService extends PreferredLab {
  _NameService(super.n);
  bool rejectReservation = false;
  @override
  Future<Map<String, String>> reserveFilenames(Map<String, String> stems) {
    if (rejectReservation) {
      throw const FormatException('Reservation unavailable.');
    }
    return super.reserveFilenames(stems);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  final capture =
      Platform.isWindows &&
      Platform.environment.containsKey('EDITOR_QA_OUTPUT');
  for (final reason in ['length', 'reserved', 'unavailable']) {
    for (final batch in [false, true]) {
      testWidgets(
        'recover a naming failure ($reason) without clearing the edit · batch $batch',
        (t) async {
          final b = _NameService(batch ? 2 : 1);
          final source = b.sessions.first;
          final reasonText = reason == 'length'
              ? 'Shorten the name. Try IMG_####.'
              : 'That name is reserved. Try IMG_####.';
          final name = switch (reason) {
            'length' => '${'ü' * 69}.HEIC',
            'reserved' => 'COM1.HEIC',
            _ => 'Holiday.HEIC',
          };
          b.sessions = [
            MediaSession(
              id: source.id,
              displayName: name,
              origin: source.origin,
              createdAt: source.createdAt,
              inspection: source.inspection,
              notes: source.notes,
              sourceDigest: source.sourceDigest,
            ),
            ...b.sessions.skip(1),
          ];
          final root = GlobalKey();
          final c = EditorController(b);
          addTearDown(c.dispose);
          t.view.physicalSize = batch
              ? const Size(390, 844)
              : const Size(320, 568);
          t.view.devicePixelRatio = 1;
          addTearDown(t.view.reset);
          await t.pumpWidget(
            RepaintBoundary(
              key: root,
              child: MetadataEditorApp(controller: c),
            ),
          );
          await t.pumpAndSettle();
          await c.setAppearance(batch ? 'light' : 'dark');
          await c.changePreference(
            'names',
            const NameOptions(style: NamingStyle.original).toMap(),
          );
          await t.pumpAndSettle();
          b.rejectReservation = reason == 'unavailable';
          if (batch) {
            c.batchSelection.addAll(c.sessions.map((s) => s.id));
            c.startBatchEditing();
          } else {
            c.select(c.sessions.first);
          }
          await t.pumpAndSettle();
          expect(c.preferences.names.style, NamingStyle.original);
          expect(b.reservedOutputNames, isEmpty);
          expect(t.takeException(), isNull);
          if (reason == 'reserved') {
            t.view.physicalSize = batch
                ? const Size(667, 320)
                : const Size(390, 844);
            t.platformDispatcher.textScaleFactorTestValue = batch ? 1.35 : 1.8;
            addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
            await t.pumpAndSettle();
          }
          final key = '$reason-${batch ? 'batch' : 'single'}';
          if (capture) await frame(t, root, 'before-$key', folder: 'repairs');
          final fix = find.byKey(const Key('repairNames'));
          expect(fix.hitTestable(), findsOneWidget);
          expect(
            find
                .text(batch ? 'Check filenames' : 'Check filename')
                .hitTestable(),
            findsOneWidget,
          );
          expect(
            find.textContaining('Use a shorter name without paths'),
            findsNothing,
          );
          expect(find.textContaining('Try IMG_####.'), findsNothing);
          expect(find.byKey(const Key('processCopy')), findsNothing);
          if (reason == 'reserved') {
            t.view.physicalSize = const Size(390, 844);
            t.platformDispatcher.clearTextScaleFactorTestValue();
            await t.pumpAndSettle();
          }
          String? summary() {
            final details = find.descendant(
              of: find.byKey(const Key('randomizationSummary')),
              matching: find.byType(Text),
            );
            return t
                .widgetList<Text>(details)
                .map((e) => e.data)
                .whereType<String>()
                .map((s) => RegExp(r'ISO [0-9]+').firstMatch(s)?.group(0))
                .whereType<String>()
                .firstOrNull;
          }

          final iso = summary();
          expect(iso, isNotNull);
          b.rejectReservation = false;
          await t.tap(fix);
          await t.pumpAndSettle();
          final style = find.byKey(const Key('nameStyle'));
          expect(style, findsOneWidget);
          if (reason != 'unavailable') {
            expect(find.text(reasonText), findsOneWidget);
            if (capture) {
              await frame(t, root, 'explain-$key', folder: 'repairs');
            }
          }
          await t.tap(style);
          await t.pumpAndSettle();
          final sequential = find.text(NamingStyle.counter.label).last;
          await t.ensureVisible(sequential);
          await t.pumpAndSettle();
          await t.tap(sequential);
          await t.pumpAndSettle();
          await t.tap(find.byKey(const Key('saveNames')));
          await t.pumpAndSettle();
          expect(t.takeException(), isNull);
          if (capture) await frame(t, root, 'fixed-$key', folder: 'repairs');
          expect(fix, findsNothing);
          expect(summary(), iso);
          await t.tap(find.byKey(const Key('undoEdit')));
          await t.pumpAndSettle();
          expect(fix, findsOneWidget);
          await t.tap(find.byKey(const Key('redoEdit')));
          await t.pumpAndSettle();
          expect(fix, findsNothing);
          expect(summary(), iso);
          expect(c.error, isNull);
          expect(b.calls, isEmpty);
          expect(c.preferences.names.style, NamingStyle.original);
          expect(
            b.reservedOutputNames.values,
            orderedEquals(['0001.HEIC', if (batch) '0002.HEIC']),
          );
          await t.tap(find.byKey(const Key('primaryeditAction')));
          await t.pumpAndSettle();
          expect(find.byKey(const Key('primaryreviewAction')), findsOneWidget);
          expect(b.calls, isEmpty);
        },
      );
    }
  }
}
