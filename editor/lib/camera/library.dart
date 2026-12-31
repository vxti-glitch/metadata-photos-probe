// Dart · library.dart · Flutter · bounded local camera preferences and document exchange
import 'dart:math';

import '../camera_profiles.dart';
import '../media_models.dart';
import '../metadata_patch.dart';

const _optics = {'fNumber', 'focalLength', 'focalLength35mm', 'lensModel'};
const _positions = {
  'front',
  'main',
  'ultra',
  'tele',
  'tele-3x',
  'tele-5x',
  'fixed',
};
final _safeId = RegExp(r'^[a-z0-9][a-z0-9-]{0,99}$');
final _customId = RegExp(r'^custom-[a-f0-9]{24}$');

String _string(Object? text) {
  if (text is! String ||
      text.trim().isEmpty ||
      text.length > 96 ||
      text.contains(
        RegExp(r'[\x00-\x1F\x7F-\x9F\u202A-\u202E\u2066-\u2069]'),
      )) {
    throw const FormatException('Use a readable name up to 96 characters.');
  }
  return text.trim();
}

String _newId() {
  final random = Random.secure();
  return 'custom-${List.generate(12, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join()}';
}

extension CameraDocument on CameraProfile {
  bool get isCustom => id.startsWith('custom-');
  Map<String, Object?> portable() => {
    'id': id,
    'brand': brand,
    'model': model,
    'make': make,
    'lensMake': lensMake,
    'cameras': [
      for (final c in cameras)
        {'position': c.id, 'name': c.name, 'fields': c.fields},
    ],
  };
}

/// Imported profiles never claim catalog evidence, inject URLs, change a built-in
/// profile, run a script or request changes outside the lens and device fields.
CameraProfile customCamera(Map<String, Object?> data, {bool restore = false}) {
  const keys = {'brand', 'model', 'make', 'lensMake', 'cameras', 'id'};
  final list = data['cameras'];
  if (data.keys.any((k) => !keys.contains(k)) ||
      list is! List ||
      list.isEmpty ||
      list.length > 7) {
    throw const FormatException('Choose a profile with one to seven lenses.');
  }
  final id = restore ? requiredString(data, 'id') : _newId();
  if (!_customId.hasMatch(id)) {
    throw const FormatException('Invalid profile identity.');
  }
  final positions = <String>{};
  final lenses = <ProfileCamera>[];
  for (final entry in list) {
    final lens = objectMap(entry);
    final position = requiredString(lens, 'position');
    final raw = objectMap(lens['fields']);
    if (lens.length != 3 ||
        !_positions.contains(position) ||
        !positions.add(position) ||
        raw.keys.any((key) => !_optics.contains(key)) ||
        raw.values.any((v) => v is! String && v is! num)) {
      throw const FormatException(
        'Use each camera position once and include lens fields only.',
      );
    }
    final fields = raw.cast<String, Object>();
    _string(fields['lensModel']);
    final problem = MetadataPatch(values: fields).validate();
    if (problem != null) throw FormatException(problem);
    lenses.add(
      ProfileCamera(position, _string(lens['name']), Map.unmodifiable(fields), {
        for (final k in fields.keys) k: 'custom',
      }, clearFields: _optics.difference(fields.keys.toSet())),
    );
  }
  return CameraProfile(
    id,
    _string(data['brand']),
    _string(data['model']),
    _string(data['make']),
    _string(data['lensMake']),
    List.unmodifiable(lenses),
    const [],
    const {},
    clearFields: const {'software', 'hostComputer'},
  );
}

class CameraLibrary {
  const CameraLibrary({
    this.custom = const [],
    this.favorites = const {},
    this.recent = const [],
    this.primary,
    this.lens,
    this.isolated = const [],
  });
  final List<CameraProfile> custom;
  final Set<String> favorites;
  final List<String> recent;
  final String? primary, lens;
  final List<Object?> isolated;
  static const limit = 50;

  List<CameraProfile> all(Iterable<CameraProfile> catalog) => [
    ...catalog.where((p) => !p.isCustom),
    ...custom,
  ];

  factory CameraLibrary.restore(Object? raw) {
    if (raw == null) return const CameraLibrary();
    try {
      final m = objectMap(raw);
      final models = m['custom'];
      if (m['version'] != 1 || models is! List || models.length > limit) {
        throw const FormatException('Unrecognized camera library.');
      }
      final rejected = <Object?>[
        if (m['isolated'] is List) ...(m['isolated'] as List),
      ];
      final accepted = <String, CameraProfile>{};
      for (final record in models) {
        try {
          final p = customCamera(objectMap(record), restore: true);
          if (accepted.containsKey(p.id)) throw const FormatException();
          accepted[p.id] = p;
        } on FormatException {
          rejected.add(record);
        }
      }
      Iterable<String> valid(String key) => m[key] is List
          ? (m[key] as List).whereType<String>().where(_safeId.hasMatch)
          : const [];
      final pinned = m['primary'], camera = m['lens'];
      final hasDefault =
          pinned is String &&
          _safeId.hasMatch(pinned) &&
          _positions.contains(camera);
      return CameraLibrary(
        custom: accepted.values.toList(),
        favorites: valid('favorites').take(150).toSet(),
        recent: valid('recent').toSet().take(8).toList(),
        primary: hasDefault ? pinned : null,
        lens: hasDefault ? camera as String : null,
        isolated: rejected,
      );
    } on FormatException {
      return CameraLibrary(isolated: [raw]);
    }
  }

  Map<String, Object?> toMap() => {
    'version': 1,
    'custom': [for (final item in custom) item.portable()],
    'favorites': favorites.toList(),
    'recent': recent,
    'primary': primary,
    'lens': lens,
    if (isolated.isNotEmpty) 'isolated': isolated,
  };

  CameraLibrary _change({
    List<CameraProfile>? profiles,
    Set<String>? stars,
    List<String>? used,
    String? prefer,
    String? position,
    bool reset = false,
  }) => CameraLibrary(
    custom: profiles ?? custom,
    favorites: stars ?? favorites,
    recent: used ?? recent,
    primary: reset ? null : prefer ?? primary,
    lens: reset ? null : position ?? lens,
    isolated: isolated,
  );
  CameraLibrary star(String key) => _change(
    stars: favorites.contains(key)
        ? ({...favorites}..remove(key))
        : {key, ...favorites},
  );
  CameraLibrary visit(String key) =>
      _change(used: {key, ...recent}.take(8).toList());
  CameraLibrary setDefault(CameraProfile? model, ProfileCamera? camera) {
    if (model != null && !model.cameras.contains(camera)) {
      throw const FormatException('Unknown lens.');
    }
    return _change(
      prefer: model?.id,
      position: camera?.id,
      reset: model == null,
    );
  }

  CameraLibrary add(Iterable<CameraProfile> profiles) {
    final next = [...custom, ...profiles];
    if (next.length > limit ||
        next.map((p) => p.id).toSet().length != next.length ||
        next.any((item) => !item.isCustom)) {
      throw const FormatException('Keep up to 50 distinct custom profiles.');
    }
    return _change(profiles: List.unmodifiable(next));
  }

  CameraLibrary remove(String key) => _change(
    profiles: custom.where((p) => p.id != key).toList(),
    stars: {...favorites}..remove(key),
    used: recent.where((id) => id != key).toList(),
    reset: primary == key,
  );

  static Map<String, Object?> document(Iterable<CameraProfile> profiles) => {
    'document': 'cameras',
    'version': 1,
    'profiles': [for (final p in profiles) p.portable()],
  };
  static List<CameraProfile> read(Map<String, Object?> document) {
    final list = document['profiles'];
    if (document.length != 3 ||
        document['document'] != 'cameras' ||
        document['version'] != 1 ||
        list is! List ||
        list.isEmpty ||
        list.length > limit) {
      throw const FormatException(
        'Choose an exported camera profile document.',
      );
    }
    return list.map((e) => customCamera(objectMap(e))).toList();
  }
}
