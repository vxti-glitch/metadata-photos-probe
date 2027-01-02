// Dart · report_readback_test.dart · Flutter · saved receipt and independent details
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/components/controls.dart' show FileLabel;
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/workspace/documents.dart';
import 'package:metadata_editor/workspace/post_review.dart';
import 'package:metadata_editor/workspace/storage.dart';

import 'qa/filename_layout.dart' show checkExtension;
import 'history_test.dart' show HistoryLab;
import 'qa/matrix.dart' show configure, displays, frame, exampleInspection;
import 'qa/visual_windows.dart' show prepareEditorAssets;
import 'workspace_recovery_test.dart' as lab;

const markers = [
  InspectedTag('IPTC', 'Author', 'Synthetic writer'),
  InspectedTag('EXIF', 'Model', 'Test model'),
  InspectedTag('Extra', 'Depth', 'Thumbnail'),
  InspectedTag('Image', 'Resolution unit', 'dots per inch'),
];

class _Output extends HistoryLab {
  _Output() : super(1);
  int attempts = 0;
  bool failFirst = false;
  Completer<OutputReview>? holding;
  OutputReview reply = const OutputReview(markers, null);
  @override
  Future<OutputReview> inspectOutput(
    String sessionId,
    String processingId,
  ) async {
    expect(sessionId, lab.idFor(1));
    expect(processingId, lab.idFor(12));
    attempts++;
    if (failFirst && attempts == 1) {
      throw const FormatException('Private file name');
    }
    return holding?.future ?? reply;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  testWidgets('Wrapped filenames retain their exact accessibility labels', (
    t,
  ) async {
    for (final name in const [
      '2027.view.long.many.parts.heic',
      '実験用写真.2027.画像.png',
      'ملف-تجريبي-طويل.mp4',
      'thumb\u200bname.jpeg',
      '.hidden',
      'trailing.',
      'untitled',
    ]) {
      await t.pumpWidget(
        Directionality(
          textDirection: name.startsWith('ملف')
              ? TextDirection.rtl
              : TextDirection.ltr,
          child: Center(
            child: SizedBox(
              width: 170,
              child: FileLabel(name, style: const TextStyle(fontSize: 24)),
            ),
          ),
        ),
      );
      checkExtension(t, name);
      expect(t.getSemantics(find.byType(Text)).getSemanticsData().label, name);
    }
  });
  late GlobalKey root;
  Future<void> shot(WidgetTester t, String name) async {
    if (Platform.isWindows &&
        Platform.environment.containsKey('EDITOR_QA_OUTPUT')) {
      await frame(t, root, name, folder: 'observed');
    }
  }

  Future<void> mount(
    WidgetTester t,
    _Output? b, {
    double scale = 1,
    bool dark = true,
    int screen = 0,
    IntegrityStatus result = IntegrityStatus.verified,
  }) async {
    configure(
      t,
      displays[screen],
      dark: dark,
      scale: scale,
      reduce: false,
      bold: scale > 1,
      index: 1,
    );
    final src = lab.source(1);
    final output = Processing(
      id: lab.idFor(12),
      createdAt: DateTime.utc(2026),
      patch: const CameraPatch(make: '', model: ''),
      metadataPatch: lab.patch,
      inspection: result == IntegrityStatus.mismatch
          ? src.inspection
          : exampleInspection(src, lab.patch),
      integrity: IntegrityReport(
        result,
        [
          const IntegrityCheck('Media', 'passed', 'Same'),
          if (result == IntegrityStatus.incomplete)
            const IntegrityCheck('Record', 'notChecked', 'Unknown'),
          if (result == IntegrityStatus.mismatch)
            const IntegrityCheck('Date', 'failed', 'Field differed'),
          if (result == IntegrityStatus.warning)
            const IntegrityCheck(
              'retained embedded metadata',
              'warning',
              'Some differences',
            ),
        ],
        result == IntegrityStatus.incomplete
            ? ['Additional formats unavailable']
            : [],
      ),
      outputDisplayName: 'IMG_6421.heic',
    );
    root = GlobalKey();
    await t.pumpWidget(
      RepaintBoundary(
        key: root,
        child: MaterialApp(
          theme: dark ? AppTheme.darkTheme() : AppTheme.lightTheme(),
          debugShowCheckedModeBanner: false,
          home: CompareCopy(source: src, output: output, store: b),
        ),
      ),
    );
    await t.pump();
  }

  Finder viewport() => find.byType(Scrollable).first;
  Future<void> reveal(WidgetTester t, Finder f) async {
    await t.scrollUntilVisible(f, 210, scrollable: viewport(), maxScrolls: 160);
    await Scrollable.ensureVisible(t.element(f), alignment: .35);
    await t.pumpAndSettle();
  }

  Future<void> press(WidgetTester t, String title) async {
    final f = find.text(title);
    await reveal(t, f);
    await t.tap(f);
    await t.pumpAndSettle();
  }

  for (final kind in IntegrityStatus.values) {
    testWidgets('Receipt explains ${kind.name} with no store', (t) async {
      await mount(
        t,
        null,
        result: kind,
        scale: kind == IntegrityStatus.incomplete ? 2 : 1,
        dark: kind.index.isEven,
      );
      await t.pumpAndSettle();
      await shot(t, 'receipt-${kind.name}');
      if (kind == IntegrityStatus.verified) {
        expect(find.textContaining('320'), findsOneWidget);
        expect(find.text('Not reported in copy'), findsNothing);
      }
      await press(t, switch (kind) {
        IntegrityStatus.verified => 'Verification passed',
        IntegrityStatus.warning => 'Check other file details',
        IntegrityStatus.incomplete => 'Verification limited',
        IntegrityStatus.mismatch => 'Checks failed',
      });
      await reveal(
        t,
        find.text(switch (kind) {
          IntegrityStatus.verified => 'Passed',
          IntegrityStatus.warning => 'Review',
          IntegrityStatus.incomplete => 'Not checked',
          IntegrityStatus.mismatch => 'Failed',
        }),
      );
      if (kind == IntegrityStatus.warning) {
        expect(find.text('Other file details'), findsOneWidget);
      }
      await shot(t, 'details-${kind.name}');
      await press(t, 'Changes only');
      expect(t.widget<FilterChip>(find.byType(FilterChip)).selected, isFalse);
      await reveal(
        t,
        find.text('Only saved inspection results are available.'),
      );
      expect(find.byType(TextField), findsNothing);
    });
  }
  testWidgets(
    'A transient read error can be retried and the search is case insensitive',
    (t) async {
      final b = _Output()..failFirst = true;
      await mount(t, b, screen: 4, dark: false);
      await t.pumpAndSettle();
      await reveal(t, find.text('Read the copy again'));
      expect(find.textContaining('Private file'), findsNothing);
      await shot(t, 'readback-retry');
      expect(find.textContaining('320'), findsOneWidget);
      await press(t, 'Read the copy again');
      expect(b.attempts, 2);
      expect(find.textContaining('320'), findsOneWidget);
      await reveal(t, find.byType(TextField));
      expect(find.textContaining('Personal text'), findsOneWidget);
      await shot(t, 'readback-tags');
      for (final value in [
        '  aUtHoR ',
        'iptc',
        'sYntHeTic',
        'no matching tag',
        '',
      ]) {
        await t.enterText(find.byType(TextField), value);
        await t.pumpAndSettle();
        final none = value == 'no matching tag';
        expect(find.text('No matches.'), none ? findsOneWidget : findsNothing);
        expect(find.text('Author'), none ? findsNothing : findsOneWidget);
        if (value.isEmpty) await reveal(t, find.text('Model'));
        expect(
          find.text('Model'),
          value.isEmpty ? findsOneWidget : findsNothing,
        );
        await shot(t, 'readback-find-${value.trim().split(" ").first.trim()}');
      }
      expect(b.attempts, 2);
    },
  );
  testWidgets('A closed comparison never rebuilds on a delayed read', (
    t,
  ) async {
    final b = _Output()..holding = Completer<OutputReview>();
    await mount(t, b);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await t.pumpWidget(const SizedBox.shrink());
    b.holding!.completeError(StateError('Output expired'));
    await t.pump();
    expect(t.takeException(), isNull);
    expect(b.attempts, 1);
  });
  testWidgets('Readback with a real preview and no additional tags', (t) async {
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );
    final b = _Output()..reply = OutputReview([], png);
    await mount(t, b, screen: 4);
    await t.runAsync(() async {
      await precacheImage(
        MemoryImage(png),
        t.element(find.byType(CompareCopy)),
      );
    });
    await t.pumpAndSettle();
    expect(find.byType(RawImage), findsOneWidget);
    expect(find.text('No preview'), findsNothing);
    await reveal(t, find.text('No additional readable tags reported.'));
    expect(find.byType(TextField), findsNothing);
  });
  testWidgets(
    'Large text keeps both names and the full remaining value available',
    (t) async {
      final tag = InspectedTag('IPTC', 'Author', 'x' * 4096);
      final b = _Output()..reply = OutputReview([tag], null);
      await mount(t, b, scale: 2);
      await t.pumpAndSettle();
      await shot(t, 'readback-narrow');
      await reveal(t, find.byType(TextField));
      await shot(t, 'readback-author');
      final editable = t
          .state<EditableTextState>(
            find.descendant(
              of: find.byType(SelectableText),
              matching: find.byType(EditableText),
            ),
          )
          .renderEditable;
      expect(editable.text!.toPlainText(), tag.value);
      expect(editable.maxLines, isNull);
    },
  );
  for (final scale in [1.0, 2.0, 3.0]) {
    testWidgets('Edited preview keeps a readable fallback at ${scale}x', (
      t,
    ) async {
      final b = _Output();
      await mount(t, b, scale: scale, dark: scale != 2);
      await t.pumpAndSettle();
      final f = find.text('No preview');
      await shot(t, 'pair-${scale}x');
      checkExtension(t, lab.source(1).displayName);
      checkExtension(t, 'IMG_6421.heic');
      final fr = t.getRect(f);
      final tile = t.getRect(
        find.ancestor(of: f, matching: find.byType(ClipRRect)).first,
      );
      expect(
        tile.inflate(1).contains(fr.topCenter) &&
            tile.inflate(1).contains(fr.bottomCenter),
        isTrue,
      );
      final p = t.renderObject<RenderParagraph>(f);
      final glyphs = p.getBoxesForSelection(
        const TextSelection(baseOffset: 3, extentOffset: 10),
      );
      expect(glyphs.map((b) => b.top.round()).toSet(), hasLength(1));
    });
    testWidgets('Search prompt fits at ${scale}x', (t) async {
      await mount(t, _Output(), scale: scale, dark: scale != 2);
      await t.pumpAndSettle();
      await reveal(t, find.byType(TextField));
      await shot(t, 'search-${scale}x');
      final prompt = find.descendant(
        of: find.byType(TextField),
        matching: find.byWidgetPredicate(
          (w) => w is Text && (w.data ?? '').contains('Search'),
        ),
      );
      expect(prompt, findsWidgets);
      final hint = t.renderObject<RenderParagraph>(prompt.first);
      expect(hint.didExceedMaxLines, isFalse);
    });
  }
  testWidgets(
    'Reading a large tag list does not build every off-screen field',
    (t) async {
      final b = _Output()
        ..reply = OutputReview(
          List.generate(
            301,
            (i) => InspectedTag('Embedded', 'Note $i', 'Sample $i'),
          ),
          null,
        );
      await mount(t, b, screen: 4);
      await t.pumpAndSettle();
      await reveal(t, find.byType(TextField));
      expect(find.byType(SelectableText).evaluate().length, lessThan(40));
      await t.enterText(find.byType(TextField), 'note 2');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pumpAndSettle();
      await reveal(t, find.text('Note 299'));
      await t.dragUntilVisible(
        find.byType(TextField),
        viewport(),
        const Offset(0, 300),
        maxIteration: 140,
      );
      await t.pumpAndSettle();
      expect(
        t
            .widget<EditableText>(
              find.descendant(
                of: find.byType(TextField),
                matching: find.byType(EditableText),
              ),
            )
            .controller
            .text,
        'note 2',
      );
      expect(find.text('Note 0'), findsNothing);
    },
  );
}
