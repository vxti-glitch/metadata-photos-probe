// Dart · workflow_paths_test.dart · Flutter · end-to-end editor intents with synthetic native replies
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/camera/profile_browser.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_form.dart';
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/workspace/documents.dart';
import 'package:metadata_editor/workspace/filenames.dart';
import 'package:metadata_editor/workspace/inspector_screen.dart';
import 'package:metadata_editor/workspace/naming_screen.dart';
import 'package:metadata_editor/workspace/presets.dart';
import 'package:metadata_editor/workspace/removal.dart';

import 'fake_media_bridge.dart';
import 'qa/matrix.dart' show frame;
import 'qa/visual_windows.dart' show prepareEditorAssets;
import 'simulator_fields.dart';

class _Bridge extends FakeMediaBridge implements NamedCopies, DocumentExchange {
  int reads = 0;
  @override
  Future<List<InspectedTag>> inspectTags(String id) async {
    expect(sessions.any((s) => s.id == id), isTrue);
    reads++;
    return const [];
  }

  @override
  Future<bool> exportDocument(
    DocumentKind kind,
    Map<String, Object?> document,
  ) async => throw StateError('Unexpected share');
  @override
  Future<Map<String, Object?>?> importDocument(DocumentKind kind) async =>
      throw StateError('Unexpected import');
  @override
  Future<Map<String, String>> reserveFilenames(
    Map<String, String> stems,
  ) async {
    final names = {
      for (final row in stems.entries) row.key: '${row.value}.HEIC',
    };
    reservedOutputNames.addAll(names);
    return names;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  const prior = '2024:02:29 13:14:15';
  const movie = '2024-02-29T13:14:15Z';
  const second = '00000000-0000-4000-8000-000000000017';
  late _Bridge api;
  late GlobalKey root;
  late EditorController c;
  final art =
      Platform.isWindows &&
      Platform.environment.containsKey('EDITOR_QA_OUTPUT');

  MediaSession sample({
    bool film = false,
    String id = sourceId,
    IntegrityStatus? status,
    bool timed = false,
    bool competing = false,
  }) => fixture(
    id: id,
    kind: film ? MediaKind.mov : MediaKind.heic,
    status: status,
    additionalMetadata: {
      'dateTimeOriginal': film ? movie : prior,
      'createDate': film ? movie : prior,
      if (film) 'movieCreateDate': movie,
      if (!film) 'offsetTimeOriginal': '+02:00',
      'artist': 'Test artist',
      'copyright': 'Initial rights',
      'latitude': '15.25',
      'longitude': '-51.25',
      'altitude': '42',
      'imageDirection': '37',
      'comments': 'Original notes',
    },
    additionalStructure: {
      if (timed) 'trackTypes': 'vide,soun,meta',
      if (competing) 'competingMetadata': 'true',
    },
  );
  Future<void> mount(
    WidgetTester t, {
    List<MediaSession>? files,
    int width = 390,
    double scale = 1,
    bool? dark,
  }) async {
    final items = files ?? [sample()];
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = Size(width.toDouble(), width < 360 ? 568 : 844);
    t.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(t.view.reset);
    addTearDown(t.platformDispatcher.clearAllTestValues);
    api = _Bridge()
      ..sessions = items
      ..fieldsByFormat = {
        for (final k in MediaKind.values)
          k.name: (k.isImage ? imageFields : videoFields).toList(),
      };
    c = EditorController(api);
    addTearDown(c.dispose);
    await c.initialize();
    if (items.length > 1) {
      c.batchSelection.addAll(items.map((s) => s.id));
      c.startBatchEditing();
    } else {
      c.select(items.first);
    }
    root = GlobalKey();
    await t.pumpWidget(
      RepaintBoundary(
        key: root,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: (dark ?? (width >= 360))
              ? AppTheme.darkTheme()
              : AppTheme.lightTheme(),
          home: Scaffold(
            body: MetadataForm(
              controller: c,
              session: c.selected!,
              batch: items.length > 1,
              fillAvailableSpace: true,
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(c.busy, isFalse);
    expect(c.error, isNull);
    expect(t.takeException(), isNull);
  }

  Future<void> snap(WidgetTester t, String name) async {
    if (art) await frame(t, root, name, folder: 'flows');
    expect(t.takeException(), isNull);
  }

  Finder by(String key) => find.byKey(Key(key));
  Future<void> reveal(WidgetTester t, Finder f) async {
    expect(f, findsOneWidget);
    if (f.hitTestable().evaluate().isEmpty) {
      await Scrollable.ensureVisible(t.element(f), alignment: .42);
      await t.pumpAndSettle();
    }
    expect(f.hitTestable(), findsOneWidget);
  }

  Future<void> touch(WidgetTester t, Finder f) async {
    await reveal(t, f);
    await t.tap(f);
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, String key) => touch(t, by(key));
  Future<void> choose(WidgetTester t, Workflow w, {bool open = true}) async {
    if (open) await tap(t, 'manualEditing');
    await tap(t, 'presetLibrary');
    await t.enterText(by('presetSearch'), w.title);
    await t.pumpAndSettle();
    await tap(t, 'workflow_${w.name}');
    expect(c.pendingWorkflow, isNull);
    expect(api.processes, 0);
  }

  Future<void> take(
    WidgetTester t,
    String field,
    String query, {
    String? name,
  }) async {
    await tap(t, 'mediaInfo');
    await reveal(t, by('tagSearch'));
    await t.enterText(by('tagSearch'), query);
    await t.pumpAndSettle();
    await tap(t, 'copyField-$field');
    if (name != null) await snap(t, '$name-picked');
    await tap(t, 'useTagValues');
    expect(find.byType(InspectorScreen), findsNothing);
  }

  MetadataPatch processed([String id = sourceId]) =>
      c.sessions.singleWhere((s) => s.id == id).processing!.metadataPatch!;
  Future<MetadataPatch> finish(WidgetTester t, {String? label}) async {
    await tap(t, 'primaryeditAction');
    if (label != null) await snap(t, '$label-review');
    expect(api.processes, 0);
    await tap(t, 'primaryreviewAction');
    expect(api.processes, c.sessions.length, reason: c.error);
    expect(c.error, isNull);
    expect(t.takeException(), isNull);
    return processed();
  }

  Future<void> shift(WidgetTester t) async {
    await choose(t, Workflow.shift);
    await t.enterText(by('shiftAmount'), '90');
    await touch(t, find.text('Apply shift'));
    expect(by('shiftAmount'), findsNothing);
  }

  for (final film in [false, true]) {
    final kind = film ? 'movie' : 'still';
    testWidgets(
      'Inspect a $kind without exposing Apply in read-only workflow',
      (t) async {
        await mount(t, files: [sample(film: film)]);
        await choose(t, Workflow.inspect);
        expect(find.byType(InspectorScreen), findsOneWidget);
        await t.enterText(by('tagSearch'), 'Original Make');
        await t.pumpAndSettle();
        await snap(t, '$kind-inspect');
        expect(
          find.descendant(
            of: find.byType(ListTile),
            matching: find.text('Original Make'),
          ),
          findsOneWidget,
        );
        expect(find.text('Editable'), findsNothing);
        expect(find.text('Read only'), findsOneWidget);
        expect(by('copyField-make'), findsNothing);
        await touch(t, find.byTooltip('Back').last);
        expect(api.reads, 1);
        expect(api.processes, 0);
        expect(c.selected!.processing, isNull);
      },
    );
    testWidgets(
      'Clear descriptions on a $kind keeps unrelated edits and removes only compatible text',
      (t) async {
        await mount(t, files: [sample(film: film)]);
        await choose(t, Workflow.descriptions);
        await tap(t, 'undoEdit');
        await tap(t, 'redoEdit');
        final p = await finish(t, label: '$kind-clear');
        expect(
          p.removals,
          containsAll([
            'artist',
            'comments',
            'author',
            'title',
            'copyright',
            'description',
            'keywords',
          ]),
        );
        expect(p.removals.contains('rating'), !film);
        expect(p.values['model'], isNotEmpty);
        expect(p.values.containsKey('comments'), isFalse);
        expect(c.selected!.inspection.metadata['comments'], 'Original notes');
      },
    );
    testWidgets('Erase a $kind location before writing and undo/redo', (
      t,
    ) async {
      await mount(t, files: [sample(film: film)]);
      await choose(t, Workflow.location);
      expect(find.text('Remove'), findsWidgets);
      await tap(t, 'undoEdit');
      await tap(t, 'redoEdit');
      final p = await finish(t, label: '$kind-gps');
      expect(
        p.removals,
        containsAll([
          'latitude',
          'longitude',
          'altitude',
          if (!film) 'imageDirection',
        ]),
      );
      expect(p.values.keys, isNot(contains('latitude')));
    });
    testWidgets(
      'Shift $kind times through the library using the original clock',
      (t) async {
        await mount(t, files: [sample(film: film)]);
        await shift(t);
        final p = await finish(t, label: '$kind-shift');
        expect(
          p.values['dateTimeOriginal'],
          film
              ? startsWith('2024-02-29T14:44:15')
              : equals('2024:02:29 14:44:15'),
        );
      },
    );
    testWidgets(
      'An inspector $kind timestamp applied after shift is the committed value',
      (t) async {
        await mount(t, files: [sample(film: film)]);
        await shift(t);
        await take(
          t,
          'dateTimeOriginal',
          film ? movie : prior,
          name: '$kind-transfer',
        );
        await tap(t, 'undoEdit');
        await tap(t, 'redoEdit');
        await reveal(t, by('shiftTime'));
        await snap(t, '$kind-after-transfer');
        final p = await finish(t, label: '$kind-override');
        expect(p.values['dateTimeOriginal'], film ? movie : prior);
      },
    );
    testWidgets(
      'Copy original $kind fields to edits through the editor route',
      (t) async {
        await mount(t, files: [sample(film: film)]);
        await take(t, 'make', 'Original Make', name: '$kind-make');
        await take(t, 'latitude', '15.25', name: '$kind-place');
        await tap(t, 'undoEdit');
        await tap(t, 'redoEdit');
        final p = await finish(t, label: '$kind-copy');
        expect(p.values['make'], 'Original Make');
        expect(p.values['latitude'], 15.25);
        expect(p.values['longitude'], -51.25);
        expect(api.reads, 2);
      },
    );
  }

  for (final (width, scale) in [
    (320, 1.0),
    (320, 1.45),
    (320, 2.0),
    (375, 1.6),
    (390, 1.0),
    (430, 2.0),
  ]) {
    for (final w in [Workflow.camera, Workflow.correct]) {
      testWidgets(
        'Visible selection heading for ${w.name} at $width and $scale',
        (t) async {
          await mount(t, width: width, scale: scale);
          final camera = w == Workflow.camera;
          if (!camera) {
            await take(t, 'dateTimeOriginal', prior);
          }
          await choose(t, w);
          final scope = find.byType(camera ? AppBar : DatePickerDialog).last;
          await snap(t, 'head-${w.name}-$width-$scale');
          String? label;
          if (camera) {
            label = 'Select Camera Model';
          } else {
            final dialog = t.widget<DatePickerDialog>(scope);
            label = dialog.calendarDelegate.formatMediumDate(
              dialog.initialDate!,
              MaterialLocalizations.of(t.element(scope)),
            );
            expect(label, contains(dialog.initialDate!.day.toString()));
            expect(find.text('OK').hitTestable(), findsOneWidget);
            final labelMonth = dialog.calendarDelegate.formatMonthYear(
              dialog.initialDate!,
              MaterialLocalizations.of(t.element(scope)),
            );
            final month = t.renderObject<RenderParagraph>(
              find.text(labelMonth),
            );
            expect(
              month.didExceedMaxLines,
              isFalse,
              reason: 'Missing year: $labelMonth',
            );
            for (final day in ['10', '22', '29']) {
              final cell = find.descendant(of: scope, matching: find.text(day));
              expect(cell.hitTestable(), findsOneWidget);
              final box = t.renderObject<RenderParagraph>(cell);
              expect(
                box.size.height,
                greaterThanOrEqualTo(
                  box.getMinIntrinsicHeight(box.size.width) - 1,
                ),
              );
              expect(box.didExceedMaxLines, isFalse);
            }
          }
          final heading = find.descendant(
            of: scope,
            matching: find.text(label, findRichText: true),
          );
          expect(heading, findsOneWidget);
          final para = t.renderObject<RenderParagraph>(heading);
          expect(
            para.didExceedMaxLines,
            isFalse,
            reason: 'Clipped heading: $label',
          );
          final size = t.getRect(heading);
          expect(t.getRect(scope).contains(size.center), isTrue);
          if (camera) {
            expect(
              size.height,
              lessThanOrEqualTo(t.getSize(scope).height + 0.01),
            );
          } else {
            await touch(t, find.text('OK'));
            expect(find.byType(TimePickerDialog), findsOneWidget);
            await snap(t, 'clock-$width-$scale');
            expect(find.text('OK').hitTestable(), findsOneWidget);
            expect(find.text('Cancel').hitTestable(), findsOneWidget);
            final loc = MaterialLocalizations.of(
              t.element(find.byType(TimePickerDialog)),
            );
            await touch(t, find.byTooltip(loc.inputTimeModeButtonLabel));
            await snap(t, 'clock-input-$width-$scale');
            expect(find.text('OK').hitTestable(), findsOneWidget);
            expect(
              find.text(loc.postMeridiemAbbreviation).hitTestable(),
              findsOneWidget,
            );
            for (final period in [
              loc.anteMeridiemAbbreviation,
              loc.postMeridiemAbbreviation,
            ]) {
              final text = find.text(period);
              final button = find
                  .ancestor(of: text, matching: find.byType(InkWell))
                  .first;
              final style = t.widget<Text>(text);
              final painter = TextPainter(
                text: TextSpan(text: period, style: style.style),
                textDirection: TextDirection.ltr,
                textScaler: style.textScaler!,
              )..layout();
              final box = t.getSize(button);
              expect(
                painter.width,
                lessThanOrEqualTo(box.width - 4),
                reason: period,
              );
              expect(
                painter.height,
                lessThanOrEqualTo(box.height - 2),
                reason: period,
              );
              painter.dispose();
            }
          }
        },
      );
    }
  }
  for (final (w, route) in <(Workflow, Type)>[
    (Workflow.privacy, RemovalScreen),
    (Workflow.rename, NamingScreen),
    (Workflow.camera, ProfileBrowser),
    (Workflow.correct, DatePickerDialog),
  ]) {
    testWidgets('Cancel ${w.title} without losing the in-progress draft', (
      t,
    ) async {
      await mount(t, width: 320, scale: 1.45);
      await take(t, 'make', 'Original Make');
      await choose(t, w);
      expect(find.byType(route), findsOneWidget);
      await snap(t, 'route-${w.name}');
      Navigator.pop(t.element(find.byType(route)));
      await t.pumpAndSettle();
      expect(api.processes, 0);
      final p = await finish(t);
      expect(p.values['make'], 'Original Make');
    });
  }
  testWidgets(
    'Set capture date from the library then adjust offset, undo and redo',
    (t) async {
      await mount(t);
      await choose(t, Workflow.correct);
      await touch(t, find.text('OK'));
      await snap(t, 'correct-time');
      await touch(t, find.text('OK'));
      await choose(t, Workflow.timezone, open: false);
      await t.enterText(by('workflowInput'), '+14:01');
      await tap(t, 'applyWorkflowInput');
      expect(by('workflowInput'), findsOneWidget);
      await snap(t, 'invalid-zone');
      await t.enterText(by('workflowInput'), '+09:45');
      await tap(t, 'applyWorkflowInput');
      await tap(t, 'undoEdit');
      await tap(t, 'redoEdit');
      final p = await finish(t, label: 'new-zone');
      for (final key in [
        'offsetTime',
        'offsetTimeOriginal',
        'offsetTimeDigitized',
      ]) {
        expect(p.values[key], '+09:45');
      }
      expect(p.values['dateTimeOriginal'], endsWith(':00'));
    },
  );
  for (final w in [Workflow.credit, Workflow.timezone]) {
    testWidgets('Cancel ${w.name} and verify no edit after a bad value', (
      t,
    ) async {
      await mount(t, width: 320, scale: 1.6);
      await choose(t, w);
      await t.enterText(by('workflowInput'), '  ');
      await tap(t, 'applyWorkflowInput');
      expect(by('workflowInput'), findsOneWidget);
      await snap(t, 'cancel-${w.name}');
      expect(
        find.text(
          w == Workflow.timezone
              ? 'Enter an offset such as +05:30.'
              : 'Enter copyright information.',
        ),
        findsOneWidget,
      );
      await touch(t, find.text('Cancel'));
      expect(api.processes, 0);
      expect(c.selected!.processing, isNull);
    });
  }
  for (final mode in ['photo', 'mixed', 'movie']) {
    testWidgets(
      'Validate the credit encoding before leaving the $mode workflow',
      (t) async {
        await mount(
          t,
          files: [
            sample(film: mode == 'movie'),
            if (mode == 'mixed') sample(film: true, id: second),
          ],
        );
        await choose(t, Workflow.credit);
        await t.enterText(by('workflowInput'), '© Édition');
        await tap(t, 'applyWorkflowInput');
        await snap(t, 'credit-$mode');
        if (mode != 'movie') {
          expect(by('workflowInput'), findsOneWidget);
          expect(find.textContaining('ASCII'), findsOneWidget);
          await t.enterText(by('workflowInput'), '(C) Edition');
          await tap(t, 'applyWorkflowInput');
        }
        final p = await finish(t);
        expect(
          p.values['copyright'],
          mode == 'movie' ? '© Édition' : '(C) Edition',
        );
        if (mode == 'mixed') {
          expect(processed(second).values['copyright'], '(C) Edition');
        }
      },
    );
  }
  for (final field in ['createDate', 'movieCreateDate']) {
    testWidgets(
      'Inspector copies the $field alias even after setting all dates using Calendar',
      (t) async {
        await mount(t, files: [sample(film: true)]);
        await choose(t, Workflow.correct);
        await touch(t, find.text('OK'));
        await touch(t, find.text('OK'));
        await take(t, field, movie);
        final patch = await finish(t, label: 'after-$field');
        expect(patch.values[field], movie);
        final other = field == 'createDate' ? 'movieCreateDate' : 'createDate';
        if (patch.values.containsKey(other)) expect(patch.values[other], movie);
      },
    );
  }
  for (final (w, kb) in [
    (Workflow.timezone, 0.0),
    (Workflow.timezone, 286.0),
    (Workflow.credit, 286.0),
  ]) {
    testWidgets('Show all of ${w.name} guidance with keyboard inset $kb', (
      t,
    ) async {
      await mount(t, width: 320, scale: 1.6);
      await choose(t, w);
      t.view.viewInsets = FakeViewPadding(bottom: kb);
      addTearDown(t.view.resetViewInsets);
      await t.pumpAndSettle();
      await t.enterText(by('workflowInput'), ' ');
      await tap(t, 'applyWorkflowInput');
      final label = find.text(
        w == Workflow.timezone
            ? 'Enter an offset such as +05:30.'
            : 'Enter copyright information.',
      );
      expect(label, findsOneWidget);
      await snap(t, 'error-${w.name}-${kb.toInt()}');
      final rect = t.getRect(label);
      final viewport = find
          .ancestor(of: label, matching: find.byType(Scrollable))
          .first;
      expect(t.getRect(viewport).top, lessThanOrEqualTo(rect.top + .01));
      expect(
        t.getRect(viewport).bottom,
        greaterThanOrEqualTo(rect.bottom - .01),
      );
      expect(rect.bottom, lessThanOrEqualTo(568 - kb));
      expect(by('applyWorkflowInput').hitTestable(), findsOneWidget);
      await touch(t, find.text('Cancel'));
      expect(api.processes, 0);
    });
  }
  for (final w in [Workflow.credit, Workflow.timezone]) {
    for (final night in [false, true]) {
      final sampleName = '${w.name}${night ? '-dark' : ''}';
      testWidgets(
        'Workflow input and actions remain accessible at double size for $sampleName',
        (t) async {
          await mount(t, width: 320, scale: 2, dark: night);
          await choose(t, w);
          addTearDown(t.view.resetViewInsets);
          t.view.viewInsets = const FakeViewPadding(bottom: 300);
          await t.pumpAndSettle();
          await snap(t, 'keyboard-$sampleName');
          final edit = find.descendant(
            of: by('workflowInput'),
            matching: find.byType(EditableText),
          );
          expect(edit.hitTestable(), findsOneWidget);
          final name = find.text(
            w == Workflow.timezone ? 'UTC offset' : 'Copyright',
          );
          final viewport = find
              .ancestor(of: name, matching: find.byType(Scrollable))
              .first;
          expect(
            t.getRect(name).top,
            greaterThanOrEqualTo(t.getRect(viewport).top),
          );
          await t.enterText(edit, w == Workflow.timezone ? 'invalid' : '©');
          await tap(t, 'applyWorkflowInput');
          await snap(t, 'keyboard-error-$sampleName');
          expect(by('workflowInput'), findsOneWidget);
          final error = find.textContaining(
            w == Workflow.timezone ? '±HH:MM' : 'ASCII',
          );
          final area = t.getRect(viewport);
          expect(t.getRect(error).top, greaterThanOrEqualTo(area.top - .01));
          expect(t.getRect(error).bottom, lessThanOrEqualTo(area.bottom + .01));
          expect(
            t.getRect(edit).center.dy,
            inInclusiveRange(area.top, area.bottom),
          );
          expect(by('applyWorkflowInput').hitTestable(), findsOneWidget);
          await touch(t, find.text('Cancel'));
          expect(api.processes, 0);
        },
      );
    }
  }
  for (final (w, message) in [
    (Workflow.timezone, 'Choose a photo'),
    (Workflow.location, 'does not support removing'),
    (Workflow.descriptions, 'cannot be cleared together'),
  ]) {
    testWidgets(
      'Explain an unavailable ${w.name} workflow without committing',
      (t) async {
        await mount(
          t,
          files: [sample(film: true, timed: true, competing: true)],
          width: 320,
        );
        await choose(t, w);
        final issue = find.textContaining(message);
        expect(issue, findsOneWidget);
        await snap(t, 'unsupported-${w.name}');
        expect(t.getRect(issue).top, greaterThanOrEqualTo(0));
        expect(
          t.getRect(issue).bottom,
          lessThanOrEqualTo(t.getRect(by('primaryeditAction')).top),
        );
        expect(api.processes, 0);
      },
    );
  }
  testWidgets(
    'Queued choice opens once, does not copy tags in inspection and can switch to credit',
    (t) async {
      await mount(t);
      c.stagePreset(workflow: Workflow.inspect);
      await t.pumpAndSettle();
      expect(find.byType(InspectorScreen), findsOneWidget);
      await touch(t, find.byTooltip('Back').last);
      expect(c.pendingWorkflow, isNull);
      c.stagePreset(workflow: Workflow.credit);
      await t.pumpAndSettle();
      await t.enterText(by('workflowInput'), 'New rights');
      await tap(t, 'applyWorkflowInput');
      final p = await finish(t);
      expect(p.values['copyright'], 'New rights');
      expect(c.pendingWorkflow, isNull);
    },
  );
  testWidgets(
    'Apply photograph-only offset to a mixed selection without sending offset tags to a movie',
    (t) async {
      await mount(
        t,
        files: [
          sample(),
          sample(film: true, id: second),
        ],
      );
      await choose(t, Workflow.timezone);
      await t.enterText(by('workflowInput'), '-03:30');
      await tap(t, 'applyWorkflowInput');
      final p = await finish(t, label: 'mixed-zone');
      expect(p.values['offsetTimeOriginal'], '-03:30');
      expect(
        processed(second).values.keys.where((e) => e.startsWith('offset')),
        isEmpty,
      );
      expect(processed(second).values['movieCreateDate'], isNotNull);
      expect(c.queueCompletedCount, 2);
    },
  );
  testWidgets(
    'Reopen the existing receipt from manual edits without replacing it',
    (t) async {
      await mount(t, files: [sample(status: IntegrityStatus.verified)]);
      await snap(t, 'held');
      await touch(t, find.text('Back to edit'));
      await tap(t, 'manualEditing');
      await tap(t, 'viewExistingCopy');
      await snap(t, 'held-again');
      expect(find.text('Back to edit'), findsOneWidget);
      expect(api.processes, 0);
      expect(c.selected!.processing!.id, outputId);
    },
  );
}
