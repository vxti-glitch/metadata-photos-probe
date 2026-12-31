// Dart · draft_loading.dart · Flutter · auto selection, persisted preferences and filename reservations
part of '../metadata_form.dart';

extension _DraftLoading on _MetadataFormState {
  Future<void> _prepareAutomaticDraft(List<CameraProfile> profiles) async {
    Map<String, String>? host;
    try {
      host = await widget.controller.getHostDevice();
    } catch (_) {
      // An unknown phone never becomes an invented camera profile.
    }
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
      profile ??= preferred ?? matched ?? saved;
      brand = profile?.brand;
      _autoMatched = matched != null && profile?.id == matched.id;
      final savedCamera = profile?.id == widget.controller.selectedProfileId
          ? profile?.cameras
                .where((c) => c.id == widget.controller.selectedCameraId)
                .firstOrNull
          : null;
      final preferredLens = preferred?.cameras
          .where((c) => c.id == preferences.lens)
          .firstOrNull;
      camera ??= preferredLens ?? savedCamera ?? profile?.cameras.firstOrNull;
      if (profile != null && camera != null) {
        _applySelectedProfile(initial: true);
      } else {
        _apply(
          _standaloneAutomaticDates(MetadataPatch(), widget.session),
          notify: false,
        );
      }
    });
    final c = widget.controller;
    final automatic = c.defaultPreset;
    if (_stage == _FormStage.edit &&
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
      if (c.preferences.removeLocation) {
        if (_hasCompetingMetadata ||
            _hasTimedMetadata ||
            !supported.containsAll({'latitude', 'longitude'})) {
          _locationReview = true;
        } else {
          for (final key in linkedLocationFields.where(supported.contains)) {
            modes[key] = 'remove';
            explicitOverrides.add(key);
          }
        }
      }
    }
    if (!mounted) return;
    _updateDraft(() => _preparingDraft = false);
    if (_stage == _FormStage.edit) await _primeOutputNames();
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
          sources: _sources,
          initial: _nameOptions,
          controller: widget.controller,
          current: _reviewedNames,
        ),
      ),
    );
    if (result == null || !mounted) return;
    _updateDraft(() {
      _reviewedNames = Map.unmodifiable(result.names);
      _nameOptions = result.options;
      _named = true;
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
    if (mounted && stems != null && names.isEmpty) {
      _updateDraft(
        () => _nameFailure =
            'Choose a different filename pattern before processing.',
      );
    }
    if (!mounted || names.isEmpty) return;
    _updateDraft(() => _reviewedNames = Map.unmodifiable(names));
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
