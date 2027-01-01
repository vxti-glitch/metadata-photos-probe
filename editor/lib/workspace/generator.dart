// Dart · generator.dart · Flutter · preview holds exactly what the editor will stage
import 'dart:math';

import '../camera_profiles.dart';
import '../media_models.dart';
import '../metadata_patch.dart';
import 'generation.dart';

typedef CameraPair = ({CameraProfile model, ProfileCamera lens});
String cameraKey(CameraPair choice) => '${choice.model.id}/${choice.lens.id}';

class GeneratedEdit {
  const GeneratedEdit(this.choice, this.values, this.settings, this.locked);
  final CameraPair? choice;
  final MetadataPatch values;
  final RandomizationSettings settings;
  final Set<String> locked;
}

Set<String> relatedKeys(String key) {
  if (linkedDateFields.contains(key)) return linkedDateFields;
  if (linkedCameraFields.contains(key)) return linkedCameraFields;
  if (key == 'latitude' || key == 'longitude') return {'latitude', 'longitude'};
  return {key};
}

Map<String, CameraPair> cameraChoices(List<CameraProfile> catalog) => {
  for (final p in catalog)
    for (final lens in p.cameras) '${p.id}/${lens.id}': (model: p, lens: lens),
};

class DraftGenerator {
  const DraftGenerator({
    required this.catalog,
    required this.source,
    required this.writable,
    required this.present,
    required this.canRemove,
    required this.hasTrack,
    required this.manual,
  });

  final Map<String, CameraPair> catalog;
  final Set<String> writable, present, manual;
  final MediaKind source;
  final bool canRemove, hasTrack;

  GeneratedEdit roll({
    required GeneratedEdit prior,
    required RandomizationSettings settings,
    required Set<String> locks,
    required Random random,
    required DateTime now,
    String? only,
  }) {
    final problem = settings.validate();
    if (problem != null) throw FormatException(problem);
    if (hasTrack && settings.latitude != null) {
      throw const FormatException(
        'This batch has a location track. Keep its original location.',
      );
    }
    final pool = settings.sampling.lenses;
    if (pool.any((id) => !catalog.containsKey(id))) {
      throw const FormatException('Choose available lenses in Advanced.');
    }
    final target = only == null ? null : relatedKeys(only);
    final preserved = {...manual, ...locks};
    final keepCamera = preserved.any(linkedCameraFields.contains);
    final changeCamera =
        !keepCamera &&
        (target == null || target.any(linkedCameraFields.contains));
    final pair = !changeCamera || pool.isEmpty
        ? prior.choice
        : catalog[pool[random.nextInt(pool.length)]];
    final next = MetadataPatch(
      values: prior.values.values,
      removals: prior.values.removals,
    );
    final result = {...next.values};
    final removals = {...next.removals};
    // With no known model only independent date, exposure and location fields qualify.
    // A movie can be first in a mixed batch. Generate one shared location,
    // including its direction when at least one destination can store it.
    final includeDirection = writable.contains('imageDirection');
    final raw = pair == null
        ? settings.independent(
            source,
            random,
            now,
            includePhotoDirection: includeDirection,
          )
        : settings.generate(
            pair.model,
            pair.lens,
            source,
            random,
            now,
            includePhotoDirection: includeDirection,
          );
    final candidates = {
      ...linkedDateFields,
      ...linkedCameraFields,
      ...linkedLocationFields,
      'software',
      'iso',
      'exposureTime',
      'flash',
      'exposureCompensation',
      'meteringMode',
    };
    final clear = pair == null || !canRemove
        ? <String>{}
        : {
            ...pair.model.clearFields,
            ...pair.lens.clearFields,
            'hostComputer',
            'software',
            'lensMake',
          };
    for (final k in candidates) {
      if ((target != null && !target.contains(k)) ||
          preserved.contains(k) ||
          (!changeCamera && linkedCameraFields.contains(k)) ||
          (linkedDateFields.contains(k) &&
              preserved.any(linkedDateFields.contains)) ||
          (linkedLocationFields.contains(k) &&
              preserved.any(linkedLocationFields.contains)) ||
          (!writable.contains(k) && !linkedDateFields.contains(k))) {
        continue;
      }
      result.remove(k);
      removals.remove(k);
      final value = raw.values[k];
      if (value != null) {
        result[k] = value;
      } else if (clear.contains(k) &&
          present.contains(k) &&
          (k != 'software' || settings.randomizeSoftware)) {
        removals.add(k);
      }
    }
    final output = MetadataPatch(values: result, removals: removals);
    if (output.values.isNotEmpty || removals.isNotEmpty) {
      final invalid = output.validate();
      if (invalid != null) throw FormatException(invalid);
    }
    return GeneratedEdit(pair, output, settings, Set.unmodifiable(locks));
  }
}

class EditHistory<T> {
  EditHistory(this.signature, {this.limit = 50});
  final String Function(T) signature;
  final int limit;
  final _past = <T>[], _future = <T>[];
  T? _current;
  String? _key;
  bool get canUndo => _past.isNotEmpty;
  bool get canRedo => _future.isNotEmpty;
  void observe(T current) {
    final key = signature(current);
    if (_key == key) return;
    if (_current != null) _past.add(_current as T);
    if (_past.length > limit) _past.removeAt(0);
    _current = current;
    _key = key;
    _future.clear();
  }

  T? peek({bool redo = false}) => (redo ? _future : _past).lastOrNull;
  T? step({bool redo = false}) {
    final src = redo ? _future : _past;
    if (src.isEmpty || _current == null) return null;
    (redo ? _past : _future).add(_current as T);
    final entry = src.removeLast();
    _key = signature(entry);
    _current = entry;
    return entry;
  }

  void clear() {
    _past.clear();
    _future.clear();
    _key = null;
    _current = null;
  }
}

CameraPair resolveProfileRecipe(
  ProfileRecipe recipe,
  Map<String, CameraPair> choices,
  Random random,
) {
  final lenses = recipe.settings.sampling.lenses;
  final fixed = '${recipe.profileId}/${recipe.cameraId}';
  final available = lenses.isEmpty ? [fixed] : lenses;
  if (available.any((id) => !choices.containsKey(id))) {
    throw const FormatException(
      'A camera in this preset is unavailable. Restore that profile or choose another preset.',
    );
  }
  return choices[available[random.nextInt(available.length)]]!;
}
