// Dart · inspector_dimensions_test.dart · Flutter · compare still and movie presentations.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/workspace/inspection.dart';
import 'package:metadata_editor/workspace/inspector_screen.dart';
import 'package:metadata_editor/workspace/observation.dart';

import 'observation_test.dart' show idA, idB;
import 'qa/matrix.dart' show frame;
import 'qa/visual_windows.dart' show loadAssets;

final _capture =
    Platform.isWindows && Platform.environment.containsKey('EDITOR_QA_OUTPUT');

List<FileObservation> _files(List<(String, String)> sizes) =>
    FileObservation.decode({
      'reports': [
        {
          'id': idA,
          'format': 'PNG',
          'image': true,
          'name': 'TestCard.png',
          'byteCount': 2349,
          'entries': [
            {'group': 'Image', 'name': 'PixelWidth', 'value': '1125'},
            {'group': 'Image', 'name': 'PixelHeight', 'value': '2436'},
          ],
        },
        {
          'id': idB,
          'format': 'ISO base media video',
          'image': false,
          'name': 'TestFilm.mp4',
          'byteCount': 4012,
          'entries': [
            {'group': 'Track 1 · soun', 'name': 'Media type', 'value': 'soun'},
            for (final (group, value) in sizes) ...[
              {'group': group, 'name': 'Media type', 'value': 'vide'},
              {'group': group, 'name': 'Dimensions', 'value': value},
            ],
          ],
        },
      ],
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  if (_capture) setUpAll(loadAssets);
  const movie = ('Track 2 · vide', '576 × 1024');
  const second = ('Track 3 · vide', '320 × 568');
  test(
    'retain the transformed size as read-only, with track detail in reports',
    () {
      final detail = Inspection.observe(_files([movie]).last);
      expect(detail.lines, contains('File · Dimensions — 576 × 1024'));
      expect(
        detail.lines,
        contains('Track 2 · vide · Dimensions — 576 × 1024'),
      );
      expect(
        detail.fields.any((e) => e.key == 'Dimensions' && e.editable),
        isFalse,
      );
    },
  );
  for (final tracks in <String, List<(String, String)>>{
    'unreadable': [],
    'zero': [('Track 2 · vide', '0 × 1024')],
    'descriptive': [('QuickTime', '1920 × 1080')],
    'malformed': [('Track 2 · vide', '1920x1080p')],
    'audio': [('Track 1 · soun', '8 × 9')],
    'multiple': [movie, second],
  }.entries) {
    test(
      'do not infer file dimensions from a ${tracks.key} track inventory',
      () {
        final report = Inspection.observe(_files(tracks.value).last);
        expect(
          report.fields.where(
            (e) => e.tag.group == 'File' && e.tag.name == 'Dimensions',
          ),
          isEmpty,
        );
      },
    );
  }

  for (final same in [false, true]) {
    testWidgets('Compare and swap with the same visible size: $same', (
      t,
    ) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(393, 852);
      addTearDown(t.view.reset);
      final files = _files([same ? (movie.$1, '1125 × 2436') : movie]);
      final key = GlobalKey();
      await t.pumpWidget(
        RepaintBoundary(
          key: key,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            home: InspectorScreen.observations(files: files),
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('inspect-compare')));
      await t.pumpAndSettle();
      if (_capture) await frame(t, key, 'compare-$same', folder: 'bounds');
      expect(find.text('Dimensions'), same ? findsNothing : findsOneWidget);
      expect(find.textContaining('vide · Dimensions'), findsNothing);
      void checkNames(String first, String second) {
        for (final label in ['A · $first', 'B · $second']) {
          expect(
            t.getSemantics(find.text(label)).getSemanticsData().label,
            label,
          );
        }
        expect(
          t
              .getSemantics(find.byTooltip('Swap files'))
              .getSemanticsData()
              .tooltip,
          'Swap files',
        );
      }

      checkNames('TestCard.png', 'TestFilm.mp4');
      if (!same) {
        expect(find.text('A   1125 × 2436\nB   576 × 1024'), findsOneWidget);
      }
      await t.tap(find.byTooltip('Swap files'));
      await t.pumpAndSettle();
      if (_capture) await frame(t, key, 'swap-$same', folder: 'bounds');
      checkNames('TestFilm.mp4', 'TestCard.png');
      if (!same) {
        expect(find.text('A   576 × 1024\nB   1125 × 2436'), findsOneWidget);
      }
      expect(find.text('Dimensions'), same ? findsNothing : findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }
}
