// Dart · movie_header_dates_test.dart · Flutter · one intent per QuickTime header
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/metadata_dates.dart';
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/workspace/override_editor.dart';

void main() {
  const start = '2025-04-10T10:00:00Z';
  const later = '2026-05-15T11:00:00Z';
  for (final pair in const [
    ('createDate', 'movieCreateDate'),
    ('modifyDate', 'movieModifyDate'),
  ]) {
    final (common, movie) = pair;
    final generated = MetadataPatch(
      values: {common: start, movie: start, 'trackCreateDate': start},
    );
    for (final key in [common, movie]) {
      final other = key == movie ? common : movie;
      test('restoring $key keeps both spellings of this movie header', () {
        final decision = FileOverride(
          MetadataPatch(values: {other: later}),
          {},
        ).restore(key, video: true);
        final result = decision.applyTo(generated, video: true);
        expect(result.values, {'trackCreateDate': start});
        expect(result.removals, isEmpty);
      });
      test(
        'one per-file $key decision supersedes only the automatic alias',
        () {
          for (final item in [
            MetadataPatch(values: {key: later}),
            MetadataPatch(removals: [key]),
          ]) {
            final result = FileOverride(
              item,
              {},
            ).applyTo(generated, video: true);
            expect(result.values, {...item.values, 'trackCreateDate': start});
            expect(result.removals, item.removals);
          }
        },
      );
      test(
        'manual $key wins over a generated alias and shared Keep controls both',
        () {
          final patch = MetadataPatch(values: {other: start, key: later});
          expect(resolveMovieHeaderDates(patch, explicit: {key}).values, {
            key: later,
          });
          final kept = resolveMovieHeaderDates(
            MetadataPatch(values: {other: start}),
            explicit: {key},
            keep: {key},
          );
          expect(kept.values, isEmpty);
          expect(kept.removals, isEmpty);
        },
      );
    }
    test('conflicting explicit $movie dates cannot reach processing', () {
      final decisions = {movie, common};
      for (final patch in [
        MetadataPatch(values: {movie: start, common: later}),
        MetadataPatch(values: {movie: start}, removals: [common]),
        MetadataPatch(values: {common: start}, removals: [movie]),
      ]) {
        expect(
          () => resolveMovieHeaderDates(patch, explicit: decisions),
          throwsFormatException,
        );
      }
      final same = MetadataPatch(
        values: {common: start, movie: '2025-04-10T12:00:00+02:00'},
      );
      expect(
        resolveMovieHeaderDates(same, explicit: decisions).values,
        same.values,
      );
    });
    test(
      'a second-level change overrides the matching shared $movie intent',
      () {
        final separate = FileOverride(MetadataPatch(values: {movie: later}), {
          common,
        });
        expect(separate.applyTo(generated, video: true).values, {
          'trackCreateDate': start,
          movie: later,
        });
        final image = FileOverride(
          MetadataPatch(values: {common: '2026:05:15 11:00:00'}),
          {},
        );
        expect(image.applyTo(MetadataPatch(), video: false).values, {
          common: '2026:05:15 11:00:00',
        });
      },
    );
  }
  test('movie headers reserve zero for removal, camera date can predate the header epoch', () {
    for (final key in {...movieDateKeys, 'createDate', 'modifyDate'}) {
      for (final value in [
        '1904-01-01T00:00:00Z',
        '1904-01-01T01:00:00.600+01:00',
        '1903-12-01T00:00:00Z',
      ]) {
        expect(
          () => resolveMovieHeaderDates(MetadataPatch(values: {key: value})),
          throwsFormatException,
        );
      }
      expect(
        resolveMovieHeaderDates(
          MetadataPatch(values: {key: '1904-01-01T00:00:01Z'}),
        ).values,
        contains(key),
      );
    }
    expect(
      resolveMovieHeaderDates(
        MetadataPatch(values: {'dateTimeOriginal': '1890-02-02T08:00:00Z'}),
      ).values,
      contains('dateTimeOriginal'),
    );
  });
}
