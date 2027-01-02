// Dart · history.dart · Flutter · bounded on-device processing summaries
import '../camera_profiles.dart';
import '../media_models.dart';
import '../metadata_patch.dart';
import 'delivery.dart';
import 'recovery.dart';

const historyLimits = [0, 10, 30, 50];
const versionLimits = [1, 3, 5, 10];

/// A summary has no filenames, paths, free text, coordinates, media or full
/// plans. A live plan owns its real patch until it no longer needs recovery.
class RunFile {
  const RunFile(
    this.session,
    this.stage,
    this.attempt, {
    this.output,
    this.saves = const {},
  });
  final String session;
  final String? output;
  final WorkStage stage;
  final int attempt;
  final Map<Destination, SaveOutcome> saves;

  Map<String, Object?> toMap() => {
    'source': session,
    'stage': stage.name,
    'attempt': attempt,
    if (output != null) 'result': output,
    if (saves.isNotEmpty)
      'saves': {for (final e in saves.entries) e.key.name: e.value.name},
  };
  factory RunFile.read(Object? value) {
    final m = objectMap(value);
    final stage = WorkStage.read(requiredString(m, 'stage'));
    final output = m['result'] == null ? null : identifier(m, 'result');
    final a = m['attempt'];
    if (a is! int ||
        a < 0 ||
        a > 1000000 ||
        stage == WorkStage.completed && output == null) {
      throw const FormatException('Invalid activity.');
    }
    final raw = m['saves'] == null
        ? <String, Object?>{}
        : objectMap(m['saves']);
    return RunFile(
      identifier(m, 'source'),
      stage,
      a,
      output: output,
      saves: {
        for (final e in raw.entries)
          Destination.decode(e.key): SaveOutcome.read(
            requiredString(raw, e.key),
          ),
      },
    );
  }
  RunFile updated(Map<String, Map<Destination, SaveOutcome>> now) {
    final next = now[output];
    return next == null
        ? this
        : RunFile(session, stage, attempt, output: output, saves: next);
  }
}

MetadataPatch? reusableSettings(MetadataPatch source) {
  final permitted = metadataFields
      .where((f) => f.group != 'Location' && f.group != 'Description')
      .map((f) => f.key)
      .toSet();
  final filtered = MetadataPatch(
    values: {
      for (final e in source.values.entries)
        if (permitted.contains(e.key)) e.key: e.value,
    },
    // Removing a field never copies its contents.
    removals: source.removals,
  );
  return filtered.validate() == null ? filtered : null;
}

class ProcessingRun {
  const ProcessingRun({
    required this.id,
    required this.started,
    required this.files,
    required this.fields,
    required this.mixed,
    required this.automatic,
    this.reusable,
    this.preset,
  });
  final String id;
  final DateTime started;
  final List<RunFile> files;
  final List<String> fields;
  final bool mixed, automatic;
  final String? preset;
  final MetadataPatch? reusable;
  int get completed =>
      files.where((e) => e.stage == WorkStage.completed).length;
  int get issues => files
      .where(
        (e) => [
          WorkStage.failed,
          WorkStage.review,
          WorkStage.missing,
        ].contains(e.stage),
      )
      .length;
  int get skipped => files.where((e) => e.stage == WorkStage.skipped).length;
  int get waiting => files.length - completed - issues - skipped;
  int get confirmed => files
      .where(
        (e) => e.saves.values.any(
          (v) => v == SaveOutcome.seen || v == SaveOutcome.saved,
        ),
      )
      .length;
  int get pending =>
      files.where((e) => e.saves.containsValue(SaveOutcome.pending)).length;
  int get sent =>
      files.where((e) => e.saves.containsValue(SaveOutcome.handedOff)).length;
  String get summary => [
    '$completed of ${files.length} ready',
    if (issues == 1)
      '1 needs attention'
    else if (issues > 1)
      '$issues need attention',
    if (waiting > 0) '$waiting waiting',
    if (skipped > 0) '$skipped skipped',
    if (confirmed > 0) '$confirmed saved',
    if (sent > 0) '$sent shared',
    if (pending > 0) '$pending to check',
  ].join(' · ');

  Map<String, Object?> toMap() => {
    'v': 1,
    'id': id,
    'started': started.toUtc().toIso8601String(),
    'files': files.map((e) => e.toMap()).toList(),
    'fields': fields,
    'automatic': automatic,
    'mixed': mixed,
    if (preset != null) 'preset': preset,
    if (reusable != null) 'reuse': reusable!.toMap(),
  };
  factory ProcessingRun.read(Object? value) {
    final m = objectMap(value);
    final raw = m['files'],
        fields = m['fields'],
        mixed = m['mixed'],
        auto = m['automatic'];
    final keys = metadataFields.map((e) => e.key).toSet();
    if (m['v'] != 1 ||
        raw is! List ||
        raw.isEmpty ||
        raw.length > 100 ||
        fields is! List ||
        fields.isEmpty ||
        fields.length > keys.length ||
        !fields.every(keys.contains) ||
        fields.toSet().length != fields.length ||
        mixed is! bool ||
        auto is! bool) {
      throw const FormatException('Invalid activity.');
    }
    final rows = raw.map(RunFile.read).toList();
    final plan = m['reuse'] == null ? null : MetadataPatch.decode(m['reuse']);
    // A saved history card must never stage a value or removal it didn't list.
    if (plan != null &&
        !fields.toSet().containsAll({...plan.values.keys, ...plan.removals})) {
      throw const FormatException('Settings do not match this activity.');
    }
    if (rows.map((e) => e.session.toLowerCase()).toSet().length !=
        rows.length) {
      throw const FormatException('Duplicate activity.');
    }
    return ProcessingRun(
      id: identifier(m, 'id'),
      started: timestamp(m, 'started').toUtc(),
      files: rows,
      fields: fields.cast<String>(),
      mixed: mixed,
      automatic: auto,
      preset: m['preset'] == null ? null : identifier(m, 'preset'),
      reusable: plan == null ? null : reusableSettings(plan),
    );
  }
  factory ProcessingRun.capture(
    List<QueueItem> queue, {
    String? preset,
    DateTime? time,
  }) {
    final first = queue.first;
    final keys = <String>{};
    final common = Map<String, Object>.of(first.patch.values);
    final drops = Set<String>.of(first.patch.removals);
    bool mixed = false;
    for (final q in queue) {
      keys.addAll(q.patch.values.keys);
      keys.addAll(q.patch.removals);
      if (!first.patch.equivalent(q.patch)) mixed = true;
      common.removeWhere((key, value) => q.patch.values[key] != value);
      drops.removeWhere((key) => !q.patch.removals.contains(key));
    }
    return ProcessingRun(
      id: newPlanId(),
      started: (time ?? DateTime.now()).toUtc(),
      fields: keys.toList()..sort(),
      mixed: mixed,
      automatic: first.automaticSave,
      reusable: reusableSettings(
        MetadataPatch(values: common, removals: drops),
      ),
      files: const [],
      preset: preset,
    ).checkpoint(queue, const {});
  }
  ProcessingRun checkpoint(
    List<QueueItem>? queue,
    Map<String, Map<Destination, SaveOutcome>> saves,
  ) {
    final old = {for (final f in files) f.output: f.saves};
    final current = queue == null || queue.isEmpty
        ? files
        : [
            for (final q in queue)
              RunFile(
                q.sessionId,
                q.stage,
                q.attempt,
                output: q.processingId,
                saves: q.processingId == null
                    ? const {}
                    : old[q.processingId] ?? const {},
              ),
          ];
    return ProcessingRun(
      id: id,
      started: started,
      fields: fields,
      mixed: mixed,
      preset: preset,
      automatic: automatic,
      reusable: reusable,
      files: [for (final f in current) f.updated(saves)],
    );
  }

  String? presetLabel(List<SavedPreset> values) => preset == null
      ? null
      : values.where((p) => p.id == preset).firstOrNull?.name ??
            'Earlier preset';
}

class ActivityLog {
  const ActivityLog({
    this.entries = const [],
    this.active,
    this.limit = 30,
    this.versions = 10,
    this.damaged = 0,
  });
  final List<ProcessingRun> entries;
  final int limit, versions, damaged;
  final String? active;
  static ActivityLog restore(Map<String, Object?> state) {
    final l = state['historyLimit'],
        v = state['versionLimit'],
        rows = state['activity'];
    final limit = l is int && historyLimits.contains(l) ? l : 30;
    final versions = v is int && versionLimits.contains(v) ? v : 10;
    final entries = <ProcessingRun>[];
    final ids = <String>{};
    int damaged = rows == null || rows is List ? 0 : 1;
    if (rows is List && limit > 0) {
      for (final value in rows.take(50)) {
        try {
          final item = ProcessingRun.read(value);
          if (ids.add(item.id)) {
            entries.add(item);
          } else {
            damaged++;
          }
        } on FormatException {
          damaged++;
        }
        if (entries.length == limit) break;
      }
    }
    return ActivityLog(
      entries: entries,
      limit: limit,
      versions: versions,
      damaged: damaged,
      active: entries.isNotEmpty && entries.first.id == state['activeRun']
          ? entries.first.id
          : null,
    );
  }

  Map<String, Object?> toMap() => {
    'historyLimit': limit,
    'versionLimit': versions,
    'activeRun': active,
    'activity': [for (final e in entries) e.toMap()],
  };
  ActivityLog detach() => ActivityLog(
    entries: entries,
    limit: limit,
    versions: versions,
    damaged: damaged,
  );
  ActivityLog starting(List<QueueItem> queue, String? preset) {
    if (limit == 0 || queue.isEmpty) return this;
    final run = ProcessingRun.capture(queue, preset: preset);
    return ActivityLog(
      entries: [run, ...entries.take(limit - 1)],
      active: run.id,
      limit: limit,
      versions: versions,
    );
  }

  ActivityLog configure({int? keep, int? previous, bool clear = false}) {
    final count = keep ?? limit, past = previous ?? versions;
    if (!historyLimits.contains(count) || !versionLimits.contains(past)) {
      throw const FormatException('Unsupported retention setting.');
    }
    return ActivityLog(
      entries: clear ? const [] : entries.take(count).toList(),
      active: clear || count == 0 ? null : active,
      limit: count,
      versions: past,
    );
  }

  ActivityLog sync(
    List<QueueItem> queue,
    List<SaveReceipt> receipts, {
    String? replacedSession,
  }) {
    final latest = <String, Map<Destination, SaveOutcome>>{};
    for (final r in receipts) {
      (latest[r.output] ??= {})[r.destination] = r.outcome;
    }
    return ActivityLog(
      entries: [
        for (final run in entries)
          run.checkpoint(
            run.id == active &&
                    run.files.length == queue.length &&
                    run.files.indexed.every(
                      (e) =>
                          e.$2.session == queue[e.$1].sessionId ||
                          (e.$2.session == replacedSession &&
                              e.$2.stage == WorkStage.missing &&
                              e.$2.output == null),
                    )
                ? queue
                : null,
            latest,
          ),
      ],
      active: active,
      limit: limit,
      versions: versions,
      damaged: damaged,
    );
  }
}
