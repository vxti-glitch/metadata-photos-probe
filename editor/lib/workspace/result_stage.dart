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

  List<MediaSession> _newBatchOutputs() {
    final queueById = {
      for (final item in widget.controller.queue) item.sessionId: item,
    };
    return widget.controller.sessions.where((session) {
      return _attemptedBatchIds.contains(session.id) &&
          _resultIsCurrent(session) &&
          queueById[session.id]?.status == 'completed';
    }).toList();
  }

  Widget _resultContent(BuildContext context) {
    final controller = widget.controller;
    if (!widget.batch) {
      final current =
          controller.sessions
              .where((session) => session.id == widget.session.id)
              .firstOrNull ??
          widget.session;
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
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              pending == null
                  ? 'Finish the previous edit before starting a new one.'
                  : pending.stage == WorkStage.review
                  ? 'A copy may have been saved. Check it before starting over.'
                  : pending.stage == WorkStage.missing
                  ? 'Locate the original file to resume this edit.'
                  : 'Your original is unchanged. You can retry with the same edits or skip this file to start over.',
            ),
            if (pending != null && (pending.canRetry || pending.canResume))
              FilledButton.tonalIcon(
                key: const Key('retrySingleEdit'),
                onPressed: controller.busy || !controller.ready
                    ? null
                    : () => controller.retryFile(current.id),
                icon: const Icon(CupertinoIcons.refresh),
                label: Text(
                  pending.canRetry ? 'Retry this edit' : 'Resume this edit',
                ),
              ),
            TextButton(
              key: const Key('openRecovery'),
              onPressed: controller.busy
                  ? null
                  : () => BatchScreen.open(context, controller),
              child: const Text('Review unfinished files'),
            ),
          ],
        );
      }
      return const Text(
        'No processed copy is available. Review the error, then edit and try again.',
      );
    }
    final sessions = controller.sessions
        .where(
          (session) =>
              controller.batchSelection.contains(session.id) &&
              !_excluded.contains(session.id),
        )
        .toList();
    final queueById = {
      for (final item in controller.queue) item.sessionId: item,
    };
    final withOutput = _newBatchOutputs();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Batch results', style: Theme.of(context).textTheme.headlineSmall),
        SaveOptions(
          controller: controller,
          items: withOutput,
          acknowledged: _acknowledgeBatchExport
              ? withOutput.map((s) => s.processing!.id).toSet()
              : {},
        ),
        const SizedBox(height: 4),
        Text(
          '${withOutput.length} ${_viewingExistingCopy ? 'saved copies available' : 'new copies created'} · ${_attemptedBatchIds.length - withOutput.length} attempted files need attention',
          style: TextStyle(color: AppTheme.of(context).muted),
        ),
        if (withOutput.any(
          (session) =>
              session.processing!.integrity.hasAdditionalDetailsWarning,
        )) ...[
          const SizedBox(height: 8),
          Text(
            'Some other file details may have changed in the marked copies. Your originals are unchanged.',
            key: const Key('batchAdditionalDetailsWarning'),
            style: TextStyle(color: AppTheme.of(context).warning, fontSize: 13),
          ),
        ],
        if (withOutput.any(
          (session) => session.processing!.integrity.needsAcknowledgment,
        )) ...[
          const SizedBox(height: 8),
          Text(
            'Some preservation checks have limited verification. Review each copy’s Details before exporting.',
            key: const Key('batchVerificationNotice'),
            style: TextStyle(color: AppTheme.of(context).muted, fontSize: 13),
          ),
        ],
        const SizedBox(height: 12),
        for (final session in sessions)
          Card(
            color: AppTheme.of(context).surface,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(
                children: [
                  ListTile(
                    title: Text(session.displayName),
                    subtitle: Text(
                      !_attemptedBatchIds.contains(session.id)
                          ? 'Unchanged — no copy created'
                          : queueById[session.id]?.status == 'completed' &&
                                session.processing != null &&
                                session.processing!.id !=
                                    _processingIdsBefore[session.id]
                          ? '${session.processing!.outputDisplayName ?? 'Processed copy'}\n${_viewingExistingCopy ? 'Saved copy' : 'Copy created'} · ${_integrityStatusLabel(session.processing!.integrity)}'
                          : queueById[session.id]?.message ??
                                'No new copy created',
                    ),
                    trailing: Icon(
                      !_attemptedBatchIds.contains(session.id)
                          ? Icons.remove_circle_outline
                          : queueById[session.id]?.status == 'completed' &&
                                session.processing != null &&
                                session.processing!.id !=
                                    _processingIdsBefore[session.id]
                          ? (session
                                    .processing!
                                    .integrity
                                    .hasAdditionalDetailsWarning
                                ? Icons.info_outline
                                : Icons.check_circle_outline)
                          : Icons.error_outline,
                      color: !_attemptedBatchIds.contains(session.id)
                          ? AppTheme.of(context).muted
                          : queueById[session.id]?.status == 'completed' &&
                                session.processing != null &&
                                session.processing!.id !=
                                    _processingIdsBefore[session.id]
                          ? (session
                                    .processing!
                                    .integrity
                                    .hasAdditionalDetailsWarning
                                ? AppTheme.of(context).warning
                                : AppTheme.of(context).accent)
                          : AppTheme.of(context).warning,
                    ),
                  ),
                  if (_attemptedBatchIds.contains(session.id) &&
                      session.processing != null &&
                      session.processing!.id !=
                          _processingIdsBefore[session.id]) ...[
                    _integritySummary(
                      session.processing!.integrity,
                      session.processing!.id,
                    ),
                    _openComparison(session, session.processing!),
                  ],
                ],
              ),
            ),
          ),
        if (controller.queue.any(
          (item) =>
              _attemptedBatchIds.contains(item.sessionId) && !item.finished,
        )) ...[
          FilledButton.tonalIcon(
            key: const Key('openRecovery'),
            onPressed: () => BatchScreen.open(context, controller),
            icon: const Icon(CupertinoIcons.list_bullet),
            label: const Text('Review individual files'),
          ),
          if (controller.queueFailedCount > 0 ||
              controller.queueWaitingCount > 0)
            OutlinedButton.icon(
              key: const Key('retryUnfinishedBatch'),
              onPressed: controller.busy || !controller.ready
                  ? null
                  : () {
                      _updateDraft(() {
                        _acknowledgeBatchExport = false;
                        _acknowledgedBatchOutputs = null;
                      });
                      if (controller.queueWaitingCount > 0) {
                        controller.resumeWaiting();
                      } else {
                        controller.retryFailures();
                      }
                    },
              icon: const Icon(Icons.refresh),
              label: Text(
                controller.queueWaitingCount > 0
                    ? 'Resume waiting files'
                    : 'Retry failed files',
              ),
            ),
        ],
        if (withOutput.any(
          (session) => session.processing!.integrity.needsAcknowledgment,
        ))
          CheckboxListTile(
            key: const Key('acknowledgeBatchExport'),
            value: _acknowledgeBatchExport,
            onChanged: controller.busy
                ? null
                : (value) => _updateDraft(() {
                    _acknowledgeBatchExport = value ?? false;
                    _acknowledgedBatchOutputs = _acknowledgeBatchExport
                        ? _batchOutputSignature()
                        : null;
                  }),
            title: const Text('Accept the listed limitations for ready copies'),
            subtitle: const Text(
              'Review each copy’s checks and limitations in Details before exporting.',
            ),
          ),
      ],
    );
  }
}
