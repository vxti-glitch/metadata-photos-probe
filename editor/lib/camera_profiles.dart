import 'dart:convert';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';

import 'media_models.dart';
import 'metadata_patch.dart';
import 'workspace/generation.dart';

class CameraProfile {
  CameraProfile(
    this.id,
    this.brand,
    this.model,
    this.make,
    this.lensMake,
    this.cameras,
    this.sources,
    this.randomization, {
    this.clearFields = const {},
  });
  final String id, brand, model, make, lensMake;
  final List<ProfileCamera> cameras;
  final List<String> sources;
  final Map<String, Object?> randomization;
  final Set<String> clearFields;
  factory CameraProfile.decode(Object? raw) {
    final m = objectMap(raw);
    final cameras = m['cameras'];
    if (cameras is! List || cameras.isEmpty) {
      throw const FormatException('No cameras in profile.');
    }
    return CameraProfile(
      requiredString(m, 'id'),
      requiredString(m, 'brand'),
      requiredString(m, 'model'),
      requiredString(m, 'make'),
      requiredString(m, 'lensMake'),
      cameras.map(ProfileCamera.decode).toList(),
      strings(m['sources']),
      objectMap(m['randomization']),
      clearFields: strings(m['clearFields'] ?? <String>[]).toSet(),
    );
  }
}

class ProfileCamera {
  ProfileCamera(
    this.id,
    this.name,
    this.fields,
    this.evidence, {
    this.clearFields = const {},
  });
  final String id, name;
  final Map<String, Object> fields;
  final Map<String, String> evidence;
  final Set<String> clearFields;
  factory ProfileCamera.decode(Object? raw) {
    final m = objectMap(raw);
    final fields = objectMap(m['fields']);
    if (fields.values.any((v) => v is! String && v is! num && v is! bool)) {
      throw const FormatException('Invalid camera fields.');
    }
    return ProfileCamera(
      requiredString(m, 'id'),
      requiredString(m, 'name'),
      fields.map((k, v) => MapEntry(k, v as Object)),
      stringMap(m['fieldEvidence']),
      clearFields: strings(m['clearFields'] ?? <String>[]).toSet(),
    );
  }
}

Future<List<CameraProfile>>? _cachedCatalog;
// Frozen with each new plan. Loading a different catalog with stale code must
// never label a job with the wrong revision.
const cameraCatalogRevision = '2026-12-31';
List<CameraProfile>? _loadedCatalog;
Future<List<CameraProfile>> loadCameraProfiles() => _loadedCatalog != null
    ? SynchronousFuture(_loadedCatalog!)
    : (_cachedCatalog ??= _readCameraProfiles().whenComplete(() {
        // Share only the in-flight read. A failed asset request must be retryable.
        _cachedCatalog = null;
      }));
Future<List<CameraProfile>> _readCameraProfiles() async {
  final m = objectMap(
    jsonDecode(
      await rootBundle.loadString('assets/camera_profiles.json', cache: false),
    ),
  );
  if (m['schemaVersion'] != 1 ||
      m['revision'] != cameraCatalogRevision ||
      m['profiles'] is! List) {
    throw const FormatException('Incompatible camera catalog.');
  }
  final profiles = (m['profiles'] as List).map(CameraProfile.decode).toList();
  if (profiles.map((p) => p.id).toSet().length != profiles.length) {
    throw const FormatException('Duplicate camera profiles.');
  }
  _loadedCatalog = List.unmodifiable(profiles);
  return _loadedCatalog!;
}

class RandomizationSettings {
  const RandomizationSettings({
    this.isoMin = 40,
    this.isoMax = 1000,
    this.pastDays = 365,
    this.shutters = const [
      1 / 24,
      1 / 30,
      1 / 60,
      1 / 120,
      1 / 240,
      1 / 500,
      1 / 1000,
    ],
    this.randomizeExposure = true,
    this.randomizeDates = true,
    this.randomizeSoftware = true,
    this.latitude,
    this.longitude,
    this.altitude,
    this.locationRadiusMeters = 50,
    this.sampling = const SamplingOptions(),
  });
  final int isoMin, isoMax, pastDays;
  final List<double> shutters;
  final bool randomizeExposure, randomizeDates, randomizeSoftware;
  final double? latitude, longitude, altitude;
  final double locationRadiusMeters;
  final SamplingOptions sampling;
  String? validate() {
    if (isoMin < 1 ||
        isoMax > 65535 ||
        isoMax < isoMin ||
        pastDays < 0 ||
        pastDays > 36500 ||
        shutters.isEmpty ||
        shutters.length > 100 ||
        shutters.any((s) => !s.isFinite || s < 1e-9 || s > 86400)) {
      return 'Check the ISO, shutter and date ranges.';
    }
    return locationProblem ?? sampling.validate();
  }

  String? get locationProblem {
    if ((latitude == null) != (longitude == null) ||
        (latitude != null &&
            (!latitude!.isFinite ||
                latitude!.abs() > 90 ||
                !longitude!.isFinite ||
                longitude!.abs() > 180)) ||
        !locationRadiusMeters.isFinite ||
        locationRadiusMeters < 0 ||
        locationRadiusMeters > 100000 ||
        (altitude != null &&
            (!altitude!.isFinite || altitude!.abs() > 100000))) {
      return 'Check the location and radius.';
    }
    if (latitude == null && (altitude != null || sampling.direction != null)) {
      return 'Choose a location before adding altitude or direction.';
    }
    return null;
  }

  RandomizationSettings withoutLocation() => RandomizationSettings.decode({
    ...toMap(),
    'latitude': null,
    'longitude': null,
    'altitude': null,
    'locationRadiusMeters': 50,
    'sampling': {...sampling.toMap(), 'direction': null},
  });
  RandomizationSettings withoutLensPool() => RandomizationSettings.decode({
    ...toMap(),
    'sampling': {...sampling.toMap(), 'lenses': <String>[]},
  });

  DateTime selectDate(Random random, DateTime now) =>
      sampling.window?.sample(random) ??
      now.subtract(
        Duration(seconds: random.nextInt(max(1, pastDays * 86400 + 1))),
      );

  RandomizationSettings withAutomaticDates(bool enabled) =>
      RandomizationSettings.decode({...toMap(), 'randomizeDates': enabled});
  Map<String, Object?> toMap() => {
    'isoMin': isoMin,
    'isoMax': isoMax,
    'pastDays': pastDays,
    'shutters': shutters,
    'randomizeExposure': randomizeExposure,
    'randomizeDates': randomizeDates,
    'randomizeSoftware': randomizeSoftware,
    'latitude': latitude,
    'longitude': longitude,
    'altitude': altitude,
    'locationRadiusMeters': locationRadiusMeters,
    'sampling': sampling.toMap(),
  };
  factory RandomizationSettings.decode(Object? raw) {
    final m = objectMap(raw);
    num number(String key) {
      final value = m[key];
      if (value is! num || !value.isFinite) {
        throw const FormatException('Invalid randomization number.');
      }
      return value;
    }

    int integer(String key) {
      final v = number(key);
      if (v != v.roundToDouble()) {
        throw const FormatException('Invalid integer.');
      }
      return v.toInt();
    }

    bool flag(String key) {
      final value = m[key];
      if (value is! bool) {
        throw const FormatException('Invalid randomization option.');
      }
      return value;
    }

    double? optional(String key) =>
        m[key] == null ? null : number(key).toDouble();
    final shutters = m['shutters'];
    if (shutters is! List ||
        shutters.length > 100 ||
        shutters.any((v) => v is! num)) {
      throw const FormatException('Invalid shutter choices.');
    }
    final settings = RandomizationSettings(
      isoMin: integer('isoMin'),
      isoMax: integer('isoMax'),
      pastDays: integer('pastDays'),
      shutters: shutters.cast<num>().map((v) => v.toDouble()).toList(),
      randomizeExposure: flag('randomizeExposure'),
      randomizeDates: flag('randomizeDates'),
      randomizeSoftware: flag('randomizeSoftware'),
      latitude: optional('latitude'),
      longitude: optional('longitude'),
      altitude: optional('altitude'),
      locationRadiusMeters: number('locationRadiusMeters').toDouble(),
      sampling: m['sampling'] == null
          ? const SamplingOptions()
          : SamplingOptions.decode(m['sampling']),
    );
    final invalid = settings.validate();
    if (invalid != null) throw FormatException(invalid);
    return settings;
  }
  MetadataPatch generate(
    CameraProfile profile,
    ProfileCamera camera,
    MediaKind kind,
    Random random,
    DateTime now, {
    Set<String>? supportedFields,
    bool includePhotoDirection = false,
  }) {
    final invalid = validate();
    if (invalid != null) throw FormatException(invalid);
    final values = <String, Object>{
      'make': profile.make,
      'model': profile.model,
      'lensMake': profile.lensMake,
      ...camera.fields,
    };
    if (!profile.id.startsWith('custom-') &&
        profile.brand == 'Apple' &&
        profile.model.startsWith('iPhone')) {
      values['hostComputer'] = 'iPhone';
    }
    values.addAll(
      independent(
        kind,
        random,
        now,
        includePhotoDirection: includePhotoDirection,
      ).values,
    );
    if (randomizeSoftware && sampling.software.isEmpty) {
      final versions = profile.randomization['software'];
      if (versions is List && versions.isNotEmpty) {
        values['software'] =
            versions[random.nextInt(versions.length)] as String;
      }
    }
    if (supportedFields != null) {
      values.removeWhere((key, value) => !supportedFields.contains(key));
    }
    return MetadataPatch(values: values);
  }

  MetadataPatch independent(
    MediaKind kind,
    Random random,
    DateTime now, {
    bool includePhotoDirection = false,
  }) {
    final invalid = validate();
    if (invalid != null) throw FormatException(invalid);
    final values = <String, Object>{};
    if (randomizeExposure) {
      values.addAll({
        'iso': isoMin + random.nextInt(isoMax - isoMin + 1),
        'exposureTime': shutters[random.nextInt(shutters.length)],
        'exposureCompensation': 0,
        'meteringMode': 5,
        'flash': 16,
      });
    }
    if (randomizeSoftware) {
      final versions = sampling.software;
      if (versions.isNotEmpty) {
        values['software'] = versions[random.nextInt(versions.length)];
      }
    }
    if (randomizeDates) {
      final date = selectDate(random, now);
      String two(int v) => v.toString().padLeft(2, '0');
      final dateText =
          '${date.year}:${two(date.month)}:${two(date.day)} ${two(date.hour)}:${two(date.minute)}:${two(date.second)}';
      final offset = date.timeZoneOffset;
      final minutes = offset.inMinutes.abs();
      final offsetText =
          '${offset.isNegative ? '-' : '+'}${two(minutes ~/ 60)}:${two(minutes % 60)}';
      if (kind.isImage) {
        values.addAll({
          'dateTimeOriginal': dateText,
          'createDate': dateText,
          'modifyDate': dateText,
          'offsetTime': offsetText,
          'offsetTimeOriginal': offsetText,
          'offsetTimeDigitized': offsetText,
        });
      } else {
        final videoIso =
            '${date.year}-${two(date.month)}-${two(date.day)}T${two(date.hour)}:${two(date.minute)}:${two(date.second)}$offsetText';
        for (final key in [
          'dateTimeOriginal',
          'createDate',
          'modifyDate',
          'movieCreateDate',
          'movieModifyDate',
          'trackCreateDate',
          'trackModifyDate',
          'mediaCreateDate',
          'mediaModifyDate',
        ]) {
          values[key] = videoIso;
        }
      }
    }
    if (latitude != null && longitude != null) {
      // Follow a great circle so a radius remains bounded near the poles.
      final arc = sqrt(random.nextDouble()) * locationRadiusMeters / 6371008.8;
      final angle = random.nextDouble() * 2 * pi;
      final start = latitude! * pi / 180;
      final end = asin(
        (sin(start) * cos(arc) + cos(start) * sin(arc) * cos(angle)).clamp(
          -1.0,
          1.0,
        ),
      );
      final delta = atan2(
        sin(angle) * sin(arc) * cos(start),
        cos(arc) - sin(start) * sin(end),
      );
      values['latitude'] = arc == 0 ? latitude! : end * 180 / pi;
      values['longitude'] = arc == 0
          ? longitude!
          : ((longitude! + delta * 180 / pi + 540) % 360) - 180;
      if (altitude != null) values['altitude'] = altitude!;
      if (sampling.direction != null &&
          (kind.isImage || includePhotoDirection)) {
        values['imageDirection'] = sampling.direction!;
      }
    }
    return MetadataPatch(values: values);
  }
}

class SavedPreset {
  SavedPreset(
    this.id,
    this.name,
    this.patch, {
    this.recipe,
    this.folder = '',
    this.favorite = false,
  });
  final String folder;
  final bool favorite;
  SavedPreset revised({
    String? id,
    String? name,
    String? folder,
    bool? favorite,
  }) => SavedPreset.decode({
    ...toMap(),
    'id': id ?? this.id,
    'name': (name ?? this.name).trim(),
    'folder': (folder ?? this.folder).trim(),
    'favorite': favorite ?? this.favorite,
  });
  final String id, name;
  final MetadataPatch patch;
  final ProfileRecipe? recipe;
  Map<String, Object?> toMap() => {
    'schemaVersion': 1,
    if (folder.isNotEmpty) 'folder': folder,
    if (favorite) 'favorite': true,
    'id': id,
    'name': name,
    'patch': patch.toMap(),
    if (recipe != null) 'recipe': recipe!.toMap(),
  };
  factory SavedPreset.decode(Object? raw) {
    final m = objectMap(raw);
    if (m['schemaVersion'] != 1) {
      throw const FormatException('Unsupported preset version.');
    }
    final name = requiredString(m, 'name');
    final invalidName = validatePresetName(name);
    if (invalidName != null) throw FormatException(invalidName);
    final folder = m['folder'] ?? '';
    final favorite = m['favorite'] ?? false;
    if (folder is! String ||
        favorite is! bool ||
        (folder.isNotEmpty && validatePresetName(folder) != null)) {
      throw const FormatException('Check the preset folder or favorite.');
    }
    return SavedPreset(
      identifier(m, 'id'),
      name.trim(),
      MetadataPatch.decode(m['patch']),
      recipe: m['recipe'] == null ? null : ProfileRecipe.decode(m['recipe']),
      folder: folder.trim(),
      favorite: favorite,
    );
  }
}

String? validatePresetName(String name) {
  final trimmed = name.trim();
  if (trimmed.isEmpty) return 'Preset name must not be empty.';
  if (RegExp(r'[\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]')
      .hasMatch(name)) {
    return 'Use a single line of readable text.';
  }
  if (utf8.encode(name).length > 128) {
    return 'Preset name must be no more than 128 UTF-8 bytes.';
  }
  return null;
}

class ProfileRecipe {
  ProfileRecipe(
    this.profileId,
    this.cameraId,
    this.settings, {
    this.overrides,
    this.keepFields = const {},
  });
  final String profileId, cameraId;
  final RandomizationSettings settings;
  final MetadataPatch? overrides;
  final Set<String> keepFields;
  Map<String, Object?> toMap() => {
    'profileId': profileId,
    'cameraId': cameraId,
    'settings': settings.toMap(),
    'overrides': overrides?.toMap(),
    'keepFields': keepFields.toList(),
  };
  factory ProfileRecipe.decode(Object? raw) {
    final m = objectMap(raw);
    final profile = requiredString(m, 'profileId'),
        camera = requiredString(m, 'cameraId');
    if (profile.isEmpty ||
        profile.length > 120 ||
        camera.isEmpty ||
        camera.length > 120) {
      throw const FormatException('Invalid profile recipe.');
    }
    final keep = strings(m['keepFields']).toSet();
    if (keep.any((key) => !metadataFields.any((f) => f.key == key))) {
      throw const FormatException('Invalid kept recipe field.');
    }
    final overrides = m['overrides'] == null
        ? null
        : MetadataPatch.decode(m['overrides']);
    if (overrides != null &&
        keep.any(
          (key) =>
              overrides.values.containsKey(key) ||
              overrides.removals.contains(key),
        )) {
      throw const FormatException('Contradictory recipe fields.');
    }
    return ProfileRecipe(
      profile,
      camera,
      RandomizationSettings.decode(m['settings']),
      overrides: overrides,
      keepFields: keep,
    );
  }
}

MetadataPatch applyRecipeOverrides(
  MetadataPatch generated,
  ProfileRecipe recipe, {
  Set<String>? supportedFields,
}) {
  final values = {...generated.values};
  final removals = {...generated.removals};
  for (final key in recipe.keepFields) {
    values.remove(key);
    removals.remove(key);
  }
  for (final e
      in recipe.overrides?.values.entries ?? <MapEntry<String, Object>>[]) {
    if (supportedFields == null || supportedFields.contains(e.key)) {
      values[e.key] = e.value;
      removals.remove(e.key);
    }
  }
  for (final key in recipe.overrides?.removals ?? <String>{}) {
    if (supportedFields == null || supportedFields.contains(key)) {
      values.remove(key);
      removals.add(key);
    }
  }
  return MetadataPatch(values: values, removals: removals);
}
