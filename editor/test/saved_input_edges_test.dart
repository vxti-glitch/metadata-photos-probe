// Dart · saved_input_edges_test.dart · Flutter iOS · stored settings and transfer
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/workspace/documents.dart';
import 'package:metadata_editor/workspace/filenames.dart';
import 'package:metadata_editor/workspace/generation.dart';
import 'package:metadata_editor/workspace/generator.dart';
import 'package:metadata_editor/workspace/history.dart';
import 'package:metadata_editor/workspace/inspection.dart';
import 'package:metadata_editor/workspace/places.dart';
import 'package:metadata_editor/workspace/presets.dart';
import 'package:metadata_editor/workspace/recovery.dart';
import 'package:metadata_editor/workspace/review.dart';

import 'workspace_recovery_test.dart' show idFor;

void main() {
  final noon = DateTime(2024, 3, 1, 12);
  final first = MediaSession(
    id: idFor(1),
    displayName: 'Trip',
    origin: 'Files',
    createdAt: noon,
    inspection: const MediaInspection(
      kind: MediaKind.png,
      byteCount: 144,
      metadata: {'latitude': '1', 'longitude': '2'},
      structure: {},
      notes: [],
    ),
    notes: [],
  );

  test('Require agreement between GPS tag components and their references', () {
    const axes = {'latitude', 'longitude'};
    Inspection report(String reference) => Inspection(first, axes, [
      const InspectedTag('XMP', 'GPSLatitude', '1,0,0N'),
      InspectedTag('XMP', 'GPSLatitudeRef', reference),
    ]);
    final consistent = report('N');
    expect(consistent.differs('latitude'), isFalse);
    expect(consistent.canTransfer('longitude', axes), isTrue);
    final conflict = report('S');
    expect(conflict.differs('latitude'), isTrue);
    expect(conflict.canTransfer('latitude', axes), isFalse);
    expect(conflict.canTransfer('longitude', axes), isFalse);
  });

  test('Quarantine invalid, repeated and excess places with no change on reopening', () {
    final points = [
      for (var i = 0; i < 51; i++) Place(1.0, i.toDouble()).toMap(),
    ];
    final input = <String, Object>{
      'version': 1,
      'recent': 'damaged',
      'saved': [points.first, ...points],
    };
    final places = PlaceBook.read(input);
    expect(places.saved, hasLength(50));
    expect(places.saved.first.longitude, 0);
    expect(places.saved.last.longitude, 49);
    expect(places.rejected, [points.first, points.last, 'damaged']);
    expect(places.recent, isEmpty);
    expect(PlaceBook.read(places.toMap()).toMap(), places.toMap());
    final future = {...input, 'version': 2};
    expect(PlaceBook.read(future).rejected, [future]);
  });

  test('Reject impossible capture and sampling constraints before drawing', () {
    for (final window in [
      CaptureWindow(noon, noon.subtract(const Duration(days: 1))),
      CaptureWindow(noon, noon, firstMinute: 38, lastMinute: 37),
      CaptureWindow(noon, noon, lastMinute: 1440),
    ]) {
      expect(() => CaptureWindow.decode(window.toMap()), throwsFormatException);
      expect(() => window.sample(Random(7)), throwsFormatException);
    }
    for (final options in [
      const SamplingOptions(direction: 360),
      const SamplingOptions(lenses: ['a/b', 'a/b']),
      const SamplingOptions(software: ['']),
    ]) {
      expect(
        () => SamplingOptions.decode(options.toMap()),
        throwsFormatException,
      );
    }
  });

  test(
    'Resampling replaces stale hardware tags but respects an explicit keep',
    () {
      final lens = ProfileCamera('main', 'Main', {}, {});
      final profile = CameraProfile(
        'custom-trip',
        'Camera',
        'Model',
        'Camera',
        'Camera',
        [lens],
        [],
        {},
      );
      const settings = RandomizationSettings(
        randomizeDates: false,
        randomizeExposure: false,
      );
      const generator = DraftGenerator(
        catalog: {},
        source: MediaKind.png,
        writable: {'make', 'model', 'software', 'hostComputer'},
        present: {'hostComputer', 'software'},
        canRemove: true,
        hasTrack: false,
        manual: {},
      );
      final previous = GeneratedEdit(
        (model: profile, lens: lens),
        MetadataPatch(),
        settings,
        {},
      );
      GeneratedEdit next(RandomizationSettings config, Set<String> locks) =>
          generator.roll(
            prior: previous,
            settings: config,
            locks: locks,
            random: Random(91),
            now: noon,
          );
      expect(next(settings, {}).values.removals, {'hostComputer', 'software'});
      expect(next(settings, {'software'}).values.removals, {'hostComputer'});
      expect(next(settings, {'model'}).values.removals, {'software'});
      expect(
        next(
          const RandomizationSettings(randomizeSoftware: false),
          {},
        ).values.removals,
        {'hostComputer'},
      );
      expect(
        () => next(const RandomizationSettings(isoMax: 0), {}),
        throwsFormatException,
      );
      expect(previous.values.toMap(), MetadataPatch().toMap());
    },
  );

  test(
    'Recover a single historic preset record and isolate a damaged queue',
    () {
      final remove = MetadataPatch(removals: ['artist']);
      final p = SavedPreset(idFor(5), 'Trip', remove);
      final journal = RestoredWorkspace.read(
        {'presets': p.toMap(), 'queue': 'invalid'},
        [first],
      );
      expect(journal.presets.single.patch.removals, {'artist'});
      expect(journal.rejectedJobs, ['invalid']);
      expect(journal.isolated, 1);
      final combined = PresetBundle.merge(
        p,
        SavedPreset(idFor(6), 'Trip B', remove),
        'Cleanup',
      );
      expect(combined.patch.removals, {'artist'});
      expect(combined.patch.values, isEmpty);
      expect(commonValues(const []), isEmpty);
      final files = const NameOptions(style: NamingStyle.original)
          .plan([first], Random(93), noon);
      expect(files, {first.id: 'Trip'});
    },
  );

  test(
    'Batch counts distinguish waiting rows from files needing attention',
    () {
      final run = ProcessingRun(
        id: idFor(6),
        started: noon,
        files: [
          RunFile(idFor(1), WorkStage.failed, 1),
          RunFile(idFor(2), WorkStage.review, 1),
          RunFile(idFor(3), WorkStage.interrupted, 1),
          RunFile(idFor(4), WorkStage.skipped, 1),
        ],
        fields: ['make'],
        mixed: true,
        automatic: false,
      );
      expect(
        run.summary,
        '0 of 4 ready · 2 need attention · 1 waiting · 1 skipped',
      );
    },
  );
}
