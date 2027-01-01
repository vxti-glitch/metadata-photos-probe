// Dart · result_guidance_test.dart · Flutter test
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/metadata_form.dart';
import 'package:metadata_editor/media_models.dart';

import 'fake_media_bridge.dart';
import 'qa/matrix.dart' show configure, displays, frame;
import 'qa/visual_windows.dart' show prepareEditorAssets;
import 'workspace_recovery_test.dart' as lab;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  for (final (i, n) in [
    (0, 1),
    (3, 1),
    (1, 2),
    (3, 2),
    (1, 10),
    (8, 10),
    (10, 1),
    (9, 10),
  ]) {
    testWidgets(
      'Review checks reaches confirmation without consenting on display $i with $n file(s)',
      (t) async {
        configure(
          t,
          displays[i],
          dark: i <= 1,
          scale: i == 0 ? 1.5 : 1,
          reduce: i == 0,
          bold: i == 0,
          index: i,
        );
        final b = FakeMediaBridge()
          ..sessions = List.generate(
            n,
            (j) => fixture(
              id: lab.idFor(j + 1),
              kind: j.isOdd ? MediaKind.jpeg : MediaKind.mp4,
            ),
          );
        final c = await lab.open(b);
        if (n == 1) {
          c.select(c.sessions.first);
        } else {
          c.batchSelection.addAll(c.sessions.map((s) => s.id));
          c.startBatchEditing();
        }
        final key = GlobalKey();
        await t.pumpWidget(
          RepaintBoundary(
            key: key,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: AppTheme.lightTheme(),
              darkTheme: AppTheme.darkTheme(),
              home: Scaffold(
                body: SafeArea(
                  child: MetadataForm(
                    controller: c,
                    session: c.selected!,
                    batch: n > 1,
                    fillAvailableSpace: true,
                  ),
                ),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        Future<void> shot(String suffix) async {
          if (Platform.isWindows &&
              Platform.environment.containsKey('EDITOR_QA_OUTPUT')) {
            await frame(t, key, '$i-$n-$suffix', folder: 'guidance');
          }
        }

        for (final k in ['primaryeditAction', 'primaryreviewAction']) {
          await t.tap(find.byKey(Key(k)));
          await t.pumpAndSettle();
        }
        expect(b.processes, n, reason: c.error);
        expect(c.sessions.where((s) => s.processing != null), hasLength(n));
        if (n == 1) {
          expect(c.canExport, isFalse);
          expect(c.selected?.processing, isNotNull, reason: c.error);
        } else {
          expect(c.queueCompletedCount, n, reason: c.error);
        }
        await shot('1-first');
        final export = find.byKey(
          Key(n > 1 ? 'exportReadyBatchCopies' : 'exportFiles'),
        );
        final choice = find.byKey(
          Key(n > 1 ? 'acknowledgeBatchExport' : 'acknowledge'),
        );
        final prompt = find.byKey(const Key('reviewChecks'));
        if (n > 8) {
          final position = t
              .state<ScrollableState>(
                find
                    .descendant(
                      of: find.byKey(const Key('batchResultList')),
                      matching: find.byType(Scrollable),
                    )
                    .first,
              )
              .position;
          position.jumpTo(position.maxScrollExtent);
          await t.pumpAndSettle();
          expect(choice.hitTestable(), findsNothing);
        }
        expect(t.widget<FilledButton>(export).enabled, isFalse);
        if (n == 1) {
          expect(find.byIcon(Icons.info_outline_rounded), findsWidgets);
          expect(find.byIcon(Icons.check_circle_outline_rounded), findsNothing);
        } else {
          expect(find.byIcon(Icons.info_outline), findsWidgets);
          expect(find.byIcon(Icons.check_circle_outline), findsNothing);
        }
        expect(prompt.hitTestable(), findsOneWidget);
        await t.tap(prompt);
        await t.pumpAndSettle();
        await shot('2-revealed');
        expect(choice.hitTestable(), findsOneWidget);
        expect(t.widget<CheckboxListTile>(choice).value, isFalse);
        expect(t.widget<FilledButton>(export).enabled, isFalse);
        await t.tap(choice);
        await t.pumpAndSettle();
        await shot('3-accepted');
        expect(t.widget<CheckboxListTile>(choice).value, isTrue);
        expect(prompt, findsNothing);
        if (n > 1) {
          expect(find.textContaining('Limitations accepted.'), findsOneWidget);
        } else {
          expect(
            find.textContaining('Held in the app. Choose where to save'),
            findsOneWidget,
          );
        }
        expect(
          find
              .byKey(Key(n > 1 ? 'shareReadyBatchCopies' : 'shareFiles'))
              .hitTestable(),
          findsOneWidget,
        );
        expect(t.widget<FilledButton>(export).enabled, isTrue);
        expect([b.exports, b.shares], [0, 0]);
      },
    );
  }
}
