// Dart · presets.dart · Flutter · versioned, data-only preset interchange
import 'dart:convert';

import '../camera_profiles.dart';
import '../media_models.dart';
import '../metadata_patch.dart';
import 'generation.dart';
import 'recovery.dart';

enum Workflow {
  location('Remove location', 'Clear GPS and direction'),
  privacy('Privacy cleanup', 'Choose what to remove'),
  correct('Correct capture date', 'Choose a date and time'),
  credit('Copyright information', 'Set a credit or rights statement'),
  camera('Camera metadata', 'Pick a camera profile and lens'),
  shift('Shift capture times', 'Correct each file by the same offset'),
  timezone('Adjust time zone', 'Update the UTC offset on photos'),
  rename('Rename files', 'Preview a pattern and sequence'),
  descriptions('Clear descriptions', 'Clear titles, credits and keywords'),
  inspect('Inspect only', 'Read original tags without processing');

  const Workflow(this.title, this.hint);
  final String title, hint;
}

class PresetBundle {
  static const limit = 500, maxBytes = 1048576;
  static void _sizeCheck(Object? data) {
    if (utf8.encode(jsonEncode(data)).length > maxBytes) {
      throw const FormatException('Choose a preset file up to 1 MB.');
    }
  }

  static void _keys(Object? data, Set<String> keys) {
    final value = objectMap(data);
    if (value.keys.any((k) => !keys.contains(k))) {
      throw const FormatException(
        'This preset contains unsupported instructions or fields.',
      );
    }
  }

  static void _patch(Object? raw) {
    _keys(raw, {'values', 'removals'});
    final p = objectMap(raw);
    final list = strings(p['removals']);
    if (list.toSet().length != list.length) {
      throw const FormatException('Duplicate removals.');
    }
  }

  static SavedPreset entry(Object? row) {
    try {
      final preset = objectMap(row);
      _keys(preset, {
        'schemaVersion',
        'id',
        'name',
        'patch',
        'favorite',
        'folder',
        'recipe',
      });
      _patch(preset['patch']);
      if (preset['recipe'] != null) {
        final rec = objectMap(preset['recipe']);
        _keys(rec, {
          'profileId',
          'cameraId',
          'settings',
          'overrides',
          'keepFields',
        });
        for (final id in ['profileId', 'cameraId']) {
          if (!RegExp(r'^[a-zA-Z0-9_-]{1,120}$')
              .hasMatch(requiredString(rec, id))) {
            throw const FormatException('Unsupported camera identifier.');
          }
        }
        if (rec['overrides'] != null) _patch(rec['overrides']);
        final settings = objectMap(rec['settings']);
        _keys(settings, const RandomizationSettings().toMap().keys.toSet());
        if (settings['sampling'] != null) {
          final opts = objectMap(settings['sampling']);
          _keys(opts, {'window', 'direction', 'software', 'lenses'});
          if (opts['window'] != null) {
            _keys(opts['window'], {'first', 'last', 'from', 'until'});
          }
        }
      }
      return SavedPreset.decode(row);
    } on TypeError {
      throw const FormatException('The preset contains an invalid value.');
    }
  }

  static List<SavedPreset> read(Map<String, Object?> raw) {
    _sizeCheck(raw);
    if (raw['schemaVersion'] != null) return [entry(raw)];
    _keys(raw, {'document', 'version', 'items'});
    final rows = raw['items'];
    if (raw['document'] != 'presets' ||
        raw['version'] != 1 ||
        rows is! List ||
        rows.isEmpty ||
        rows.length > limit) {
      throw const FormatException(
        'Choose a valid Metadata Editor preset file.',
      );
    }
    final result = rows.map(entry).toList(growable: false);
    final ids = result.map((p) => p.id.toLowerCase()).toSet();
    if (ids.length != result.length) {
      throw const FormatException('Duplicate preset IDs in this file.');
    }
    return result;
  }

  static Map<String, Object?> write(Iterable<SavedPreset> items) {
    final result = <String, Object?>{
      'document': 'presets',
      'version': 1,
      'items': items.map((e) => e.toMap()).toList(),
    };
    read(result);
    return result;
  }

  static bool includesLocation(SavedPreset p) {
    bool contains(MetadataPatch? patch) =>
        patch?.values.keys.any(linkedLocationFields.contains) == true;
    return contains(p.patch) ||
        contains(p.recipe?.overrides) ||
        p.recipe?.settings.latitude != null;
  }

  static List<SavedPreset> append(
    List<SavedPreset> existing,
    List<SavedPreset> incoming,
  ) {
    if (incoming.length + existing.length > limit) {
      throw const FormatException('You can keep up to 500 saved presets.');
    }
    final ids = existing.map((e) => e.id.toLowerCase()).toSet();
    final names = existing.map((e) => e.name.trim().toLowerCase()).toSet();
    final result = List.of(existing);
    for (final p in incoming) {
      var id = p.id;
      while (!ids.add(id.toLowerCase())) {
        id = newPlanId();
      }
      String name = p.name.trim();
      int suffix = 2;
      while (!names.add(name.toLowerCase())) {
        final tail = ' (${suffix++})';
        final buffer = StringBuffer();
        var length = tail.length;
        for (final scalar in p.name.trim().runes) {
          final r = String.fromCharCode(scalar);
          length += utf8.encode(r).length;
          if (length > 128) break;
          buffer.write(r);
        }
        name = '${buffer.toString().trimRight()}$tail';
      }
      result.add(p.revised(id: id, name: name));
    }
    return result;
  }

  static List<SavedPreset> filter(
    Iterable<SavedPreset> all,
    String query, {
    String? folder,
    bool favorites = false,
  }) {
    final term = query.toLowerCase().trim();
    return all
        .where(
          (item) =>
              (!favorites || item.favorite) &&
              (folder == null || item.folder == folder) &&
              ('${item.name} ${item.folder}'.toLowerCase().contains(term)),
        )
        .toList();
  }

  static SavedPreset merge(SavedPreset a, SavedPreset b, String name) {
    if (a.id == b.id) {
      throw const FormatException('Choose two different presets.');
    }
    if (a.recipe != null && b.recipe != null) {
      throw const FormatException('Choose at most one camera recipe.');
    }
    final first = b.recipe == null ? a : b;
    final second = first == a ? b : a;
    final one = first.patch, two = second.patch;
    final base = {...one.values.keys, ...one.removals},
        extra = {...two.values.keys, ...two.removals};
    if (extra
        .intersection(base)
        .any(
          (k) =>
              one.values[k] != two.values[k] ||
              one.removals.contains(k) != two.removals.contains(k),
        )) {
      throw const FormatException(
        'These presets change the same field in different ways.',
      );
    }
    final rec = first.recipe;
    // Recipes can specify edits which were absent in their sample file.
    // A merge must not silently overwrite these or combine different pins.
    final dependencies = {
      ...base,
      ...?rec?.keepFields,
      ...?rec?.overrides?.values.keys,
      ...?rec?.overrides?.removals,
      if (rec?.settings.latitude != null) ...linkedLocationFields,
    };
    if (rec != null && !extra.isDisjointFrom(dependencies)) {
      throw const FormatException(
        'This field already depends on the camera recipe.',
      );
    }
    for (final pair in [
      linkedLocationFields,
      linkedDateFields,
      linkedCameraFields,
    ]) {
      if (!dependencies.isDisjointFrom(pair) &&
          !extra.isDisjointFrom(pair) &&
          !base.containsAll(extra.intersection(pair))) {
        throw const FormatException(
          'These presets contain overlapping camera, date or location settings.',
        );
      }
    }
    final values = overridePatch(one, two);
    final combined = rec == null
        ? null
        : ProfileRecipe(
            rec.profileId,
            rec.cameraId,
            rec.settings,
            overrides: overridePatch(rec.overrides ?? MetadataPatch(), two),
            keepFields: rec.keepFields,
          );
    return SavedPreset.decode(
      SavedPreset(
        newPlanId(),
        name.trim(),
        values,
        recipe: combined,
        folder: a.folder,
      ).toMap(),
    );
  }
}

extension on Set<String> {
  bool isDisjointFrom(Set<String> other) => !any(other.contains);
}
