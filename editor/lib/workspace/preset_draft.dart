// Dart · preset_draft.dart · Flutter · apply to an edit, never to the original
part of '../metadata_form.dart';

extension _PresetDraft on _MetadataFormState {
  Widget _quickPresets() {
    final c = widget.controller;
    final ready = !c.busy && !_preparingDraft && !_startingCopy;
    final shortcuts = [
      ...c.presets.where((p) => p.favorite),
      ...c.presets.where((p) => !p.favorite),
    ].take(3);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SectionLabel('Saved presets'),
        for (final item in shortcuts)
          ActionRow(
            key: Key('quickPreset_${item.id}'),
            title: item.name,
            icon: item.favorite
                ? CupertinoIcons.star_fill
                : CupertinoIcons.bookmark,
            detail: PresetBundle.includesLocation(item)
                ? 'Includes a location'
                : (item.folder.isEmpty ? null : item.folder),
            onTap: ready ? () => _applyChoice(PresetChoice.saved(item)) : null,
          ),
        ActionRow(
          key: const Key('presetLibrary'),
          icon: CupertinoIcons.square_stack,
          title: 'Presets and workflows',
          detail: 'Browse, import or organize',
          onTap: !ready
              ? null
              : () async {
                  final outcome = await Navigator.push<PresetChoice>(
                    context,
                    MaterialPageRoute(
                      builder: (_) =>
                          PresetLibrary(controller: c, picking: true),
                    ),
                  );
                  if (outcome != null && mounted) await _applyChoice(outcome);
                },
        ),
        ActionRow(
          key: const Key('saveDraftPreset'),
          title: 'Save current edits',
          icon: CupertinoIcons.bookmark,
          onTap: ready ? _savePreset : null,
        ),
      ],
    );
  }

  void _consumePreset() {
    final c = widget.controller;
    if ((c.pendingPreset == null && c.pendingWorkflow == null) ||
        c.busy ||
        _updatingReview ||
        _startingCopy ||
        _preparingDraft) {
      return;
    }
    final rev = c.presetRevision;
    if (_consumingRev == rev) return;
    _consumingRev = rev;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || c.presetRevision != rev || c.selected == null) return;
      if (c.busy || _preparingDraft || _startingCopy || _updatingReview) {
        _consumingRev = -1;
        return;
      }
      final p = c.pendingPreset, w = c.pendingWorkflow;
      c.pendingPreset = null;
      c.pendingWorkflow = null;
      if (p == null && w == null) return;
      if (_stage != _FormStage.edit) _returnToEdit();
      await _applyChoice(
        p == null ? PresetChoice.builtIn(w!) : PresetChoice.saved(p),
      );
    });
  }

  Future<void> _applyChoice(PresetChoice item) async {
    final c = widget.controller;
    if (c.busy || _preparingDraft || _startingCopy) return;
    final p = item.preset;
    if (p != null) {
      if ((_history.canUndo && _appliedSignature != _draftSignature()) ||
          _exceptions.isNotEmpty ||
          _locks.isNotEmpty ||
          PresetBundle.includesLocation(p)) {
        final accepted = await confirmPresetFile(
          context,
          [p],
          'Apply',
          detail: 'This replaces the current draft, including overrides and locks. You can undo this before processing.',
        );
        if (!accepted || !mounted || c.busy) return;
      }
      await _loadPreset(p);
      return;
    }
    final w = item.workflow!;
    void unavailable(String text) => _updateDraft(() => formError = text);
    switch (w) {
      case Workflow.location:
        if (_hasTimedMetadata ||
            !supported.containsAll({'latitude', 'longitude'})) {
          unavailable(
            'This selection does not support removing a static location. Check location tracks in Info.',
          );
          return;
        }
        await _usePin((action: LocationAction.remove, place: null));
      case Workflow.privacy:
        await _editPrivacy(context);
      case Workflow.correct:
        if (!supported.any(linkedDateFields.contains)) {
          unavailable('These files have no editable date.');
          return;
        }
        await _setDateIntent('set');
      case Workflow.camera:
        final profiles = c.cameras.all(await catalog);
        if (mounted) await _openModelSearchSheet(context, profiles);
      case Workflow.shift:
        if (!supported.any(linkedDateFields.contains)) {
          unavailable('These files have no editable date.');
          return;
        }
        await _shiftTime();
      case Workflow.credit:
      case Workflow.timezone:
        final isTime = w == Workflow.timezone;
        final fields = supported.intersection(
          isTime
              ? {'offsetTime', 'offsetTimeOriginal', 'offsetTimeDigitized'}
              : {'copyright'},
        );
        if (fields.isEmpty) {
          unavailable(
            isTime
                ? 'Choose a photo to adjust its time zone. Movie dates use UTC.'
                : 'This file cannot store a copyright field.',
          );
          return;
        }
        await _setTextFields(fields, isTime);
      case Workflow.rename:
        if (c.hasWorkToResume) {
          unavailable('Finish pending work before renaming files.');
          return;
        }
        await _editNames();
      case Workflow.descriptions:
        final inventory = RemovalInventory(_sources, c.capabilities!);
        final keys = metadataFields
            .where((e) => e.group == 'Description')
            .map((e) => e.key)
            .toSet()
            .intersection(inventory.allowed);
        if (keys.isEmpty) {
          unavailable(
            'These fields cannot be cleared together. Check the individual sources in Info.',
          );
          return;
        }
        _applyRemovals(
          RemovalPlan({
            ...keys,
            for (final e in modes.entries)
              if (e.value == 'remove') e.key,
          }, onlyRemove: false),
        );
      case Workflow.inspect:
        await _inspectSources(_sources, canApply: false);
    }
  }

  Future<void> _setTextFields(Set<String> fields, bool zone) async {
    final input = TextEditingController(text: inputs[fields.first]?.text ?? '');
    final fieldError = GlobalKey();
    String? failure;
    final value = await _ownedControllerDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, update) {
          final available =
              MediaQuery.sizeOf(ctx).height -
              MediaQuery.viewInsetsOf(ctx).bottom;
          final compact =
              available <
              MediaQuery.textScalerOf(ctx).scale(305).clamp(360, 560);
          return AlertDialog(
            insetPadding: EdgeInsets.symmetric(
              horizontal: 18,
              vertical: compact ? 10 : 16,
            ),
            scrollable: true,
            title: compact
                ? null
                : Text(zone ? 'Adjust time zone' : 'Copyright information'),
            contentPadding: compact
                ? const EdgeInsets.fromLTRB(18, 18, 18, 6)
                : null,
            actionsPadding: compact
                ? const EdgeInsets.fromLTRB(12, 0, 12, 10)
                : null,
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (zone && !compact)
                  const Footnote(
                    'Set the offset on supported photo dates. The local clock time stays the same. Video dates stay in UTC.',
                  ),
                // AlertDialog scales down its padding at large text sizes.
                // Keep the floating label inside the top of the scroll area.
                if (compact || zone) const SizedBox(height: 14),
                TextField(
                  key: const Key('workflowInput'),
                  controller: input,
                  autofocus: true,
                  onChanged: (_) {
                    if (failure != null) update(() => failure = null);
                  },
                  decoration: InputDecoration(
                    isDense: compact,
                    labelText: zone ? 'UTC offset' : 'Copyright',
                    hintText: zone ? '+05:30' : null,
                    error: failure == null
                        ? null
                        : Semantics(
                            key: fieldError,
                            liveRegion: true,
                            child: Text(failure!),
                          ),
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel'),
              ),
              TextButton(
                key: const Key('applyWorkflowInput'),
                onPressed: () {
                  final literal = input.text.trim();
                  final problem =
                      MetadataPatch(
                        values: {for (final field in fields) field: literal},
                      ).validate(
                        image: _sources.any((s) => s.inspection.kind.isImage),
                      );
                  if (literal.isEmpty) {
                    update(
                      () => failure = zone
                          ? 'Enter an offset such as +05:30.'
                          : 'Enter copyright information.',
                    );
                  } else if (problem != null) {
                    update(() => failure = problem);
                  } else {
                    Navigator.pop(ctx, literal);
                    return;
                  }
                  FocusScope.of(ctx).unfocus();
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    final error = fieldError.currentContext;
                    if (error != null && error.mounted) {
                      Scrollable.ensureVisible(error, alignment: .85);
                    }
                  });
                },
                child: const Text('Apply'),
              ),
            ],
          );
        },
      ),
    );
    input.dispose();
    if (!mounted || value == null || widget.controller.busy) return;
    _updateDraft(() {
      for (final field in fields) {
        inputs[field]!.text = value;
        modes[field] = 'set';
        explicitOverrides.add(field);
        _locks.remove(field);
      }
      formError = null;
    });
  }
}
