// Dart · delivery.dart · Flutter · explicit per-output receipts
import '../media_models.dart';

enum Destination {
  files('Files'),
  photos('Photos'),
  share('Share'),
  archive('ZIP archive'),
  automatic('Processed Media');

  const Destination(this.label);
  final String label;
  static Destination decode(String value) =>
      values.where((d) => d.name == value).firstOrNull ??
      (throw const FormatException('Unknown save destination.'));
}

enum SaveOutcome {
  pending('Check destination'),
  saved('Saved'),
  handedOff('Handed off'),
  canceled('Canceled'),
  failed('Save failed'),
  seen('Confirmed by you'),
  missing('Not found by you');

  const SaveOutcome(this.label);
  final String label;
  bool get completed => this == saved || this == handedOff || this == seen;
  bool get mayRetry => this == failed || this == missing || this == canceled;
  static SaveOutcome read(String value) =>
      values.where((o) => o.name == value).firstOrNull ??
      (throw const FormatException('Unknown save status.'));
}

class SaveReceipt {
  const SaveReceipt(
    this.output,
    this.destination,
    this.outcome,
    this.time, {
    this.earlier,
    this.receipt,
  });
  final String output;
  final Destination destination;
  final SaveOutcome outcome;
  final DateTime time;
  final SaveOutcome? earlier;
  final String? receipt;
  bool get pending => outcome == SaveOutcome.pending;
  bool get duplicateRisk => outcome.completed || earlier != null;
  String get description => '${destination.label} · ${outcome.label}';
  factory SaveReceipt.decode(Object? value) {
    final data = objectMap(value);
    final destination = Destination.decode(requiredString(data, 'kind'));
    final outcome = SaveOutcome.read(requiredString(data, 'state'));
    final prior = data['earlier'] == null
        ? null
        : SaveOutcome.read(requiredString(data, 'earlier'));
    if ((prior != null && !prior.completed) ||
        (destination == Destination.share &&
            [outcome, prior].contains(SaveOutcome.saved)) ||
        (destination != Destination.share &&
            [outcome, prior].contains(SaveOutcome.handedOff))) {
      throw const FormatException('Unrecognized save receipt.');
    }
    return SaveReceipt(
      identifier(data, 'id'),
      destination,
      outcome,
      timestamp(data, 'time'),
      earlier: prior,
      receipt: data['receipt'] == null ? null : identifier(data, 'receipt'),
    );
  }
  static List<SaveReceipt> list(Map<String, Object?> reply) {
    final items = reply['items'];
    if (items is! List || items.length > 500) {
      throw const FormatException('Check the saved copy history.');
    }
    final result = items.map(SaveReceipt.decode).toList();
    final ids = result
        .map((e) => (e.output.toLowerCase(), e.destination))
        .toSet();
    if (ids.length != result.length) {
      throw const FormatException('Duplicate save records.');
    }
    result.sort((a, b) => b.time.compareTo(a.time));
    return List.unmodifiable(result);
  }
}

// Native history timestamps have second precision. Preserve simultaneous
// destinations instead of assigning an arbitrary last destination.
List<SaveReceipt> latestReceipts(Iterable<SaveReceipt> entries) {
  final rows = <SaveReceipt>[];
  for (final e in entries) {
    if (rows.isNotEmpty) {
      final order = e.time.compareTo(rows.first.time);
      if (order < 0) continue;
      if (order > 0) rows.clear();
    }
    rows.add(e);
  }
  rows.sort((a, b) => a.destination.index.compareTo(b.destination.index));
  return rows;
}

// A request can cover many outputs. A receipt identifies only this handoff,
// even if the same files are saved twice within a single clock tick.
typedef DeliveryReply = ({bool completed, String receipt});

abstract interface class DeliveryService {
  Future<List<SaveReceipt>> deliveryHistory();
  Future<List<SaveReceipt>> checkDestination(SaveReceipt receipt, bool found);
  Future<DeliveryReply> deliver(
    Destination destination,
    List<Map<String, Object?>> targets,
  );
}

bool readyToSave(MediaSession s) =>
    s.processing != null &&
    (s.processing!.planId == null || s.processing!.outputDigest != null) &&
    s.processing!.integrity.checks.isNotEmpty &&
    !s.processing!.integrity.hasMismatch;

List<Map<String, Object?>> deliveryTargets(
  Iterable<MediaSession> sessions,
  Set<String> acknowledged,
) {
  final seen = <String>{}, outputs = <String>{};
  final rows = <Map<String, Object?>>[];
  for (final source in sessions) {
    final copy = source.processing;
    if (copy == null ||
        !readyToSave(source) ||
        copy.needsRecheck ||
        !seen.add(source.id) ||
        !outputs.add(copy.id)) {
      throw const FormatException(
        'Reopen your results to check the available copies.',
      );
    }
    if (copy.integrity.needsAcknowledgment && !acknowledged.contains(copy.id)) {
      throw const FormatException(
        'First review the checks that could not be completed.',
      );
    }
    rows.add({
      'sessionId': source.id,
      'processingId': copy.id,
      'acknowledgeIncomplete': acknowledged.contains(copy.id),
    });
  }
  if (rows.isEmpty || rows.length > 100) {
    throw const FormatException('Choose between 1 and 100 ready copies.');
  }
  return rows;
}
