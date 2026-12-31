// Dart · places.dart · Flutter · local-only reusable coordinates
import 'dart:math';

import '../camera_profiles.dart';
import '../media_models.dart';
import '../metadata_patch.dart';
import 'generation.dart';

enum LocationAction { set, remove, keep }

typedef PinChange = ({LocationAction action, Place? place});

class Place {
  const Place(
    this.latitude,
    this.longitude, {
    this.radius = 0,
    this.altitude,
    this.direction,
    this.name = '',
  });

  final double latitude, longitude, radius;
  final double? altitude, direction;
  final String name;

  String get pair =>
      '${latitude.toStringAsFixed(6)}, ${longitude.toStringAsFixed(6)}';
  String get cardinal =>
      '${latitude.abs().toStringAsFixed(6)}°${latitude < 0 ? 'S' : 'N'}, ${longitude.abs().toStringAsFixed(6)}°${longitude < 0 ? 'W' : 'E'}';
  Place named(String label) => Place(
    latitude,
    longitude,
    radius: radius,
    altitude: altitude,
    direction: direction,
    name: label.trim(),
  );
  Map<String, Object?> toMap() => {
    'latitude': latitude,
    'longitude': longitude,
    'name': name,
    'radius': radius,
    if (altitude != null) 'altitude': altitude,
    if (direction != null) 'direction': direction,
  };
  void validate() {
    final issue = MetadataPatch(
      values: {
        'latitude': latitude,
        'longitude': longitude,
        'altitude': ?altitude,
        'imageDirection': ?direction,
      },
    ).validate();
    if (issue != null) throw FormatException(issue);
    if (!radius.isFinite || radius < 0 || radius > 100000) {
      throw const FormatException(
        'Radius must be between 0 and 100,000 metres.',
      );
    }
    if (name.length > 64 || name.contains(RegExp(r'[\x00-\x1f\x7f]'))) {
      throw const FormatException('Use a short place name.');
    }
  }

  factory Place.parse(String raw) {
    if (raw.length > 128) throw const FormatException('Paste two coordinates.');
    final m = RegExp(
      r'^\s*([+-]?(?:\d+(?:\.\d*)?|\.\d+))\s*°?\s*([NS]?)\s*(?:[,;]|\s)\s*([+-]?(?:\d+(?:\.\d*)?|\.\d+))\s*°?\s*([EW]?)\s*$',
      caseSensitive: false,
    ).firstMatch(raw.replaceAll('−', '-'));
    if (m == null) {
      throw const FormatException(
        'Paste latitude and longitude, separated by a comma.',
      );
    }
    double read(int i) {
      final v = double.parse(m[i]!);
      final suffix = m[i + 1]!.toUpperCase();
      if (suffix.isEmpty) return v;
      if (m[i]!.startsWith('-') || m[i]!.startsWith('+')) {
        throw const FormatException('Use either a sign or compass letters.');
      }
      return ['S', 'W'].contains(suffix) ? -v : v;
    }

    return Place(read(1), read(3))..validate();
  }
  factory Place.decode(Object? input) {
    final map = objectMap(input);
    double read(String k) {
      final v = map[k];
      if (v is! num) throw const FormatException('Check saved place.');
      return v.toDouble();
    }

    return Place(
      read('latitude'),
      read('longitude'),
      name: requiredString(map, 'name'),
      radius: read('radius'),
      altitude: map['altitude'] == null ? null : read('altitude'),
      direction: map['direction'] == null ? null : read('direction'),
    )..validate();
  }

  MetadataPatch sample(Random random, Set<String> allowed) {
    validate();
    final config = RandomizationSettings(
      randomizeDates: false,
      randomizeExposure: false,
      randomizeSoftware: false,
      latitude: latitude,
      longitude: longitude,
      altitude: altitude,
      locationRadiusMeters: radius,
      sampling: SamplingOptions(direction: direction),
    );
    final values = config
        .independent(MediaKind.jpeg, random, DateTime.now())
        .values;
    return MetadataPatch(
      values: {
        for (final k in linkedLocationFields)
          if (allowed.contains(k) && values[k] != null) k: values[k]!,
      },
    );
  }
}

class PlaceBook {
  const PlaceBook({
    this.saved = const [],
    this.recent = const [],
    this.rejected = const [],
  });
  final List<Place> saved, recent;
  final List<Object?> rejected;
  Map<String, Object?> toMap() => {
    'version': 1,
    'saved': saved.map((e) => e.toMap()).toList(),
    'recent': recent.map((e) => e.toMap()).toList(),
    if (rejected.isNotEmpty) 'rejected': rejected,
  };
  factory PlaceBook.read(Object? value) {
    if (value == null) return const PlaceBook();
    if (value is! Map || value['version'] != 1) {
      return PlaceBook(rejected: [value]);
    }
    final rejected = <Object?>[
      if (value['rejected'] is List) ...value['rejected'] as List,
    ];
    List<Place> items(String key, int maximum) {
      final list = value[key];
      if (list is! List) {
        if (list != null) rejected.add(list);
        return [];
      }
      final out = <Place>[];
      for (final raw in list) {
        try {
          final parsed = Place.decode(raw);
          if (out.length >= maximum || out.any((e) => e.pair == parsed.pair)) {
            rejected.add(raw);
            continue;
          }
          out.add(parsed);
        } on FormatException {
          rejected.add(raw);
        }
      }
      return List.unmodifiable(out);
    }

    final pins = items('saved', 50);
    final visits = items('recent', 10);
    return PlaceBook(saved: pins, recent: visits, rejected: rejected);
  }
  PlaceBook visit(Place point) {
    point.validate();
    return PlaceBook(
      saved: saved,
      rejected: rejected,
      recent: [
        point,
        ...recent.where((e) => e.pair != point.pair),
      ].take(10).toList(),
    );
  }

  PlaceBook star(Place point) {
    point.validate();
    final remaining = saved.where((e) => e.pair != point.pair).toList();
    if (remaining.length >= 50) {
      throw const FormatException(
        'You have 50 favorites. Remove one to add a place.',
      );
    }
    return PlaceBook(
      saved: [point, ...remaining],
      recent: recent,
      rejected: rejected,
    );
  }

  PlaceBook forget(Place point) => PlaceBook(
    saved: saved.where((e) => e.pair != point.pair).toList(),
    recent: recent,
    rejected: rejected,
  );
  PlaceBook clearRecent() => PlaceBook(saved: saved, rejected: rejected);
}
