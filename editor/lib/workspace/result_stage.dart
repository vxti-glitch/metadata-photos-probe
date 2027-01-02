// Dart · result_stage.dart · Flutter · single result, recoverable errors and batch outcomes
part of '../metadata_form.dart';

extension _ResultStage on _MetadataFormState {
  bool _resultIsCurrent(MediaSession session) {
    final result = session.processing;
    if (result == null || result.id == _processingIdsBefore[session.id]) {
      return false;
    }
    if (widget.controller.needsPlanReview(result)) return false;
    if (_viewingExistingCopy || result.planId == null) return true;
    final row = widget.controller.queue
        .where((q) => q.sessionId == session.id)
        .firstOrNull;
    return row != null &&
        row.stage == WorkStage.completed &&
        row.matches(session);
  }

  // Processing updates Recents in completion order. Keep the results and
  // handoff in the original review order even when resuming a subset.
  List<MediaSession> _newBatchOutputs() {
    final ready = {
      for (final copy in widget.controller.completedCopies) copy.id: copy,
    };
    return [
      for (final id in _attemptedBatchIds)
        if (widget.controller.batchSelection.contains(id) &&
            !_excluded.contains(id) &&
            ready.containsKey(id) &&
            ready[id]!.processing!.id != _processingIdsBefore[id])
          ready[id]!,
    ];
  }

  MediaSession get _singleResultSession =>
      widget.controller.sessions
          .where((session) => session.id == widget.session.id)
          .firstOrNull ??
      widget.session;

  Widget _resultContent(BuildContext context) {
    final controller = widget.controller;
    if (!widget.batch) {
      final current = _singleResultSession;
      final output = current.processing;
      final isNew = output != null && _resultIsCurrent(current);
      if (isNew) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              output.integrity.hasMismatch
                  ? _viewingExistingCopy
                        ? 'Saved copy failed integrity checks'
                        : 'New output failed integrity checks'
                  : _viewingExistingCopy
                  ? 'Saved copy'
                  : 'Copy created',
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            SaveOptions(
              controller: controller,
              items: [current],
              acknowledged: controller.acknowledged ? {output.id} : {},
            ),
            _buildProcessingResults(context, output),
          ],
        );
      }
      if (controller.hasWorkToResume) {
        final pending = controller.queue
            .where((row) => row.sessionId == current.id && !row.finished)
            .firstOrNull;
        final name = pending?.reservedName;
        final nameTaken =
            pending?.canRetry == true &&
            name != null &&
            validOutputName(name) &&
            pending?.message == nameConflictMessage(name);
        final changedSource =
            pending?.canRetry == true &&
            pending?.message == changedSourceMessage;
        final VoidCallback? review = controller.busy
            ? null
            : () => BatchScreen.open(context, controller);
        final VoidCallback? retry = controller.busy || !controller.ready
            ? null
            : () => controller.retryFile(current.id);
        final reviewButton = FilledButton.tonal(
          key: const Key('openRecovery'),
          onPressed: review,
          child: const Text('Review file', textAlign: TextAlign.center),
        );
        final checkButton = TextButton(
          key: const Key('retrySingleEdit'),
          onPressed: retry,
          child: const Text(
            'Check file and retry',
            textAlign: TextAlign.center,
          ),
        );
        final size = MediaQuery.sizeOf(context);
        final sideBySide =
            size.width > size.height &&
            size.width >= 510 &&
            MediaQuery.textScalerOf(context).scale(14) <= 18;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              pending == null
                  ? 'Finish the previous edit before starting a new one.'
                  : nameTaken
                  ? 'Check $name in Files → Processed Media. Move or rename it before retrying.'
                  : changedSource
                  ? 'Choose Skip in Recovery, then select the original again.'
                  : pending.stage == WorkStage.review
                  ? 'A copy may have been saved. Check it before starting over.'
                  : pending.stage == WorkStage.missing
                  ? 'Locate the original file to resume this edit.'
                  : 'Your original is unchanged. You can retry with the same edits or skip this file to start over.',
            ),
            if (changedSource) ...[
              const SizedBox(height: 12),
              if (sideBySide)
                Row(
                  children: [
                    Expanded(child: reviewButton),
                    const SizedBox(width: 8),
                    Expanded(child: checkButton),
                  ],
                )
              else ...[
                reviewButton,
                checkButton,
              ],
            ] else ...[
              if (pending != null && (pending.canRetry || pending.canResume))
                FilledButton.tonalIcon(
                  key: const Key('retrySingleEdit'),
                  onPressed: retry,
                  icon: const Icon(CupertinoIcons.refresh),
                  label: Text(
                    pending.canRetry ? 'Retry this edit' : 'Resume this edit',
                  ),
                ),
              TextButton(
                key: const Key('openRecovery'),
                onPressed: review,
                child: const Text(
                  'Review unfinished files',
                  textAlign: TextAlign.center,
                ),
              ),
            ],
          ],
        );
      }
      return const Text(
        'No processed copy is available. Review the error, then edit and try again.',
      );
    }
    final byId = {
      for (final session in controller.sessions) session.id: session,
    };
    final sessions = [
      for (final id in {..._attemptedBatchIds, ...controller.batchSelection})
        if (controller.batchSelection.contains(id) &&
            !_excluded.contains(id) &&
            byId.containsKey(id))
          byId[id]!,
    ];
    final queueById = {
      for (final item in controller.queue) item.sessionId: item,
    };
    final withOutput = _newBatchOutputs();
    final readyIds = withOutput.map((s) => s.id).toSet();
    final scope = _attemptedBatchIds
        .intersection(controller.batchSelection)
        .difference(_excluded);
    final jobs = queueById.values.where((q) => scope.contains(q.sessionId));
    final active = jobs.where((q) => q.stage == WorkStage.running).length;
    final waiting = jobs.where((q) => q.canResume).length;
    final skipped = jobs.where((q) => q.stage == WorkStage.skipped).length;
    final attention =
        scope.length - readyIds.length - active - waiting - skipped;
    final summary = [
      if (withOutput.length == 1)
        _viewingExistingCopy ? '1 saved copy available' : '1 new copy created'
      else
        '${withOutput.length} ${_viewingExistingCopy ? 'saved copies available' : 'new copies created'}',
      if (active > 0) '$active processing',
      if (waiting > 0) '$waiting waiting',
      if (skipped > 0) '$skipped skipped',
      if (attention > 0)
        attention == 1 ? '1 needs attention' : '$attention need attention',
    ].join(' · ');
    final checked = withOutput.where((s) => !s.processing!.needsRecheck);
    final limited = checked.any(
      (s) => s.processing!.integrity.needsAcknowledgment,
    );
    final header = <Widget>[
      Text('Batch results', style: Theme.of(context).textTheme.headlineSmall),
      SaveOptions(
        controller: controller,
        items: withOutput,
        acknowledged: _acceptedLimits(withOutput),
      ),
      const SizedBox(height: 4),
      Semantics(
        liveRegion: true,
        child: Text(
          summary,
          style: TextStyle(color: AppTheme.of(context).muted),
        ),
      ),
      if (checked.any(
        (session) => session.processing!.integrity.hasAdditionalDetailsWarning,
      )) ...[
        const SizedBox(height: 8),
        Text(
          'Some other file details may have changed in the marked copies. Your originals are unchanged.',
          key: const Key('batchAdditionalDetailsWarning'),
          style: TextStyle(color: AppTheme.of(context).warning, fontSize: 13),
        ),
      ],
      if (limited) ...[
        const SizedBox(height: 8),
        Text(
          _acknowledgeBatchExport
              ? 'Limitations accepted. See Details on each copy.'
              : 'Some checks couldn’t run. Review the limitations in Details on each copy.',
          key: const Key('batchVerificationNotice'),
          style: TextStyle(color: AppTheme.of(context).muted, fontSize: 13),
        ),
      ],
      const SizedBox(height: 12),
      if (jobs.any((q) => !q.finished)) ...[
        FilledButton.tonalIcon(
          key: const Key('openRecovery'),
          onPressed: controller.busy
              ? null
              : () => BatchScreen.open(context, controller),
          icon: const Icon(CupertinoIcons.list_bullet),
          label: const Text('Review individual files'),
        ),
        if (jobs.any((q) => q.canRetry) || waiting > 0)
          OutlinedButton.icon(
            key: const Key('retryUnfinishedBatch'),
            onPressed: controller.busy || !controller.ready
                ? null
                : () {
                    _updateDraft(() {
                      _acknowledgedBatchOutputs = null;
                    });
                    if (waiting > 0) {
                      controller.resumeWaiting(only: scope);
                    } else {
                      controller.retryFailures(only: scope);
                    }
                  },
            icon: Icon(waiting > 0 ? Icons.play_arrow_rounded : Icons.refresh),
            label: Text(
              waiting > 0 ? 'Resume waiting files' : 'Retry failed files',
            ),
          ),
      ],
    ];
    final reviewedOutputs = limited ? _batchReports(withOutput) : null;
    final acknowledgments = <Widget>[
      if (reviewedOutputs != null)
        KeyedSubtree(
          key: _checkAnchor,
          child: CheckboxListTile(
            key: const Key('acknowledgeBatchExport'),
            value: _acknowledgeBatchExport,
            onChanged: controller.busy
                ? null
                : (value) {
                    if (!mounted ||
                        controller.busy ||
                        !controller.ready ||
                        _stage != _FormStage.result ||
                        !mapEquals(reviewedOutputs, _batchReports())) {
                      return;
                    }
                    _updateDraft(() {
                      _acknowledgedBatchOutputs = value == true
                          ? reviewedOutputs
                          : null;
                    });
                  },
            title: const Text('Accept the listed limitations for ready copies'),
          ),
        ),
    ];
    final labels = controller.selectionLabels;
    Widget row(MediaSession session) => _batchResultRow(
      context,
      session,
      labels[session.id] ?? session.displayName,
      queueById[session.id],
      readyIds.contains(session.id),
    );
    if (widget.fillAvailableSpace && sessions.length > 8) {
      // Build only visible receipts. Keep the controls in reach even if
      // one hundred files need a manual acknowledgment.
      return ListView.builder(
        key: const Key('batchResultList'),
        controller: _batchResults,
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
        itemCount: sessions.length + 1,
        itemBuilder: (context, index) {
          if (index == 0) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [...header, ...acknowledgments],
            );
          }
          return row(sessions[index - 1]);
        },
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ...header,
        for (final session in sessions) row(session),
        ...acknowledgments,
      ],
    );
  }

  Widget _batchResultRow(
    BuildContext context,
    MediaSession session,
    String label,
    QueueItem? row,
    bool ready,
  ) {
    final theme = AppTheme.of(context);
    final output = ready ? session.processing : null;
    final (status, icon, tint) = switch (row?.stage) {
      _ when !_attemptedBatchIds.contains(session.id) => (
        'Unchanged — no copy created',
        Icons.remove_circle_outline,
        theme.muted,
      ),
      WorkStage.skipped => ('Skipped', Icons.skip_next_rounded, theme.muted),
      WorkStage.pending || WorkStage.interrupted => (
        widget.controller.busy &&
                widget.controller.operation == EditorOperation.processing
            ? 'Waiting'
            : 'Waiting to resume',
        Icons.schedule,
        theme.muted,
      ),
      WorkStage.running => ('Processing…', Icons.hourglass_empty, theme.accent),
      WorkStage.completed when output?.needsRecheck == true => (
        '${output!.outputDisplayName ?? 'Saved copy'}\nCheck before saving',
        Icons.schedule,
        theme.warning,
      ),
      WorkStage.completed when output != null => (
        '${output.outputDisplayName ?? 'Processed copy'}\n${_viewingExistingCopy ? 'Saved copy' : 'Copy created'} · ${_integrityStatusLabel(output.integrity)}',
        output.integrity.hasAdditionalDetailsWarning ||
                output.integrity.needsAcknowledgment
            ? Icons.info_outline
            : Icons.check_circle_outline,
        output.integrity.hasAdditionalDetailsWarning ||
                output.integrity.needsAcknowledgment
            ? theme.warning
            : theme.accent,
      ),
      _ => (
        row?.message ?? 'No new copy created',
        Icons.error_outline,
        theme.warning,
      ),
    };
    return Card(
      key: PageStorageKey('result-${session.id}-${output?.id}'),
      color: theme.surface,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          children: [
            ListTile(
              title: FileLabel(label),
              subtitle:
                  row?.stage == WorkStage.completed &&
                      output?.outputDisplayName != null
                  ? FileLabel(status)
                  : Text(status),
              trailing: Icon(icon, color: tint),
            ),
            if (output != null && !output.needsRecheck) ...[
              _integritySummary(output.integrity, output.id),
              _openComparison(session, output),
            ],
          ],
        ),
      ),
    );
  }
}
