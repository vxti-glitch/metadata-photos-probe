// Dart · recovery.dart · Metadata Editor 2 / Flutter 3.47
import 'dart:math';

import '../camera_profiles.dart';
import '../media_models.dart';
import 'filenames.dart';
import '../metadata_patch.dart';

/// A new ID is created only for a deliberate new plan. Retry preserves it.
String newPlanId() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes.map((v) => v.toRadixString(16).padLeft(2, '0')).join();
  return [
    hex.substring(0, 8),
    hex.substring(8, 12),
    hex.substring(12, 16),
    hex.substring(16, 20),
    hex.substring(20),
  ].join('-').toUpperCase();
}

enum WorkStage {
  pending,
  running,
  interrupted,
  failed,
  missing,
  review,
  completed,
  skipped;

  static WorkStage read(String value) =>
      values.where((v) => v.name == value).firstOrNull ??
      (throw const FormatException('Invalid batch stage.'));
}

class QueueItem {
  QueueItem(
    this.sessionId,
    this.patch, {
    String status = 'pending',
    this.message,
    this.planId,
    this.reservedName,
    this.sourceDigest,
    this.processingId,
    this.priorOutputId,
    this.attempt = 0,
    this.automaticSave = true,
    this.catalogRevision,
  }) : stage = WorkStage.read(status);

  final String sessionId;
  final MetadataPatch patch;
  final bool automaticSave;
  // A legacy plan may predate revision tracking. Never give it today's stamp.
  final String? catalogRevision;
  String? planId;
  String? reservedName;
  String? sourceDigest;
  String? processingId;
  final String? priorOutputId;
  int attempt;
  WorkStage stage;
  String? message;
  String get status => stage.name;
  set status(String v) => stage = WorkStage.read(v);
  bool get canResume =>
      stage == WorkStage.pending || stage == WorkStage.interrupted;
  bool get canReconnect =>
      stage == WorkStage.missing &&
      sourceDigest != null &&
      reservedName != null &&
      processingId == null;
  bool get canRetry => stage == WorkStage.failed;
  bool get finished =>
      stage == WorkStage.completed || stage == WorkStage.skipped;
  bool get needsHelp =>
      stage == WorkStage.missing || stage == WorkStage.review || canRetry;

  bool matches(MediaSession session, {bool requireIdentity = true}) {
    final output = session.processing;
    if (session.id != sessionId ||
        output == null ||
        output.integrity.hasMismatch ||
        output.integrity.checks.isEmpty ||
        output.inspection.kind != session.inspection.kind ||
        (sourceDigest != null && session.sourceDigest != sourceDigest) ||
        (reservedName != null && output.outputDisplayName != reservedName) ||
        (processingId != null && processingId != output.id)) {
      return false;
    }
    if (requireIdentity && planId != null && output.planId != planId) {
      return false;
    }
    // Native JSON can round fractional shutter speeds and coordinates.
    // Match the same typed patch contract as executePlan and export.
    return output.metadataPatch?.equivalent(patch) == true;
  }

  void complete(Processing receipt) {
    stage = WorkStage.completed;
    processingId = receipt.id;
    reservedName = receipt.outputDisplayName;
    message = receipt.integrity.hasAdditionalDetailsWarning
        ? 'Some other file details may have changed.'
        : receipt.integrity.needsAcknowledgment
        ? 'Review unchecked details before saving.'
        : null;
  }

  bool recoveredCommit = false;

  bool get attemptsExhausted => attempt >= 1000000;
  void requireReview() {
    stage = WorkStage.review;
    message = 'Check earlier copies before starting a new edit.';
  }

  /// Restore never starts a second write. Only an exact receipt can repair
  /// a running checkpoint. A 1.x checkpoint has no reliable operation ID.
  void restore(MediaSession? session) {
    if (stage == WorkStage.skipped) return;
    if (session == null ||
        (sourceDigest != null && sourceDigest != session.sourceDigest)) {
      stage = WorkStage.missing;
      message = canReconnect
          ? 'Choose the original file to continue.'
          : 'This file is no longer available.';
      return;
    }
    if (stage == WorkStage.completed && !matches(session)) {
      stage = planId == null ? WorkStage.interrupted : WorkStage.review;
      message = 'Check the previous copy before starting a new edit.';
      return;
    }
    if (stage == WorkStage.pending &&
            (planId != null || processingId != null || attemptsExhausted) ||
        stage == WorkStage.running ||
        stage == WorkStage.interrupted ||
        stage == WorkStage.failed) {
      if (planId != null && matches(session)) {
        complete(session.processing!);
        recoveredCommit = true;
        return;
      }
      if (session.processing != null &&
          (session.processing!.planId == planId && planId != null ||
              planId == null && matches(session, requireIdentity: false))) {
        stage = WorkStage.review;
        message = 'A copy may already exist. Check it before processing again.';
        return;
      }
      if (processingId != null || attemptsExhausted) {
        requireReview();
        return;
      }
      if (stage == WorkStage.running) {
        stage = WorkStage.interrupted;
        message = 'Interrupted. Resume to finish.';
      }
    }
  }

  Map<String, Object?> toMap() => {
    'sessionId': sessionId,
    'patch': patch.toMap(),
    'status': status,
    'message': message,
    if (planId != null) 'planId': planId,
    if (reservedName != null) 'reservedName': reservedName,
    if (sourceDigest != null) 'sourceDigest': sourceDigest,
    if (processingId != null) 'processingId': processingId,
    if (priorOutputId != null) 'priorOutputId': priorOutputId,
    if (attempt > 0) 'attempt': attempt,
    if (!automaticSave) 'automaticSave': false,
    if (catalogRevision != null) 'catalogRevision': catalogRevision,
  };

  factory QueueItem.decode(Object? raw) {
    final m = objectMap(raw);
    final reserved = m['reservedName'], attempt = m['attempt'] ?? 0;
    final revision = m['catalogRevision'];
    if (revision != null &&
        (revision is! String ||
            !RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(revision) ||
            DateTime.tryParse('${revision}T00:00:00Z')
                    ?.toIso8601String()
                    .split('T')
                    .first !=
                revision)) {
      throw const FormatException('Invalid camera catalog revision.');
    }
    if ((m['message'] != null && m['message'] is! String) ||
        (reserved != null &&
            (reserved is! String ||
                !validOutputName(reserved) &&
                    !(m['planId'] == null &&
                        m['status'] == 'completed' &&
                        validOutputName(reserved.toUpperCase())))) ||
        (m['automaticSave'] != null && m['automaticSave'] is! bool) ||
        attempt is! int ||
        attempt < 0 ||
        attempt > 1000000) {
      throw const FormatException('Invalid batch queue.');
    }
    return QueueItem(
      identifier(m, 'sessionId'),
      MetadataPatch.decode(m['patch']),
      status: requiredString(m, 'status'),
      message: m['message'] as String?,
      planId: m['planId'] == null ? null : identifier(m, 'planId'),
      processingId: m['processingId'] == null
          ? null
          : identifier(m, 'processingId'),
      priorOutputId: m['priorOutputId'] == null
          ? null
          : identifier(m, 'priorOutputId'),
      reservedName: reserved as String?,
      sourceDigest: optionalDigest(m, 'sourceDigest'),
      attempt: attempt,
      automaticSave: m['automaticSave'] != false,
      catalogRevision: revision as String?,
    );
  }
}

/// Invalid entries stay private and repairable. A bad row must neither
/// poison launch nor vanish when an unrelated preference is changed.
class RestoredWorkspace {
  final presets = <SavedPreset>[];
  final jobs = <QueueItem>[];
  final rejectedPresets = <Object?>[];
  final rejectedJobs = <Object?>[];
  int get isolated => rejectedPresets.length + rejectedJobs.length;

  static Iterable<Object?> _records(Object? value) => value is List
      ? value
      : value == null
      ? const []
      : [value];

  RestoredWorkspace.read(
    Map<String, Object?> raw,
    List<MediaSession> sessions,
  ) {
    final sources = {for (final source in sessions) source.id: source};
    final presetIds = <String>{}, itemIds = <String>{}, plans = <String>{};
    rejectedPresets.addAll(_records(raw['rejectedPresets']));
    rejectedJobs.addAll(_records(raw['rejectedJobs']));
    for (final item in _records(raw['presets'])) {
      try {
        final model = SavedPreset.decode(item);
        if (!presetIds.add(model.id.toLowerCase())) {
          throw const FormatException('Duplicate preset.');
        }
        presets.add(model);
      } on FormatException {
        rejectedPresets.add(item);
      } on TypeError {
        rejectedPresets.add(item);
      }
    }
    final names = <String>{};
    for (final item in _records(raw['queue'])) {
      try {
        final row = QueueItem.decode(item);
        if (jobs.length >= 100 ||
            itemIds.contains(row.sessionId.toLowerCase()) ||
            row.planId != null && !plans.add(row.planId!.toLowerCase())) {
          throw const FormatException('Duplicate or excess job.');
        }
        final source = sources[row.sessionId];
        itemIds.add(row.sessionId.toLowerCase());
        row.restore(source);
        final name = row.reservedName;
        if (name != null && row.stage != WorkStage.skipped) {
          final legacy = row.planId == null && row.stage == WorkStage.completed;
          if (source != null &&
                  !validReservation(
                    legacy ? name.toUpperCase() : name,
                    source.inspection.kind,
                  ) ||
              !names.add(name.toUpperCase())) {
            // Keep a possibly committed copy tied to the row. Dropping it
            // would remove the export hold and expose an unverified result.
            row.requireReview();
          }
        }
        jobs.add(row);
      } on FormatException {
        rejectedJobs.add(item);
      } on TypeError {
        rejectedJobs.add(item);
      }
    }
  }
}
