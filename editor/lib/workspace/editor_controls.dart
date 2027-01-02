// Dart · editor_controls.dart · Flutter · primary actions by stage and destination
part of '../metadata_form.dart';

extension _EditorControls on _MetadataFormState {
  bool get _canRepairNames =>
      _nameFailure != null &&
      widget.controller.bridge is NamedCopies &&
      !widget.controller.hasWorkToResume;

  Widget _primaryActionBar() {
    final c = widget.controller;
    final busy = c.busy || _startingCopy || _updatingReview || _preparingDraft;
    final repairNames = _canRepairNames;
    final colors = AppTheme.of(context);
    final size = MediaQuery.sizeOf(context);
    final landscape = size.width > size.height && size.width >= 510;
    final showHint =
        !landscape &&
        size.height >= 580 &&
        MediaQuery.textScalerOf(context).scale(12) <= 19;
    final actions = switch (_stage) {
      _FormStage.result => _resultFooterActions(),
      _FormStage.edit => [
        Row(
          children: [
            IconButton(
              key: const Key('undoEdit'),
              tooltip: 'Undo edit',
              onPressed: !busy && _history.canUndo ? () => _step(false) : null,
              icon: const Icon(CupertinoIcons.arrow_uturn_left, size: 20),
            ),
            Expanded(
              child: _updatingReview && !_startingCopy
                  ? Semantics(
                      liveRegion: true,
                      child: const Padding(
                        padding: EdgeInsets.symmetric(vertical: 10),
                        child: Text(
                          'Preparing review…',
                          textAlign: TextAlign.center,
                        ),
                      ),
                    )
                  : repairNames
                  ? Semantics(
                      liveRegion: true,
                      child: Text(
                        widget.batch ? 'Check filenames' : 'Check filename',
                        textAlign: TextAlign.center,
                      ),
                    )
                  : FilledButton(
                      key: const Key('primaryeditAction'),
                      style: FilledButton.styleFrom(
                        foregroundColor: colors.accent,
                        backgroundColor: Colors.transparent,
                        disabledBackgroundColor: Colors.transparent,
                        minimumSize: const Size(0, 44),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 5,
                        ),
                      ),
                      onPressed: !busy && !_preparingDraft
                          ? _reviewChanges
                          : null,
                      child: Text(
                        widget.batch
                            ? 'Review ${_sources.length} ${_sources.length == 1 ? 'file' : 'files'}'
                            : 'Review changes',
                        textAlign: TextAlign.center,
                      ),
                    ),
            ),
            IconButton(
              key: const Key('redoEdit'),
              tooltip: 'Redo edit',
              onPressed: !busy && _history.canRedo ? () => _step(true) : null,
              icon: const Icon(CupertinoIcons.arrow_uturn_right, size: 20),
            ),
          ],
        ),
        if (repairNames)
          MainAction(
            key: const Key('repairNames'),
            label: widget.batch ? 'Edit filenames' : 'Edit filename',
            icon: CupertinoIcons.doc,
            onPressed: busy ? null : _editNames,
          )
        else
          MainAction(
            key: const Key('processCopy'),
            label: _reviewBeforeProcessing
                ? 'Review & process'
                : widget.batch
                ? 'Process ${_sources.length} ${_sources.length == 1 ? 'file' : 'files'}'
                : 'Process copy',
            icon: CupertinoIcons.check_mark,
            onPressed: busy || _preparingDraft ? null : _quickProcess,
            busy: _startingCopy && (c.busy || _updatingReview),
          ),
        if (showHint) ...[
          const SizedBox(height: 8),
          Text(
            widget.batch
                ? 'Your originals stay unchanged.'
                : 'Your original stays unchanged.',
            textAlign: TextAlign.center,
            style: TextStyle(color: colors.muted, fontSize: 12),
          ),
        ],
      ],
      _FormStage.review => [
        FilledButton.icon(
          key: const Key('primaryreviewAction'),
          style: FilledButton.styleFrom(
            minimumSize: const Size(0, 52),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
            backgroundColor: colors.button,
            foregroundColor: Colors.white,
          ),
          onPressed: busy || _reviewedNames.isEmpty || _reviewUpdateFailed
              ? null
              : _createReviewedCopy,
          icon: Icon(
            c.operation == EditorOperation.processing
                ? CupertinoIcons.hourglass
                : CupertinoIcons.check_mark,
            size: 20,
          ),
          label: Text(
            c.operation == EditorOperation.processing
                ? c.pauseRequested
                      ? 'Pausing…'
                      : 'Working…'
                : widget.controller.hasWorkToResume
                ? 'Review unfinished files'
                : widget.batch
                ? 'Create ${_reviewedNames.length} ${_reviewedNames.length == 1 ? 'copy' : 'copies'}'
                : 'Create edited copy',
            textAlign: TextAlign.center,
          ),
        ),
        TextButton(
          key: const Key('returnToEdit'),
          onPressed: busy ? null : _returnToEdit,
          child: const Text('Back to edit'),
        ),
      ],
    };
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: size.height * (landscape ? .44 : .38),
        ),
        child: SingleChildScrollView(
          primary: false,
          padding: EdgeInsets.fromLTRB(18, landscape ? 4 : 8, 18, 6),
          child: landscape && actions.length > 1
              ? Row(
                  children: [
                    Expanded(
                      flex: _stage == _FormStage.review ? 3 : 2,
                      child: actions.first,
                    ),
                    const SizedBox(width: 12),
                    Expanded(flex: 2, child: actions.last),
                  ],
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: actions,
                ),
        ),
      ),
    );
  }

  Future<void> _showChecks() async {
    // A long batch may have recycled the first row with the confirmation.
    if (_checkAnchor.currentContext == null && _batchResults.hasClients) {
      _batchResults.jumpTo(0);
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
    }
    final anchor = _checkAnchor.currentContext;
    if (anchor == null || !anchor.mounted) return;
    await Scrollable.ensureVisible(
      anchor,
      alignment: .76,
      duration: MediaQuery.disableAnimationsOf(anchor)
          ? Duration.zero
          : const Duration(milliseconds: 230),
      curve: Curves.easeOutCubic,
    );
  }

  Widget _reviewChecksButton() => TextButton(
    key: const Key('reviewChecks'),
    onPressed: widget.controller.busy ? null : _showChecks,
    child: const Text('Review checks', textAlign: TextAlign.center),
  );

  List<Widget> _resultFooterActions() {
    final c = widget.controller;
    final preferred = c.bridge is DeliveryService
        ? c.preferences.destination
        : Destination.files;
    final secondary = preferred == Destination.share
        ? Destination.files
        : Destination.share;
    // Direct first handoffs stay one tap. A repeat needs the same duplicate
    // confirmation as Save options, scoped to these copies and this destination.
    bool needsOptions(List<MediaSession> items, Destination target) {
      if (c.bridge is! DeliveryService) return false;
      if (c.receiptIssue ||
          preferred != Destination.files ||
          c.preferences.confirmSave ||
          items.any((s) => s.processing?.needsRecheck == true)) {
        return true;
      }
      final ids = items
          .map((item) => item.processing?.id)
          .whereType<String>()
          .toSet();
      if (ids.any((id) => c.checkRepeat(id, target))) return true;
      return c.receipts.any(
        (r) =>
            ids.contains(r.output) &&
            r.destination == target &&
            (r.pending || r.duplicateRisk),
      );
    }

    // Capture the reviewed list. A late tap must never expand the selection
    // or transfer consent to a different report or output.
    final accepted = widget.batch ? _acknowledgeBatchExport : c.acknowledged;
    Future<void> handoff(
      List<MediaSession> items,
      Destination target, {
      bool options = false,
    }) async {
      if (!mounted || c.busy || !c.ready) return;
      if (widget.batch &&
              items.any(
                (s) =>
                    !c.batchSelection.contains(s.id) ||
                    _excluded.contains(s.id),
              ) ||
          !widget.batch && c.selected?.id != items.single.id) {
        c.error = 'The selection changed. Review your copies again.';
        c.recordError(c.error!, code: 'ERR_EXPORT_UNREADY');
        return;
      }
      final ids = widget.batch
          ? (accepted ? _acceptedLimits(items) : <String>{})
          : <String>{
              if (accepted && c.acknowledged) items.single.processing!.id,
            };
      if (options) {
        await SaveScreen.open(context, c, items, start: target, accepted: ids);
      } else {
        await c.deliverCopies(target, items, acknowledgedIds: ids);
      }
    }

    if (!widget.batch) {
      final current =
          widget.controller.sessions
              .where((session) => session.id == widget.session.id)
              .firstOrNull ??
          widget.session;
      final output = current.processing;
      final showOptions = needsOptions([current], preferred);
      final recheck = showOptions && output?.needsRecheck == true;
      final isNew = output != null && _resultIsCurrent(current);
      if (!isNew && c.hasWorkToResume) {
        return [
          TextButton(
            key: const Key('primaryresultAction'),
            onPressed: c.busy ? null : _returnToEdit,
            child: const Text('Back to edit'),
          ),
        ];
      }
      final canExport =
          isNew &&
          (widget.controller.canExport ||
              (showOptions &&
                  output.needsRecheck &&
                  !output.integrity.hasMismatch &&
                  !c.busy));
      return [
        FilledButton.icon(
          key: const Key('exportFiles'),
          onPressed: !canExport
              ? null
              : showOptions
              ? () => handoff([current], preferred, options: true)
              : () => handoff([current], preferred),
          icon: Icon(
            recheck
                ? CupertinoIcons.checkmark_shield
                : showOptions
                ? preferred.symbol
                : Icons.folder_shared_outlined,
          ),
          label: Text(recheck ? 'Check copy' : preferred.verb),
        ),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 4,
          runSpacing: 0,
          children: [
            if (!canExport &&
                isNew &&
                !output.integrity.hasMismatch &&
                !output.needsRecheck &&
                output.integrity.needsAcknowledgment &&
                !c.acknowledged)
              _reviewChecksButton()
            else
              TextButton.icon(
                key: const Key('shareFiles'),
                onPressed: !canExport
                    ? null
                    : needsOptions([current], secondary)
                    ? () => handoff([current], secondary, options: true)
                    : () => handoff([current], secondary),
                icon: Icon(
                  preferred == Destination.share
                      ? Icons.folder_open
                      : Icons.ios_share_outlined,
                ),
                label: Text(
                  preferred == Destination.share
                      ? 'Export to Files'
                      : 'Share copy',
                ),
              ),
            TextButton(
              key: const Key('primaryresultAction'),
              onPressed: widget.controller.busy ? null : _returnToEdit,
              child: const Text('Back to edit'),
            ),
          ],
        ),
      ];
    }
    final outputs = _newBatchOutputs();
    final showOptions = needsOptions(outputs, preferred);
    final recheck =
        showOptions && outputs.any((s) => s.processing!.needsRecheck);
    final count = outputs.length;
    final copies = count == 1 ? '1 copy' : '$count copies';
    // Save options checks pending copies in a separate step. A warning on
    // another file blocks delivery, never the inspection of its siblings.
    final canProceed =
        outputs.isNotEmpty &&
        outputs.every(
          (session) =>
              !session.processing!.integrity.hasMismatch &&
              (recheck ||
                  !session.processing!.integrity.needsAcknowledgment ||
                  _acknowledgeBatchExport),
        ) &&
        !widget.controller.busy;
    return [
      FilledButton.icon(
        key: const Key('exportReadyBatchCopies'),
        onPressed: canProceed
            ? showOptions
                  ? () => handoff(outputs, preferred, options: true)
                  : () => handoff(outputs, preferred)
            : null,
        icon: Icon(
          recheck
              ? CupertinoIcons.checkmark_shield
              : showOptions
              ? preferred.symbol
              : Icons.folder_shared_outlined,
        ),
        label: Text(
          recheck
              ? (count == 1 ? 'Check copy' : 'Check copies')
              : showOptions
              ? preferred.verb
              : count == 0
              ? 'Export processed copies'
              : 'Export $copies',
        ),
      ),
      Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 4,
        runSpacing: 0,
        children: [
          if (!canProceed &&
              !_acknowledgeBatchExport &&
              outputs.any(
                (s) =>
                    !s.processing!.needsRecheck &&
                    !s.processing!.integrity.hasMismatch &&
                    s.processing!.integrity.needsAcknowledgment,
              ))
            _reviewChecksButton()
          else
            TextButton.icon(
              key: const Key('shareReadyBatchCopies'),
              onPressed: canProceed
                  ? needsOptions(outputs, secondary)
                        ? () => handoff(outputs, secondary, options: true)
                        : () => handoff(outputs, secondary)
                  : null,
              icon: Icon(
                preferred == Destination.share
                    ? Icons.folder_open
                    : Icons.ios_share_outlined,
              ),
              label: Text(
                preferred == Destination.share
                    ? 'Export to Files'
                    : count == 0
                    ? 'Share copies'
                    : 'Share $copies',
              ),
            ),
          TextButton(
            key: const Key('primaryresultAction'),
            onPressed: widget.controller.busy ? null : _returnToEdit,
            child: const Text('Back to edit'),
          ),
        ],
      ),
    ];
  }
}
