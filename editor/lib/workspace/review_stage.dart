// Dart · review_stage.dart · Flutter · proposal, constraints and per-item exceptions
part of '../metadata_form.dart';

extension _ReviewStage on _MetadataFormState {
  Future<int?> _availableStorage() async {
    final service = widget.controller.bridge;
    if (service is! WorkspaceStorage) return null;
    try {
      return (await (service as WorkspaceStorage).storageSnapshot().timeout(
        const Duration(seconds: 10),
      )).available;
    } catch (_) {
      // The native writer always checks space again immediately before each write.
      return null;
    }
  }

  SpaceEstimate get _space => SpaceEstimate(
    _sources.where((s) => _reviewedNames.containsKey(s.id)),
    autoSave: widget.controller.automaticSave,
  );

  Set<String> get _requestedKeys => {
    for (final e in modes.entries)
      if (e.value == 'set' || e.value == 'remove') e.key,
  };

  bool get _pendingUnsupported {
    final keys = _requestedKeys;
    return _sources.any(
      (s) => !widget.controller.capabilities!
          .fieldsFor(s.inspection.kind)
          .containsAll(keys),
    );
  }

  Future<void> _editSelection() async {
    final files = widget.controller.sessions
        .where((s) => widget.controller.batchSelection.contains(s.id))
        .toList();
    final included = await Navigator.push<Set<String>>(
      context,
      MaterialPageRoute(
        builder: (_) => SelectionEditor(
          labels: widget.controller.selectionLabels,
          files: files,
          included: _sources.map((s) => s.id).toSet(),
        ),
      ),
    );
    if (included == null ||
        included.isEmpty ||
        !mounted ||
        widget.controller.busy) {
      return;
    }
    if (_nameFailure == null &&
        included.length == _sources.length &&
        _sources.every((s) => included.contains(s.id))) {
      return;
    }
    _updateDraft(() {
      _preparingDraft = true;
      _excluded = {
        for (final s in files)
          if (!included.contains(s.id)) s.id,
      };
      _reviewedDraftSignature = null;
      _reviewedPatches = null;
      formError = null;
    });
    try {
      await _primeOutputNames();
    } finally {
      if (mounted) _updateDraft(() => _preparingDraft = false);
    }
  }

  Future<MetadataPatch> _forFile(SavedPreset saved, MediaSession item) async {
    final recipe = saved.recipe;
    if (recipe == null) return saved.patch;
    final choices = cameraChoices(widget.controller.cameras.all(await catalog));
    if (!mounted) throw const FormatException('Reopen this edit.');
    final pair = resolveProfileRecipe(recipe, choices, random);
    final generated = _generateProfile(
      item,
      pair.model,
      pair.lens,
      recipe.settings,
    );
    final override = recipe.overrides == null
        ? MetadataPatch()
        : datesForMedia(
            recipe.overrides!,
            image: item.inspection.kind.isImage,
            keptOffsets: item.inspection.metadata,
            keepFields: recipe.keepFields,
          );
    // A generated wall time is tied to the clock used to sample it. Convert
    // the instant before dropping a kept offset. Leave fixed dates alone.
    final base = item.inspection.kind.isImage
        ? randomDatesWithKeptZones(
            generated.patch,
            keepFields: recipe.keepFields,
            destinationMetadata: item.inspection.metadata,
            fixedDates: {
              ...recipe.keepFields,
              ...override.values.keys,
              ...override.removals,
            },
          )
        : generated.patch;
    return FileOverride(
      override,
      recipe.keepFields,
    ).applyTo(base, video: !item.inspection.kind.isImage);
  }

  Future<void> _fileChanges(MediaSession session, String label) async {
    if (_updatingReview || widget.controller.busy) return;
    try {
      final shared = await _resolvePatches(sharedOnly: true);
      if (!mounted || shared[session.id] == null) return;
      final correction = await Navigator.push<FileOverride>(
        context,
        MaterialPageRoute(
          builder: (_) => OverrideEditor(
            displayLabel: label,
            source: session,
            allowed: widget.controller.capabilities!.fieldsFor(
              session.inspection.kind,
            ),
            shared: shared[session.id]!,
            initial: _exceptions[session.id],
            presets: widget.controller.presets,
            resolvePreset: (p) => _forFile(p, session),
          ),
        ),
      );
      if (!mounted || correction == null) return;
      await _replaceOverride(session.id, correction);
    } on FormatException catch (e) {
      if (mounted) _updateDraft(() => formError = e.message);
    }
  }

  Future<void> _replaceOverride(String id, FileOverride next) async {
    if (_updatingReview || widget.controller.busy) return;
    final previous = _exceptions[id];
    _updateDraft(() => _updatingReview = true);
    void restore() {
      if (previous == null) {
        _exceptions.remove(id);
      } else {
        _exceptions[id] = previous;
      }
    }

    try {
      if (next.empty) {
        _exceptions.remove(id);
      } else {
        _exceptions[id] = next;
      }
      final patches = await _resolvePatches();
      if (!mounted) return;
      final ids = [
        for (final e in patches.entries)
          if (e.value.values.isNotEmpty || e.value.removals.isNotEmpty) e.key,
      ];
      final names = ids.every(_reviewedNames.containsKey)
          ? {for (final k in ids) k: _reviewedNames[k]!}
          : await widget.controller.reserveOutputNames(ids);
      if (!mounted) return;
      if (names.length != ids.length) {
        throw const FormatException('Check the output names and try again.');
      }
      _updateDraft(() {
        _reviewedNames = Map.unmodifiable(names);
        _reviewedPatches = Map.unmodifiable(patches);
        _reviewedDraftSignature = _draftSignature();
        _reviewUpdateFailed = false;
        formError = null;
        _history.observe(_snapshot());
      });
    } on FormatException catch (e) {
      restore();
      if (mounted) {
        _updateDraft(() {
          // The restored plan differs from the last requested edit. Require
          // a successful correction or another review before creating copies.
          _reviewUpdateFailed = true;
          _requiresFreshReview = true;
          formError = '${e.message} Retry the change or go back to edit.';
        });
      }
    } finally {
      if (mounted) _updateDraft(() => _updatingReview = false);
    }
  }

  Widget _reviewContent(BuildContext context) {
    final labels = widget.controller.selectionLabels;
    final patches = _reviewedPatches!;
    final items = _sources.where((s) => patches.containsKey(s.id)).toList();
    final common = commonValues(
      patches.values.where((p) => p.values.isNotEmpty || p.removals.isNotEmpty),
    );
    final count = _reviewedNames.length, space = _space;
    final busy = _updatingReview || widget.controller.busy || _startingCopy;
    final c = AppTheme.of(context);
    final shared = [
      for (final k in ['model', 'iso', 'dateTimeOriginal'])
        if (common[k] != null)
          '${_fieldLabel(k)} · ${friendlyValue(k, common[k]!)}',
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Review changes',
          style: Theme.of(context).textTheme.headlineSmall
              ?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -.6),
        ),
        const SizedBox(height: 8),
        Text(
          widget.batch
              ? '$count ${count == 1 ? 'copy' : 'copies'} planned · ${items.length - count} skipped'
              : count == 0
              ? 'No changes selected'
              : 'One new copy · original stays untouched',
          style: TextStyle(color: c.muted),
        ),
        const SizedBox(height: 14),
        if (count > 0 && space.low(_capacity)) ...[
          Semantics(
            liveRegion: true,
            child: Text(
              widget.batch
                  ? 'Space may run out. Free up space or process a smaller selection.'
                  : 'Space may run out. Free up space before processing.',
              style: TextStyle(color: c.warning),
            ),
          ),
          const SizedBox(height: 12),
        ],
        if (!widget.batch && items.isNotEmpty) ...[
          MediaPreview(session: items.first, height: 135, fit: BoxFit.cover),
          const Footnote('Original preview · metadata changes only'),
        ],
        if (widget.batch && count > 1 && shared.isNotEmpty) ...[
          const SectionLabel('Shared metadata'),
          InsetGroup(
            inset: 14,
            children: [
              for (final line in shared)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(line),
                  ),
                ),
            ],
          ),
        ],
        if (count > 0) ...[
          const SizedBox(height: 12),
          Text(
            'Estimated output · ${readableSize(space.output)}',
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          Footnote(
            'Allow ${readableSize(space.working)} to process${space.autoSave ? ' and save' : ''}.${_capacity == null ? '' : ' ${readableSize(_capacity!)} available.'}',
          ),
        ],
        if (formError != null)
          Semantics(
            key: _issueAnchor,
            liveRegion: true,
            child: Text(formError!, style: TextStyle(color: c.error)),
          ),
        if (_hasCompetingMetadata)
          const Footnote(
            'Other metadata stores may hold duplicate values. Removals that cannot be checked are blocked.',
          ),
        if (_hasTimedMetadata)
          const Footnote(
            'Timed tracks stay in the original recording. Check location before sharing.',
          ),
        if (_catalogUnavailable)
          Text(
            _MetadataFormState._catalogMessage,
            style: TextStyle(color: c.warning),
          ),
        if (_locationReview)
          Text(
            _MetadataFormState._keptLocation,
            style: TextStyle(color: c.warning),
          ),
        if (_defaultIssue != null)
          Text(_defaultIssue!, style: TextStyle(color: c.warning)),
        if (_nameAdjusted)
          Text(
            _MetadataFormState._adjustedNameMessage,
            style: TextStyle(color: c.warning),
          ),
        if (_pendingUnsupported)
          const Footnote(
            'Some edits are unavailable in this selection. Expand a file to see which fields will be skipped.',
          ),
        const SizedBox(height: 8),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            FilterChip(
              key: const Key('changedOnly'),
              label: const Text('Changes only'),
              selected: _showChangesOnly,
              onSelected: busy
                  ? null
                  : (v) => _updateDraft(() => _showChangesOnly = v),
            ),
            TextButton.icon(
              key: const Key('reviewSavePreset'),
              icon: const Icon(CupertinoIcons.bookmark, size: 17),
              label: Text(widget.batch ? 'Save shared preset' : 'Save preset'),
              onPressed: busy ? null : _savePreset,
            ),
          ],
        ),
        if (widget.batch)
          const Footnote(
            'Open a file to adjust its values or choose a separate preset.',
          ),
        for (final item in items.take(_visibleReviews))
          _reviewRow(
            item,
            patches[item.id]!,
            busy,
            widget.batch
                ? labels[item.id] ?? item.displayName
                : item.displayName,
          ),
        if (items.length > _visibleReviews)
          TextButton(
            key: const Key('moreReviews'),
            onPressed: () => _updateDraft(() => _visibleReviews += 10),
            child: Text(
              'Show more · ${items.length - _visibleReviews} remaining',
            ),
          ),
        const Footnote(
          'These changes are proposed. Checks run after writing each copy.',
        ),
      ],
    );
  }

  Widget _reviewDelta(
    FieldDelta field, {
    required bool busy,
    required MediaSession item,
    required FileOverride? original,
  }) {
    final id = item.id;
    final c = AppTheme.of(context);
    final icon = Tooltip(
      message: field.kind.label,
      excludeFromSemantics: true,
      child: Icon(
        switch (field.kind) {
          ChangeKind.added => CupertinoIcons.plus_circle,
          ChangeKind.changed => CupertinoIcons.pencil,
          ChangeKind.unavailable => CupertinoIcons.exclamationmark_circle,
          ChangeKind.retained => CupertinoIcons.equal,
          _ => CupertinoIcons.minus_circle,
        },
        semanticLabel: field.kind.label,
        size: 19,
        color: switch (field.kind) {
          ChangeKind.added => c.success,
          ChangeKind.changed => c.accent,
          ChangeKind.retained => c.muted,
          _ => c.warning,
        },
      ),
    );
    final restore = field.requested
        ? IconButton(
            key: Key('restore-$id-${field.key}'),
            tooltip: 'Restore original ${field.label}',
            icon: const Icon(CupertinoIcons.arrow_counterclockwise, size: 18),
            onPressed: busy
                ? null
                : () => _replaceOverride(
                    id,
                    (original ?? FileOverride(MetadataPatch(), {})).restore(
                      field.key,
                      video: !item.inspection.kind.isImage,
                    ),
                  ),
          )
        : null;
    final title = Text(
      field.label,
      style: const TextStyle(fontWeight: FontWeight.w600),
    );
    return LayoutBuilder(
      builder: (context, box) {
        // Reserve room for both actions and a full word at large text sizes.
        if (box.maxWidth - 106 <
            8.5 * MediaQuery.textScalerOf(context).scale(16)) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(14, 6, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    ExcludeSemantics(child: icon),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        field.kind.label,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                    ?restore,
                  ],
                ),
                title,
                const SizedBox(height: 4),
                Text(
                  field.description,
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ],
            ),
          );
        }
        return ListTile(
          contentPadding: const EdgeInsets.fromLTRB(14, 4, 6, 4),
          title: title,
          subtitle: Text(field.description),
          leading: icon,
          trailing: restore,
        );
      },
    );
  }

  Widget _reviewRow(
    MediaSession item,
    MetadataPatch patch,
    bool busy,
    String label,
  ) {
    final id = item.id;
    final original = _exceptions[id];
    final target = _reviewedNames[id];
    final c = AppTheme.of(context);
    final allowed = widget.controller.capabilities!.fieldsFor(
      item.inspection.kind,
    );
    final opened = _expandedReviews.contains(id);
    final deltas = opened
        ? changesFor(item, patch, allowed, requested: _requestedKeys)
              .where(
                (field) =>
                    !_showChangesOnly || field.kind != ChangeKind.retained,
              )
              .toList()
        : <FieldDelta>[];
    return Card(
      margin: const EdgeInsets.only(top: 10),
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        key: ValueKey('reviewFile-$id'),
        initiallyExpanded: opened,
        onExpansionChanged: (open) => _updateDraft(() {
          if (open) {
            _expandedReviews.add(id);
          } else {
            _expandedReviews.remove(id);
          }
        }),
        shape: const Border(),
        collapsedShape: const Border(),
        leading: widget.batch
            ? MediaPreview(
                session: item,
                height: 46,
                width: 46,
                borderRadius: BorderRadius.circular(9),
              )
            : null,
        title: FileLabel(
          label,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: FileLabel(
          target == null
              ? 'No supported changes — skipped'
              : 'Copy · $target${original == null ? '' : ' · Custom'}',
        ),
        children: [
          if (widget.batch) ...[
            MediaPreview(session: item, height: 132),
            ActionRow(
              key: Key('editFile-$id'),
              icon: CupertinoIcons.slider_horizontal_3,
              title: 'Edit this file',
              detail: original?.presetId == null
                  ? null
                  : widget.controller.presets
                        .where((p) => p.id == original!.presetId)
                        .firstOrNull
                        ?.name,
              onTap: busy ? null : () => _fileChanges(item, label),
            ),
          ],
          if (deltas.isEmpty)
            Footnote(
              _showChangesOnly
                  ? 'No differences to show. Turn off Changes only to see existing values.'
                  : 'No fields to display.',
            ),
          for (final field in deltas) ...[
            Divider(color: c.border, height: 1, indent: 12),
            _reviewDelta(field, busy: busy, item: item, original: original),
          ],
          if (original != null)
            TextButton(
              key: Key('resetFile-$id'),
              onPressed: busy
                  ? null
                  : () =>
                        _replaceOverride(id, FileOverride(MetadataPatch(), {})),
              child: Text(
                widget.batch
                    ? 'Use shared changes'
                    : 'Reset review adjustments',
              ),
            ),
        ],
      ),
    );
  }
}
