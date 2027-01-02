// Dart · help_lookup_test.dart · Flutter · codes, read-only help and clipboard boundaries
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/settings_screen.dart';
import 'package:metadata_editor/workspace/documents.dart';
import 'package:metadata_editor/support/diagnostics.dart';
import 'package:metadata_editor/support/diagnostics_screen.dart';

import 'qa/matrix.dart' show configure, displays, frame;
import 'qa/visual_windows.dart' show prepareEditorAssets;
import 'support_test.dart' show SupportLab, tap;

class _Blocked extends SupportLab {
  @override
  Future<bool> exportDocument(
    DocumentKind kind,
    Map<String, Object?> document,
  ) async => throw const FormatException('private.mov');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  late GlobalKey root;
  late SupportLab bridge;
  late EditorController editor;
  late List<String> writes;
  late bool refuse;
  setUp(() async {
    root = GlobalKey();
    bridge = SupportLab();
    editor = EditorController(bridge);
    addTearDown(editor.dispose);
    await editor.initialize();
    writes = [];
    refuse = false;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        if (refuse) {
          throw PlatformException(
            code: 'denied',
            message: 'untrusted file:///private/secret',
          );
        }
        writes.add((call.arguments as Map)['text'] as String);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
  });
  Finder key(String name) => find.byKey(Key(name));
  Future<void> capture(WidgetTester t, String name) async {
    if (Platform.isWindows &&
        Platform.environment.containsKey('EDITOR_QA_OUTPUT')) {
      await frame(t, root, name, folder: 'help');
    }
  }

  Future<void> mount(
    WidgetTester t, {
    bool diagnostic = false,
    double scale = 1,
    bool dark = true,
  }) async {
    configure(
      t,
      displays[scale > 1 ? 0 : 3],
      dark: dark,
      scale: scale,
      reduce: true,
      bold: scale > 1,
      index: 0,
    );
    await t.pumpWidget(
      RepaintBoundary(
        key: root,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dark ? AppTheme.darkTheme() : AppTheme.lightTheme(),
          home: diagnostic
              ? DiagnosticsSettingsPage(controller: editor)
              : ErrorGuidePage(controller: editor),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> reveal(WidgetTester t, Finder f) async {
    await Scrollable.ensureVisible(t.element(f), alignment: .26);
    await t.pumpAndSettle();
  }

  Future<void> search(WidgetTester t, String text) async {
    final f = key('errorSearchInput');
    await reveal(t, f);
    await t.enterText(f, text);
    await t.testTextInput.receiveAction(TextInputAction.search);
    await t.pumpAndSettle();
  }

  testWidgets(
    'Every editor code can be expanded and folded without losing its steps',
    (t) async {
      await mount(t);
      for (final item in kErrorGuideCatalog) {
        final title = find.text(item.title);
        await reveal(t, title);
        await t.tap(title);
        await t.pumpAndSettle();
        final card = key('errorTile_${item.code}');
        for (final sentence in [item.cause, ...item.steps, item.proTip]) {
          expect(
            find.descendant(of: card, matching: find.text(sentence)),
            findsOneWidget,
          );
        }
        await reveal(t, title);
        await capture(t, 'opened-${item.code}');
        await t.tap(title);
        await t.pumpAndSettle();
        expect(find.text(item.proTip), findsNothing);
      }
      expect(writes, isEmpty);
    },
  );
  testWidgets(
    'Controller changes refresh help and disconnect the old subscription',
    (t) async {
      final previous = editor;
      await mount(t);
      await search(t, 'location');
      editor = EditorController(SupportLab());
      addTearDown(editor.dispose);
      await editor.initialize();
      editor.recordError('private', code: 'ERR_PROCESSING');
      final app = t.widget<MaterialApp>(find.byType(MaterialApp));
      await t.pumpWidget(
        RepaintBoundary(
          key: root,
          child: MaterialApp(
            theme: app.theme,
            home: ErrorGuidePage(controller: editor),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(key('errorSearchInput'), findsNothing);
      previous.recordError('secret', code: 'ERR_DATE_FMT');
      await t.pumpAndSettle();
      expect(find.textContaining('ERR_PROCESSING'), findsOneWidget);
      editor.clearLastError();
      await t.pumpAndSettle();
      expect(
        t.widget<TextField>(key('errorSearchInput')).controller!.text,
        isEmpty,
      );
    },
  );
  testWidgets('All common issue codes work in short form and when copied', (
    t,
  ) async {
    await mount(t, dark: false);
    for (final item in kErrorGuideCatalog) {
      if (item.previousTitle case final old?) {
        await search(t, old);
        expect(key('errorTile_${item.code}'), findsOneWidget);
      }
      final code = shortCode(item.code);
      expect(code, isNot('APP-00'));
      for (final text in [
        ' ${code.toLowerCase()} ',
        '$code · ${item.code} · ${item.title}',
      ]) {
        await search(t, text);
        if (item == kErrorGuideCatalog.first && text.startsWith(' ')) {
          await capture(t, 'short');
        }
        final result = key('errorTile_${item.code}');
        expect(result, findsOneWidget, reason: text);
        expect(find.text('1 match'), findsOneWidget);
        expect(
          find.descendant(of: result, matching: find.textContaining(code)),
          findsWidgets,
        );
      }
    }
  });
  testWidgets(
    'Activation, workspace and report codes resolve without importing private messages',
    (t) async {
      await mount(t);
      for (final prefix in {
        'NET': 6,
        'LIC': 12,
        'APP': 6,
        'STO': 7,
        'MET': 5,
        'EXP': 2,
        'VER': 1,
        'IMP': 2,
        'REC': 1,
        'BAT': 1,
      }.entries) {
        for (var n = 1; n <= prefix.value; n++) {
          final code = '${prefix.key}-${n.toString().padLeft(2, "0")}';
          await search(t, '$code · message to ignore');
          if (code == 'NET-05') await capture(t, 'network');
          expect(find.text('1 match'), findsOneWidget, reason: code);
          expect(
            find.textContaining('No matching error'),
            findsNothing,
            reason: code,
          );
          expect(find.textContaining(code), findsWidgets);
        }
      }
      await search(t, 'NET-99');
      expect(find.textContaining('No matching error'), findsOneWidget);
    },
  );
  test('Recovery guidance uses the editor’s actual controls and keeps both date formats', () {
    String advice(String id) {
      final item = kErrorGuideCatalog.singleWhere((e) => e.code == id);
      return [item.cause, ...item.steps, item.proTip].join(' ');
    }

    expect(advice('ERR_DATE_FMT'), contains('Set date & time'));
    expect(advice('ERR_DATE_FMT'), contains('2026:10:10 14:30:00'));
    expect(advice('ERR_DATE_FMT'), contains('2026-10-10T14:30:00-04:00'));
    expect(advice('ERR_GPS_BOUNDS'), contains('Choose on map'));
    expect(advice('ERR_STORAGE_FULL'), contains('Local projects'));
    expect(
      advice('ERR_STORAGE_FULL'),
      isNot(contains('Local Projects & Copies')),
    );
    expect(advice('ERR_MEDIA_INTEGRITY'), contains('Review checks'));
  });
  for (final size in [1.0, 2.0]) {
    testWidgets(
      'Each diagnostic announces its own name and value at ${size}x',
      (t) async {
        await mount(t, diagnostic: true, scale: size, dark: size == 1);
        await tap(t, 'runDiagnostics');
        for (final title in [
          'Temporary storage',
          'Workspace database',
          'JPEG write and readback',
        ]) {
          final label = find.text(title);
          await reveal(t, label);
          if (title.startsWith('Temporary')) {
            await capture(t, 'status-${size}x');
          }
          expect(
            t.getSemantics(label).getSemanticsData().label,
            '$title\nPassed',
          );
        }
      },
    );
  }

  for (final action in ['exportDiagnostic', 'shareDiagnostic']) {
    testWidgets('A failed $action leaves the reviewed text available', (
      t,
    ) async {
      editor = EditorController(_Blocked());
      addTearDown(editor.dispose);
      await editor.initialize();
      await mount(t, diagnostic: true, dark: false);
      await tap(t, 'runDiagnostics');
      await tap(t, 'reviewDiagnostic');
      final preview = t.widget<SelectableText>(key('diagnosticPreview')).data;
      await tap(t, action);
      await capture(t, action);
      expect(find.textContaining('EXP-02'), findsNothing);
      expect(
        find.textContaining(
          action == 'exportDiagnostic' ? 'Couldn’t export' : 'Couldn’t share',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('private'), findsNothing);
      await tap(t, 'copyDiagnostic');
      expect(writes, [preview]);
    });
  }
  for (final dark in [false, true]) {
    testWidgets(
      'Search has one outline and a visible focus state in dark=$dark',
      (t) async {
        await mount(t, dark: dark);
        final field = key('errorSearchInput');
        await reveal(t, field);
        await capture(t, 'outline-$dark');
        final box = t.getSize(field);
        await t.tap(field);
        await t.pumpAndSettle();
        await capture(t, 'focused-$dark');
        final input = t.widget<TextField>(field);
        final decoration = input.decoration!.applyDefaults(
          Theme.of(t.element(field)).inputDecorationTheme,
        );
        final focus = decoration.focusedBorder;
        expect(box.height, greaterThanOrEqualTo(48));
        expect(t.getSize(field), box);
        expect(focus, isA<OutlineInputBorder>());
        expect(
          focus!.borderSide.width,
          greaterThan(decoration.enabledBorder!.borderSide.width),
        );
        expect(
          focus.borderSide.color,
          isNot(decoration.enabledBorder!.borderSide.color),
        );
        expect(
          find.ancestor(
            of: field,
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is Container &&
                  widget.decoration is BoxDecoration &&
                  (widget.decoration! as BoxDecoration).border != null,
            ),
          ),
          findsNothing,
        );
      },
    );
  }

  for (final factor in [2.0, 3.0]) {
    testWidgets('Help instructions stay readable at ${factor}x', (t) async {
      await mount(t, scale: factor, dark: factor > 2);
      final f = key('errorSearchInput');
      await reveal(t, f);
      await capture(t, 'prompt-${factor}x');
      final prompt = find.descendant(
        of: f,
        matching: find.textContaining('Search'),
      );
      expect(
        t.renderObject<RenderParagraph>(prompt).didExceedMaxLines,
        isFalse,
      );
    });
    testWidgets('Ordinal markers remain whole at ${factor}x', (t) async {
      await mount(t, scale: factor, dark: factor > 2);
      final title = find.text(kErrorGuideCatalog.first.title);
      await reveal(t, title);
      await t.tap(title);
      await t.pumpAndSettle();
      final first = find.text('1.');
      await reveal(t, first);
      await capture(t, 'steps-${factor}x');
      final boxes = t
          .renderObject<RenderParagraph>(first)
          .getBoxesForSelection(
            const TextSelection(baseOffset: 0, extentOffset: 2),
          );
      expect(boxes.map((b) => b.top.round()).toSet(), hasLength(1));
    });
  }
  testWidgets(
    'Copy issue shares only its reviewed catalog entry, or suggests using its code',
    (t) async {
      final item = kErrorGuideCatalog.first;
      editor.recordError('secret private', code: item.code);
      await mount(t, dark: false);
      await tap(t, 'copyLatestError');
      expect(writes, [
        '${shortCode(item.code)} · ${item.code} · ${item.title}',
      ]);
      expect(find.textContaining('Error copied'), findsOneWidget);
      await t.pump(const Duration(seconds: 6));
      await t.pumpAndSettle();
      refuse = true;
      await tap(t, 'copyLatestError');
      expect(writes, hasLength(1));
      expect(
        find.textContaining('Couldn’t copy. Use ${shortCode(item.code)}'),
        findsOneWidget,
      );
      expect(find.textContaining('private'), findsNothing);
    },
  );
  testWidgets(
    'Clipboard failure after review never blames a filename collision',
    (t) async {
      editor.recordError('private-photo.heic', code: 'ERR_GPS_BOUNDS');
      await mount(t, diagnostic: true);
      await tap(t, 'runDiagnostics');
      expect(writes, isEmpty);
      await tap(t, 'reviewDiagnostic');
      final safe = t.widget<SelectableText>(key('diagnosticPreview')).data!;
      expect(safe, isNot(contains('private-photo')));
      expect(safe, contains('MET-02'));
      expect(writes, isEmpty);
      refuse = true;
      await tap(t, 'copyDiagnostic');
      expect(writes, isEmpty);
      await capture(t, 'clipboard');
      expect(find.textContaining('EXP-02'), findsNothing);
      expect(find.textContaining('Couldn’t copy'), findsOneWidget);
      expect(find.textContaining('secret'), findsNothing);
      refuse = false;
      await tap(t, 'copyDiagnostic');
      expect(writes, [safe]);
      expect(find.text('Report copied.'), findsOneWidget);
      expect(bridge.reports, isEmpty);
    },
  );
}
