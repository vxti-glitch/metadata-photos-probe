// Dart · activity_actions.dart · Flutter · recovery and storage actions
part of '../editor_controller.dart';

extension ActivityActions on EditorController {
  Future<void> preferencesForHistory({
    int? keep,
    int? versions,
    bool clear = false,
  }) => _run(EditorOperation.preferences, (_) async {
    final prior = activity;
    activity = activity.configure(keep: keep, previous: versions, clear: clear);
    try {
      await _persist();
    } catch (_) {
      activity = prior;
      rethrow;
    }
    if (clear) {
      notice =
          'History cleared. Your projects and unfinished work are still here.';
    }
  });
  Future<void> inspectSpace({bool clean = false}) => _run(
    clean ? EditorOperation.cleaning : EditorOperation.storage,
    (generation) async {
      final service = bridge;
      if (service is! WorkspaceStorage) {
        throw const FormatException('Storage details are unavailable.');
      }
      disk = null;
      final api = service as WorkspaceStorage;
      final snapshot = clean
          ? await api.clearTemporary()
          : await api.storageSnapshot();
      if (!_current(generation)) return;
      if (clean) {
        final id = selected?.id;
        final restored = await bridge.listSessions();
        if (!_current(generation)) return;
        _sessions = restored;
        selected = restored.where((e) => e.id == id).firstOrNull;
        _normalizeBatchState();
        notice = 'Temporary files and previews cleared. Your projects and exports are unchanged.';
      }
      disk = snapshot;
    },
    reconcileOnFailure: clean,
  );
  List<MediaSession> currentResults(ProcessingRun entry) {
    final wanted = {
      for (final f in entry.files)
        if (f.stage == WorkStage.completed && f.output != null)
          f.session: f.output,
    };
    return sessions
        .where(
          (s) =>
              readyToSave(s) &&
              !needsPlanReview(s.processing) &&
              wanted[s.id] == s.processing?.id,
        )
        .toList();
  }

  bool get hasPendingDestination => receiptIssue || unconfirmedSaves.isNotEmpty;
  Future<void> useRun(ProcessingRun run, {bool? photos}) async {
    if (!ready || busy || hasWorkToResume || run.reusable == null) return;
    final recipe = run.reusable!;
    if (photos != null) {
      final initial = sessions.map((s) => s.id).toSet();
      await importSelection(
        photos ? ImportSource.original : ImportSource.files,
        intent: ImportIntent.history(run.id),
      );
      if (selected == null || initial.contains(selected!.id)) return;
    }
    if (_disposed ||
        selected == null ||
        busy ||
        selected!.processing != null ||
        !ready) {
      return;
    }
    stagePreset(preset: SavedPreset(newPlanId(), 'Earlier settings', recipe));
  }

  Future<void> restoreVersion(String session, String output) =>
      _run(EditorOperation.restoring, (generation) async {
        final api = bridge;
        final existing = _sessions.where((s) => s.id == session).firstOrNull;
        if (api is! VersionStore ||
            existing == null ||
            _heldReceipts.contains(output) ||
            hasPendingDestination ||
            hasWorkToResume) {
          throw const FormatException(
            'Check your saves and finish your current changes first.',
          );
        }
        final revived = await (api as VersionStore).restoreVersion(
          session,
          output,
        );
        if (!_current(generation)) return;
        if (!readyToSave(revived) ||
            revived.processing?.needsRecheck != false ||
            revived.processing?.outputDigest == null ||
            revived.inspection.kind != existing.inspection.kind ||
            revived.id != session ||
            revived.processing?.id != output ||
            revived.sourceDigest == null ||
            revived.sourceDigest != existing.sourceDigest) {
          throw const FormatException('The earlier copy could not be checked.');
        }
        if (queue.any((q) => q.sessionId == session)) {
          activity = activity.sync(queue, receipts).detach();
          queue = [];
        }
        _rememberInPlace(revived);
        acknowledgedProcessingId = null;
        await _readDeliveries();
        await _persist();
        notice = 'Earlier copy checked. Review it before saving.';
      }, reconcileOnFailure: true);
}
