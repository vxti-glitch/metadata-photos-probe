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
          !needsPlanReview(s.processing) &&
          row.matches(s, requireIdentity: bridge is JobExecutor);
    }).toList();
  }

  // The journal can survive longer than the currently open copy. Keep
  // unresolved destinations with their version, even with History disabled.
  Iterable<String> _versionsOf(MediaSession s) sync* {
    if (s.processing != null) yield s.processing!.id;
    for (final version in s.previous) {
      yield version.id;
    }
  }

  bool get _hasStoredSaveHolds {
    final saved = _editorState['uncertainSaves'];
    return saved is Map && saved.isNotEmpty;
  }

  Map<String, Map<String, List<String>>> _saveHolds() {
    final result = <String, Map<String, List<String>>>{};
    if (_uncertainSaves.isEmpty) return result;
    for (final source in _sessions) {
      for (final id in _versionsOf(source)) {
        for (final d in Destination.values) {
          if (checkRepeat(id, d)) {
            ((result[source.id] ??= {})[id] ??= []).add(d.name);
          }
        }
      }
    }
    return result;
  }

  void _restoreSaveHolds(Object? value) {
    final retained = <(String, Destination)>{};
    for (final s in _sessions) {
      final records = value is Map ? value[s.id] : null;
      for (final id in _versionsOf(s)) {
        final names = records is Map ? records[id] : null;
        for (final d in Destination.values) {
          if (d != Destination.automatic &&
              (names is List && names.contains(d.name) || checkRepeat(id, d))) {
            retained.add((id, d));
          }
        }
      }
    }
    _uncertainSaves
      ..clear()
      ..addAll(retained);
  }

  Future<void> _readDeliveries({bool explicit = false}) async {
    final api = bridge;
    if (api is! DeliveryService) return;
    try {
      receipts = await (api as DeliveryService).deliveryHistory();
      final active = _sessions.expand(_versionsOf).toSet();
      _uncertainSaves.removeWhere((key) => !active.contains(key.$1));
      if (explicit) receiptIssue = false;
    } catch (_) {
      receiptIssue = true;
    }
  }

  Future<void> refreshDeliveries() => _run(EditorOperation.loading, (_) async {
    await _readDeliveries(explicit: true);
    if (receiptIssue) {
      throw const FormatException(
        'Check the destination before saving again. Save history is unavailable.',
      );
    }
  });
  bool hasUnconfirmedDelivery(String id) =>
      _uncertainSaves.any((key) => key.$1 == id);
  bool checkRepeat(String id, Destination destination) =>
      _uncertainSaves.contains((id, destination));

  // A provider completion alone cannot certify a multi-file export. Read the
  // journal committed by Swift before telling the editor what happened.
  Future<void> _confirmDelivery(
    int generation,
    Destination destination,
    Set<String> outputs,
    SaveOutcome expected, {
    List<SaveReceipt>? reply,
    required String? receipt,
  }) async {
    final replay =
        reply == null &&
        receipt != null &&
        receipts.any((r) => r.receipt == receipt);
    final prior = {
      for (final r in receipts)
        if (r.destination == destination && r.duplicateRisk)
          r.output: r.outcome.completed ? r.outcome : r.earlier,
    };
    _finishTransfer('Checking save history…');
    await _readDeliveries();
    _deliveryReadGeneration = generation;
    if (_disposed) return;
    final rows = <String, SaveReceipt>{};
    for (final r in receipts) {
      if (r.destination != destination || !outputs.contains(r.output)) continue;
      if (rows.containsKey(r.output)) receiptIssue = true;
      rows[r.output] = r;
    }
    final unresolved = <String>{};
    for (final id in outputs) {
      final row = rows[id];
      if (receiptIssue ||
          replay ||
          row == null ||
          row.receipt != receipt ||
          row.outcome != expected ||
          (prior.containsKey(id) && row.earlier != prior[id]) ||
          (reply != null &&
              !reply.any(
                (r) =>
                    r.output == id &&
                    r.destination == destination &&
                    r.outcome == expected &&
                    r.receipt == receipt,
              ))) {
        unresolved.add(id);
      } else if (expected != SaveOutcome.canceled) {
        _uncertainSaves.remove((id, destination));
      }
    }
    if (unresolved.isEmpty) return;
    for (final id in unresolved) {
      if (rows[id]?.pending == true && !receiptIssue) continue;
      _uncertainSaves.add((id, destination));
      receiptIssue = true;
    }
    throw PlatformException(
      code: 'save_uncertain',
      message: expected == SaveOutcome.seen || expected == SaveOutcome.missing
          ? 'Couldn’t confirm your choice. Check the save history.'
          : 'Couldn’t confirm the save. Check the destination before retrying.',
    );
  }

  Future<void> checkDestination(SaveReceipt receipt, bool found) =>
      _run(EditorOperation.exporting, (generation) async {
        final api = bridge;
        final current = receipts
            .where(
              (r) =>
                  r.output == receipt.output &&
                  r.destination == receipt.destination &&
                  r.pending &&
                  r.time == receipt.time &&
                  r.receipt == receipt.receipt &&
                  r.earlier == receipt.earlier,
            )
            .singleOrNull;
        if (!receipt.pending || api is! DeliveryService || current == null) {
          throw const FormatException('Reopen your save details.');
        }
        final reply = await (api as DeliveryService).checkDestination(
          current,
          found,
        );
        if (!_current(generation)) return;
        await _confirmDelivery(
          generation,
          current.destination,
          {current.output},
          found ? SaveOutcome.seen : SaveOutcome.missing,
          reply: reply,
          receipt: current.receipt,
        );
        if (!_current(generation)) return;
        notice = found
            ? 'Marked as found by you.'
            : 'Marked as missing. Save again when ready.';
      }, transfer: _Transfer.receipt);
  bool sameVerifiedCopy(MediaSession original, MediaSession current) =>
      current.processing?.needsRecheck == false && _sameCopy(original, current);

  // Reopening history can decode the same receipt into a new Dart object.
  bool _sameCopy(MediaSession original, MediaSession? current) {
    if (current == null) return false;
    final before = original.processing;
    final after = current.processing;
    final patch = before?.metadataPatch;
    return before != null &&
        after != null &&
        readyToSave(original) &&
        readyToSave(current) &&
        current.id == original.id &&
        current.sourceDigest == original.sourceDigest &&
        current.inspection.kind == original.inspection.kind &&
        after.inspection.kind == current.inspection.kind &&
        before.id == after.id &&
        before.outputDigest == after.outputDigest &&
        before.planId == after.planId &&
        before.outputDisplayName == after.outputDisplayName &&
        (patch == null
            ? after.metadataPatch == null &&
                  mapEquals(before.patch.toMap(), after.patch.toMap())
            : after.metadataPatch?.equivalent(patch) == true);
  }

  bool _sameReport(IntegrityReport before, IntegrityReport after) =>
      before.status == after.status &&
      listEquals(before.limitations, after.limitations) &&
      listEquals(
        [
          for (final check in before.checks)
            (check.name, check.status, check.detail),
        ],
        [
          for (final check in after.checks)
            (check.name, check.status, check.detail),
        ],
      );

  /// Refresh only selected results. This operation cannot deliver a file.
  /// Changes to warnings require a fresh review on the same screen.
  Future<void> checkRecoveredCopies(List<MediaSession> chosen) {
    final pending = chosen
        .where((s) => s.processing?.needsRecheck == true)
        .toList(growable: false);
    return _run(EditorOperation.checkingCopies, (generation) async {
      final api = bridge;
      final byId = {for (final s in _sessions) s.id: s};
      final jobs = {for (final row in queue) row.sessionId: row};
      if (api is! JobExecutor ||
          pending.isEmpty ||
          chosen.length > 100 ||
          chosen.map((e) => e.id).toSet().length != chosen.length ||
          chosen.map((e) => e.processing?.id).toSet().length != chosen.length ||
          chosen.any((s) => !_sameCopy(s, byId[s.id]))) {
        throw const FormatException(
          'These results changed. Review your copies again.',
        );
      }
      _checkingTotal = pending.length;
      var failed = 0;
      try {
        for (final original in pending) {
          if (!_current(generation)) return;
          ++_checkingIndex;
          _emit();
          final copy = original.processing!;
          if (acknowledgedProcessingId == copy.id) {
            acknowledgedProcessingId = null;
          }
          final row = jobs[original.id];
          final matching = row != null && row.matches(original);
          try {
            final result = await (api as JobExecutor).verifyReceipt(
              original.id,
              copy.id,
            );
            if (!_current(generation)) return;
            final index = _sessions.indexWhere((s) => _sameCopy(original, s));
            if (index < 0 ||
                !sameVerifiedCopy(original, result) ||
                matching && !row.matches(result)) {
              throw const FormatException('Recovered copy changed.');
            }
            _sessions = List.of(_sessions)..[index] = result;
            if (selected?.id == original.id) selected = result;
            if (matching && row.stage != WorkStage.skipped) {
              _heldReceipts.remove(copy.id);
              row.complete(result.processing!);
            }
          } catch (_) {
            if (!_current(generation)) return;
            failed++;
            if (matching && row.stage != WorkStage.skipped) {
              _heldReceipts.add(copy.id);
              row.stage = WorkStage.review;
              row.message =
                  'Could not verify this copy. Check the original or retry.';
            }
          }
        }
        if (!_current(generation)) return;
        await _persist();
        if (!_current(generation)) return;
        if (failed > 0) {
          throw FormatException(
            'Could not verify $failed of $_checkingTotal. Retry or deselect the unchecked copies.',
          );
        }
        notice = 'Checks finished. Review your selection before saving.';
      } finally {
        _checkingIndex = 0;
        _checkingTotal = 0;
      }
    });
  }

  Future<void> deliverCopies(
    Destination where,
    List<MediaSession> chosen, {
    Set<String> acknowledgedIds = const {},
    bool permitRepeat = false,
  }) {
    final copies = List<MediaSession>.of(chosen);
    final accepted = Set<String>.of(acknowledgedIds);
    return _run(
      EditorOperation.exporting,
      (generation) async {
        final byId = {for (final s in sessions) s.id: s};
        final current = <MediaSession>[];
        for (final original in copies) {
          final source = byId[original.id];
          if (source == null ||
              original.processing?.needsRecheck != false ||
              !sameVerifiedCopy(original, source) ||
              !_sameReport(
                original.processing!.integrity,
                source.processing!.integrity,
              )) {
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
      },
      reconcileOnFailure: true,
      transfer: _Transfer.forDestination(where),
    );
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
    if (current.any((s) => needsPlanReview(s.processing))) {
      throw const FormatException(
        'Check the unfinished edit before saving this copy.',
      );
    }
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
      if (!permitRepeat && ids.any((id) => checkRepeat(id, where))) {
        throw const FormatException(
          'Check the destination. Use Save options if you need another copy.',
        );
      }
      if (!permitRepeat && existing.any((r) => r.duplicateRisk)) {
        throw const FormatException(
          'You already saved or shared this copy. Use Save options to make another copy.',
        );
      }
      final DeliveryReply response;
      try {
        response = await (api as DeliveryService).deliver(where, targets);
        done = response.completed;
      } catch (failure) {
        if (failure is FormatException ||
            (failure is PlatformException &&
                failure.code == 'save_uncertain')) {
          _uncertainSaves.addAll(ids.map((id) => (id, where)));
        }
        rethrow;
      }
      // Cancel can race a committed save. Reconcile its receipt even when
      // the cancellation made this generation ineligible for a success notice.
      if (_disposed) return;
      await _confirmDelivery(
        generation,
        where,
        ids,
        !done
            ? SaveOutcome.canceled
            : where == Destination.share
            ? SaveOutcome.handedOff
            : SaveOutcome.saved,
        receipt: response.receipt,
      );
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
    final remaining = count == 1 ? 'copy is' : 'copies are';
    notice = !done
        ? '${where == Destination.share ? "Share" : "Export"} canceled. Your processed $remaining still available here.'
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
  ) => _run(
    EditorOperation.exporting,
    (generation) async {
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
    },
    reconcileOnFailure: true,
    transfer: _Transfer.forDestination(where),
  );
}
