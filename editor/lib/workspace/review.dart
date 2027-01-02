// Dart · review.dart · Flutter · proposed edits and independent output comparison
import '../media_models.dart';
import '../metadata_patch.dart';
import 'inspection.dart';

enum ChangeKind {
  added('Added'),
  changed('Changed'),
  removed('Removed'),
  clearIfPresent('Remove if present'),
  retained('Unchanged'),
  removalUnconfirmed('Removal not confirmed'),
  stillPresent('Still present'),
  unreported('Not reported in copy'),
  writeUnconfirmed('Change not confirmed'),
  unavailable('Unsupported');

  const ChangeKind(this.label);
  final String label;
}

class FieldDelta {
  const FieldDelta(
    this.key,
    this.kind,
    this.before,
    this.after, {
    this.requested = true,
    this.confirmedCopy = false,
  });
  final String key;
  final ChangeKind kind;
  final String? before, after;
  final bool requested, confirmedCopy;
  String get label => Inspection.fieldIndex[key]?.label ?? key;
  bool get needsReview => switch (kind) {
    ChangeKind.removalUnconfirmed ||
    ChangeKind.stillPresent ||
    ChangeKind.unreported ||
    ChangeKind.writeUnconfirmed => true,
    _ => false,
  };
  String get description => switch (kind) {
    ChangeKind.removalUnconfirmed ||
    ChangeKind.stillPresent ||
    ChangeKind.unreported ||
    ChangeKind.writeUnconfirmed => kind.label,
    ChangeKind.removed when confirmedCopy => kind.label,
    ChangeKind.unavailable => 'Unavailable for this file format',
    ChangeKind.clearIfPresent => 'Not reported  →  Remove if present',
    ChangeKind.retained =>
      before == null ? 'Not reported' : MetadataField.readable(key, before!),
    _ =>
      '${before == null ? 'Not present' : MetadataField.readable(key, before!)}  →  ${after == null ? 'Removed' : MetadataField.readable(key, after!)}',
  };
}

String displayField(Object v) {
  if (v is num && v.isFinite && v == v.toInt()) return v.toInt().toString();
  return v.toString();
}

List<FieldDelta> reportedChanges(MediaSession original, Processing output) =>
    changesFor(
      original,
      output.metadataPatch ?? MetadataPatch(),
      Inspection.fieldIndex.keys.toSet(),
      result: output.inspection,
      confirmRemovals:
          !output.integrity.hasMismatch &&
          !output.integrity.needsAcknowledgment,
    );

List<FieldDelta> changesFor(
  MediaSession session,
  MetadataPatch patch,
  Set<String> allowed, {
  Set<String> requested = const {},
  MediaInspection? result,
  bool confirmRemovals = true,
}) {
  // Only compare like-for-like scans. Import-only details can include values
  // that the output reader never returns, even when they are still present.
  final before = result == null
      ? Inspection(session, allowed).canonicalValues
      : Inspection.reportedValues(
          session.inspection.metadata,
          session.inspection.location,
        );
  final targeted = {...patch.values.keys, ...patch.removals};
  final observed = result == null
      ? null
      : Inspection.reportedValues(result.metadata, result.location);
  final changes = <FieldDelta>[];
  for (final f in metadataFields) {
    final key = f.key;
    final source = before[key];
    final changed = targeted.contains(key);
    if (!allowed.contains(key) && requested.contains(key) && result == null) {
      changes.add(
        FieldDelta(key, ChangeKind.unavailable, source, null, requested: false),
      );
      continue;
    }
    final raw = patch.values[key];
    final after = observed != null
        ? observed[key]
        : raw != null
        ? displayField(raw)
        : patch.removals.contains(key)
        ? null
        : source;
    if (observed != null) {
      final remove = patch.removals.contains(key);
      final gps = const {
        'latitude',
        'longitude',
        'altitude',
        'imageDirection',
      }.contains(key);
      final locationUnknown =
          gps &&
          result?.location?['state'] != 'notFound' &&
          (result?.location?['state'] != 'present' ||
              key == 'latitude' ||
              key == 'longitude');
      ChangeKind? warning;
      if (remove && after != null) {
        warning = ChangeKind.stillPresent;
      } else if (remove && (!confirmRemovals || locationUnknown)) {
        if (source != null || locationUnknown) {
          warning = ChangeKind.removalUnconfirmed;
        }
      } else if (after == null && !remove) {
        if (changed) {
          warning = ChangeKind.writeUnconfirmed;
        } else if (source != null) {
          warning = ChangeKind.unreported;
        }
      }
      if (warning != null) {
        changes.add(
          FieldDelta(key, warning, source, after, requested: changed),
        );
        continue;
      }
      if (source == null && after == null) continue;
    } else if (source == null && after == null && !changed) {
      continue;
    }
    final equivalent =
        source == after ||
        (f.numeric &&
            source != null &&
            after != null &&
            num.tryParse(source) != null &&
            num.tryParse(source) == num.tryParse(after));
    final kind =
        source == null &&
            after == null &&
            patch.removals.contains(key) &&
            result == null
        ? ChangeKind.clearIfPresent
        : equivalent
        ? ChangeKind.retained
        : source == null
        ? ChangeKind.added
        : after == null
        ? ChangeKind.removed
        : ChangeKind.changed;
    changes.add(
      FieldDelta(
        key,
        kind,
        source,
        after,
        requested: changed,
        confirmedCopy: observed != null,
      ),
    );
  }
  return changes;
}

Map<String, Object> commonValues(Iterable<MetadataPatch> patches) {
  final first = patches.firstOrNull;
  if (first == null) return {};
  return {
    for (final e in first.values.entries)
      if (patches.every((p) => p.values[e.key] == e.value)) e.key: e.value,
  };
}

String friendlyValue(String key, Object v) {
  if (key == 'dateTimeOriginal' && v is String && v.length >= 19) {
    return '${v.substring(0, 10).replaceAll(':', '-')} · ${v.substring(11, 19)}';
  }
  return MetadataField.readable(key, displayField(v));
}
