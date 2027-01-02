// Dart · draft_loading.dart · Flutter · auto selection, persisted preferences and filename reservations
part of '../metadata_form.dart';

extension _DraftLoading on _MetadataFormState {
  void _initializeValues({bool datesOnly = false}) {
    void populate() {
      if (!datesOnly && profile != null && camera != null) {
        _applySelectedProfile(initial: true);
      } else if (datesOnly) {
        _apply(
          _standaloneAutomaticDates(MetadataPatch(), widget.session),
          notify: false,
        );
      } else {
        // An unknown phone has no hardware profile. Continue to prepare
        // independent values once for every compatible file in the selection.
        final fields = supported;
        final edits = settings.withoutLocation().independent(
          widget.session.inspection.kind,
          random,
          DateTime.now(),
        );
        final dates = _completeGeneratedDateFamily(
          MetadataPatch(
            values: {
              for (final e in edits.values.entries)
                if (linkedDateFields.contains(e.key)) e.key: e.value,
            },
          ),
        );
        _generatedDateFamily = dates;
        _apply(
          MetadataPatch(
            values: {
              for (final e in {...edits.values, ...dates.values}.entries)
                if (fields.contains(e.key)) e.key: e.value,
            },
          ),
          notify: false,
        );
      }
    }

    try {
      populate();
    } on UnavailableCaptureTime {
      // Leave the saved range intact. Do not move a capture to another day.
      settings = settings.withAutomaticDates(false);
      _defaultIssue = 'Your saved range overlaps a clock change. Dates were kept. Choose another time in Randomization.';
      populate();
    }
  }

  Future<void> _prepareAutomaticDraft(List<CameraProfile> profiles) async {
    final host = await widget.controller.getHostDevice();
    if (!mounted) return;
    final matched = profiles
        .where((p) => p.id == host?['profileId'])
        .firstOrNull;
    final saved = profiles
        .where((p) => p.id == widget.controller.selectedProfileId)
        .firstOrNull;
    _updateDraft(() {
      final preferences = widget.controller.cameras;
      final preferred = profiles
          .where((p) => p.id == preferences.primary)
          .firstOrNull;
      final pool = settings.sampling.lenses;
      CameraPair? sampled;
      if (pool.isNotEmpty) {
        final choices = cameraChoices(profiles);
        if (pool.every(choices.containsKey)) {
          sampled = choices[pool[random.nextInt(pool.length)]];
        } else {
          _defaultIssue = 'A saved camera is unavailable. Review the current camera or choose another set in Randomization.';
        }
      }
      profile ??= sampled?.model ?? preferred ?? matched ?? saved;
      brand = profile?.brand;
      _autoMatched =
          sampled == null &&
          preferred == null &&
          matched != null &&
          profile?.id == matched.id;
      final savedCamera = profile?.id == widget.controller.selectedProfileId
          ? profile?.cameras
                .where((c) => c.id == widget.controller.selectedCameraId)
                .firstOrNull
          : null;
      final preferredLens = preferred?.cameras
          .where((c) => c.id == preferences.lens)
          .firstOrNull;
      camera ??=
          sampled?.lens ??
          preferredLens ??
          savedCamera ??
          profile?.cameras.firstOrNull;
      _initializeValues(datesOnly: _catalogUnavailable && profile == null);
    });
    final c = widget.controller;
    final automatic = c.defaultPreset;
    // A retained result opens on its receipt first. Prepare its *new*
    // draft using the same defaults without touching the saved copy.
    if ((_stage == _FormStage.edit || _viewingExistingCopy) &&
        c.pendingPreset == null &&
        c.pendingWorkflow == null) {
      if (automatic != null) {
        await _loadPreset(automatic, knownProfiles: profiles);
        if (mounted && _presetId != automatic.id) {
          _defaultIssue = 'Your default preset couldn’t be applied. Review the proposed changes before continuing.';
          formError = null;
        }
      }
      if (!mounted) return;
      _applyLocationDefault();
    }
    if (!mounted) return;
    if (_stage == _FormStage.edit) await _primeOutputNames();
    if (mounted) _updateDraft(() => _preparingDraft = false);
  }

  void _applyLocationDefault() {
    if (!widget.controller.preferences.removeLocation) return;
    if (_hasCompetingMetadata ||
        _hasTimedMetadata ||
        !supported.containsAll({'latitude', 'longitude'})) {
      _locationReview = true;
      return;
    }
    for (final key in linkedLocationFields.where(supported.contains)) {
      modes[key] = 'remove';
      explicitOverrides.add(key);
    }
  }

  List<MediaSession> get _sources => widget.batch
      ? widget.controller.sessions
            .where(
              (s) =>
                  widget.controller.batchSelection.contains(s.id) &&
                  !_excluded.contains(s.id),
            )
            .toList()
      : [widget.session];

  Future<void> _editNames() async {
    if (widget.controller.busy) return;
    final result = await Navigator.push<ReservedNames>(
      context,
      MaterialPageRoute(
        builder: (_) => NamingScreen(
          labels: widget.batch ? widget.controller.selectionLabels : null,
          sources: _sources,
          initial: _nameOptions,
          controller: widget.controller,
          current: _draftNames,
        ),
      ),
    );
    if (result == null || !mounted) return;
    _updateDraft(() {
      _draftNames = _reviewedNames = Map.unmodifiable(result.names);
      _nameOptions = result.options;
      _nameAdjusted = result.adjusted;
      _renameCount++;
      _nameFailure = null;
      _reviewedPatches = null;
      _reviewedDraftSignature = null;
      formError = null;
    });
  }

  Future<void> _primeOutputNames() async {
    if (!mounted ||
        widget.controller.busy ||
        widget.controller.hasWorkToResume) {
      return;
    }
    final ids = _sources.map((s) => s.id).toList();
    if (ids.isEmpty) return;
    Map<String, String>? stems;
    final options = _nameOptions;
    if (options.style != NamingStyle.camera ||
        options.prefix.isNotEmpty ||
        options.suffix.isNotEmpty) {
      try {
        stems = options.plan(_sources, random, DateTime.now());
      } on FormatException catch (e) {
        _updateDraft(() {
          _nameFailure = e.message;
          _nameAdjusted = false;
          _draftNames = _reviewedNames = const {};
          formError = e.message;
        });
        return;
      }
    }
    final names = await widget.controller.reserveOutputNames(
      ids,
      background: true,
      stems: stems,
    );
    if (!mounted) return;
    _updateDraft(() {
      if (_nameFailure != null && formError == _nameFailure) formError = null;
      _nameFailure = stems != null && names.isEmpty
          ? 'Choose a different filename pattern before processing.'
          : null;
      _nameAdjusted = stems != null && reservedNamesAdjusted(stems, names);
      _draftNames = _reviewedNames = Map.unmodifiable(names);
    });
  }

  Future<void> _restoreSavedProfile(List<CameraProfile> profiles) async {
    if (profile != null) return;
    final savedBrand = widget.controller.selectedBrand;
    final savedProfileId = widget.controller.selectedProfileId;
    final savedCameraId = widget.controller.selectedCameraId;

    if (savedBrand != null || savedProfileId != null) {
      CameraProfile? matchedProfile;
      if (savedProfileId != null) {
        matchedProfile = profiles
            .where((p) => p.id == savedProfileId)
            .firstOrNull;
      }
      ProfileCamera? matchedCamera;
      if (matchedProfile != null) {
        if (savedCameraId != null) {
          matchedCamera = matchedProfile.cameras
              .where((c) => c.id == savedCameraId)
              .firstOrNull;
        }
        matchedCamera ??= matchedProfile.cameras.firstOrNull;
      }

      if (mounted) {
        _updateDraft(() {
          brand = matchedProfile?.brand ?? savedBrand;
          profile = matchedProfile;
          camera = matchedCamera;
          if (widget.session.processing?.metadataPatch == null &&
              profile != null &&
              camera != null) {
            _apply(
              _profilePatch(widget.session),
              notify: false,
              fromProfile: true,
            );
          }
        });
      }
      return;
    }

    final host = await widget.controller.getHostDevice();
    if (!mounted || profile != null) return;
    if (host != null && host['profileId'] != null) {
      final hostProfile = profiles
          .where((p) => p.id == host['profileId'])
          .firstOrNull;
      if (hostProfile != null) {
        _updateDraft(() {
          brand = hostProfile.brand;
          profile = hostProfile;
          camera = hostProfile.cameras.firstOrNull;
        });
      }
    }
  }
}
