// Dart · per_file_changes_test.dart · Flutter iOS · an individual exception in a shared batch.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/workspace/override_editor.dart';

import 'fake_media_bridge.dart';
import 'qa/filename_layout.dart';
import 'qa/matrix.dart' show configure, displays, frame;
import 'qa/visual_windows.dart' show prepareEditorAssets;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  late GlobalKey root;
  late MetadataPatch shared;
  FileOverride? result;
  Finder by(String id) => find.byKey(Key(id));
  final previews =
      Platform.isWindows &&
      Platform.environment.containsKey('EDITOR_QA_OUTPUT');
  Future<void> snap(WidgetTester t, String filename) async {
    if (previews) await frame(t, root, filename, folder: 'per-file');
    expect(t.takeException(), isNull);
  }

  Future<void> show(WidgetTester t, Finder target) async {
    if (target.evaluate().isEmpty) {
      await t.scrollUntilVisible(
        target,
        130,
        scrollable: find.byType(Scrollable).first,
        maxScrolls: 18,
      );
      await t.pumpAndSettle();
    }
    expect(target, findsOneWidget);
    if (target.hitTestable().evaluate().isEmpty) {
      await Scrollable.ensureVisible(t.element(target), alignment: .4);
      await t.pumpAndSettle();
    }
    expect(target.hitTestable(), findsOneWidget);
  }

  Future<void> press(WidgetTester t, Finder target) async {
    await show(t, target);
    await t.tap(target);
    await t.pumpAndSettle();
  }

  Future<void> start(
    WidgetTester t, {
    bool movie = false,
    bool timed = false,
    int display = 3,
    double scale = 1,
    Set<String> allowed = const {'iso', 'model', 'artist', 'title'},
    Map<String, Object> changes = const {
      'iso': 80,
      'model': 'Cam',
      'title': 'Batch',
    },
    Map<String, String> originals = const {},
    FileOverride? initial,
    List<SavedPreset> presets = const [],
    Future<MetadataPatch> Function(SavedPreset)? resolve,
  }) async {
    result = null;
    root = GlobalKey();
    configure(
      t,
      displays[display],
      dark: display.isOdd,
      scale: scale,
      reduce: false,
      bold: scale > 1,
      index: display,
    );
    shared = MetadataPatch(values: changes);
    await t.pumpWidget(
      RepaintBoundary(
        key: root,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: display.isOdd ? AppTheme.darkTheme() : AppTheme.lightTheme(),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  result = await Navigator.push<FileOverride>(
                    context,
                    MaterialPageRoute(
                      builder: (_) => OverrideEditor(
                        source: fixture(
                          kind: movie ? MediaKind.mp4 : MediaKind.jpeg,
                          additionalMetadata: originals,
                          additionalStructure: timed
                              ? {'trackTypes': 'vide, soun, mdta'}
                              : {},
                        ),
                        allowed: allowed,
                        shared: shared,
                        initial: initial,
                        presets: presets,
                        resolvePreset: resolve ?? (p) async => p.patch,
                      ),
                    ),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    await press(t, find.text('Open'));
  }

  Future<void> mode(WidgetTester t, String field, String action) async {
    await press(t, by('exceptionMode-$field'));
    await press(t, find.text(action).last);
  }

  Future<void> enter(WidgetTester t, String name, String value) async {
    final f = by('exceptionValue-$name');
    await show(t, f);
    await t.enterText(f, value);
    await t.pumpAndSettle();
  }

  final use = by('useExceptions');
  final mixed = SavedPreset(
    outputId,
    'Portrait',
    MetadataPatch(
      values: {'iso': 111, 'artist': 'Fixture'},
      removals: {'model'},
    ),
  );
  Future<void> preset(WidgetTester t, SavedPreset p) async {
    await press(t, find.text('Use a different preset'));
    await press(t, find.text(p.name).last);
  }

  for (final change in ['type', 'mode']) {
    for (final display in [0, 3]) {
      testWidgets(
        'Describe only the current file edit after $change at $display',
        (t) async {
          await start(
            t,
            presets: [mixed],
            allowed: {'iso', 'title', 'model', 'artist'},
            display: display,
          );
          await preset(t, mixed);
          expect(find.text('This file uses only the preset.'), findsOneWidget);
          if (change == 'type') {
            await enter(t, 'iso', '137');
          } else {
            await mode(t, 'title', 'Use shared change');
          }
          t
              .state<ScrollableState>(find.byType(Scrollable).first)
              .position
              .jumpTo(0);
          await t.pumpAndSettle();
          await show(t, find.text('Use a different preset'));
          await snap(t, 'label-$change-$display');
          expect(find.textContaining('only the preset'), findsNothing);
          expect(find.text(mixed.name), findsNothing);
          await press(t, use);
          expect(result!.presetId, isNull);
          final out = result!.applyTo(shared, video: false);
          expect(out.values['iso'], change == 'type' ? 137 : 111);
          expect(out.values['title'], change == 'type' ? isNull : 'Batch');
          expect(out.removals, {'model'});
        },
      );
    }
  }

  test('Restoring a requested value drops its per-file preset label', () {
    final override = FileOverride(mixed.patch, {'title'}, presetId: mixed.id);
    final result = override.restore('iso');
    expect(result.presetId, isNull);
    expect(result.keep, {'title', 'iso'});
    expect(result.patch.values, {'artist': 'Fixture'});
    expect(override.presetId, mixed.id);
  });

  testWidgets(
    'Compatible preset overrides a single file and keeps unrelated fields',
    (t) async {
      await start(t, presets: [mixed], allowed: {'iso', 'title', 'model'});
      await preset(t, mixed);
      await snap(t, 'subset');
      expect(find.textContaining('Artist'), findsOneWidget);
      await press(t, use);
      expect(result?.presetId, mixed.id);
      final out = result!.applyTo(shared, video: false);
      expect(out.values, {'iso': 111});
      expect(out.removals, {'model'});
      expect(shared.values['iso'], 80);
    },
  );
  testWidgets(
    'No compatible fields or protected location leaves the draft intact',
    (t) async {
      final pin = SavedPreset(
        sourceId,
        'Pin',
        MetadataPatch(values: {'latitude': 0, 'longitude': 0}),
      );
      await start(
        t,
        movie: true,
        timed: true,
        presets: [mixed, pin],
        allowed: {'title', 'latitude', 'longitude'},
        changes: {'title': 'Shared'},
      );
      await preset(t, mixed);
      expect(find.textContaining('fields this file supports'), findsOneWidget);
      await preset(t, pin);
      expect(find.textContaining('Keep the original location'), findsOneWidget);
      await show(t, by('exceptionMode-latitude'));
      await snap(t, 'track');
      final modes = t.widget<DropdownButton<String>>(
        by('exceptionMode-latitude'),
      );
      expect(modes.items!.where((i) => i.enabled).map((i) => i.value), [
        'shared',
        'keep',
      ]);
      await press(t, use);
      expect(result!.empty, isTrue);
    },
  );
  testWidgets('Cancel, apply and reset use the latest per-file decision', (
    t,
  ) async {
    final initial = FileOverride(MetadataPatch(values: {'iso': 131}), {
      'model',
    });
    await start(t, initial: initial, presets: [mixed]);
    await press(t, find.text('Use a different preset'));
    await t.tapAt(const Offset(18, 30));
    await t.pumpAndSettle();
    expect(
      t.widget<TextField>(by('exceptionValue-iso')).controller!.text,
      '131',
    );
    await preset(t, mixed);
    await press(t, find.text('Use all shared changes'));
    await press(t, use);
    expect(result!.empty, isTrue);
    expect(result?.presetId, isNull);
    expect(result!.applyTo(shared, video: false).equivalent(shared), isTrue);
  });
  testWidgets('A pending per-file preset cannot replace a later manual edit', (
    t,
  ) async {
    final slow = Completer<MetadataPatch>();
    await start(
      t,
      initial: FileOverride(MetadataPatch(values: {'iso': 131}), {}),
      presets: [mixed],
      resolve: (_) => slow.future,
    );
    await preset(t, mixed);
    final input = t.widget<TextField>(by('exceptionValue-iso'));
    final menu = t.widget<DropdownButton<String>>(by('exceptionMode-iso'));
    final editable = input.enabled != false || menu.onChanged != null;
    if (input.enabled != false) await enter(t, 'iso', '165');
    slow.complete(mixed.patch);
    await t.pumpAndSettle();
    await press(t, use);
    expect(result!.patch.values['iso'], editable ? 165 : 111);
    expect(editable, isFalse);
  });

  testWidgets(
    'Dismiss while a preset is resolving cannot pop or mutate the next view',
    (t) async {
      final slow = Completer<MetadataPatch>();
      await start(t, presets: [mixed], resolve: (_) => slow.future);
      await preset(t, mixed);
      expect(
        t
            .widget<FilledButton>(
              find.descendant(of: use, matching: find.byType(FilledButton)),
            )
            .onPressed,
        isNull,
      );
      await t.pageBack();
      await t.pumpAndSettle();
      slow.complete(mixed.patch);
      await t.pumpAndSettle();
      expect(result, isNull);
      expect(find.text('Open'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'An explicit movie date supersedes the shared alias and no sibling',
    (t) async {
      const sample = '2024-01-02T03:04:05Z';
      const next = '2025-02-01T03:04:05+09:00';
      await start(
        t,
        movie: true,
        allowed: {'createDate', 'movieCreateDate', 'title'},
        changes: {
          'createDate': sample,
          'movieCreateDate': sample,
          'title': 'Batch',
        },
      );
      await mode(t, 'createDate', 'Keep original');
      await mode(t, 'movieCreateDate', 'Set value');
      await enter(t, 'movieCreateDate', next);
      await snap(t, 'movie');
      await press(t, use);
      expect(result!.applyTo(shared, video: true).values, {
        'movieCreateDate': next,
        'title': 'Batch',
      });
    },
  );
  testWidgets(
    'Group both coordinates for a single-file exception and reject incomplete input',
    (t) async {
      await start(
        t,
        allowed: {'latitude', 'longitude', 'altitude'},
        changes: {'latitude': 6, 'longitude': 4, 'altitude': -41},
      );
      await mode(t, 'latitude', 'Set value');
      await enter(t, 'longitude', '-3.2');
      await enter(t, 'latitude', '94');
      await press(t, use);
      expect(find.byType(OverrideEditor), findsOneWidget);
      await enter(t, 'latitude', '-75.5');
      await press(t, use);
      expect(result!.applyTo(shared, video: false).values, {
        'latitude': -75.5,
        'longitude': -3.2,
        'altitude': -41,
      });
    },
  );
  for (final setting in ['shared', 'keep', 'set']) {
    testWidgets(
      'Individual photo date preserves the instant with $setting time zone',
      (t) async {
        await start(
          t,
          allowed: {'dateTimeOriginal', 'offsetTimeOriginal'},
          changes: {'offsetTimeOriginal': '-03:30'},
          originals: {'offsetTimeOriginal': '+05:45'},
        );
        await mode(t, 'dateTimeOriginal', 'Set value');
        await enter(t, 'dateTimeOriginal', '2024-03-01T00:30:00Z');
        if (setting == 'keep') {
          await mode(t, 'offsetTimeOriginal', 'Keep original');
        }
        if (setting == 'set') {
          await mode(t, 'offsetTimeOriginal', 'Set value');
          await enter(t, 'offsetTimeOriginal', '+09:30');
        }
        await press(t, use);
        final actual = result!.applyTo(
          shared,
          video: false,
          originals: {'offsetTimeOriginal': '+05:45'},
        );
        expect(actual.values, {
          'dateTimeOriginal': switch (setting) {
            'keep' => '2024:03:01 06:15:00',
            'set' => '2024:03:01 10:00:00',
            _ => '2024:02:29 21:00:00',
          },
          if (setting != 'keep')
            'offsetTimeOriginal': setting == 'set' ? '+09:30' : '-03:30',
        });
      },
    );
  }
  testWidgets(
    'Per-file shutter keeps an exact reciprocal in the field and summary',
    (t) async {
      await start(
        t,
        changes: {'exposureTime': 1 / 49},
        allowed: {'exposureTime'},
      );
      await mode(t, 'exposureTime', 'Set value');
      await snap(t, 'shutter');
      expect(
        t.widget<TextField>(by('exceptionValue-exposureTime')).controller!.text,
        '1/49',
      );
      expect(find.textContaining('Shared · 1/49'), findsOneWidget);
      await press(t, use);
      expect(result?.patch.values['exposureTime'], 1 / 49);
    },
  );
  testWidgets(
    'Keeping a missing photo offset blocks an ISO instant and preserves the editor',
    (t) async {
      await start(
        t,
        allowed: {'dateTimeOriginal', 'offsetTimeOriginal'},
        changes: {'offsetTimeOriginal': '-03:30'},
      );
      await mode(t, 'dateTimeOriginal', 'Set value');
      await enter(t, 'dateTimeOriginal', '2024-03-01T00:30:00Z');
      await mode(t, 'offsetTimeOriginal', 'Keep original');
      await press(t, use);
      await snap(t, 'missing-zone');
      expect(find.textContaining('missing photo time zone'), findsOneWidget);
      expect(result, isNull);
      await mode(t, 'offsetTimeOriginal', 'Use shared change');
      await press(t, use);
      expect(result, isNotNull);
    },
  );
  testWidgets('ISO validation suggests an integer instead of a shutter value', (
    t,
  ) async {
    await start(t, allowed: {'iso'}, changes: {'iso': 80});
    await mode(t, 'iso', 'Set value');
    await enter(t, 'iso', 'invalid');
    await press(t, use);
    await snap(t, 'invalid-iso');
    expect(find.textContaining('1/120 for ISO'), findsNothing);
    expect(find.textContaining('whole number'), findsOneWidget);
  });
  for (final display in [0, 9, 11]) {
    testWidgets(
      'A field error remains repairable on a short viewport $display',
      (t) async {
        await start(
          t,
          display: display,
          scale: 2,
          allowed: {'exposureTime'},
          changes: {'exposureTime': 1 / 64},
        );
        await show(t, by('exceptionMode-exposureTime'));
        await snap(t, 'initial-$display');
        final current = t.widget<DropdownButton<String>>(
          by('exceptionMode-exposureTime'),
        );
        expect(
          current.itemHeight,
          isNull,
          reason: 'Long intent labels must wrap at large text sizes',
        );
        await mode(t, 'exposureTime', 'Set value');
        await enter(t, 'exposureTime', '0/0');
        await press(t, use);
        await snap(t, 'invalid-$display');
        expect(
          find.textContaining('positive denominator').hitTestable(),
          findsOneWidget,
        );
        final notice = find.textContaining('positive denominator');
        final container = find
            .ancestor(of: notice, matching: find.byType(SingleChildScrollView))
            .first;
        expect(
          t.getSize(notice).height,
          lessThanOrEqualTo(t.getSize(container).height + 1),
        );
        final list = t.getRect(find.byType(ListView).first);
        expect(list.height, greaterThanOrEqualTo(90));
        await enter(t, 'exposureTime', '1/123');
        await press(t, use);
        expect(result?.patch.values['exposureTime'], 1 / 123);
      },
    );
  }
  testWidgets('Keep the file type visible on an individual edit', (t) async {
    await start(t, display: 0, scale: 2);
    expect(find.text('Other files keep their changes.'), findsOneWidget);
    await snap(t, 'filename-override');
    checkExtension(t, 'controlled.jpeg');
  });
}
