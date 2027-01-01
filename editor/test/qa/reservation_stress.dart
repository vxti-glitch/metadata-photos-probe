// Dart · reservation_stress.dart · Flutter · filenames before the iOS channel
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/workspace/filenames.dart';

import '../fake_media_bridge.dart';
import '../workspace_recovery_test.dart' show idFor;

void main() {
  test('compare exact suffix selection to a separate first-free search', () {
    final now = DateTime.utc(2026, 12, 31, 23, 59, 59);
    final random = Random(23693);
    int stamps = 0;
    for (final kinds in [
      <MediaKind>[MediaKind.jpeg],
      MediaKind.values,
    ]) {
      final entries = List.generate(
        100,
        (i) => fixture(id: idFor(i + 1), kind: kinds[i % kinds.length]),
      );
      for (final option in [
        const NameOptions(style: NamingStyle.digits, padding: 1),
        const NameOptions(
          style: NamingStyle.custom,
          template: 'p{number}',
          padding: 1,
        ),
        const NameOptions(style: NamingStyle.camera),
        const NameOptions(style: NamingStyle.timestamp),
      ]) {
        for (var k = 0; k < 30; k++) {
          final seed = random.nextInt(2000000);
          final optionsRandom = Random(seed);
          final got = option.plan(entries, Random(seed), now);
          final reserved = <String>{};
          for (final e in entries) {
            int raw = option.style == NamingStyle.camera
                ? 1000 + optionsRandom.nextInt(9000)
                : optionsRandom.nextInt(pow(10, option.padding).toInt());
            final root = switch (option.style) {
              NamingStyle.custom => 'p$raw',
              NamingStyle.timestamp => '20261231_235959',
              NamingStyle.camera => 'IMG_$raw',
              _ => raw.toString(),
            };
            String chosen = root;
            var count = 1;
            while (!reserved.add('$chosen.${extensionFor(e)}')) {
              count++;
              chosen = option.style == NamingStyle.camera
                  ? 'IMG_${1000 + ((raw - 1000 + count - 1) % 9000)}'
                  : '$root-$count';
            }
            expect(got[e.id], chosen);
            stamps++;
          }
        }
      }
    }
    stdout.writeln('Names comparable to independent reference: $stamps');
  });
  test('repeat 100 identical lengthy Unicode names 100 times', () {
    final now = DateTime.utc(2026, 1, 1);
    final inputs = List.generate(100, (i) => fixture(id: idFor(i + 1)));
    final random = Random(112358);
    final pattern = NameOptions(
      style: NamingStyle.custom,
      template: 'e\u0301' * 45 + 'A',
    );
    final timings = <int>[];
    for (var i = 0; i < 110; i++) {
      final clock = Stopwatch()..start();
      final names = pattern.plan(inputs, random, now);
      clock.stop();
      if (i >= 10) timings.add(clock.elapsedMicroseconds);
      expect(names.values.toSet(), hasLength(100));
      expect(names.values.every((v) => utf8.encode(v).length <= 136), isTrue);
    }
    timings.sort();
    stdout.writeln(
      '100 names, 100 runs, Windows test microseconds median ${timings[49]}, p95 ${timings[94]}, max ${timings.last}',
    );
  });
}
