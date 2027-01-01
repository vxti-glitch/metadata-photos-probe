// Dart · recipe_actions.dart · Flutter · apply and save a recipe or a fixed preset
part of '../metadata_form.dart';

extension _RecipeActions on _MetadataFormState {
  Future<void> _loadPreset(
    SavedPreset preset, {
    List<CameraProfile>? knownProfiles,
  }) async {
    try {
      final recipe = preset.recipe;
      final profiles = recipe == null
          ? <CameraProfile>[]
          : knownProfiles ?? widget.controller.cameras.all(await catalog);
      if (!mounted || widget.controller.busy) return;
      final choice = recipe == null
          ? null
          : resolveProfileRecipe(recipe, cameraChoices(profiles), random);
      final config =
          recipe?.settings ??
          const RandomizationSettings(randomizeDates: false);
      if (config.latitude != null && _hasTimedMetadata) {
        throw const FormatException(
          'A location track prevents a static location change.',
        );
      }
      final generated = choice == null
          ? null
          : _generateProfile(widget.session, choice.model, choice.lens, config);
      final override = recipe?.overrides == null
          ? null
          : datesForMedia(
              recipe!.overrides!,
              image: widget.session.inspection.kind.isImage,
              keptOffsets: widget.session.inspection.metadata,
              keepFields: recipe.keepFields,
            );
      final patch = generated == null
          ? preset.patch
          : overridePatch(
              generated.patch,
              widget.batch
                  ? MetadataPatch(
                      values: {
                        ...?recipe!.overrides?.values,
                        ...?override?.values,
                      },
                      removals: {
                        ...?recipe.overrides?.removals,
                        ...?override?.removals,
                      },
                    )
                  : override ?? MetadataPatch(),
              keep: recipe!.keepFields,
            );
      final resolved = widget.batch
          ? patch
          : datesForMedia(
              patch,
              image: widget.session.inspection.kind.isImage,
              keptOffsets: widget.session.inspection.metadata,
              keepFields: recipe?.keepFields ?? const {},
            );
      if (!{
        ...resolved.values.keys,
        ...resolved.removals,
      }.any(supported.contains)) {
        throw const FormatException(
          'This preset has no compatible fields for the current selection.',
        );
      }
      final problem = resolved.validate();
      if (problem != null) throw FormatException(problem);
      _updateDraft(() {
        _locks.clear();
        _exceptions.clear();
        _batchStaggerSeconds = 0;
        _relativeShift = null;
        _generatedDateFamily = generated?.dates;
        _autoMatched = false;
        profile = choice?.model;
        camera = choice?.lens;
        brand = choice?.model.brand;
        settings = config;
        _apply(resolved, notify: false, fromProfile: choice != null);
        _defaultIssue = null;
        _presetId = preset.id;
        profileBaseline = generated?.patch;
        if (recipe != null) {
          explicitOverrides.addAll(recipe.overrides?.values.keys ?? const []);
          explicitOverrides.addAll(recipe.overrides?.removals ?? const []);
          explicitOverrides.addAll(recipe.keepFields);
          explicitOverrides.addAll(override?.values.keys ?? const []);
          explicitOverrides.addAll(override?.removals ?? const []);
        } else {
          explicitOverrides.addAll({
            ...resolved.values.keys,
            ...resolved.removals,
          });
        }
        _appliedSignature = _draftSignature();
        formError = null;
      });
      if (choice != null && knownProfiles == null) {
        await widget.controller.rememberSelectedProfile(
          brand: brand,
          profileId: profile!.id,
          cameraId: camera!.id,
        );
      }
    } on FormatException catch (e) {
      widget.controller.recordError(e.message);
      if (mounted) _updateDraft(() => formError = e.message);
    }
  }

  ProfileRecipe? _currentRecipe(MetadataPatch patch) {
    final baseline = profileBaseline;
    if (profile == null || camera == null || baseline == null) return null;
    final overrides = <String, Object>{};
    final removed = <String>{};
    final keep = <String>{};
    for (final e in patch.values.entries) {
      // Date controls can regenerate the clock without changing the lens
      // baseline. A refreshed sample is not a fixed date in a recipe.
      final autoDate =
          settings.randomizeDates &&
          linkedDateFields.contains(e.key) &&
          _generatedDateFamily?.values.containsKey(e.key) == true;
      if ((!autoDate && baseline.values[e.key] != e.value) ||
          explicitOverrides.contains(e.key) ||
          _locks.contains(e.key)) {
        overrides[e.key] = e.value;
      }
    }
    for (final key in patch.removals) {
      if (!baseline.removals.contains(key) ||
          explicitOverrides.contains(key) ||
          _locks.contains(key)) {
        removed.add(key);
      }
    }
    for (final key in {
      ...baseline.values.keys,
      ...baseline.removals,
      ...explicitOverrides,
      ..._locks,
    }) {
      if (!patch.values.containsKey(key) && !patch.removals.contains(key)) {
        keep.add(key);
      }
    }
    // Manual and locked pins are already concrete overrides. Never export
    // an unused randomization center in the serialized recipe.
    final sampleLocation =
        patch.values.containsKey('latitude') &&
        !overrides.containsKey('latitude') &&
        !keep.contains('latitude');
    // The live generator treats a manual or locked optical field as
    // fixing the whole camera. Keep the same pair when the recipe reopens.
    final fixedCamera = linkedCameraFields.any(
      (key) => _locks.contains(key) || explicitOverrides.contains(key),
    );
    final config = sampleLocation ? settings : settings.withoutLocation();
    return ProfileRecipe(
      profile!.id,
      camera!.id,
      fixedCamera ? config.withoutLensPool() : config,
      overrides: overrides.isEmpty && removed.isEmpty
          ? null
          : MetadataPatch(values: overrides, removals: removed),
      keepFields: keep,
    );
  }

  Future<void> _savePreset() async {
    try {
      MetadataPatch? exact;
      if (!widget.batch) {
        if (_stage == _FormStage.review) {
          exact = _reviewedPatches?[widget.session.id];
        } else if (widget.fillAvailableSpace && _relativeShift != null) {
          exact = (await _resolvePatches())[widget.session.id];
        }
      }
      if (!mounted || widget.controller.busy) return;
      final patch = exact ?? _patch();
      if (patch.values.isEmpty && patch.removals.isEmpty) {
        throw const FormatException(
          'Choose at least one edit before saving a preset.',
        );
      }
      final scope = widget.batch
          ? (_relativeShift != null ||
                    _batchStaggerSeconds != 0 ||
                    _exceptions.isNotEmpty)
                ? 'Saves shared edits only. File overrides, time shifts and spacing stay in this batch.'
                : null
          : _relativeShift != null
          ? 'Saves corrected times as fixed dates. The shift won’t repeat on other files.'
          : null;
      final text = TextEditingController();
      final canSaveRecipe =
          profileBaseline != null && (_exceptions.isEmpty || widget.batch);
      var saveRecipe = canSaveRecipe;
      final name = await _ownedControllerDialog<String>(
        context: context,
        builder: (context) => StatefulBuilder(
          builder: (context, update) => AlertDialog(
            scrollable: true,
            insetPadding: const EdgeInsets.symmetric(
              horizontal: 16,
              vertical: 12,
            ),
            title: const Text('Save preset'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: text,
                  onChanged: (_) => update(() {}),
                  decoration: InputDecoration(
                    errorMaxLines: 4,
                    labelText: 'Name',
                    helperText: 'Up to 128 UTF-8 bytes',
                    errorText: text.text.isEmpty
                        ? null
                        : validatePresetName(text.text),
                  ),
                ),
                if (scope != null) Footnote(scope),
                if (canSaveRecipe)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: saveRecipe,
                    onChanged: (value) =>
                        update(() => saveRecipe = value ?? false),
                    title: const Text('Save camera & randomization recipe'),
                  ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Cancel'),
              ),
              TextButton(
                onPressed: validatePresetName(text.text) == null
                    ? () => Navigator.pop(context, text.text)
                    : null,
                child: const Text('Save'),
              ),
            ],
          ),
        ),
      );
      text.dispose();
      if (name != null && mounted && !widget.controller.busy) {
        await widget.controller.savePreset(
          name,
          patch,
          recipe: saveRecipe ? _currentRecipe(patch) : null,
        );
      }
    } on FormatException catch (e) {
      if (!mounted) return;
      widget.controller.recordError(e.message);
      _updateDraft(() => formError = e.message);
    }
  }
}
