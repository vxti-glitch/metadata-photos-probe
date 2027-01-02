// Dart · randomization_controls_test.dart · Flutter · production draft roll and UI.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/workspace/generation.dart';
import 'package:metadata_editor/workspace/generation_screen.dart';
import 'package:metadata_editor/workspace/generator.dart';

import 'qa/matrix.dart' show configure, displays, frame, press;
import 'qa/visual_windows.dart' show prepareEditorAssets;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Map<String, CameraPair> catalog;
  late CameraPair camera;
  setUpAll(() async {
    await prepareEditorAssets();
    catalog = cameraChoices(await loadCameraProfiles());
    camera = catalog['apple-iphone-15-pro-max/main']!;
  });
  final render =
      Platform.isWindows &&
      Platform.environment.containsKey('EDITOR_QA_OUTPUT');
  late GlobalKey key;
  GeneratedEdit? result;
  Future<void> start(
    WidgetTester t, {
    RandomizationSettings settings = const RandomizationSettings(),
    Set<String> manual = const {},
    Set<String> remove = const {},
    Set<String>? writable,
    Map<String, Object> values = const {},
    int index = 1,
    bool? twentyFour,
    double scale = 1,
    RandomizationSettings? last,
  }) async {
    result = null;
    key = GlobalKey();
    configure(
      t,
      displays[index],
      dark: index == 1,
      scale: scale,
      reduce: false,
      bold: false,
      index: index,
    );
    final engine = DraftGenerator(
      catalog: catalog,
      source: MediaKind.jpeg,
      writable: writable ?? metadataFields.map((f) => f.key).toSet(),
      present: {...values.keys, ...manual, ...remove},
      manual: manual,
      canRemove: true,
      hasTrack: false,
    );
    final draft = GeneratedEdit(
      camera,
      MetadataPatch(values: values, removals: remove),
      settings,
      {},
    );
    await t.pumpWidget(
      RepaintBoundary(
        key: key,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: index == 1 ? AppTheme.darkTheme() : AppTheme.lightTheme(),
          builder: (context, child) => twentyFour == null
              ? child!
              : MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(alwaysUse24HourFormat: twentyFour),
                  child: child!,
                ),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () async {
                    result = await Navigator.of(context).push<GeneratedEdit>(
                      MaterialPageRoute(
                        builder: (_) => GenerationScreen(
                          engine: engine,
                          draft: draft,
                          last: last,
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
      ),
    );
    await t.tap(find.text('Open'));
    await t.pumpAndSettle();
  }

  Future<void> snap(WidgetTester t, String name) async {
    if (render) {
      await frame(t, key, name, folder: 'roll');
    }
    expect(t.takeException(), isNull);
  }

  Future<void> reach(WidgetTester t, Finder target) async {
    await Scrollable.ensureVisible(t.element(target), alignment: .42);
    await t.pumpAndSettle();
    expect(target.hitTestable(), findsOneWidget);
  }

  Future<void> visit(WidgetTester t, String label) async {
    final target = find.text(label);
    await reach(t, target);
    await t.tap(target);
    await t.pumpAndSettle();
  }

  Future<void> fill(WidgetTester t, String field, String value) async {
    final target = find.byKey(Key('generation-$field'));
    await reach(t, target);
    await t.enterText(target, value);
    await t.pumpAndSettle();
  }

  void scenario(String name, Future<void> Function(WidgetTester) run) =>
      testWidgets(
        name,
        run,
        variant: TargetPlatformVariant.only(TargetPlatform.iOS),
      );
  for (final (field, value, toggle) in [
    ('low', '', 'Randomize ISO and shutter'),
    ('days', '5000000', 'Randomize dates'),
    ('software', 'Q' * 90, 'Use software choices'),
  ]) {
    scenario(
      'Switching off $field ignores invalid controls that are no longer visible',
      (t) async {
        await start(t);
        if (field == 'software') {
          await visit(t, 'Advanced');
        }
        await fill(t, field, value);
        await visit(t, toggle);
        expect(find.byKey(Key('generation-$field')), findsNothing);
        await press(t, 'rollAll');
        await snap(t, 'disabled-$field');
        await press(t, 'useGenerator');
        expect(result, isNotNull);
        expect(result!.settings.validate(), isNull);
        final affected = {
          'days': 'dateTimeOriginal',
          'low': 'iso',
          'software': 'software',
        }[field]!;
        expect(result!.values.values.containsKey(affected), isFalse);
        expect(
          result!.settings.toMap(),
          containsPair(switch (field) {
            'low' => 'randomizeExposure',
            'days' => 'randomizeDates',
            _ => 'randomizeSoftware',
          }, false),
        );
      },
    );
  }
  scenario('Manual keep and remove stay distinct in the generator', (t) async {
    await start(t, manual: {'iso', 'software'}, remove: {'software'}, index: 3);
    await snap(t, 'manual');
    expect(find.text('Manual · Manual'), findsNothing);
    expect(find.text('Keep original · Manual'), findsOneWidget);
    expect(find.text('Remove · Manual'), findsOneWidget);
    expect(find.byKey(const Key('lock-iso')), findsNothing);
    await press(t, 'rollAll');
    await press(t, 'useGenerator');
    expect(result!.values.removals, contains('software'));
    expect(result!.values.values.containsKey('iso'), isFalse);
  });
  scenario(
    'Location text using decimal comma, zero radius, manual priority, and no retained pin on reuse',
    (t) async {
      await start(
        t,
        last: const RandomizationSettings(isoMin: 445, isoMax: 445),
      );
      await visit(t, 'Advanced');
      await fill(t, 'lat', '-15,5');
      await fill(t, 'lon', '177,25');
      await fill(t, 'radius', '0');
      await fill(t, 'alt', '-90');
      await fill(t, 'bearing', '359,9');
      await snap(t, 'location-form');
      await press(t, 'rollAll');
      expect(find.text('-15.50000, 177.25000'), findsOneWidget);
      await press(t, 'lock-latitude');
      await snap(t, 'location-preview');
      await t.tap(find.byTooltip('Configurations'));
      await t.pumpAndSettle();
      await t.tap(find.text('Reuse settings without location'));
      await t.pumpAndSettle();
      await press(t, 'useGenerator');
      expect(result!.values.values['iso'], 445);
      expect(
        result!.values.values.keys.where(linkedLocationFields.contains),
        isEmpty,
      );
      expect(result!.locked, isEmpty);
    },
  );
  scenario(
    'Switching a saved lens search from deep scroll starts on first match',
    (t) async {
      await start(t, index: 3);
      await visit(t, 'Advanced');
      await visit(t, 'Choose lenses');
      final list = find.byType(ListView).last;
      await t.drag(list, const Offset(0, -1800));
      await t.pumpAndSettle();
      final scroll = t.state<ScrollableState>(
        find.descendant(of: list, matching: find.byType(Scrollable)).first,
      );
      expect(scroll.position.pixels, greaterThan(300));
      await t.enterText(find.byType(TextField).first, 'iPhone');
      await t.pumpAndSettle();
      await snap(t, 'lens-filter');
      expect(scroll.position.pixels, 0);
      await t.enterText(find.byType(TextField).first, 'No such model');
      await t.pumpAndSettle();
      await snap(t, 'lens-empty');
      expect(find.textContaining('No matching'), findsOneWidget);
      await t.enterText(find.byType(TextField).first, '15 Pro Max');
      await t.pumpAndSettle();
      await t.tap(find.byType(CheckboxListTile).first);
      await t.pumpAndSettle();
      await snap(t, 'selected');
      await t.tap(find.text('Use 1 selected'));
      await t.pumpAndSettle();
      await press(t, 'useGenerator');
      expect(result!.values.values['model'], 'iPhone 15 Pro Max');
      expect(result!.settings.sampling.lenses, hasLength(1));
    },
  );
  scenario(
    'Locked ISO and manually corrected fields survive reset of locked and unlocked rolls',
    (t) async {
      await start(
        t,
        values: {'iso': 221, 'software': 'Manual'},
        manual: {'software'},
      );
      await press(t, 'lock-iso');
      await fill(t, 'low', '250');
      await fill(t, 'high', '250');
      await fill(t, 'shutter', '1/60');
      await press(t, 'rollAll');
      await press(t, 'roll-exposureTime');
      await snap(t, 'locked');
      expect(find.text('221'), findsOneWidget);
      expect(find.text('1/60 s'), findsOneWidget);
      await press(t, 'lock-iso');
      await press(t, 'roll-iso');
      await press(t, 'useGenerator');
      expect(result!.values.values['iso'], 250);
      expect(result!.values.values['software'], 'Manual');
    },
  );
  scenario(
    'A search with no lenses shows feedback and Clear resets the selection',
    (t) async {
      await start(t, index: 3);
      await visit(t, 'Advanced');
      await visit(t, 'Choose lenses');
      await t.tap(find.byType(CheckboxListTile).first);
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField).first, 'No such model');
      await t.pumpAndSettle();
      await snap(t, 'lens-no-matches');
      expect(find.textContaining('No matching'), findsOneWidget);
      expect(find.text('Use 1 selected'), findsOneWidget);
      await t.tap(find.text('Clear'));
      await t.pumpAndSettle();
      await t.tap(find.text('Use current lens'));
      await t.pumpAndSettle();
      await press(t, 'useGenerator');
      expect(result!.settings.sampling.lenses, isEmpty);
    },
  );
  scenario(
    'Supported exact fractions survive opening and editing a different range',
    (t) async {
      await start(
        t,
        settings: const RandomizationSettings(shutters: [1 / 49]),
        values: {'exposureTime': 1 / 49},
      );
      await snap(t, 'fraction');
      expect(find.text('1/49 s'), findsOneWidget);
      expect(find.text('1/49'), findsOneWidget);
      await fill(t, 'low', '200');
      await press(t, 'useGenerator');
      expect(result!.values.values['exposureTime'], 1 / 49);
    },
  );
  scenario(
    'Extreme text and erroneous shutter still leave the use button and a visible input area',
    (t) async {
      await start(t, index: 0, scale: 2);
      await fill(t, 'shutter', '/XY');
      await press(t, 'useGenerator');
      await snap(t, 'shutter-problem');
      expect(find.textContaining('shutter', findRichText: true), findsWidgets);
      final control = find.byKey(const Key('useGenerator'));
      expect(t.getBottomLeft(control).dy, lessThanOrEqualTo(displays.first.$2));
      expect(
        t.getSize(find.byType(SingleChildScrollView).last).height,
        greaterThan(104),
      );
      expect(result, isNull);
    },
  );
  scenario('Disable dates after editing a clock range in reverse', (t) async {
    final day = DateTime(2025, 1, 3);
    final window = CaptureWindow(day, day, firstMinute: 60, lastMinute: 61);
    await start(
      t,
      settings: RandomizationSettings(
        sampling: SamplingOptions(window: window),
      ),
    );
    await visit(t, 'From');
    Navigator.of(t.element(find.byType(TimePickerDialog)))
        .pop(const TimeOfDay(hour: 3, minute: 0));
    await t.pumpAndSettle();
    await press(t, 'useGenerator');
    expect(result, isNull);
    expect(find.textContaining('end time'), findsOneWidget);
    await visit(t, 'Randomize dates');
    await press(t, 'rollAll');
    await snap(t, 'ignored-window');
    await press(t, 'useGenerator');
    expect(result, isNotNull);
    expect(result!.settings.sampling.window!.toMap(), window.toMap());
    expect(
      result!.values.values.keys.where(linkedDateFields.contains),
      isEmpty,
    );
  });
  scenario('Manual altitude prevents a misleading regenerate location button', (
    t,
  ) async {
    await start(
      t,
      settings: const RandomizationSettings(
        latitude: 1,
        longitude: 2,
        altitude: 1,
      ),
      values: {'latitude': 1.0, 'longitude': 2.0, 'altitude': 3.0},
      manual: {'altitude'},
    );
    await snap(t, 'altitude-manual');
    expect(find.byKey(const Key('roll-latitude')), findsNothing);
    expect(find.text('1.00000, 2.00000 · Manual'), findsOneWidget);
    await press(t, 'rollAll');
    await press(t, 'useGenerator');
    expect(result!.values.values, containsPair('altitude', 3));
    expect(result!.values.values, containsPair('latitude', 1));
  });
  scenario('Hidden Advanced issue returns to visible area controls to repair', (
    t,
  ) async {
    await start(t);
    await visit(t, 'Advanced');
    await fill(t, 'lat', '88');
    await visit(t, 'Simple');
    await press(t, 'useGenerator');
    expect(result, isNull);
    await snap(t, 'lat-advanced');
    expect(find.byKey(const Key('generation-lat')), findsOneWidget);
    await fill(t, 'lon', '-3');
    await press(t, 'useGenerator');
    expect(result!.settings.longitude, -3);
  });
  scenario(
    'Date range calendar and clock cancel without losing the active window',
    (t) async {
      final day = DateTime(2024, 2, 29);
      final window = CaptureWindow(day, day, firstMinute: 60, lastMinute: 61);
      await start(
        t,
        settings: RandomizationSettings(
          sampling: SamplingOptions(window: window),
        ),
      );
      await visit(t, 'Date range');
      await snap(t, 'calendar');
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      await visit(t, 'From');
      await snap(t, 'time');
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      await press(t, 'rollAll');
      await press(t, 'useGenerator');
      expect(result!.settings.sampling.window!.toMap(), window.toMap());
      expect(
        result!.values.values['dateTimeOriginal'].toString(),
        startsWith('2024:02:29 01:0'),
      );
    },
  );
  scenario('24-hour entry accepts the last minute of the day', (t) async {
    final day = DateTime(2024, 2, 29);
    await start(
      t,
      index: 1,
      scale: 1.6,
      twentyFour: true,
      settings: RandomizationSettings(
        sampling: SamplingOptions(
          window: CaptureWindow(day, day, firstMinute: 1438),
        ),
      ),
    );
    await visit(t, 'From');
    final context = t.element(find.byType(TimePickerDialog));
    expect(MediaQuery.alwaysUse24HourFormatOf(context), isTrue);
    final loc = MaterialLocalizations.of(context);
    await t.tap(find.byTooltip(loc.inputTimeModeButtonLabel));
    await t.pumpAndSettle();
    expect(find.text(loc.postMeridiemAbbreviation), findsNothing);
    final inputs = find.descendant(
      of: find.byType(TimePickerDialog),
      matching: find.byType(EditableText),
    );
    await t.enterText(inputs.first, '23');
    await t.enterText(inputs.last, '59');
    await t.pumpAndSettle();
    await snap(t, 'twenty-four-hour');
    await t.tap(find.text(loc.okButtonLabel));
    await t.pumpAndSettle();
    await press(t, 'useGenerator');
    expect(
      result!.values.values['dateTimeOriginal'],
      startsWith('2024:02:29 23:59:'),
    );
  });
  for (final index in [0, 1, 3, 8]) {
    scenario('Cross-year range entry stays legible at double scale $index', (
      t,
    ) async {
      final window = CaptureWindow(
        DateTime(2023, 11, 29),
        DateTime(2025, 12, 31),
      );
      await start(
        t,
        index: index,
        scale: 2,
        settings: RandomizationSettings(
          sampling: SamplingOptions(window: window),
        ),
      );
      await visit(t, 'Date range');
      await snap(t, 'two-years-$index');
      void expectReadableDates() {
        final dates = find.descendant(
          of: find.byType(DateRangePickerDialog),
          matching: find.byType(RichText),
        );
        final rendered = <String>[];
        for (final text in t.widgetList<RichText>(dates)) {
          final label = text.text.toPlainText(includeSemanticsLabels: false);
          if (!label.contains('/202')) continue;
          rendered.add(label);
          expect(
            t
                .renderObject<RenderParagraph>(find.byWidget(text))
                .didExceedMaxLines,
            isFalse,
            reason: label,
          );
        }
        expect(rendered.join(' '), contains('11/29/2023'));
        expect(rendered.join(' '), contains('12/31/2025'));
      }

      expectReadableDates();
      final loc = MaterialLocalizations.of(
        t.element(find.byType(DateRangePickerDialog)),
      );
      await t.tap(find.byTooltip(loc.inputDateModeButtonLabel));
      await t.pumpAndSettle();
      await snap(t, 'two-years-input-$index');
      final inputs = find.descendant(
        of: find.byType(DateRangePickerDialog),
        matching: find.byType(EditableText),
      );
      expect(inputs, findsNWidgets(2));
      for (final entry in t.stateList<EditableTextState>(inputs)) {
        expect(entry.renderEditable.offset is ScrollPosition, isTrue);
        expect(
          (entry.renderEditable.offset as ScrollPosition).maxScrollExtent,
          lessThanOrEqualTo(1.0),
          reason: entry.widget.controller.text,
        );
      }
      expectReadableDates();
      expect(find.text(loc.okButtonLabel).hitTestable(), findsOneWidget);
      await t.tap(find.text(loc.okButtonLabel));
      await t.pumpAndSettle();
      await visit(t, 'Until');
      await t.tap(find.byTooltip(loc.inputTimeModeButtonLabel));
      await t.pumpAndSettle();
      await snap(t, 'two-years-clock-$index');
      expect(find.text(loc.okButtonLabel).hitTestable(), findsOneWidget);
      await t.tap(find.text(loc.okButtonLabel));
      await t.pumpAndSettle();
      await press(t, 'useGenerator');
      expect(result!.settings.sampling.window!.toMap(), window.toMap());
    });
  }
  for (final index in [0, 3]) {
    for (final twentyFour in [false, true]) {
      final mode = twentyFour ? '24h' : '12h';
      final capture = twentyFour ? '$index-24' : '$index';
      scenario(
        'Calendar selection and both clock edits really constrain the generated time $index $mode',
        (t) async {
          final day = DateTime(2024, 2, 29);
          final window = CaptureWindow(
            day,
            day,
            firstMinute: 65,
            lastMinute: 73,
          );
          await start(
            t,
            index: index,
            twentyFour: twentyFour,
            settings: RandomizationSettings(
              sampling: SamplingOptions(window: window),
            ),
          );
          await visit(t, 'Date range');
          await snap(t, 'range-entry-$capture');
          final loc = MaterialLocalizations.of(
            t.element(find.byType(DateRangePickerDialog)),
          );
          final entry = find.byTooltip(loc.inputDateModeButtonLabel);
          await t.tap(entry);
          await t.pumpAndSettle();
          final type = find.descendant(
            of: find.byType(DateRangePickerDialog),
            matching: find.byType(EditableText),
          );
          expect(type, findsNWidgets(2));
          await t.enterText(type.first, '03/01/2024');
          await t.enterText(type.last, '03/01/2024');
          await t.pumpAndSettle();
          await snap(t, 'range-manual-$capture');
          final heading = find.descendant(
            of: find.byType(DateRangePickerDialog),
            matching: find.textContaining(' – ', findRichText: true),
          );
          expect(
            t
                .renderObject<RenderParagraph>(
                  find
                      .descendant(
                        of: heading.first,
                        matching: find.byType(RichText),
                        matchRoot: true,
                      )
                      .first,
                )
                .didExceedMaxLines,
            isFalse,
          );
          await t.tap(find.text(loc.okButtonLabel));
          await t.pumpAndSettle();
          expect(find.byType(DateRangePickerDialog), findsNothing);
          for (final part in ['From', 'Until']) {
            await visit(t, part);
            final labels = MaterialLocalizations.of(
              t.element(find.byType(TimePickerDialog)),
            );
            await t.tap(find.byTooltip(labels.inputTimeModeButtonLabel));
            await t.pumpAndSettle();
            final type = find.descendant(
              of: find.byType(TimePickerDialog),
              matching: find.byType(EditableText),
            );
            expect(type, findsNWidgets(2));
            await t.enterText(type.first, twentyFour ? '21' : '09');
            await t.enterText(type.last, '15');
            await t.pumpAndSettle();
            await snap(t, 'range-$part-$capture');
            expect(
              find.text(labels.okButtonLabel).hitTestable(),
              findsOneWidget,
            );
            if (twentyFour) {
              expect(find.text(labels.postMeridiemAbbreviation), findsNothing);
              expect(find.text(labels.anteMeridiemAbbreviation), findsNothing);
            } else {
              expect(
                find.text(labels.postMeridiemAbbreviation).hitTestable(),
                findsOneWidget,
              );
              await t.tap(find.text(labels.postMeridiemAbbreviation));
              await t.pumpAndSettle();
              await t.tap(find.text(labels.anteMeridiemAbbreviation));
              await t.pumpAndSettle();
            }
            await t.tap(find.text(labels.okButtonLabel));
            await t.pumpAndSettle();
            expect(find.byType(TimePickerDialog), findsNothing);
            if (part == 'From') {
              await press(t, 'useGenerator');
              expect(result, isNull);
              await snap(t, 'range-order-$capture');
              expect(
                find.textContaining('Choose an end time at or after'),
                findsOneWidget,
              );
            }
          }
          await press(t, 'rollAll');
          await snap(t, 'range-set-$capture');
          await press(t, 'useGenerator');
          expect(
            result!.settings.sampling.window!.firstMinute,
            twentyFour ? 1275 : 555,
          );
          expect(
            result!.settings.sampling.window!.lastMinute,
            twentyFour ? 1275 : 555,
          );
          expect(
            result!.values.values['dateTimeOriginal'],
            startsWith(twentyFour ? '2024:03:01 21:15:' : '2024:03:01 09:15:'),
          );
        },
      );
    }
    scenario(
      'Single lens count, optional location and custom software, back to relative days $index',
      (t) async {
        final day = DateTime(2024, 2, 29);
        await start(
          t,
          index: index,
          settings: RandomizationSettings(
            sampling: SamplingOptions(
              lenses: ['apple-iphone-15-pro-max/main'],
              window: CaptureWindow(day, day),
            ),
          ),
        );
        await visit(t, 'Use past days');
        await fill(t, 'days', '1');
        await visit(t, 'Advanced');
        await visit(t, 'Choose lenses');
        await t.enterText(find.byType(TextField).first, '15 Pro Max');
        await t.pumpAndSettle();
        final main = find.byType(CheckboxListTile).first;
        expect(t.widget<CheckboxListTile>(main).value, isTrue);
        await t.tap(main);
        await t.pumpAndSettle();
        expect(t.widget<CheckboxListTile>(main).value, isFalse);
        await t.tap(main);
        await t.pumpAndSettle();
        await t.tap(find.text('Use 1 selected'));
        await t.pumpAndSettle();
        await reach(t, find.text('Choose lenses'));
        await snap(t, 'single-$index');
        expect(find.text('1 choice'), findsOneWidget);
        await fill(t, 'lat', '--');
        await visit(t, 'Simple');
        await press(t, 'useGenerator');
        expect(
          find.byKey(const Key('generation-lat')).hitTestable(),
          findsOneWidget,
        );
        await snap(t, 'coordinate-$index');
        await fill(t, 'lat', '');
        await fill(t, 'software', 'A' * 71);
        await visit(t, 'Simple');
        await press(t, 'useGenerator');
        await snap(t, 'software-$index');
        expect(
          find.byKey(const Key('generation-software')).hitTestable(),
          findsOneWidget,
        );
        await fill(t, 'software', ' Field test  , Lab, , ');
        await press(t, 'useGenerator');
        expect(result!.settings.sampling.software, ['Field test', 'Lab']);
        expect(result!.values.values['software'], anyOf('Field test', 'Lab'));
        expect(result!.settings.sampling.window, isNull);
        expect(result!.settings.pastDays, 1);
      },
    );
  }
  scenario(
    'Invalid visible ISO range stays editable and can be corrected in place at large type',
    (t) async {
      await start(t, scale: 1.6);
      await fill(t, 'low', '65000');
      await press(t, 'useGenerator');
      expect(result, isNull);
      await snap(t, 'iso-error');
      expect(find.textContaining('Check the ISO'), findsOneWidget);
      await fill(t, 'low', '500');
      await press(t, 'useGenerator');
      expect(result!.values.values['iso'], inInclusiveRange(500, 1000));
    },
  );
}
