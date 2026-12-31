// Dart · delivery_actions.dart · Flutter · serialize handoffs and recheck native status
part of '../editor_controller.dart';

extension DeliveryActions on EditorController {
  List<SaveReceipt> receiptsFor(String output) =>
      receipts.where((r) => r.output == output).toList();
  List<SaveReceipt> get unconfirmedSaves {
    final ids = sessions
        .map((s) => s.processing?.id)
        .whereType<String>()
        .toSet();
    return receipts.where((r) => r.pending && ids.contains(r.output)).toList();
  }

  List<MediaSession> get completedCopies {
    final byId = {
      for (final item in queue)
        if (item.stage == WorkStage.completed) item.sessionId: item,
    };
    return sessions.where((s) {
      final row = byId[s.id];
      return row != null &&
          readyToSave(s) &&
          row.matches(s, requireIdentity: bridge is JobExecutor);
    }).toList();
  }

  Future<void> _readDeliveries() async {
    final api = bridge;
    if (api is! DeliveryService) return;
    try {
      receipts = await (api as DeliveryService).deliveryHistory();
      receiptIssue = false;
    } catch (_) {
      receiptIssue = true;
    }
  }

  Future<void> refreshDeliveries() => _run(EditorOperation.loading, (_) async {
    await _readDeliveries();
    if (receiptIssue) {
      throw const FormatException(
        'Check the destination before saving again. Save history is unavailable.',
      );
    }
  });
  Future<void> checkDestination(SaveReceipt receipt, bool found) =>
      _run(EditorOperation.exporting, (_) async {
        final api = bridge;
        if (!receipt.pending || api is! DeliveryService) {
          throw const FormatException('Reopen your save details.');
        }
        receipts = await (api as DeliveryService).checkDestination(
          receipt,
          found,
        );
        receiptIssue = false;
        notice = found
            ? 'Marked as found by you.'
            : 'Marked as missing. Save again when ready.';
      });
  Future<void> deliverCopies(
    Destination where,
    List<MediaSession> chosen, {
    Set<String> acknowledgedIds = const {},
    bool permitRepeat = false,
  }) {
    final pairs = chosen
        .map((s) => (s.id, s.processing?.id))
        .toList(growable: false);
    final accepted = Set<String>.of(acknowledgedIds);
    return _run(EditorOperation.exporting, (generation) async {
      final byId = {for (final s in sessions) s.id: s};
      final current = <MediaSession>[];
      for (final pair in pairs) {
        final source = byId[pair.$1];
        if (source == null ||
            pair.$2 == null ||
            source.processing?.id != pair.$2) {
          throw const FormatException(
            'These results changed. Review your copies again.',
          );
        }
        current.add(source);
      }
      await _handoff(
        where,
        current,
        accepted,
        generation,
        permitRepeat: permitRepeat,
      );
    }, reconcileOnFailure: true);
  }

  Future<void> _handoff(
    Destination where,
    List<MediaSession> current,
    Set<String> accepted,
    int generation, {
    bool permitRepeat = false,
    bool batch = false,
  }) async {
    if (!_current(generation)) return;
    final targets = deliveryTargets(current, accepted);
    final api = bridge;
    bool done;
    if (api is DeliveryService) {
      if (where == Destination.automatic) {
        throw const FormatException('Choose a save destination.');
      }
      final ids = current.map((s) => s.processing!.id).toSet();
      final existing = receipts.where(
        (r) => ids.contains(r.output) && r.destination == where,
      );
      if (receiptIssue || existing.any((r) => r.pending)) {
        throw const FormatException(
          'Check the destination before saving another copy.',
        );
      }
      if (!permitRepeat && existing.any((r) => r.duplicateRisk)) {
        throw const FormatException(
          'You already saved or shared this copy. Use Save options to make another copy.',
        );
      }
      done = await (api as DeliveryService).deliver(where, targets);
    } else if (where == Destination.files || where == Destination.share) {
      final external = where == Destination.share;
      if (batch || targets.length > 1) {
        done = external
            ? await api.shareBatch(targets)
            : await api.exportBatch(targets);
      } else {
        final source = current.single;
        final output = source.processing!.id;
        done = external
            ? await api.shareFiles(source.id, output, accepted.contains(output))
            : await api.exportFiles(
                source.id,
                output,
                accepted.contains(output),
              );
      }
    } else {
      throw const FormatException(
        'This destination is unavailable on this build.',
      );
    }
    if (!_current(generation)) return;
    final count = current.length;
    final noun = count == 1 ? 'Copy' : '$count copies';
    notice = !done
        ? (where == Destination.share
              ? 'Share canceled. Your processed copy is still available here.'
              : 'Export canceled. Your processed copy is still available here.')
        : switch (where) {
            Destination.photos =>
              '$noun added to Photos. Your originals are unchanged.',
            Destination.files => '$noun saved to Files.',
            Destination.share => '$noun handed off. Check the app you chose.',
            Destination.archive =>
              'ZIP saved to Files with $count ${count == 1 ? "copy" : "copies"}.',
            Destination.automatic => throw const FormatException(
              'Use a manual destination.',
            ),
          };
  }

  Future<void> _deliverReady(
    Destination where,
    bool acknowledgeIncomplete,
    bool onlyReady,
  ) => _run(EditorOperation.exporting, (generation) async {
    if (_reconcileCompletedQueueRows()) await _persist();
    final completedIds = queue
        .where((q) => q.stage == WorkStage.completed)
        .map((q) => q.sessionId)
        .toSet();
    final chosen = sessions
        .where(
          (s) => (onlyReady ? completedIds : batchSelection).contains(s.id),
        )
        .toList();
    final ready = chosen
        .where(
          (s) =>
              readyToSave(s) &&
              (!s.processing!.integrity.needsAcknowledgment ||
                  acknowledgeIncomplete),
        )
        .toList();
    if (ready.isEmpty) {
      throw const FormatException(
        'No processed copies are ready. Review the results and any unchecked items first.',
      );
    }
    if (ready.length != chosen.length) {
      throw const FormatException(
        'Selected files contain unprocessed copies or checks that still need review.',
      );
    }
    await _handoff(
      where,
      ready,
      acknowledgeIncomplete ? ready.map((s) => s.processing!.id).toSet() : {},
      generation,
      batch: true,
    );
  }, reconcileOnFailure: true);
}
