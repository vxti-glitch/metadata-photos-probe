// Dart · batch_execution.dart · Flutter · queue admission, checkpoint, execution and receipt reconciliation
part of '../editor_controller.dart';

extension _BatchExecution on EditorController {
  Future<bool> _checkpointCommitted() async {
    try {
      final state = await bridge.loadEditorState();
      final stored = state['queue'] ?? const [];
      if ((state.isNotEmpty && state['schemaVersion'] != 1) ||
          stored is! List) {
        throw const FormatException('Check saved edits.');
      }
      if (_sameRecords(stored, queue.map((q) => q.toMap()).toList())) {
        _editorState = state;
        return true;
      }
      if (_sameRecords(stored, _editorState['queue'] ?? const [])) return false;
    } catch (_) {
      // The commit outcome is unknown. Recovery on startup owns this journal.
    }
    _stateWriteBlocked = true;
    capabilities = null;
    return false;
  }

  static bool _sameRecords(Object? left, Object? right) {
    if (left is List && right is List) {
      return left.length == right.length &&
          left.asMap().entries.every(
            (e) => _sameRecords(e.value, right[e.key]),
          );
    }
    if (left is Map && right is Map) {
      return left.length == right.length &&
          left.keys.every(
            (key) =>
                right.containsKey(key) && _sameRecords(left[key], right[key]),
          );
    }
    return left == right;
  }

  Future<void> _processReviewedBatch(
    Map<String, MetadataPatch> patches, {
    bool retry = false,
    String? presetId,
  }) async {
    if (busy || !ready || patches.isEmpty) return;
    final sources = {for (final s in _sessions) s.id: s};
    final ids = patches.keys.toSet();
    if (receiptIssue ||
        unconfirmedSaves.any(
          (r) => ids.any((id) => sources[id]?.processing?.id == r.output),
        )) {
      error = 'Check the previous save in Save options before editing this file again.';
      recordError(error!, code: 'ERR_EXPORT_UNREADY');
      return;
    }
    if (ids.length > 100) {
      error = 'Choose up to 100 files at a time.';
      recordError(error!);
      return;
    }
    final wasBatchMode = isBatchMode;
    final priorSelectionId = selected?.id;
    for (final entry in patches.entries) {
      final s = sources[entry.key];
      final invalid = entry.value.validate(
        image: s?.inspection.kind.isImage == true,
      );
      final supported = s == null
          ? const <String>{}
          : capabilities!.fieldsFor(s.inspection.kind);
      if (s == null ||
          invalid != null ||
          !supported.containsAll(entry.value.values.keys) ||
          !supported.containsAll(entry.value.removals)) {
        error = invalid ?? 'A batch field is unsupported.';
        recordError(error!);
        return;
      }
    }
    final service = bridge;
    final executor = service is JobExecutor ? service as JobExecutor : null;
    if (retry &&
        (!ids.every(
          (id) => queue.any(
            (q) =>
                q.sessionId == id &&
                (q.canRetry || q.canResume) &&
                q.patch.equivalent(patches[id]!),
          ),
        ))) {
      error = 'Choose a waiting or failed file.';
      recordError(error!);
      return;
    }
    if (!retry && hasWorkToResume) {
      notice = null;
      error = 'Resume or skip unfinished files before starting another edit.';
      recordError(error!);
      return;
    }
    await _run(EditorOperation.processing, (generation) async {
      _batchRunning = true;
      _pauseRequested = false;
      _attemptTotal = ids.length;
      _attempted = 0;
      _pauseMessage = null;
      try {
        if (executor != null) {
          final nameless = ids
              .where((id) => !_reviewedNames.containsKey(id))
              .toList();
          final assigned = nameless.isEmpty
              ? <String, String>{}
              : await bridge.reserveOutputNames(nameless);
          if (!_current(generation)) return;
          _validateReservations(nameless, assigned);
          final names = {
            for (final id in ids) id: assigned[id] ?? _reviewedNames[id]!,
          };
          _validateReservations(ids, names);
          if (ids.any((id) => sources[id]?.sourceDigest == null)) {
            throw const FormatException(
              'The original or its filename could not be confirmed.',
            );
          }
          _reviewedNames.addAll(assigned);
        }
        final prior = queue;
        final priorLog = activity;
        if (!retry) {
          queue = [
            for (final entry in patches.entries)
              QueueItem(
                entry.key,
                entry.value,
                reservedName: _reviewedNames[entry.key],
                sourceDigest: sources[entry.key]!.sourceDigest,
                planId: executor == null ? null : newPlanId(),
                priorOutputId: sources[entry.key]!.processing?.id,
                automaticSave: automaticSave,
                catalogRevision: cameraCatalogRevision,
              ),
          ];
        }
        if (!retry || activity.active == null) {
          activity = activity.starting(
            queue,
            presets.any((p) => p.id == presetId) ? presetId : null,
          );
        }
        try {
          await _persist();
        } catch (_) {
          // A failed platform reply does not tell us whether SQLite committed.
          // Never let a later diagnostics write overwrite an admitted batch.
          if (retry || !await _checkpointCommitted()) {
            activity = priorLog;
            queue = prior;
          }
          rethrow;
        }
        _emit();
        void finishing() {
          _finishTransfer(
            queue.length > 1 ? 'Finishing batch…' : 'Finishing your copy…',
          );
        }

        final admitted = queue.where((q) => ids.contains(q.sessionId)).toList();
        _remainingAttempt = admitted;
        for (final (index, item) in admitted.indexed) {
          if (!_current(generation) || _pauseRequested) break;
          _remainingAttempt = admitted.skip(index + 1);
          // A failed write refreshes the whole list. A missing sibling
          // still occupies its reviewed position in the progress count.
          if (!item.canRetry &&
              !item.canResume &&
              item.stage != WorkStage.missing) {
            continue;
          }
          final source = _sessions
              .where((s) => s.id == item.sessionId)
              .firstOrNull;
          if (item.stage == WorkStage.missing ||
              source == null ||
              item.sourceDigest != null &&
                  item.sourceDigest != source.sourceDigest) {
            item.restore(null);
            _attempted++;
            if (_attempted == _attemptTotal) finishing();
            await _persist();
            _emit();
            continue;
          }
          if (executor != null) {
            item.planId ??= newPlanId();
            item.sourceDigest ??= source.sourceDigest;
            item.reservedName ??= _reviewedNames[source.id];
          }
          item.stage = WorkStage.running;
          item.attempt++;
          item.message = null;
          try {
            await _persist();
          } catch (_) {
            item.stage = WorkStage.interrupted;
            rethrow;
          }
          _emit();
          if (!_current(generation)) {
            item.stage = WorkStage.interrupted;
            break;
          }
          String? failureCode;
          try {
            _rememberInPlace(source.withoutOutput());
            final result = executor == null
                ? await bridge.processMetadata(source.id, item.patch)
                : await executor.executePlan(
                    sessionId: source.id,
                    planId: item.planId!,
                    attempt: item.attempt,
                    expectedName: item.reservedName!,
                    sourceDigest: item.sourceDigest!,
                    patch: item.patch,
                    automaticSave: item.automaticSave,
                  );
            if (!_current(generation)) {
              item.stage = WorkStage.interrupted;
              break;
            }
            _validateProcessed(source, item.patch, result);
            if (!item.matches(result)) {
              throw const FormatException(
                'Processed copy does not match the reviewed plan.',
              );
            }
            _rememberInPlace(result);
            _heldReceipts.remove(result.processing!.id);
            item.complete(result.processing!);
          } catch (failure) {
            if (!_current(generation)) {
              item.stage = WorkStage.interrupted;
              break;
            }
            item.stage = WorkStage.failed;
            item.message = jobError(failure, item.reservedName);
            failureCode = EditorController.classifyFailureCode(
              failure,
              item.message!,
            );
            try {
              final recovered = await bridge.listSessions();
              if (!_current(generation)) {
                item.stage = WorkStage.interrupted;
                break;
              }
              _sessions = recovered;
              _normalizeBatchState();
              _holdUnconfirmedOutputs();
              acknowledgedProcessingId = null;
              final current = recovered
                  .where((s) => s.id == item.sessionId)
                  .firstOrNull;
              if (current != null &&
                  item.planId != null &&
                  item.matches(current) &&
                  executor != null) {
                // A transport failure may arrive after the native job committed.
                item.stage = WorkStage.review;
                item.message = 'Check the saved copy before retrying.';
                final checked = await executor.verifyReceipt(
                  current.id,
                  current.processing!.id,
                );
                if (_current(generation) &&
                    item.matches(checked) &&
                    sameVerifiedCopy(current, checked)) {
                  _rememberInPlace(checked);
                  _heldReceipts.remove(checked.processing!.id);
                  item.complete(checked.processing!);
                }
              }
            } catch (_) {
              if (_current(generation) && item.stage != WorkStage.review) {
                capabilities = null;
                error = 'Local history could not be refreshed. Restart before exporting.';
              }
            }
          }
          if (failureCode != null && !item.finished) {
            // The next checkpoint owns this write. A separate recordError
            // call here would defer history past the durable job checkpoint.
            final code = failureCode;
            final checks = code == 'ERR_MEDIA_INTEGRITY'
                ? safeIntegrityCheckLabels(item.message)
                : const <String>[];
            final message = checks.isNotEmpty
                ? 'Verification failed. Checks: ${checks.join(', ')}.'
                : code == 'ERR_UNSUPPORTED_MEDIA' &&
                      movieLocationHelp(item.message) != null
                ? item.message
                : null;
            _rememberIssue(code, message);
            if (capabilities == null && error != null) {
              _rememberIssue('ERR_WORKSPACE_READ', error);
            }
            if (item.canRetry && item.attemptsExhausted) item.requireReview();
            // Retried siblings stay failed until their turn. Only the
            // remaining jobs in this attempt determine whether to pause.
            if (preferences.pauseOnError && _hasUnstartedWork) {
              _pauseRequested = true;
            }
          }
          _attempted++;
          if (_attempted == _attemptTotal) finishing();
          await _persist();
          _emit();
          if (!ready) break;
        }
        if (!_current(generation)) {
          for (final item in queue.where((e) => ids.contains(e.sessionId))) {
            if (item.stage == WorkStage.running ||
                item.stage == WorkStage.pending) {
              item.stage = WorkStage.interrupted;
            }
          }
        }
        if (_current(generation)) finishing();
        if (!_disposed) await _persist();
        if (_current(generation)) {
          selected = _sessions
              .where((s) => s.id == priorSelectionId)
              .firstOrNull;
          isBatchMode = wasBatchMode;
          _normalizeBatchState();
          if (queue.isNotEmpty && queue.every((q) => q.finished)) _feedback();
          if (_pauseRequested && _hasUnstartedWork) {
            final reason = _pauseMessage ?? 'Batch paused.';
            notice = queueAttentionCount > 0
                ? '$reason Review the files that need attention.'
                : '$reason Resume when ready.';
          } else if (retry &&
              !wasBatchMode &&
              queueTotal == 1 &&
              queue.single.sessionId == priorSelectionId &&
              queue.single.canRetry) {
            // Retry goes straight through the queue, skipping processMetadata's
            // single-edit banner. Explain the latest failure on this draft too.
            notice = null;
            error ??= queue.single.message;
          } else if (queueWaitingCount > 0 || queueAttentionCount > 0) {
            _showBatchTotals(
              [
                '$queueCompletedCount of $queueTotal ready.',
                if (queueWaitingCount > 0) '$queueWaitingCount waiting.',
                if (queueAttentionCount > 0)
                  queueAttentionCount == 1
                      ? '1 needs attention.'
                      : '$queueAttentionCount need attention.',
              ].join(' '),
            );
          } else if (!wasBatchMode &&
              queueTotal == 1 &&
              queueCompletedCount == 1) {
            final anotherDraft =
                retry &&
                priorSelectionId != null &&
                !ids.contains(priorSelectionId);
            notice = anotherDraft
                ? 'Previous edit finished. Your current draft is unchanged.'
                : EditorController.copyReadyNotice;
          } else {
            _showBatchTotals(
              'Batch finished: $queueCompletedCount/$queueTotal ready.',
            );
          }
        }
      } finally {
        _remainingAttempt = null;
        _attemptTotal = 0;
        _attempted = 0;
        _pauseMessage = null;
        _pauseRequested = false;
        _batchRunning = false;
      }
    }, reconcileOnFailure: true);
  }
}
