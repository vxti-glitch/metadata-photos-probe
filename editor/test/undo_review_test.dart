// Dart · undo_review_test.dart · Flutter iOS · restore draft warnings and names
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/metadata_form.dart';
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/workspace/generation.dart';

import 'draft_filenames_test.dart' as names;
import 'form_test_helpers.dart';
import 'preferences_test.dart' show PreferredLab;
import 'qa/matrix.dart' show configure, displays, frame;
import 'qa/visual_windows.dart' show prepareEditorAssets;
import 'workspace_recovery_test.dart' show open, patch;

class _ConflictingNames extends PreferredLab {
  _ConflictingNames() : super(2);
  bool conflict = false;
  @override
  Future<Map<String, String>> reserveFilenames(Map<String, String> stems) =>
      super.reserveFilenames({
        for (final row in stems.entries)
          row.key: conflict && row.value.startsWith('Day_')
              ? '${row.value}-2'
              : row.value,
      });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  for (final camera in [true, false]) {
    testWidgets(
      'Undo preset restores the review gate for ${camera ? "missing camera" : "incompatible default"}',
      (t) async {
        final b = PreferredLab(1);
        if (!camera) {
          b.fieldsByFormat = {
            'heic': [
              'make',
              'model',
              'iso',
              'dateTimeOriginal',
              'createDate',
              'modifyDate',
              'offsetTime',
              'offsetTimeOriginal',
              'offsetTimeDigitized',
            ],
          };
        }
        final setup = await open(b);
        if (camera) {
          await setup.changePreference('useLastRanges', true);
          await setup.rememberGeneration(
            const RandomizationSettings(
              sampling: SamplingOptions(lenses: ['custom-retired/ultra']),
            ),
          );
        } else {
          await setup.savePreset(
            'Byline',
            MetadataPatch(values: {'artist': 'Creator'}),
          );
          await setup.changePreference('preset', setup.presets.single.id);
        }
        await setup.savePreset('Studio', patch);
        final c = await open(b);
        final layer = GlobalKey();
        configure(
          t,
          displays[4],
          dark: camera,
          scale: 1,
          reduce: false,
          bold: false,
          index: 4,
        );
        c.select(c.sessions.first);
        await t.pumpWidget(
          RepaintBoundary(
            key: layer,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: AppTheme.lightTheme(),
              darkTheme: AppTheme.darkTheme(),
              home: Scaffold(
                body: SafeArea(
                  child: MetadataForm(
                    controller: c,
                    session: c.selected!,
                    fillAvailableSpace: true,
                  ),
                ),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        final warning = find.textContaining(
          camera ? 'saved camera' : 'default preset couldn’t be applied',
        );
        expect(warning, findsWidgets);
        await expandManualEditing(t);
        await names.tap(
          t,
          'quickPreset_${c.presets.singleWhere((p) => p.name == 'Studio').id}',
        );
        expect(warning, findsNothing);
        await names.tap(t, 'undoEdit');
        final hasWarning = warning.evaluate().isNotEmpty;
        await names.tap(t, 'processCopy');
        if (Platform.environment.containsKey('EDITOR_QA_OUTPUT')) {
          await frame(
            t,
            layer,
            camera ? 'undo-camera' : 'undo-default',
            folder: 'states',
          );
        }
        expect(
          b.calls,
          isEmpty,
          reason: 'Undo must keep fallback values behind a fresh review.',
        );
        expect(find.byKey(const Key('primaryreviewAction')), findsOneWidget);
        expect(hasWarning, isTrue);
        expect(warning, findsWidgets);
        await names.tap(t, 'primaryreviewAction');
        expect(b.calls, hasLength(1));
        expect(c.queue.single.patch.values['artist'], isNull);
        expect(t.takeException(), isNull);
      },
    );
  }

  for (final initial in [true, false]) {
    testWidgets(
      'Confirm a name collision before processing, initial $initial',
      (t) async {
        final b = _ConflictingNames()..conflict = initial;
        final c = await names.draft(t, b);
        final warning = find.textContaining('adjusted filenames');
        if (!initial) {
          expect(warning, findsNothing);
          b.conflict = true;
          await names.rename(t, 'Day_trip_');
        }
        expect(b.reservedOutputNames.values.first, endsWith('0001-2.HEIC'));
        final requested = b.reservedOutputNames.values.toList();
        await names.tap(t, 'processCopy');
        expect(b.calls, isEmpty);
        expect(warning, findsWidgets);
        await names.tap(t, 'primaryreviewAction');
        expect(c.queue.map((q) => q.reservedName), requested);
        expect(b.calls, hasLength(2));
        expect(t.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'Adjusted names require review until the exact other reservation is restored',
    (t) async {
      final b = _ConflictingNames();
      final c = await names.draft(t, b);
      await names.rename(t, 'Sun_');
      b.conflict = true;
      await names.tap(t, 'undoEdit');
      final warning = find.textContaining('adjusted filenames');
      expect(warning, findsWidgets);
      expect(b.reservedOutputNames.values.first, 'Day_0001-2.HEIC');
      await names.tap(t, 'redoEdit');
      expect(b.reservedOutputNames.values.first, 'Sun_0001.HEIC');
      expect(warning, findsNothing);
      await names.tap(t, 'undoEdit');
      expect(warning, findsWidgets);
      await names.tap(t, 'processCopy');
      expect(b.calls, isEmpty);
      expect(warning, findsWidgets);
      await names.tap(t, 'primaryreviewAction');
      expect(c.queue.map((q) => q.reservedName), [
        'Day_0001-2.HEIC',
        'Day_0002-2.HEIC',
      ]);
      expect(t.takeException(), isNull);
    },
  );
}
