// Dart · filename_test.dart · Flutter · copy name planning and native transaction contract
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/workspace/filenames.dart';
import 'package:metadata_editor/workspace/naming_screen.dart';
import 'package:metadata_editor/workspace/recovery.dart';

import 'fake_media_bridge.dart';

class _Copies extends FakeMediaBridge implements NamedCopies {
  int changed = 0;
  @override
  Future<Map<String, String>> reserveFilenames(
    Map<String, String> stems,
  ) async {
    changed++;
    return {for (final row in stems.entries) row.key: '${row.value}.HEIC'};
  }
}

void main() {
  final now = DateTime(2025, 1, 9, 8, 7, 6);
  final items = List.generate(100, (i) => fixture(id: newPlanId()));
  for (final size in [1, 5, 10, 25, 50, 100]) {
    test('all filename options handle $size sources without duplicates', () {
      for (final style in NamingStyle.values) {
        final options = NameOptions(style: style, padding: 1);
        final generated = options.plan(
          items.take(size).toList(),
          Random(2),
          now,
        );
        expect(
          generated.values.map((v) => v.toUpperCase()).toSet().length,
          size,
        );
        for (final stem in generated.values) {
          expect(validOutputName('$stem.HEIC'), isTrue);
        }
        expect(
          NameOptions.decode(options.toMap())
              .plan(items.take(size).toList(), Random(2), now),
          generated,
        );
      }
    });
  }
  test('template controls date, starting number, extension and prefix', () {
    const o = NameOptions(
      style: NamingStyle.custom,
      start: 6,
      padding: 3,
      prefix: 'Studio',
      template: '{prefix}_{year}_{month}_{day}_{counter}-{time}',
    );
    expect(
      o.plan([fixture()], Random(), now).values.single,
      'Studio_2025_01_09_006-080706',
    );
    expect(extensionFor(fixture(kind: MediaKind.mp4)), 'MP4');
    expect(extensionFor(fixture(kind: MediaKind.jpeg)), 'JPEG');
  });
  test('stems and template tokens reject paths, ambiguous names and injected fields', () {
    for (final s in [
      'CON',
      'NUL.jpg',
      '.info',
      '..',
      'x..y',
      'x/2',
      'x\\2',
      'a\n',
      'foo:3',
      'a\u0000',
      'ä' * 80,
      'x ',
      'x.',
      ' x',
      'x\u202E',
    ]) {
      expect(validStem(s), isFalse, reason: s);
    }
    for (final s in [
      '{missing}',
      '{time',
      '{time}}',
      '../{time}',
      '{date}/a',
    ]) {
      expect(
        () => NameOptions(
          style: NamingStyle.custom,
          template: s,
        ).plan(items, Random(), now),
        throwsFormatException,
      );
    }
    expect(validStem('Öl #1'), isFalse);
    expect(validStem('2006.10.21-東京_例 (5)'), isTrue);
  });
  testWidgets(
    'preview commits exactly once, leaving the original name intact',
    (tester) async {
      final b = _Copies()..sessions = [fixture()];
      final c = EditorController(b);
      addTearDown(c.dispose);
      await c.initialize();
      ReservedNames? selected;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  selected = await Navigator.push<ReservedNames>(
                    context,
                    MaterialPageRoute(
                      builder: (_) => NamingScreen(
                        sources: c.sessions,
                        initial: const NameOptions(style: NamingStyle.counter),
                        controller: c,
                        current: const {},
                      ),
                    ),
                  );
                },
                child: const Text('Go'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Go'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, 'Project_');
      await tester.pumpAndSettle();
      expect(find.text('Project_0001.HEIC'), findsOneWidget);
      expect(b.changed, 0);
      await tester.tap(find.byKey(const Key('saveNames')));
      await tester.pumpAndSettle();
      expect(selected?.names[sourceId], 'Project_0001.HEIC');
      expect(b.changed, 1);
      expect(c.sessions.first.displayName, 'controlled.heic');
    },
  );
}
