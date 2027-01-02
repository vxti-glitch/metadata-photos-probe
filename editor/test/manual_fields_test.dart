// Dart · manual_fields_test.dart · Flutter · supported fields and edit controls
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/workspace/inspection.dart';
import 'package:metadata_editor/workspace/field_input.dart';

import 'fake_media_bridge.dart';

void main() {
  for (final (field, limit) in [('flash', 127), ('meteringMode', 255)]) {
    testWidgets(
      'Enter validates custom $field and Cancel preserves the previous code',
      (t) async {
        final input = TextEditingController(text: '1');
        addTearDown(input.dispose);
        var changes = 0;
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: StatefulBuilder(
                builder: (context, update) => FieldInput(
                  field: Inspection.fieldIndex[field]!,
                  controller: input,
                  image: true,
                  controlKey: Key(field),
                  onChanged: () => update(() {
                    changes++;
                  }),
                ),
              ),
            ),
          ),
        );
        final code = find.byKey(const Key('customCode'));
        Future<void> enter(int n) async {
          await t.tap(find.byKey(Key(field)));
          await t.pumpAndSettle();
          final custom = find.text('Enter EXIF code…').last;
          await t.ensureVisible(custom);
          await t.pumpAndSettle();
          await t.tap(custom);
          await t.pumpAndSettle();
          await t.enterText(code, '$n');
          await t.testTextInput.receiveAction(TextInputAction.done);
          await t.pumpAndSettle();
        }

        await enter(limit + 1);
        expect(find.text('Use 0 to $limit.'), findsOneWidget);
        await t.tap(find.text('Cancel'));
        await t.pumpAndSettle();
        expect(input.text, '1');
        expect(changes, 0);
        await enter(limit);
        expect(code, findsNothing);
        expect(input.text, '$limit');
        expect(changes, 1);
        expect(t.takeException(), isNull);
      },
    );
  }
  test(
    'white balance and star ratings accept exact integers in their own range',
    () {
      for (final entry in {
        'whiteBalance': [0, 1],
        'rating': [1, 2, 3, 4, 5],
      }.entries) {
        for (final value in entry.value) {
          final patch = MetadataPatch(values: {entry.key: value});
          expect(MetadataPatch.decode(patch.toMap()).equivalent(patch), isTrue);
        }
        for (final n in [
          entry.value.first - 1,
          entry.value.last + 1,
          entry.value.first + 0.5,
        ]) {
          expect(MetadataPatch(values: {entry.key: n}).validate(), isNotNull);
        }
      }
    },
  );
  test(
    'UTF-8 movie fields stay available while ASCII photos fail before writing',
    () {
      for (final key in [
        'make',
        'model',
        'artist',
        'software',
        'description',
        'copyright',
        'lensMake',
        'lensModel',
        'hostComputer',
      ]) {
        final patch = MetadataPatch(values: {key: 'Café'});
        expect(patch.validate(image: true), contains('ASCII'));
        expect(patch.validate(image: false), isNull);
      }
      final multilingual = MetadataPatch(
        values: {
          'comments': '夜景',
          'author': 'Zoë',
          'title': 'Résumé',
          'keywords': 'São;東京',
        },
      );
      expect(multilingual.validate(image: true), isNull);
      expect(
        MetadataPatch.decode(multilingual.toMap()).values,
        multilingual.values,
      );
      expect(
        MetadataPatch(values: {'author': 'A\u0000B'}).validate(),
        isNotNull,
      );
      expect(
        MetadataPatch(values: {'author': '🌐' * 257}).validate(),
        isNotNull,
      );
    },
  );
  test('source annotations retain their own identities', () {
    final report = Inspection(
      fixture(
        additionalMetadata: {
          'Artist': 'A',
          'XPAuthor': 'B',
          'UserComment': 'C',
          'XPComment': 'D',
          'Rating': '5',
          'RatingPercent': '20',
        },
      ),
      {'comments', 'author', 'artist', 'rating'},
    );
    expect(report.canonicalValues['artist'], 'A');
    expect(report.canonicalValues['author'], 'B');
    expect(report.canonicalValues['comments'], 'D');
    expect(report.canonicalValues['rating'], '5');
    expect(
      report.fields.any(
        (e) =>
            e.key == 'userComment' && e.tag.value == 'C' && e.category != null,
      ),
      isTrue,
    );
    expect(report.differs('comments'), isFalse);
    expect(
      Inspection.canonical('mdta/com.apple.quicktime.comment'),
      'comments',
    );
    expect(Inspection.canonical('mdta/com.apple.quicktime.author'), 'author');
  });
  test(
    'reject bad rational syntax, year zero, and duplicate remove intents',
    () {
      final field = Inspection.fieldIndex['exposureTime']!;
      expect(MetadataPatch.parseField(field, ' 1 / 120 '), 1 / 120);
      for (final num in [
        '1/0',
        '0/0',
        '-1/-60',
        '2/Infinity',
        'NaN',
        '1/2/3',
        '1e308/1e-20',
        'f/1.8',
        '',
      ]) {
        expect(
          () => MetadataPatch.parseField(field, num),
          throwsFormatException,
        );
      }
      expect(isStrictISODate('0000-12-01T00:00:00Z'), isFalse);
      expect(
        MetadataPatch(values: {'createDate': '0000:12:01 00:00:00'}).validate(),
        isNotNull,
      );
      expect(
        () => MetadataPatch.decode({
          'values': <String, Object>{},
          'removals': ['rating', 'rating'],
        }),
        throwsFormatException,
      );
    },
  );
  test(
    'mixed batch rejects an incompatible entry without processing siblings',
    () async {
      final bridge = FakeMediaBridge()
        ..sessions = [fixture(kind: MediaKind.mov), fixture(id: nextOutputId)];
      final editor = EditorController(bridge);
      addTearDown(editor.dispose);
      await editor.initialize();
      editor.batchSelection.addAll(editor.sessions.map((e) => e.id));
      editor.startBatchEditing();
      final patch = MetadataPatch(values: {'artist': 'Renée'});
      await editor.processBatch({sourceId: patch, nextOutputId: patch});
      expect(editor.error, contains('ASCII'));
      expect(editor.queue, isEmpty);
      expect(editor.sessions.every((s) => s.processing == null), isTrue);
    },
  );

  for (final light in [false, true]) {
    testWidgets(
      'at 320 points large text keeps selectors and exposes encoding issues $light',
      (tester) async {
        tester.view.physicalSize = const Size(320, 730);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final controllers = {
          for (final key in [
            'rating',
            'whiteBalance',
            'artist',
            'exposureTime',
            'flash',
          ])
            key: TextEditingController(),
        };
        addTearDown(() {
          for (final c in controllers.values) {
            c.dispose();
          }
        });
        await tester.pumpWidget(
          MaterialApp(
            theme: light ? AppTheme.lightTheme() : AppTheme.darkTheme(),
            home: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(1.6)),
              child: Scaffold(
                body: SingleChildScrollView(
                  padding: const EdgeInsets.all(18),
                  child: StatefulBuilder(
                    builder: (context, setState) => Column(
                      children: [
                        for (final item in controllers.entries)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 10),
                            child: FieldInput(
                              field: Inspection.fieldIndex[item.key]!,
                              controller: item.value,
                              controlKey: Key(item.key),
                              image: true,
                              onChanged: () => setState(() {}),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        for (final entry in {
          'rating': '4 stars',
          'whiteBalance': 'Manual',
        }.entries) {
          final button = find.byKey(Key(entry.key));
          await tester.ensureVisible(button);
          await tester.pumpAndSettle();
          await tester.tap(button);
          await tester.pumpAndSettle();
          await tester.tap(find.text(entry.value).last);
          await tester.pumpAndSettle();
          expect(
            controllers[entry.key]!.text,
            entry.key == 'rating' ? '4' : '1',
          );
        }
        final artist = find.byKey(const Key('artist'));
        await tester.ensureVisible(artist);
        await tester.enterText(artist, 'Léa');
        await tester.pumpAndSettle();
        expect(find.textContaining('uses ASCII'), findsOneWidget);
        await tester.enterText(artist, 'Lea');
        await tester.pumpAndSettle();
        expect(find.textContaining('uses ASCII'), findsNothing);
        final shutter = tester.widget<TextField>(
          find.byKey(const Key('exposureTime')),
        );
        expect(shutter.keyboardType, TextInputType.text);
        final flash = find.byKey(const Key('flash'));
        await tester.ensureVisible(flash);
        await tester.pumpAndSettle();
        await tester.tap(flash);
        await tester.pumpAndSettle();
        final custom = find.text('Enter EXIF code…').last;
        await tester.ensureVisible(custom);
        await tester.pumpAndSettle();
        await tester.tap(custom);
        await tester.pumpAndSettle();
        final code = find.byKey(const Key('customCode'));
        await tester.enterText(code, '150');
        await tester.tap(find.text('Use code'));
        await tester.pumpAndSettle();
        expect(find.text('Use 0 to 127.'), findsOneWidget);
        await tester.enterText(code, '31');
        await tester.tap(find.text('Use code'));
        await tester.pumpAndSettle();
        expect(controllers['flash']!.text, '31');
        expect(tester.takeException(), isNull);
      },
    );
  }
}
