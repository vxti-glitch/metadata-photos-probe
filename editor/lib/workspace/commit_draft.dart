// Dart · commit_draft.dart · Flutter · freeze, review, preflight and submit the chosen plan
part of '../metadata_form.dart';

extension _CommitDraft on _MetadataFormState {
  // A picker, retry or navigation event can change selection before a
  // queued tap runs, even while this widget is still mounted.
  bool get _selectionMatchesSource {
    final selected = widget.controller.selected;
    return selected != null &&
        selected.id == widget.session.id &&
        selected.inspection.kind == widget.session.inspection.kind &&
        selected.sourceDigest == widget.session.sourceDigest;
  }

  bool _canSubmitSelection() {
    if (!mounted || widget.controller.busy || !widget.controller.ready) {
      return false;
    }
    if (widget.batch ||
        (_selectionMatchesSource && !widget.controller.isBatchMode)) {
      return true;
    }
    const message =
        'The selection changed. Review the current file before processing.';
    widget.controller.error = message;
    widget.controller.recordError(message);
    return false;
  }

  String _draftSignature() => jsonEncode({
    'modes': {for (final key in (modes.keys.toList()..sort())) key: modes[key]},
    'inputs': {
      for (final key in (inputs.keys.toList()..sort())) key: inputs[key]!.text,
    },
    'settings': settings.toMap(),
    'presetId': _presetId,
    'profile': profile?.id,
    'camera': camera?.id,
    'overrides': explicitOverrides.toList()..sort(),
    'locks': _locks.toList()..sort(),
    'shift': _relativeShift?.inSeconds,
    'exceptions': {for (final e in _exceptions.entries) e.key: e.value.toMap()},
    'batchStaggerSeconds': _batchStaggerSeconds,
    'quickDateSelected': _quickDateSelected,
    'renameCount': _renameCount,
    'calendarFields': _calendarFields.toList()..sort(),
    if (widget.batch)
      'selectedSources':
          (widget.controller.sessions
              .where(
                (session) =>
                    widget.controller.batchSelection.contains(session.id) &&
                    !_excluded.contains(session.id),
              )
              .map((session) => '${session.id}:${session.inspection.kind.name}')
              .toList()
            ..sort()),
  });

  Future<Map<String, MetadataPatch>> _resolvePatches({
    bool sharedOnly = false,
  }) async {
    // Values have already been generated into the draft. Resolving a review
    // shapes the same frozen patch for every file; it never draws new values.
    final sources = widget.batch
        ? widget.controller.sessions
              .where(
                (s) =>
                    widget.controller.batchSelection.contains(s.id) &&
                    !_excluded.contains(s.id),
              )
              .toList()
        : [widget.session];
    var manual = _patch(allowEmpty: true, fields: supported);
    if (settings.randomizeDates && _generatedDateFamily != null) {
      manual = MetadataPatch(
        values: {
          for (final entry in _generatedDateFamily!.values.entries)
            if (!manual.removals.contains(entry.key) &&
                !(explicitOverrides.contains(entry.key) &&
                    modes[entry.key] == 'keep'))
              entry.key: entry.value,
          ...manual.values,
        },
        removals: manual.removals,
      );
    }
    if (!widget.fillAvailableSpace && profileBaseline == null) {
      manual = _standaloneAutomaticDates(manual, widget.session);
    }
    final kept = explicitOverrides.where((key) => modes[key] == 'keep').toSet();
    // Keep means retaining each photo's offset while preserving one generated
    // instant. A mixed batch also needs the generating clock for the movie,
    // even when the first photo uses a different zone or no profile matched.
    final origin = widget.fillAvailableSpace && settings.randomizeDates
        ? _generatedDateFamily?.values ?? profileBaseline?.values
        : profileBaseline?.values;
    final fixedDates = sharedDateOffsets.keys
        .where(
          (key) =>
              explicitOverrides.contains(key) ||
              manual.values[key] != origin?[key],
        )
        .toSet();
    final clock = <String, Object>{
      for (final e in sharedDateOffsets.entries)
        if (kept.contains(e.value) &&
            !fixedDates.contains(e.key) &&
            manual.values.containsKey(e.key) &&
            !manual.values.containsKey(e.value) &&
            !manual.removals.contains(e.value) &&
            origin?[e.value] != null)
          e.value: origin![e.value]!,
    };
    final timed = clock.isEmpty
        ? manual
        : MetadataPatch(
            values: {...manual.values, ...clock},
            removals: manual.removals,
          );
    final patches = <String, MetadataPatch>{};
    for (final source in sources) {
      var shaped = timed;
      if (origin != null && source.inspection.kind.isImage) {
        final normalized = randomDatesWithKeptZones(
          timed,
          keepFields: kept,
          destinationMetadata: source.inspection.metadata,
          fixedDates: {...fixedDates, ...kept},
        );
        shaped = MetadataPatch(
          values: {
            for (final entry in normalized.values.entries)
              if (!kept.contains(entry.key)) entry.key: entry.value,
          },
          removals: normalized.removals,
        );
      }
      final item = datesForMedia(
        shaped,
        image: source.inspection.kind.isImage,
        keptOffsets: source.inspection.kind.isImage
            ? source.inspection.metadata
            : widget.session.inspection.metadata,
        keepFields: kept,
      );
      final fields = widget.controller.capabilities!.fieldsFor(
        source.inspection.kind,
      );
      var resolved = MetadataPatch(
        values: {
          for (final e in item.values.entries)
            if (fields.contains(e.key)) e.key: e.value,
        },
        removals: item.removals.where(fields.contains),
      );
      if (_relativeShift != null) {
        // The correction predates any subsequent field-specific choice.
        // A removal (or a return to Keep) must not resurrect that timestamp.
        final shiftable = fields.difference(explicitOverrides);
        resolved = overridePatch(
          resolved,
          shiftOriginals(source, _relativeShift!, shiftable),
          keep: linkedDateFields.intersection(shiftable),
        );
      }
      patches[source.id] = source.inspection.kind.isImage
          ? resolved
          : resolveMovieHeaderDates(
              resolved,
              explicit: explicitOverrides.difference(_calendarFields),
              keep: kept,
            );
    }
    final staggered = offsetBatchDatePatches(
      patches,
      Duration(seconds: _batchStaggerSeconds),
    );
    for (final source in sources) {
      final exception = sharedOnly ? null : _exceptions[source.id];
      if (exception != null && staggered.containsKey(source.id)) {
        staggered[source.id] = exception.applyTo(
          staggered[source.id]!,
          video: !source.inspection.kind.isImage,
          originals: source.inspection.metadata,
          allowed: widget.controller.capabilities!.fieldsFor(
            source.inspection.kind,
          ),
        );
      }
      final item = staggered[source.id];
      if (item == null || (item.values.isEmpty && item.removals.isEmpty)) {
        continue;
      }
      final invalid = item.validate(image: source.inspection.kind.isImage);
      if (invalid != null) throw FormatException(invalid);
    }
    return staggered;
  }

  Future<void> _quickProcess() async {
    if (!mounted ||
        _stage != _FormStage.edit ||
        _startingCopy ||
        _updatingReview ||
        widget.controller.busy ||
        _preparingDraft) {
      return;
    }
    _updateDraft(() => _startingCopy = true);
    try {
      await _reviewChanges();
      if (!mounted ||
          _stage != _FormStage.review ||
          formError != null ||
          _draftSignature() != _reviewedDraftSignature) {
        return;
      }
      final edits = _reviewedPatches!;
      // Only proceed without a second tap if every input is eligible.
      if (widget.controller.hasWorkToResume ||
          _reviewBeforeProcessing ||
          edits.values.any((e) => e.values.isEmpty && e.removals.isEmpty) ||
          _hasCompetingMetadata ||
          _hasTimedMetadata ||
          _space.low(_capacity) ||
          _pendingUnsupported ||
          _exceptions.isNotEmpty ||
          edits.values.any(
            (patch) => patch.removals.isNotEmpty && patch.values.isEmpty,
          ) ||
          _sources.map((s) => s.inspection.kind.isImage).toSet().length > 1) {
        return;
      }
      await _createReviewedCopy();
    } finally {
      if (mounted) _updateDraft(() => _startingCopy = false);
    }
  }

  // Recovery can finish after the customer has left its route. Compare
  // live versions at idle, before another tap can reuse a consumed name.
  void _checkReviewVersions() {
    final previous = _reviewVersions!;
    final current = widget.controller.sessions;
    if (!current.any(
      (s) => previous.containsKey(s.id) && s.processing?.id != previous[s.id],
    )) {
      return;
    }
    _reviewVersions = null;
    _requiresFreshReview = true;
    _nameAdjusted = false;
    _reviewedPatches = null;
    _reviewedDraftSignature = null;
    _draftNames = _reviewedNames = const {};
    _history.clear();
    _renameCount = 0;
    _stage = _FormStage.edit;
    formError = 'A previous edit finished. Review the new filename before creating another copy.';
    scheduleMicrotask(() {
      if (mounted) unawaited(_primeOutputNames());
    });
  }

  void _openReview() {
    final ids = _sources.map((s) => s.id).toSet();
    _reviewVersions = {
      for (final s in widget.controller.sessions)
        if (ids.contains(s.id)) s.id: s.processing?.id,
    };
    _acknowledgedBatchOutputs = null;
    if (!widget.batch) _expandedReviews.add(widget.session.id);
    _reviewUpdateFailed = false;
    _stage = _FormStage.review;
    formError = null;
  }

  // Only the proposed edits are stable across visits. Other apps and file
  // providers may have consumed or released space since the previous review.
  Future<bool> _refreshCapacity(String signature) async {
    final available = await _availableStorage();
    if (!mounted) return false;
    if (signature != _draftSignature()) {
      _updateDraft(
        () => formError =
            'Your edits changed while preparing copies. Review them again.',
      );
      return false;
    }
    _capacity = available;
    return true;
  }

  Future<void> _reviewChanges() async {
    if (_updatingReview ||
        _stage != _FormStage.edit ||
        _preparingDraft ||
        !_canSubmitSelection()) {
      return;
    }
    _updateDraft(() => _updatingReview = true);
    try {
      if (_nameFailure != null) throw FormatException(_nameFailure!);
      final pendingSignature = _draftSignature();
      if (_reviewedPatches != null &&
          _reviewedDraftSignature == pendingSignature) {
        if (await _refreshCapacity(pendingSignature) && mounted) {
          _updateDraft(_openReview);
        }
        return;
      }
      final patches = await _resolvePatches();
      if (!mounted) return;
      if (pendingSignature != _draftSignature()) {
        throw const FormatException(
          'Your edits changed. Review the updated copy.',
        );
      }
      if (patches.values.every(
        (patch) => patch.values.isEmpty && patch.removals.isEmpty,
      )) {
        throw const FormatException('Choose at least one metadata change.');
      }
      final signature = _draftSignature();
      final changedIds = patches.entries
          .where(
            (e) => e.value.values.isNotEmpty || e.value.removals.isNotEmpty,
          )
          .map((e) => e.key)
          .toList();
      final names = await widget.controller.reserveOutputNames(changedIds);
      if (!mounted) return;
      if (names.length != changedIds.length) {
        _updateDraft(
          () => formError =
              widget.controller.error ??
              'Output names could not be prepared. Try reviewing again.',
        );
        return;
      }
      if (!await _refreshCapacity(signature) || !mounted) return;
      _updateDraft(() {
        if (names.entries.any(
          (e) =>
              _draftNames.containsKey(e.key) && _draftNames[e.key] != e.value,
        )) {
          _nameAdjusted = true;
        }
        _reviewedNames = Map.unmodifiable(names);
        _reviewedPatches = Map.unmodifiable(patches);
        _reviewedDraftSignature = _draftSignature();
        _openReview();
      });
    } on FormatException catch (e) {
      widget.controller.recordError(e.message);
      if (mounted) _updateDraft(() => formError = e.message);
    } finally {
      if (mounted) _updateDraft(() => _updatingReview = false);
    }
  }

  Future<void> _createReviewedCopy() async {
    final patches = _reviewedPatches;
    if (_stage != _FormStage.review ||
        _updatingReview ||
        patches == null ||
        !_canSubmitSelection()) {
      return;
    }
    if (_reviewedNames.isEmpty || _reviewUpdateFailed) return;
    if (widget.controller.hasWorkToResume) {
      await BatchScreen.open(context, widget.controller);
      return;
    }
    if (_draftSignature() != _reviewedDraftSignature) {
      _updateDraft(() {
        formError = 'These edits changed. Review your copies again.';
        _stage = _FormStage.edit;
      });
      return;
    }
    try {
      _acknowledgedBatchOutputs = null;
      _reviewVersions = null;
      _requiresFreshReview = false;
      _viewingExistingCopy = false;
      _processingIdsBefore = {
        for (final session in widget.controller.sessions)
          session.id: session.processing?.id,
      };
      if (widget.batch) {
        final changed = {
          for (final entry in patches.entries)
            if (entry.value.values.isNotEmpty ||
                entry.value.removals.isNotEmpty)
              entry.key: entry.value,
        };
        _attemptedBatchIds = changed.keys.toSet();
        if (changed.isNotEmpty) {
          await widget.controller.processBatch(changed, presetId: _presetId);
        }
      } else {
        final patch = patches[widget.session.id];
        if (patch == null) return;
        _attemptedBatchIds = {widget.session.id};
        await widget.controller.processMetadata(patch, presetId: _presetId);
      }
      if (mounted) _updateDraft(() => _stage = _FormStage.result);
    } on FormatException catch (e) {
      widget.controller.recordError(e.message);
      if (mounted) _updateDraft(() => formError = e.message);
    }
  }

  Future<void> _process() async {
    if (!_canSubmitSelection()) return;
    try {
      final signature = _draftSignature();
      final patches = await _resolvePatches();
      if (!_canSubmitSelection()) return;
      if (signature != _draftSignature()) {
        throw const FormatException(
          'Your edits changed. Review the updated copy.',
        );
      }
      if (widget.batch) {
        await widget.controller.processBatch(patches, presetId: _presetId);
      } else {
        await widget.controller.processMetadata(
          patches[widget.session.id]!,
          presetId: _presetId,
        );
      }
      if (mounted) _updateDraft(() => formError = null);
    } on FormatException catch (e) {
      widget.controller.recordError(e.message);
      if (mounted) _updateDraft(() => formError = e.message);
    }
  }

  void _returnToEdit() {
    final reset = _stage == _FormStage.result;
    _updateDraft(() {
      if (_reviewUpdateFailed) {
        _reviewUpdateFailed = false;
        formError = null;
      }
      if (_stage == _FormStage.result) {
        _reviewedPatches = null;
        _reviewedDraftSignature = null;
        _draftNames = _reviewedNames = const {};
        _nameAdjusted = false;
        _history.clear();
        _renameCount = 0;
      }
      _stage = _FormStage.edit;
    });
    if (reset) unawaited(_primeOutputNames());
  }
}
