// Dart · boundary_matrix.dart · Flutter host · batch names, dates and numeric receipts
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/metadata_dates.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/workspace/filenames.dart';

import '../fake_media_bridge.dart';
import '../simulator_fields.dart';

void main() {
  final items = List.generate(
    100,
    (i) =>
        fixture(id: '00000000-0000-4000-8000-${i.toString().padLeft(12, '0')}'),
  );
  final now = DateTime.utc(2026, 12, 31, 23, 59, 59);
  test('every duplicate name in a long template preview is reservable', () {
    for (final base in [
      'x' * 136,
      'ñ' * 68,
      '春' * 45 + 'a',
      'e\u0301' * 45 + 'a',
      '${'q' * 132}${'東京'.substring(0, 1)}a',
    ]) {
      final plan = NameOptions(
        style: NamingStyle.custom,
        template: base,
      ).plan(items, Random(123), now);
      expect(plan.values.first, base);
      expect(plan.values.toSet().length, 100);
      for (final e in plan.values) {
        expect(
          validStem(e, maxBytes: 136),
          true,
          reason: 'reservation length ${utf8.encode(e).length}',
        );
      }
    }
  });
  test('offset conversion keeps one instant across photos and movies', () {
    int passed = 0;
    for (final offset in [
      '-14:00',
      '-12:00',
      '-09:30',
      '-05:00',
      '-03:30',
      '+00:00',
      '+03:30',
      '+05:30',
      '+05:45',
      '+08:45',
      '+12:45',
      '+13:00',
      '+14:00',
    ]) {
      for (final value in [
        '1905-01-01T00:00:01',
        '1999-12-31T23:59:59',
        '2000-02-29T12:12:12',
        '2026-03-08T02:30:00',
        '2026-11-01T01:00:00',
        '2028-02-29T23:59:59',
        '2040-02-06T06:28:16',
        '2099-12-31T23:59:59',
      ]) {
        final stamp = DateTime.parse(value + offset);
        final src = MetadataPatch(
          values: {
            for (final key in sharedDateOffsets.keys)
              key: value.replaceAll('-', ':').replaceAll('T', ' '),
            for (final key in sharedDateOffsets.values) key: offset,
          },
        );
        final film = resolveMovieHeaderDates(datesForMedia(src, image: false));
        expect(film.values.length, 9);
        for (final v in film.values.values) {
          expect(DateTime.parse(v as String), stamp);
        }
        for (final dst in ['+14:00', '-12:00', '+05:45', '-03:30', '+00:00']) {
          final back = datesForMedia(
            film,
            image: true,
            keptOffsets: {for (final k in sharedDateOffsets.values) k: dst},
          );
          expect(back.values.length, 6);
          final again = datesForMedia(back, image: false);
          expect(again.equivalent(film), true);
          passed++;
        }
      }
    }
    stdout.writeln('Date conversion round trips: $passed');
  });
  test('thousands of GPS, ISO, and fraction combinations survive JSON on all formats', () {
    final r = Random(89578);
    for (final kind in MediaKind.values) {
      final fields = kind.isImage ? imageFields : videoFields;
      for (int i = 0; i < 2400; i++) {
        final options = RandomizationSettings(
          isoMin: 1,
          isoMax: 65535,
          pastDays: 36500,
          shutters: const [1e-9, 1 / 6000, 1 / 120, 1 / 24, 86400],
          latitude: [90.0, -90.0, 0.0, -35.35, 45.125][i % 5],
          longitude: [-180.0, 180.0, 179.8, -1.4][i % 4],
          altitude: i.isEven ? -100000 : 100000,
          locationRadiusMeters: i.isEven ? 0 : 100000,
        );
        final a = RandomizationSettings.decode(
          jsonDecode(jsonEncode(options.toMap())),
        ).independent(kind, r, now);
        final p = MetadataPatch(
          values: {
            for (final e in a.values.entries)
              if (fields.contains(e.key)) e.key: e.value,
          },
        );
        expect(p.validate(image: kind.isImage), isNull);
        final q = MetadataPatch.decode(jsonDecode(jsonEncode(p.toMap())));
        expect(p.equivalent(q), true);
        expect(p.values['longitude'], inInclusiveRange(-180, 180));
        expect(p.values['latitude'], inInclusiveRange(-90, 90));
      }
    }
  });
}
