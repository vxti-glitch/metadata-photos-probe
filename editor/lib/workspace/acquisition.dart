// Dart · acquisition.dart · Flutter · file selections and transfer events
import '../media_models.dart';

enum ImportSource { files, original, edited }

enum ImportPhase { preparing, downloading, copying, inspecting }

class ImportProgress {
  const ImportProgress(this.index, this.total, this.phase, this.percent);
  final int index, total;
  final ImportPhase phase;
  final int? percent;

  static ImportProgress? read(Object? raw, String id) {
    if (raw is! Map ||
        raw.length != (raw.containsKey('percent') ? 6 : 5) ||
        raw['version'] is! int ||
        raw['version'] != 2 ||
        raw['requestId'] != id) {
      return null;
    }
    final index = raw['index'], total = raw['total'], p = raw['percent'];
    final phase = ImportPhase.values
        .where((v) => v.name == raw['phase'])
        .firstOrNull;
    if (index is! int ||
        total is! int ||
        index < 1 ||
        index > total ||
        total > 100 ||
        phase == null) {
      return null;
    }
    final counted =
        phase == ImportPhase.copying || phase == ImportPhase.downloading;
    if (counted
        ? (p is! int || p < 0 || p > 100)
        : raw.containsKey('percent')) {
      return null;
    }
    return ImportProgress(index, total, phase, p as int?);
  }

  bool follows(ImportProgress? prior) {
    if (prior == null) return true;
    if (total != prior.total || index < prior.index) return false;
    if (index > prior.index) return true;
    if (phase != prior.phase) {
      return prior.phase == ImportPhase.preparing ||
          (phase == ImportPhase.inspecting &&
              prior.phase != ImportPhase.inspecting);
    }
    return percent != null && percent! > (prior.percent ?? -1);
  }

  String get label {
    final stage = switch (phase) {
      ImportPhase.preparing => 'Opening',
      ImportPhase.downloading => 'Downloading from iCloud',
      ImportPhase.copying => 'Copying',
      ImportPhase.inspecting => 'Checking media',
    };
    return '$stage · $index of $total${percent == null ? '' : ' · $percent%'}';
  }
}

const maxImportCount = 100;

// UUID spelling may differ across native transports. An import creates
// fresh projects, even when the same original was selected twice.
void validateImportedSessions(
  Iterable<MediaSession> sessions, {
  Iterable<String> existing = const [],
}) {
  final seen = {for (final id in existing) id.toLowerCase()};
  for (final s in sessions) {
    if (!seen.add(s.id.toLowerCase()) ||
        s.processing != null ||
        s.previous.isNotEmpty) {
      throw const FormatException('Check the imported files and try again.');
    }
  }
}

class BatchImport {
  const BatchImport(this.sessions, this.errors, this.canceled);
  final List<MediaSession> sessions;
  final List<String> errors;
  final bool canceled;
  factory BatchImport.decode(Object? raw) {
    final map = objectMap(raw);
    final items = map['sessions'], errors = map['errors'];
    if (items is! List ||
        errors is! List ||
        items.length + errors.length > maxImportCount ||
        map['canceled'] is! bool ||
        (items.isEmpty && errors.isEmpty && map['canceled'] != true) ||
        map.length != 3) {
      throw const FormatException('Invalid batch import.');
    }
    final sessions = items.map(MediaSession.decode).toList(growable: false);
    validateImportedSessions(sessions);
    final issues = errors
        .map((error) {
          final value = objectMap(error);
          final name = requiredString(value, 'name'),
              message = requiredString(value, 'message');
          if (name.trim().isEmpty ||
              message.trim().isEmpty ||
              name.length > 512 ||
              message.length > 1024 ||
              value.length != 2) {
            throw const FormatException('Invalid import message.');
          }
          return '$name · $message';
        })
        .toList(growable: false);
    return BatchImport(sessions, issues, map['canceled'] as bool);
  }
}

abstract interface class MediaAcquisition {
  Future<BatchImport> acquire(
    ImportSource source,
    void Function(ImportProgress) progress,
  );
}

// Keep the initiating action only for this in-memory selection. Resolve
// the ID against the live library rather than retaining deleted edits.
class ImportIntent {
  const ImportIntent.history(String id)
    : run = id,
      preset = null,
      workflow = null;
  const ImportIntent.saved(String id)
    : preset = id,
      run = null,
      workflow = null;
  const ImportIntent.builtIn(String name)
    : workflow = name,
      run = null,
      preset = null;
  final String? run, preset, workflow;
}

class PendingImport {
  PendingImport(
    this.source,
    Iterable<String> prepared,
    Iterable<String> failures, {
    this.canceled = false,
    this.additional = 0,
    this.intent,
  }) : ids = List.unmodifiable(prepared),
       errors = List.unmodifiable(failures);
  final ImportSource source;
  final ImportIntent? intent;
  final List<String> ids, errors;
  final bool canceled;
  final int additional;
  String get summary {
    if (additional > 0) {
      return '${ids.length} ready · Limit of $maxImportCount files';
    }
    if (!canceled && errors.isEmpty) {
      return '${ids.length} ready · Try opening again';
    }
    if (canceled) {
      return ids.isEmpty
          ? 'Import canceled.'
          : 'Import stopped · ${ids.length} ready';
    }
    return '${ids.length} ready · ${errors.length} couldn’t open';
  }
}
