// Dart · draft_values.dart · Flutter · camera choices, explicit overrides and supported fields
part of '../metadata_form.dart';

extension _DraftValues on _MetadataFormState {
  void _applySelectedProfile({bool initial = false}) {
    if (initial ||
        (!widget.fillAvailableSpace &&
            profileBaseline == null &&
            explicitOverrides.isEmpty)) {
      _apply(_profilePatch(widget.session), notify: false, fromProfile: true);
      return;
    }
    // A lens change must not resample the other values already on screen.
    final old = profileBaseline;
    final changed = {...linkedCameraFields};
    if (old?.values['model'] != profile!.model &&
        settings.randomizeSoftware &&
        !_locks.contains('software')) {
      changed.add('software');
    }
    changed.removeAll(explicitOverrides);
    _locks.removeAll(linkedCameraFields);
    final replacement = _generateProfile(
      widget.session,
      profile!,
      camera!,
      settings.withAutomaticDates(false),
    ).patch;
    for (final key in changed) {
      if (!inputs.containsKey(key)) continue;
      final next = replacement.values[key];
      modes[key] = next != null
          ? 'set'
          : replacement.removals.contains(key)
          ? 'remove'
          : 'keep';
      inputs[key]!.text =
          next?.toString() ?? widget.session.inspection.metadata[key] ?? '';
    }
    profileBaseline = MetadataPatch(
      values: {
        for (final entry in old?.values.entries ?? <MapEntry<String, Object>>[])
          if (!changed.contains(entry.key)) entry.key: entry.value,
        for (final entry in replacement.values.entries)
          if (changed.contains(entry.key)) entry.key: entry.value,
      },
      removals: {
        ...?old?.removals.where((key) => !changed.contains(key)),
        ...replacement.removals.where(changed.contains),
      },
    );
  }

  Set<String> get supported {
    final capabilities = widget.controller.capabilities!;
    if (!widget.batch) {
      return capabilities.fieldsFor(widget.session.inspection.kind);
    }
    return widget.controller.sessions
        .where(
          (session) =>
              widget.controller.batchSelection.contains(session.id) &&
              !_excluded.contains(session.id),
        )
        .expand((session) => capabilities.fieldsFor(session.inspection.kind))
        .toSet();
  }

  void _apply(
    MetadataPatch patch, {
    bool notify = true,
    bool fromProfile = false,
  }) {
    _presetId = null;
    profileBaseline = fromProfile ? patch : null;
    _quickDateSelected = false;
    explicitOverrides.clear();
    _calendarFields.clear();
    for (final key in inputs.keys) {
      if (patch.values.containsKey(key)) {
        inputs[key]!.text = patch.values[key].toString();
        modes[key] = 'set';
      } else if (patch.removals.contains(key)) {
        modes[key] = 'remove';
      } else {
        modes[key] = 'keep';
        inputs[key]!.text =
            widget.session.inspection.metadata[key] ??
            (key == 'lensModel'
                ? widget.session.inspection.metadata['lens']
                : null) ??
            '';
      }
    }
    if (notify) _updateDraft(() {});
  }

  bool get _hasCompetingMetadata {
    if (widget.batch) {
      return widget.controller.sessions
          .where(
            (s) =>
                widget.controller.batchSelection.contains(s.id) &&
                !_excluded.contains(s.id),
          )
          .any(
            (s) =>
                s.inspection.structure['competingMetadata'] == 'true' ||
                s.inspection.notes.any(
                  (n) =>
                      n.contains('Additional XMP') ||
                      n.contains('Additional PNG text') ||
                      n.contains('competing'),
                ),
          );
    }
    return widget.session.inspection.structure['competingMetadata'] == 'true' ||
        widget.session.inspection.notes.any(
          (n) =>
              n.contains('Additional XMP') ||
              n.contains('Additional PNG text') ||
              n.contains('competing'),
        );
  }

  bool get _hasTimedMetadata {
    if (widget.batch) {
      return widget.controller.sessions
          .where(
            (s) =>
                widget.controller.batchSelection.contains(s.id) &&
                !_excluded.contains(s.id),
          )
          .any(
            (s) =>
                s.inspection.structure['trackTypes']?.contains('meta') ==
                    true ||
                s.inspection.notes.any((n) => n.contains('timed metadata')),
          );
    }
    return widget.session.inspection.structure['trackTypes']?.contains(
              'meta',
            ) ==
            true ||
        widget.session.inspection.notes.any(
          (n) => n.contains('timed metadata'),
        );
  }

  MetadataPatch _patch({bool allowEmpty = false, Set<String>? fields}) {
    final values = <String, Object>{};
    final removed = <String>[];
    for (final f in metadataFields) {
      if (!(fields ?? supported).contains(f.key)) continue;
      if (modes[f.key] == 'remove') {
        removed.add(f.key);
      } else if (modes[f.key] == 'set') {
        values[f.key] = MetadataPatch.parseField(f, inputs[f.key]!.text);
      }
    }
    final result = MetadataPatch(values: values, removals: removed);
    if (allowEmpty && values.isEmpty && removed.isEmpty) return result;
    final invalid = result.validate();
    if (invalid != null) throw FormatException(invalid);
    return result;
  }

  MetadataPatch _standaloneAutomaticDates(
    MetadataPatch manual,
    MediaSession source,
  ) {
    final fields = widget.controller.capabilities!.fieldsFor(
      source.inspection.kind,
    );
    if (!settings.randomizeDates) {
      return MetadataPatch(
        values: {
          for (final entry in manual.values.entries)
            if (fields.contains(entry.key)) entry.key: entry.value,
        },
        removals: manual.removals.where((k) => fields.contains(k)).toList(),
      );
    }
    final date = settings.selectDate(random, DateTime.now());
    final rawGenerated = _completeGeneratedDateFamily(
      captureDatePatch(date, image: source.inspection.kind.isImage),
    );
    _generatedDateFamily = rawGenerated;
    final kept = explicitOverrides.where((key) => modes[key] == 'keep').toSet();
    final generated = source.inspection.kind.isImage
        ? randomDatesWithKeptZones(
            rawGenerated,
            keepFields: kept,
            destinationMetadata: source.inspection.metadata,
            fixedDates: {...manual.values.keys, ...kept},
          )
        : rawGenerated;
    final values = <String, Object>{
      for (final entry in generated.values.entries)
        if (fields.contains(entry.key) &&
            !manual.removals.contains(entry.key) &&
            !(explicitOverrides.contains(entry.key) &&
                modes[entry.key] == 'keep'))
          entry.key: entry.value,
      for (final entry in manual.values.entries)
        if (fields.contains(entry.key)) entry.key: entry.value,
    };
    return MetadataPatch(
      values: values,
      removals: manual.removals.where((k) => fields.contains(k)).toList(),
    );
  }

  MetadataPatch _profilePatch(MediaSession source) {
    final generated = _generateProfile(source, profile!, camera!, settings);
    _generatedDateFamily = generated.dates;
    return generated.patch;
  }

  ({MetadataPatch patch, MetadataPatch dates}) _generateProfile(
    MediaSession source,
    CameraProfile phone,
    ProfileCamera lens,
    RandomizationSettings config,
  ) {
    final fields = widget.batch
        ? supported
        : widget.controller.capabilities!.fieldsFor(source.inspection.kind);
    final raw = config.generate(
      phone,
      lens,
      source.inspection.kind,
      random,
      DateTime.now(),
      includePhotoDirection: fields.contains('imageDirection'),
    );
    final dates = _completeGeneratedDateFamily(
      MetadataPatch(
        values: {
          for (final entry in raw.values.entries)
            if (_MetadataFormState._dateFieldKeys.contains(entry.key))
              entry.key: entry.value,
        },
      ),
    );
    final patch = MetadataPatch(
      values: {
        for (final entry in {...raw.values, ...dates.values}.entries)
          if (fields.contains(entry.key)) entry.key: entry.value,
      },
    );
    final removals = <String>[];
    final hasCompeting =
        _hasCompetingMetadata ||
        source.inspection.structure['competingMetadata'] == 'true' ||
        source.inspection.notes.any(
          (n) =>
              n.contains('Additional XMP') ||
              n.contains('Additional PNG text') ||
              n.contains('competing'),
        );
    if (!hasCompeting) {
      final presentKeys = widget.batch
          ? widget.controller.sessions
                .where(
                  (s) =>
                      widget.controller.batchSelection.contains(s.id) &&
                      !_excluded.contains(s.id),
                )
                .expand((s) => s.inspection.metadata.keys)
                .toSet()
          : source.inspection.metadata.keys.toSet();
      // Unknown specifications must not become an incompatible mix of two phones.
      for (final key in [
        ...phone.clearFields,
        ...lens.clearFields,
        if (config.randomizeSoftware) 'software',
        'lensMake',
        'hostComputer',
      ]) {
        if (presentKeys.contains(key) &&
            (key != 'software' || config.randomizeSoftware) &&
            fields.contains(key) &&
            !patch.values.containsKey(key)) {
          removals.add(key);
        }
      }
    }
    return (
      patch: MetadataPatch(values: patch.values, removals: removals),
      dates: dates,
    );
  }

  MetadataPatch _completeGeneratedDateFamily(MetadataPatch generated) {
    final stamp = generated.values['dateTimeOriginal'];
    if (!widget.batch ||
        widget.session.inspection.kind.isImage ||
        stamp is! String ||
        !isStrictISODate(stamp)) {
      return generated;
    }
    // Freeze the phone's generated zone alongside the instant. Otherwise a
    // video-first batch silently adopts each image's old zone despite Set intent.
    // Explicit Keep overrides still remove these generated zones when resolving.
    final photoDates = captureDatePatch(
      DateTime.parse(stamp).toLocal(),
      image: true,
    );
    return MetadataPatch(
      values: {
        ...generated.values,
        for (final key in sharedDateOffsets.values)
          if (!generated.values.containsKey(key) &&
              !generated.removals.contains(key))
            key: photoDates.values[key]!,
      },
      removals: generated.removals,
    );
  }

  void _settingsChanged(RandomizationSettings next) {
    try {
      final previousRecipe = profileBaseline == null
          ? null
          : _currentRecipe(_patch());
      final oldSettings = settings;
      settings = next;
      try {
        if (previousRecipe != null) {
          final generated = _profilePatch(widget.session);
          final merged = applyRecipeOverrides(
            generated,
            previousRecipe,
            supportedFields: supported,
          );
          _apply(merged, notify: false, fromProfile: true);
          profileBaseline = generated;
          explicitOverrides.addAll(
            previousRecipe.overrides?.values.keys ?? <String>[],
          );
          explicitOverrides.addAll(
            previousRecipe.overrides?.removals ?? <String>{},
          );
          explicitOverrides.addAll(previousRecipe.keepFields);
        }
      } catch (_) {
        settings = oldSettings;
        rethrow;
      }
      _updateDraft(() => formError = null);
    } on FormatException catch (e) {
      widget.controller.recordError(e.message);
      _updateDraft(() => formError = e.message);
    }
  }
}
