// Dart · generation_actions.dart · Flutter · randomization, location and removal tools
part of '../metadata_form.dart';

extension _GenerationActions on _MetadataFormState {
  Future<void> _configureRandomization() async {
    final catalogItems = widget.controller.cameras.all(await catalog);
    if (!mounted || widget.controller.busy) return;
    try {
      final manual = Set.of(explicitOverrides);
      final model = profile, lens = camera;
      final draft = GeneratedEdit(
        model == null || lens == null ? null : (model: model, lens: lens),
        _patch(allowEmpty: true),
        settings,
        _locks,
      );
      final generator = DraftGenerator(
        catalog: cameraChoices(catalogItems),
        source: widget.session.inspection.kind,
        writable: supported,
        present: _sources.expand((e) => e.inspection.metadata.keys).toSet(),
        canRemove: !_hasCompetingMetadata,
        hasTrack: _hasTimedMetadata,
        manual: {...manual, if (_relativeShift != null) ...linkedDateFields},
      );
      final result = await Navigator.push<GeneratedEdit>(
        context,
        MaterialPageRoute(
          builder: (_) => GenerationScreen(
            draft: draft,
            engine: generator,
            last: widget.controller.lastGeneration,
            captureShift: explicitOverrides.contains('dateTimeOriginal')
                ? null
                : _relativeShift,
          ),
        ),
      );
      if (result == null || !mounted || widget.controller.busy) return;
      final priorDate = _quickDateSelected;
      final calendarFields = Set.of(_calendarFields);
      final base = result.values;
      final fullDates = _completeGeneratedDateFamily(
        MetadataPatch(
          values: {
            for (final e in base.values.entries)
              if (linkedDateFields.contains(e.key)) e.key: e.value,
          },
        ),
      );
      final filtered = MetadataPatch(
        values: {
          for (final e in {...fullDates.values, ...base.values}.entries)
            if (supported.contains(e.key) &&
                !base.removals.contains(e.key) &&
                !(explicitOverrides.contains(e.key) && modes[e.key] == 'keep'))
              e.key: e.value,
        },
        removals: base.removals,
      );
      _updateDraft(() {
        settings = result.settings;
        _autoMatched = _autoMatched && profile?.id == result.choice?.model.id;
        profile = result.choice?.model;
        brand = profile?.brand;
        camera = result.choice?.lens;
        _locks
          ..clear()
          ..addAll(result.locked);
        _generatedDateFamily = fullDates;
        _apply(filtered, fromProfile: profile != null, notify: false);
        _quickDateSelected = priorDate;
        _calendarFields.addAll(calendarFields);
        explicitOverrides.addAll(manual);
        formError = null;
      });
      await widget.controller.rememberGeneration(settings);
    } on FormatException catch (e) {
      if (mounted) _updateDraft(() => formError = e.message);
    }
  }

  Place? get _currentPoint {
    final lat = double.tryParse(inputs['latitude']?.text ?? '');
    final lon = double.tryParse(inputs['longitude']?.text ?? '');
    if (lat == null ||
        lon == null ||
        lat.abs() > 90 ||
        lon.abs() > 180 ||
        !lat.isFinite ||
        !lon.isFinite) {
      return null;
    }
    return Place(
      lat,
      lon,
      altitude: modes['altitude'] == 'set'
          ? double.tryParse(inputs['altitude']?.text ?? '')
          : null,
      direction: modes['imageDirection'] == 'set'
          ? double.tryParse(inputs['imageDirection']?.text ?? '')
          : null,
    );
  }

  Future<void> _selectLocationOnMap() async {
    final point = _currentPoint;
    final loc = await widget.controller.pickLocation(
      latitude: point?.latitude,
      longitude: point?.longitude,
    );
    if (loc != null && mounted) {
      await _usePin((
        action: LocationAction.set,
        place: Place(
          loc['latitude']!,
          loc['longitude']!,
          altitude: point?.altitude,
          direction: point?.direction,
        ),
      ));
    }
  }

  Future<void> _locationOptions() async {
    final change = await Navigator.push<PinChange>(
      context,
      MaterialPageRoute(
        builder: (_) => LocationEditor(
          controller: widget.controller,
          initial: _currentPoint,
          imperial: widget.controller.preferences.imperial,
          compass: widget.controller.preferences.compass,
          allowed: supported,
          allowRemoval: !_hasCompetingMetadata,
        ),
      ),
    );
    if (change != null && mounted) await _usePin(change);
  }

  Future<void> _usePin(PinChange change) async {
    if (widget.controller.busy || _hasTimedMetadata) return;
    try {
      final point = change.place;
      final patch = point?.sample(random, supported);
      final remove = change.action == LocationAction.remove;
      if (remove && _hasCompetingMetadata) {
        throw const FormatException('Other stores may retain the location.');
      }
      _updateDraft(() {
        _locks.removeAll(linkedLocationFields);
        settings = settings.withoutLocation();
        for (final key in linkedLocationFields.where(supported.contains)) {
          final value = patch?.values[key];
          modes[key] = remove
              ? 'remove'
              : value == null
              ? 'keep'
              : 'set';
          inputs[key]?.text =
              value is num && (key == 'latitude' || key == 'longitude')
              ? value.toStringAsFixed(6)
              : value?.toString() ??
                    widget.session.inspection.metadata[key] ??
                    '';
          explicitOverrides.add(key);
        }
        formError = null;
      });
      if (point != null) {
        await widget.controller.savePlaces(
          widget.controller.places.visit(point),
        );
      }
    } on FormatException catch (e) {
      if (mounted) _updateDraft(() => formError = e.message);
    }
  }

  Future<void> _editPrivacy(BuildContext context) async {
    if (widget.controller.busy || _updatingReview || _startingCopy) return;
    final api = widget.controller.bridge;
    final removals = {
      for (final e in modes.entries)
        if (e.value == 'remove') e.key,
    };
    final result = await Navigator.push<RemovalPlan>(
      context,
      MaterialPageRoute(
        builder: (_) => RemovalScreen(
          sources: _sources,
          capabilities: widget.controller.capabilities!,
          documents: api is DocumentExchange ? api as DocumentExchange : null,
          current: removals,
          hasExceptions: _exceptions.isNotEmpty,
        ),
      ),
    );
    if (result == null || !mounted || widget.controller.busy) return;
    _applyRemovals(result);
  }

  void _applyRemovals(RemovalPlan plan) {
    final keys = plan.fields;
    _updateDraft(() {
      if (plan.onlyRemove) {
        _locks.clear();
        _exceptions.clear();
        _clearDateDrafts();
        _batchStaggerSeconds = 0;
        settings = settings.withAutomaticDates(false).withoutLocation();
        _apply(MetadataPatch(removals: keys), notify: false);
      } else {
        if (keys.any(linkedDateFields.contains)) {
          _quickDateSelected = false;
          _calendarFields.removeAll(keys);
          // Partial removals leave unrelated timestamps in the plan.
          if (keys.containsAll(linkedDateFields.intersection(supported))) {
            _relativeShift = null;
            _batchStaggerSeconds = 0;
            _generatedDateFamily = null;
            settings = settings.withAutomaticDates(false);
          }
        }
        if (keys.any(linkedLocationFields.contains)) {
          settings = settings.withoutLocation();
        }
        for (final key in modes.keys.toList()) {
          if (modes[key] == 'remove' && !keys.contains(key)) {
            modes[key] = 'keep';
            explicitOverrides.add(key);
          }
        }
        for (final entry in _exceptions.entries.toList()) {
          final x = entry.value;
          final cleaned = FileOverride(
            overridePatch(x.patch, MetadataPatch(), keep: keys),
            x.keep.difference(keys),
          );
          if (cleaned.empty) {
            _exceptions.remove(entry.key);
          } else {
            _exceptions[entry.key] = cleaned;
          }
        }
      }
      for (final key in keys) {
        modes[key] = 'remove';
        explicitOverrides.add(key);
        _locks.remove(key);
      }
      formError = null;
      _reviewedPatches = null;
      _reviewedDraftSignature = null;
    });
  }
}
