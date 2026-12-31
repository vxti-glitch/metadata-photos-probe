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
      if (baseline.values[e.key] != e.value ||
          explicitOverrides.contains(e.key) ||
          _locks.contains(e.key)) {
        overrides[e.key] = e.value;
      }
    }
    for (final key in patch.removals) {
      if (!baseline.removals.contains(key)) removed.add(key);
    }
    for (final key in {...baseline.values.keys, ...baseline.removals}) {
      if (!patch.values.containsKey(key) && !patch.removals.contains(key)) {
        keep.add(key);
      }
    }
    return ProfileRecipe(
      profile!.id,
      camera!.id,
      settings,
      overrides: overrides.isEmpty && removed.isEmpty
          ? null
          : MetadataPatch(values: overrides, removals: removed),
      keepFields: keep,
    );
  }

  Future<void> _savePreset() async {
    try {
      final exact = _stage == _FormStage.review && !widget.batch
          ? (_reviewedPatches?[widget.session.id])
          : null;
      final patch = exact ?? _patch();
      final text = TextEditingController();
      final canSaveRecipe =
          profileBaseline != null && (_exceptions.isEmpty || widget.batch);
      var saveRecipe = canSaveRecipe;
      final name = await _ownedControllerDialog<String>(
        context: context,
        builder: (context) => StatefulBuilder(
          builder: (context, update) => AlertDialog(
            scrollable: true,
            title: const Text('Save preset'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: text,
                  onChanged: (_) => update(() {}),
                  decoration: InputDecoration(
                    labelText: 'Name',
                    helperText: 'Up to 128 UTF-8 bytes',
                    errorText: text.text.isEmpty
                        ? null
                        : validatePresetName(text.text),
                  ),
                ),
                if (canSaveRecipe)
                  CheckboxListTile(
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
      if (name != null) {
        await widget.controller.savePreset(
          name,
          patch,
          recipe: saveRecipe ? _currentRecipe(patch) : null,
        );
      }
    } on FormatException catch (e) {
      widget.controller.recordError(e.message);
      _updateDraft(() => formError = e.message);
    }
  }
}
