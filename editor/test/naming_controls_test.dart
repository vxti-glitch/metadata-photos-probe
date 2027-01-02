// Dart · naming_controls_test.dart · Flutter · changing filename patterns safely
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/components/controls.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/workspace/filenames.dart';
import 'package:metadata_editor/workspace/naming_screen.dart';

import 'fake_media_bridge.dart';
import 'qa/filename_layout.dart';
import 'qa/matrix.dart' show frame, configure, displays;
import 'qa/visual_windows.dart' show prepareEditorAssets;
import 'workspace_recovery_test.dart' as lab;

class _Copies extends FakeMediaBridge implements NamedCopies {
  int changed = 0;
  bool failOnce = false;
  @override
  Future<Map<String, String>> reserveFilenames(
    Map<String, String> stems,
  ) async {
    changed++;
    if (failOnce && changed == 1) {
      throw const FormatException('Couldn’t reserve the filenames.');
    }
    return {for (final row in stems.entries) row.key: '${row.value}.HEIC'};
  }
}

class _Lab {
  _Lab(this.t, this.index);
  final WidgetTester t;
  final int index;
  final bridge = _Copies();
  final key = GlobalKey();
  late final EditorController controller;
  ReservedNames? selected;
  NameOptions? saved;
  final button = find.byKey(const Key('saveNames'));
  bool get enabled => t.widget<MainAction>(button).onPressed != null;
  Finder entry(String label) => find.byWidgetPredicate(
    (w) => w is TextField && w.decoration?.labelText == label,
  );
  Future<void> populate(
    NamingStyle style, {
    int count = 1,
    Map<String, String> current = const {},
    bool defaults = false,
  }) async {
    configure(
      t,
      displays[index],
      dark: index != 4,
      scale: index == 0 ? 1.8 : 1,
      reduce: true,
      bold: index == 0,
      index: index,
    );
    bridge.sessions = List.generate(count, (i) => lab.source(i + 1));
    controller = EditorController(bridge);
    addTearDown(controller.dispose);
    await controller.initialize();
    await t.pumpWidget(
      RepaintBoundary(
        key: key,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.lightTheme(),
          darkTheme: AppTheme.darkTheme(),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  final screen = NamingScreen(
                    controller: controller,
                    initial: NameOptions(style: style),
                    sources: controller.sessions,
                    current: current,
                    setDefault: defaults,
                  );
                  if (defaults) {
                    saved = await Navigator.push<NameOptions>(
                      context,
                      MaterialPageRoute(builder: (_) => screen),
                    );
                  } else {
                    selected = await Navigator.push<ReservedNames>(
                      context,
                      MaterialPageRoute(builder: (_) => screen),
                    );
                  }
                },
                child: const Text('Go'),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('Go'));
    await t.pumpAndSettle();
  }

  Future<void> snap(String state) async {
    if (Platform.isWindows &&
        Platform.environment.containsKey('EDITOR_QA_OUTPUT')) {
      await frame(t, key, '$index-$state', folder: 'names');
    }
  }

  Future<void> change(String label, String value) async {
    final f = entry(label);
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.enterText(f, value);
    await t.pumpAndSettle();
  }

  Future<void> switchTo(NamingStyle style) async {
    final f = find.byKey(const Key('nameStyle'));
    await t.ensureVisible(f);
    await t.pumpAndSettle();
    await t.tap(f);
    await t.pumpAndSettle();
    final choice = find.text(style.label).last;
    await t.ensureVisible(choice);
    await t.pumpAndSettle();
    await t.tap(choice);
    await t.pumpAndSettle();
  }

  Future<void> use() async {
    await t.tap(button);
    await t.pumpAndSettle();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  testWidgets('Minimum digits pads each new counter without reusing a name', (
    t,
  ) async {
    final l = _Lab(t, 3);
    await l.populate(NamingStyle.counter, count: 100);
    final width = find.byType(DropdownButton<int>);
    await t.ensureVisible(width);
    await t.pumpAndSettle();
    await t.tap(width);
    await t.pumpAndSettle();
    final choice = find.text('9').last;
    await t.ensureVisible(choice);
    await t.pumpAndSettle();
    await t.tap(choice);
    await t.pumpAndSettle();
    await l.use();
    final names = l.selected!.names;
    expect(names.values.toSet(), hasLength(100));
    expect(names[lab.idFor(1)], '000000001.HEIC');
    expect(names[lab.idFor(100)], '000000100.HEIC');
    expect(t.takeException(), isNull);
  });
  for (final target in [
    NamingStyle.camera,
    NamingStyle.digits,
    NamingStyle.original,
    NamingStyle.timestamp,
  ]) {
    testWidgets('an empty number cannot block switching to ${target.name}', (
      t,
    ) async {
      final l = _Lab(t, 4);
      await l.populate(NamingStyle.counter);
      await l.change('Starting number', '');
      expect(l.enabled, isFalse);
      await l.switchTo(target);
      await l.snap('number-${target.name}');
      expect(l.enabled, isTrue);
      await l.use();
      expect(l.selected?.options.style, target);
      expect(l.selected!.options.start, 1);
    });
  }
  for (final input in ['', 'A' * 161, '{invalid}']) {
    testWidgets(
      'unused template of length ${input.length} does not poison defaults',
      (t) async {
        final l = _Lab(t, 1);
        await l.populate(NamingStyle.custom, defaults: true);
        await l.change('Template', input);
        expect(l.enabled, isFalse);
        await l.switchTo(NamingStyle.date);
        await l.snap('template-${input.length}');
        expect(l.enabled, isTrue);
        await l.use();
        expect(l.saved?.style, NamingStyle.date);
        expect(l.saved?.template, const NameOptions().template);
        expect(l.bridge.changed, 0);
      },
    );
  }
  for (final field in ['Prefix', 'Suffix']) {
    testWidgets('Long $field identifies the right field without a template', (
      t,
    ) async {
      final l = _Lab(t, 4);
      await l.populate(NamingStyle.camera);
      await l.change(field, 'X' * 49);
      await l.snap('long-$field');
      expect(l.enabled, isFalse);
      expect(find.text('$field limit is 48 characters.'), findsOneWidget);
      expect(find.text('Preview'), findsNothing);
      await l.change(field, 'X' * 48);
      expect(find.text('Preview'), findsOneWidget);
      expect(l.enabled, isTrue);
    });
  }
  testWidgets('partial input survives a round trip while changing styles', (
    t,
  ) async {
    final l = _Lab(t, 4);
    await l.populate(NamingStyle.custom);
    await l.change('Starting number', '');
    await l.change('Template', 'A_{counter}');
    await l.switchTo(NamingStyle.camera);
    expect(l.enabled, isTrue);
    await l.switchTo(NamingStyle.custom);
    expect(
      t.widget<TextField>(l.entry('Starting number')).controller!.text,
      '',
    );
    expect(l.enabled, isFalse);
    await l.change('Starting number', '020');
    await l.use();
    expect(l.selected?.names.values.single, 'A_0020.HEIC');
  });
  testWidgets(
    'do not reinterpret pasted hexadecimal or signed input as a counter',
    (t) async {
      final l = _Lab(t, 1);
      await l.populate(NamingStyle.counter);
      for (final raw in ['0x2c', '+5', '-0', '1.2', '-1', '1000000000']) {
        await l.change('Starting number', raw);
        expect(l.enabled, isFalse, reason: raw);
      }
      await l.change('Starting number', '099');
      expect(l.enabled, isTrue);
    },
  );
  for (final current in [
    <String, String>{},
    {lab.idFor(2): 'Other.HEIC'},
  ]) {
    testWidgets(
      'unreserved preview with ${current.length} stale names commits on the first tap',
      (t) async {
        final l = _Lab(t, 4);
        await l.populate(NamingStyle.counter, current: current);
        await l.snap('unclaimed-${current.length}');
        await l.use();
        expect(l.selected?.names, {lab.idFor(1): '0001.HEIC'});
        expect(l.bridge.changed, 1);
      },
    );
  }
  testWidgets('unchanged matching names close without a second reservation', (
    t,
  ) async {
    final current = {lab.idFor(1): 'Still.HEIC'};
    final l = _Lab(t, 1);
    await l.populate(NamingStyle.original, current: current);
    expect(find.text('Still.HEIC'), findsOneWidget);
    await l.use();
    expect(l.selected, isNull);
    expect(l.bridge.changed, 0);
  });
  for (final index in [0, 1, 4, 10]) {
    testWidgets(
      'invalid counter shows a visible reason at display $index with keyboard',
      (t) async {
        final l = _Lab(t, index);
        await l.populate(NamingStyle.custom);
        final (w, h, d, _, _) = displays[index];
        final bottom = (w > h ? 160 : 260).toDouble();
        t.view.viewInsets = FakeViewPadding(bottom: bottom * d);
        await t.pumpAndSettle();
        await l.change('Starting number', '');
        await l.snap('typing');
        if (l.button.evaluate().isNotEmpty) expect(l.enabled, isFalse);
        final reason = find.byWidgetPredicate(
          (w) => w is Text && (w.data?.contains('999999999') ?? false),
        );
        expect(reason, findsOneWidget);
        expect(t.getBottomRight(reason).dy, lessThanOrEqualTo(h - bottom));
        expect(t.getTopLeft(reason).dy, greaterThanOrEqualTo(0));
        await l.change('Starting number', '4');
        await l.snap('valid');
        expect(find.byTooltip('Dismiss keyboard'), findsOneWidget);
        await t.tap(find.byTooltip('Dismiss keyboard'));
        t.view.resetViewInsets();
        await t.pumpAndSettle();
        expect(t.testTextInput.isVisible, isFalse);
        expect(l.enabled, isTrue);
      },
    );
  }
  testWidgets(
    'a reservation failure is visible above the action and retries once',
    (t) async {
      final l = _Lab(t, 1);
      await l.populate(NamingStyle.custom);
      l.bridge.failOnce = true;
      await l.change('Prefix', 'Test_');
      await l.use();
      await l.snap('retry');
      expect(l.selected, isNull);
      final reason = find.text(l.controller.error!);
      expect(reason, findsOneWidget);
      expect(
        t.getBottomRight(reason).dy,
        lessThanOrEqualTo(t.getTopLeft(l.button).dy),
      );
      await l.use();
      expect(l.selected?.names.length, 1);
      expect(l.bridge.changed, 2);
    },
  );
  testWidgets(
    'template chips replace selection and produce 100 distinct assigned copies',
    (t) async {
      final l = _Lab(t, 8);
      await l.populate(NamingStyle.custom, count: 100);
      await l.change('Template', 'ABC_replace');
      final c = t.widget<TextField>(l.entry('Template')).controller!;
      c.selection = const TextSelection(baseOffset: 11, extentOffset: 4);
      final f = find.text('{counter}');
      await t.ensureVisible(f);
      await t.pumpAndSettle();
      await t.tap(f);
      await t.pumpAndSettle();
      await l.snap('insert');
      expect(c.text, 'ABC_{counter}');
      expect(c.selection.baseOffset, 13);
      await l.use();
      expect(l.selected?.names.length, 100);
      expect(l.selected!.names.values.toSet().length, 100);
      expect(l.selected!.names.values.last, 'ABC_0100.HEIC');
    },
  );

  for (final index in [0, 9, 11]) {
    testWidgets('names remain readable at large sizes and on rotation $index', (
      t,
    ) async {
      final l = _Lab(t, index);
      await l.populate(NamingStyle.custom);
      t.platformDispatcher.textScaleFactorTestValue = 2.2;
      await t.pumpAndSettle();
      await l.snap('custom');
      final label = find.text(NamingStyle.custom.label);
      final field = l.entry('Template');
      expect(
        t.getBottomLeft(label).dy,
        lessThanOrEqualTo(t.getTopLeft(field).dy),
      );
      final labelBox = t.renderObject<RenderBox>(label);
      expect(
        labelBox.getMaxIntrinsicHeight(labelBox.size.width),
        lessThanOrEqualTo(labelBox.size.height + 0.1),
      );

      await l.change('Template', '../unsafe');
      await l.snap('invalid');
      expect(l.enabled, isFalse);
      t.view.viewInsets = FakeViewPadding(
        bottom: (index == 0 ? 301 : 205) * displays[index].$3.toDouble(),
      );
      await t.pumpAndSettle();
      await l.snap('narrow');
      final reason = find.text('Remove slashes.');
      expect(reason, findsOneWidget);
      final view = displays[index];
      final safeBottom = view.$2 - (index == 0 ? 301 : 205);
      expect(t.getBottomLeft(reason).dy, lessThanOrEqualTo(safeBottom));
      expect(
        t.getTopLeft(reason).dy,
        greaterThanOrEqualTo(t.getBottomLeft(find.byType(ListView)).dy),
      );
      expect(t.getSize(find.byType(ListView)).height, greaterThanOrEqualTo(50));
      expect(find.byTooltip('Dismiss keyboard').hitTestable(), findsOneWidget);
      expect(find.byType(ListView).hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }
  testWidgets('template offers regenerate only for variable values', (t) async {
    final l = _Lab(t, 1);
    await l.populate(NamingStyle.custom);
    final generate = find.text('Generate again');
    await l.change('Template', 'Archive_{counter}');
    await t.drag(find.byType(ListView), const Offset(0, -200));
    await t.pumpAndSettle();
    await l.snap('fixed');
    expect(generate, findsNothing);
    for (final token in ['{number}', '{time}', '{timestamp}']) {
      await l.change('Template', token);
      expect(generate, findsOneWidget);
      await t.ensureVisible(generate);
      await t.pumpAndSettle();
      await t.tap(generate);
      await t.pumpAndSettle();
      expect(l.enabled, isTrue);
    }
  });
  for (final (issue, value, remedy) in [
    ('braces', 'Test_{counter', 'Match the braces.'),
    ('symbol', 'Oops:2026', 'Remove invalid symbols.'),
    ('unsupported', '{unknown}', 'Choose a listed field.'),
    ('length', 'A' * 137, 'Shorten the name.'),
    ('period', 'Sunset.', 'Remove the last dot.'),
    ('reserved', 'COM1', 'That name is reserved.'),
    ('start', ' Archive', 'Trim outside spaces.'),
    ('end', 'Archive ', 'Trim outside spaces.'),
    ('period-first', '.private', 'Remove the first dot.'),
    ('empty', '{prefix}', 'Enter a name.'),
    ('prefix', 'a' * 49, 'Prefix limit is 48 characters.'),
    ('suffix', 'b' * 49, 'Suffix limit is 48 characters.'),
    ('template', 'a' * 161, 'Template limit is 160 characters.'),
    ('duplicate', 'a${'\u0301' * 67}', 'Shorten the name.'),
  ]) {
    testWidgets('Name problem fits above a compact keyboard for $issue', (
      t,
    ) async {
      final l = _Lab(t, 9);
      await l.populate(NamingStyle.custom, count: issue == 'duplicate' ? 2 : 1);
      t.platformDispatcher.textScaleFactorTestValue = 2.2;
      await t.pumpAndSettle();
      await l.change(switch (issue) {
        'prefix' => 'Prefix',
        'suffix' => 'Suffix',
        _ => 'Template',
      }, value);
      expect(l.enabled, isFalse);
      const bottom = 205;
      t.view.viewInsets = FakeViewPadding(
        bottom: bottom * displays[9].$3.toDouble(),
      );
      await t.pumpAndSettle();
      await l.snap('alert-$issue');
      final tip = find.descendant(
        of: find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.liveRegion == true,
        ),
        matching: find.byType(Text),
      );
      expect(tip, findsOneWidget);
      final text = t.widget<Text>(tip);
      expect(text.data, remedy);
      final detail = switch (issue) {
        'braces' => 'Close each field with a matching brace.',
        'duplicate' => 'Use a shorter name to leave room for numbered copies.',
        'symbol' => 'Use letters, numbers, spaces, periods, dashes, parentheses or underscores.',
        _ => remedy,
      };
      expect(text.semanticsLabel ?? text.data, detail);
      expect(
        t.getBottomLeft(tip).dy,
        lessThanOrEqualTo(displays[9].$2 - bottom),
      );
      expect(
        t.getTopLeft(tip).dy,
        greaterThanOrEqualTo(t.getBottomLeft(find.byType(ListView)).dy),
      );
      expect(find.byTooltip('Dismiss keyboard').hitTestable(), findsOneWidget);
      await t.tap(find.byTooltip('Dismiss keyboard'));
      t.view.resetViewInsets();
      await t.pumpAndSettle();
      expect(find.text(detail), findsOneWidget);
      expect(l.enabled, isFalse);
      expect(l.bridge.changed, 0);
    });
  }
  testWidgets('Keep the file type visible in a proposed filename', (t) async {
    final l = _Lab(t, 0);
    await l.populate(NamingStyle.custom);
    t.platformDispatcher.textScaleFactorTestValue = 2.2;
    await t.pumpAndSettle();
    await l.change('Template', 'Match_0192');
    await t.scrollUntilVisible(
      find.text('Match_0192.HEIC'),
      220,
      scrollable: find.byType(Scrollable).first,
    );
    await t.pumpAndSettle();
    await l.snap('filename-preview');
    checkExtension(t, 'Match_0192.HEIC');
    checkExtension(t, 'controlled.heic');
    expect(l.bridge.changed, 0);
  });
}
