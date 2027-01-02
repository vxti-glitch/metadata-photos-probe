import 'dart:convert';

import 'metadata_patch.dart';

enum MediaKind {
  jpeg,
  heic,
  png,
  mp4,
  mov;

  bool get isImage => this == jpeg || this == heic || this == png;
  String get label => name.toUpperCase();
}

enum IntegrityStatus { verified, warning, incomplete, mismatch }

Map<String, Object?> objectMap(Object? value) {
  if (value is! Map) throw const FormatException('Expected an object.');
  return value.map((key, value) {
    if (key is! String) throw const FormatException('Invalid object key.');
    return MapEntry(key, value);
  });
}

String requiredString(Map<String, Object?> value, String key) {
  final field = value[key];
  if (field is! String) throw FormatException('Invalid $key.');
  return field;
}

List<String> strings(Object? value) {
  if (value is! List || value.any((item) => item is! String)) {
    throw const FormatException('Expected a string list.');
  }
  return List<String>.unmodifiable(value.cast<String>());
}

Map<String, String> stringMap(Object? value) {
  final map = objectMap(value);
  return Map<String, String>.unmodifiable(
    map.map((key, value) {
      if (value is! String) {
        throw const FormatException('Invalid metadata value.');
      }
      return MapEntry(key, value);
    }),
  );
}

String identifier(Map<String, Object?> value, String key) {
  final result = requiredString(value, key);
  if (!RegExp(r'^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$')
      .hasMatch(result)) {
    throw FormatException('Invalid $key identifier.');
  }
  return result;
}

DateTime timestamp(Map<String, Object?> value, String key) {
  final result = DateTime.tryParse(requiredString(value, key));
  if (result == null) throw FormatException('Invalid $key timestamp.');
  return result;
}

/// Bind the comparison to the reviewed output as well as the two byte streams.
/// A stale comparison may be internally consistent but belong to another edit.
bool validateComparison(Map<String, Object?> data, {Processing? output}) {
  final expected = optionalDigest(data, 'expectedSHA256');
  final actual = optionalDigest(data, 'actualSHA256');
  final expectedSize = data['expectedBytes'];
  final actualSize = data['actualBytes'];
  final match = data['exactMatch'];
  if (expected == null ||
      actual == null ||
      expectedSize is! int ||
      expectedSize <= 0 ||
      actualSize is! int ||
      actualSize <= 0 ||
      match is! bool ||
      match != (expected == actual && expectedSize == actualSize) ||
      (output != null &&
          (output.outputDigest != expected ||
              output.inspection.byteCount != expectedSize))) {
    throw const FormatException(
      'The comparison could not be confirmed. Select the file again.',
    );
  }
  return match;
}

String? optionalDigest(Map<String, Object?> value, String key) {
  if (value[key] == null) return null;
  final digest = requiredString(value, key).toLowerCase();
  if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(digest)) {
    throw const FormatException('Invalid file fingerprint.');
  }
  return digest;
}

class CameraPatch {
  const CameraPatch({required this.make, required this.model, this.lens});
  final String make;
  final String model;
  final String? lens;
  Map<String, Object?> toMap() => {'make': make, 'model': model, 'lens': lens};

  String? validate(MediaKind kind) {
    if (!kind.isImage && lens != null && lens!.isNotEmpty) {
      return 'Lens editing is available for images only.';
    }
    for (final value in [make, model, ?lens]) {
      if (value.trim().isEmpty ||
          utf8.encode(value).length > 256 ||
          value.runes.any(
            (rune) => rune < 32 || (rune >= 127 && rune <= 159),
          )) {
        return 'Use 1–256 UTF-8 bytes per field, without control characters.';
      }
      if (kind == MediaKind.heic && value.runes.any((rune) => rune > 127)) {
        return 'HEIC camera changes currently support ASCII text only.';
      }
    }
    return null;
  }
}

class MediaInspection {
  const MediaInspection({
    required this.kind,
    required this.byteCount,
    required this.metadata,
    required this.structure,
    required this.notes,
    this.location,
  });
  final MediaKind kind;
  final int byteCount;
  final Map<String, String> metadata;
  final Map<String, String> structure;
  final List<String> notes;
  final Map<String, Object?>? location;

  factory MediaInspection.decode(Object? data) {
    final value = objectMap(data);
    final kind = MediaKind.values.where((kind) => kind.name == value['kind']);
    final size = value['byteCount'];
    if (kind.length != 1 || size is! int || size < 0) {
      throw const FormatException('Invalid media inspection.');
    }
    return MediaInspection(
      kind: kind.single,
      byteCount: size,
      metadata: stringMap(value['metadata']),
      structure: stringMap(value['structure']),
      notes: strings(value['notes']),
      location: value['location'] == null
          ? null
          : Map<String, Object?>.unmodifiable(objectMap(value['location'])),
    );
  }

  String get sizeLabel => sizeForBytes(byteCount);
}

String sizeForBytes(int byteCount) {
  if (byteCount < 1024) return '$byteCount bytes';
  if (byteCount < 1024 * 1024) {
    return '${(byteCount / 1024).toStringAsFixed(1)} KB';
  }
  return '${(byteCount / (1024 * 1024)).toStringAsFixed(2)} MB';
}

class IntegrityCheck {
  const IntegrityCheck(this.name, this.status, this.detail);
  final String name;
  final String status;
  final String detail;
  String get consumerName =>
      status == 'warning' && _isAdditionalMetadataCheck(name)
      ? 'Other file details'
      : name;
  factory IntegrityCheck.decode(Object? data) {
    final value = objectMap(data);
    final status = requiredString(value, 'status');
    if (!['passed', 'warning', 'failed', 'notChecked'].contains(status)) {
      throw const FormatException('Invalid integrity check.');
    }
    return IntegrityCheck(
      requiredString(value, 'name'),
      status,
      requiredString(value, 'detail'),
    );
  }
}

bool _isAdditionalMetadataCheck(String name) =>
    const {
      'retained embedded metadata',
      'retained metadata numeric key',
      'retained metadata unnamed key',
      'retained metadata unrecognized key',
      'retained metadata location tuple',
    }.contains(name) ||
    metadataFields.any(
      (field) => name == 'retained metadata field ${field.key}',
    );

class IntegrityReport {
  const IntegrityReport(this.status, this.checks, this.limitations);
  final IntegrityStatus status;
  final List<IntegrityCheck> checks;
  final List<String> limitations;

  // Only shorten known native caveats. The review always retains the full
  // report, and unfamiliar warnings must remain visible before approval.
  String limitationSummary(String original) => switch (original) {
    'Opaque EXIF maker notes and XMP fields not exposed by ImageIO are not fully qualified; this result cannot certify arbitrary originals.' => 'Some camera and editing tags can’t be checked. Compare the details with the original.',
    'Opaque PNG eXIf/TIFF tags, maker notes and SubIFD graphs are not fully qualified; this result cannot certify arbitrary originals.' => 'Some embedded photo details can’t be checked. Compare them with the original.',
    'HEIC iloc/iinf/iref/iprp item graph, primary item, transformations, tiles, auxiliary images, depth and HDR gain maps require an independent full HEIF verifier.' => 'Check the image, depth effects and HDR against the original. These may differ.',
    'Track signatures do not prove preservation of all opaque container atoms, edit-list semantics, Dolby Vision/HDR side data, metadata namespaces or AVFoundation-invisible tracks.' => 'Some tracks and tags can’t be checked. Compare playback, edits and HDR with the original.',
    _ => original,
  };
  bool get hasMismatch =>
      status == IntegrityStatus.mismatch ||
      checks.any(
        (check) =>
            check.status == 'failed' ||
            (check.status == 'warning' &&
                !_isAdditionalMetadataCheck(check.name)),
      );
  bool get hasAdditionalDetailsWarning =>
      status == IntegrityStatus.warning ||
      checks.any((check) => check.status == 'warning');
  bool get needsAcknowledgment =>
      status == IntegrityStatus.incomplete ||
      limitations.isNotEmpty ||
      checks.any((check) => check.status == 'notChecked');
  factory IntegrityReport.decode(Object? data) {
    final value = objectMap(data);
    final status = IntegrityStatus.values.where(
      (status) => status.name == value['status'],
    );
    final checks = value['checks'];
    if (status.length != 1 || checks is! List || checks.isEmpty) {
      throw const FormatException('Invalid integrity report.');
    }
    final decodedChecks = List<IntegrityCheck>.unmodifiable(
      checks.map(IntegrityCheck.decode),
    );
    final warningChecks = decodedChecks.where(
      (check) => check.status == 'warning',
    );
    final limitations = strings(value['limitations']);
    if (status.single == IntegrityStatus.verified &&
        (limitations.isNotEmpty ||
            decodedChecks.any((c) => c.status != 'passed'))) {
      throw const FormatException(
        'Verification details disagree. Check the copy again.',
      );
    }
    if (warningChecks.any((check) => !_isAdditionalMetadataCheck(check.name)) ||
        (status.single == IntegrityStatus.warning &&
            (warningChecks.isEmpty ||
                decodedChecks.any(
                  (check) =>
                      check.status == 'failed' || check.status == 'notChecked',
                ) ||
                limitations.isNotEmpty))) {
      throw const FormatException('Invalid warning report.');
    }
    return IntegrityReport(status.single, decodedChecks, limitations);
  }
}

class Processing {
  const Processing({
    required this.id,
    required this.createdAt,
    required this.patch,
    required this.inspection,
    required this.integrity,
    this.metadataPatch,
    this.outputDisplayName,
    this.autoExportFolder,
    this.planId,
    this.outputDigest,
    this.needsRecheck = false,
  });
  final String id;
  final DateTime createdAt;
  final CameraPatch patch;
  final MetadataPatch? metadataPatch;
  final String? outputDisplayName;
  final String? autoExportFolder;
  final String? planId;
  final String? outputDigest;

  /// Set by the current native session, never restored from a saved report.
  final bool needsRecheck;
  final MediaInspection inspection;
  final IntegrityReport integrity;
  factory Processing.decode(Object? data) {
    final value = objectMap(data);
    final patch = objectMap(value['patch']);
    final isFull = patch.containsKey('values');
    final fullPatch = isFull ? MetadataPatch.decode(patch) : null;
    final lens = isFull ? fullPatch!.values['lensModel'] : patch['lens'];
    if (lens != null && lens is! String) {
      throw const FormatException('Invalid lens.');
    }
    final outputDisplayName = value['outputDisplayName'];
    final autoExportFolder = value['autoExportFolder'];
    if ((value.containsKey('needsRecheck') && value['needsRecheck'] is! bool) ||
        (outputDisplayName != null && outputDisplayName is! String) ||
        (autoExportFolder != null && autoExportFolder is! String)) {
      throw const FormatException('Invalid output display information.');
    }
    return Processing(
      id: identifier(value, 'id'),
      createdAt: timestamp(value, 'createdAt'),
      patch: CameraPatch(
        make: isFull
            ? (fullPatch!.values['make']?.toString() ?? '')
            : requiredString(patch, 'make'),
        model: isFull
            ? (fullPatch!.values['model']?.toString() ?? '')
            : requiredString(patch, 'model'),
        lens: lens as String?,
      ),
      metadataPatch: fullPatch,
      outputDisplayName: outputDisplayName as String?,
      autoExportFolder: autoExportFolder as String?,
      planId: value['planId'] == null ? null : identifier(value, 'planId'),
      outputDigest: optionalDigest(value, 'outputDigest'),
      needsRecheck: value['needsRecheck'] == true,
      inspection: MediaInspection.decode(value['outputInspection']),
      integrity: IntegrityReport.decode(value['integrity']),
    );
  }
}

class StoredVersion {
  const StoredVersion(this.id, this.date);
  final String id;
  final DateTime date;
  static List<StoredVersion> decode(Object? raw) {
    if (raw == null) return const [];
    if (raw is! List || raw.length > 10) {
      throw const FormatException('Check the earlier versions.');
    }
    final out = raw.map((item) {
      final value = objectMap(item);
      return StoredVersion(identifier(value, 'id'), timestamp(value, 'date'));
    }).toList();
    if (out.map((e) => e.id.toLowerCase()).toSet().length != out.length) {
      throw const FormatException('Repeated earlier version.');
    }
    return List.unmodifiable(out);
  }
}

/// Position in the unfiltered list disambiguates imports without changing a
/// source filename, a saved project, a recovery key or a reserved export name.
Map<String, String> projectLabels(Iterable<MediaSession?> files) {
  final sessions = files.toList(growable: false);
  String key(String name) => name.trim().toLowerCase();
  final seen = <String>{}, duplicates = <String>{};
  for (final s in sessions.nonNulls) {
    final name = key(s.displayName);
    if (!seen.add(name)) duplicates.add(name);
  }
  // A file may itself be named "1 · a.jpg". If numbering only the
  // duplicates would produce another ambiguity, number every row.
  Map<String, String> names({required bool all}) => {
    for (final (i, s) in sessions.indexed)
      if (s != null)
        s.id: all || duplicates.contains(key(s.displayName))
            ? '${i + 1} · ${s.displayName}'
            : s.displayName,
  };
  final labels = names(all: false);
  return duplicates.isNotEmpty &&
          labels.values.map(key).toSet().length != labels.length
      ? names(all: true)
      : labels;
}

class MediaSession {
  const MediaSession({
    required this.id,
    required this.displayName,
    required this.origin,
    required this.createdAt,
    required this.inspection,
    required this.notes,
    this.details = const {},
    this.previous = const [],
    this.previewPath,
    this.sourceDigest,
    this.processing,
  });
  final String id;
  final String displayName;
  final String origin;
  final DateTime createdAt;
  final MediaInspection inspection;
  final List<String> notes;
  final Map<String, String> details;
  final List<StoredVersion> previous;
  final String? previewPath;
  final String? sourceDigest;
  final Processing? processing;
  MediaSession withoutOutput() => MediaSession(
    id: id,
    displayName: displayName,
    origin: origin,
    createdAt: createdAt,
    inspection: inspection,
    notes: notes,
    details: details,
    previewPath: previewPath,
    previous: previous,
    sourceDigest: sourceDigest,
  );
  factory MediaSession.decode(Object? data) {
    final value = objectMap(data);
    final preview = value['previewPath'];
    if (preview != null && preview is! String) {
      throw const FormatException('Invalid preview.');
    }
    final result = MediaSession(
      id: identifier(value, 'id'),
      displayName: requiredString(value, 'displayName'),
      origin: requiredString(value, 'origin'),
      createdAt: timestamp(value, 'createdAt'),
      inspection: MediaInspection.decode(value['inspection']),
      notes: strings(value['notes']),
      details: value['details'] == null
          ? const {}
          : stringMap(value['details']),
      previewPath: preview as String?,
      previous: StoredVersion.decode(value['previous']),
      sourceDigest: optionalDigest(value, 'sourceDigest'),
      processing: value['processing'] == null
          ? null
          : Processing.decode(value['processing']),
    );
    if (result.previous.any(
      (v) => v.id.toLowerCase() == result.processing?.id.toLowerCase(),
    )) {
      throw const FormatException('Repeated earlier version.');
    }
    if (result.processing != null &&
        result.processing!.inspection.kind != result.inspection.kind) {
      throw const FormatException('The output format differs from the source.');
    }
    return result;
  }
}

class MediaCapabilities {
  const MediaCapabilities(
    this.formats,
    this.editableFields,
    this.videoStatus, [
    this.fieldsByFormat = const {},
  ]);
  final List<String> formats;
  final List<String> editableFields;
  final String videoStatus;
  final Map<String, List<String>> fieldsByFormat;
  Set<String> fieldsFor(MediaKind kind) =>
      (fieldsByFormat[kind.name] ?? editableFields).toSet();
  factory MediaCapabilities.decode(Object? data) {
    final value = objectMap(data);
    final version = value['protocolVersion'];
    if (version is! int || (version != 1 && version != 2)) {
      throw const FormatException(
        'This app and its media engine are incompatible.',
      );
    }
    final formats = strings(value['formats']);
    final fields = strings(value['editableFields']);
    if (formats.toSet().length != formats.length ||
        fields.toSet().length != fields.length ||
        !formats.contains('jpeg') ||
        !fields.contains('make') ||
        !fields.contains('model')) {
      throw const FormatException(
        'Required editing capabilities are unavailable.',
      );
    }
    final byFormat = <String, List<String>>{};
    if (value['editableFieldsByFormat'] != null) {
      final rows = objectMap(value['editableFieldsByFormat']);
      final advertised = fields.toSet();
      if (rows.length != formats.length || !formats.every(rows.containsKey)) {
        throw const FormatException(
          'A file format has no editing information.',
        );
      }
      final union = <String>{};
      for (final entry in rows.entries) {
        final supported = strings(entry.value);
        if (!supported.every(advertised.contains) ||
            supported.toSet().length != supported.length) {
          throw const FormatException('Invalid editing capabilities.');
        }
        byFormat[entry.key] = supported;
        union.addAll(supported);
      }
      if (!union.containsAll(fields)) {
        throw const FormatException('Invalid editing capabilities.');
      }
    }
    return MediaCapabilities(
      formats,
      fields,
      requiredString(value, 'videoStatus'),
      Map.unmodifiable(byFormat),
    );
  }
}
