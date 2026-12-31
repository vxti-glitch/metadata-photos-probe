// Dart · draft_history.dart · Flutter · undoable edits and per-source timestamp corrections
part of '../metadata_form.dart';

typedef _Snapshot = ({
  String signature,
  String? presetId,
  NameOptions nameOptions,
  Map<String, String> names,
  String? nameFailure,
  int renameCount,
  Map<String, String> text,
  Map<String, String> modes,
  CameraProfile? profile,
  ProfileCamera? lens,
  RandomizationSettings settings,
  MetadataPatch? baseline,
  MetadataPatch? dates,
  Set<String> manual,
  Set<String> locked,
  Map<String, FileOverride> exceptions,
  Set<String> excluded,
  bool matched,
  bool chosen,
  Set<String> calendarFields,
  int stagger,
  Duration? shift,
});

extension _History on _MetadataFormState {
  _Snapshot _snapshot() => (
    signature: _draftSignature(),
    presetId: _presetId,
    nameOptions: _nameOptions,
    names: _draftNames,
    nameFailure: _nameFailure,
    renameCount: _renameCount,
    text: {for (final e in inputs.entries) e.key: e.value.text},
    modes: Map.of(modes),
    profile: profile,
    lens: camera,
    settings: settings,
    baseline: profileBaseline,
    dates: _generatedDateFamily,
    manual: Set.of(explicitOverrides),
    locked: Set.of(_locks),
    matched: _autoMatched,
    chosen: _quickDateSelected,
    calendarFields: Set.of(_calendarFields),
    exceptions: Map.of(_exceptions),
    excluded: Set.of(_excluded),
    stagger: _batchStaggerSeconds,
    shift: _relativeShift,
  );
  Future<void> _step(bool redo) async {
    final controller = widget.controller;
    if (_preparingDraft ||
        _updatingReview ||
        _startingCopy ||
        controller.busy) {
      return;
    }
    final s = _history.peek(redo: redo);
    if (s == null) return;
    FocusScope.of(context).unfocus();
    // Reclaim the exact names, including random numbers. A failed storage
    // operation must leave both the visible draft and the history cursor intact.
    var names = s.names;
    if (controller.bridge is NamedCopies &&
        names.isNotEmpty &&
        !mapEquals(names, _draftNames)) {
      _updateDraft(() => _preparingDraft = true);
      try {
        names = await controller.reserveOutputNames(
          s.names.keys.toList(),
          stems: {
            for (final e in s.names.entries)
              e.key: e.value.substring(0, e.value.lastIndexOf('.')),
          },
        );
        if (!mounted) return;
        if (names.isEmpty) {
          _updateDraft(
            () => formError =
                controller.error ??
                'Couldn’t restore the filenames. Try again.',
          );
          return;
        }
      } finally {
        if (mounted) _updateDraft(() => _preparingDraft = false);
      }
    }
    _history.step(redo: redo);
    _updateDraft(() {
      _nameOptions = s.nameOptions;
      _draftNames = _reviewedNames = Map.unmodifiable(names);
      _renameCount = s.renameCount;
      _nameFailure = s.nameFailure;
      if (!mapEquals(names, s.names)) {
        _defaultIssue = 'A name is already in use. Review the adjusted filenames before continuing.';
      }
      for (final e in s.text.entries) {
        inputs[e.key]!.text = e.value;
      }
      modes
        ..clear()
        ..addAll(s.modes);
      _presetId = s.presetId;
      profile = s.profile;
      camera = s.lens;
      brand = profile?.brand;
      settings = s.settings;
      profileBaseline = s.baseline;
      _generatedDateFamily = s.dates;
      explicitOverrides
        ..clear()
        ..addAll(s.manual);
      _locks
        ..clear()
        ..addAll(s.locked);
      _autoMatched = s.matched;
      _quickDateSelected = s.chosen;
      _calendarFields
        ..clear()
        ..addAll(s.calendarFields);
      _batchStaggerSeconds = s.stagger;
      _relativeShift = s.shift;
      _exceptions = Map.of(s.exceptions);
      _excluded = Set.of(s.excluded);
      formError = s.nameFailure;
      _reviewedPatches = null;
      _reviewedDraftSignature = null;
    });
  }

  void _restoreOriginal(String key) {
    _updateDraft(() {
      final keys = key == 'latitude' || key == 'longitude'
          ? {'latitude', 'longitude'}
          : _sources.every((s) => !s.inspection.kind.isImage)
          ? movieDatePeers(key).intersection(supported)
          : {key};
      if (linkedDateFields.contains(key)) {
        _relativeShift = null;
        _quickDateSelected = false;
      }
      for (final k in keys) {
        modes[k] = 'keep';
        _calendarFields.remove(k);
        explicitOverrides.add(k);
        _locks.remove(k);
        inputs[k]?.text =
            widget.session.inspection.metadata[k] ??
            (k == 'lensModel'
                ? widget.session.inspection.metadata['lens']
                : null) ??
            '';
      }
      formError = null;
    });
  }

  Future<void> _shiftTime() async {
    final value = TextEditingController(
      text: _relativeShift == null ? '60' : '${_relativeShift!.inSeconds}',
    );
    int unit = _relativeShift == null ? 60 : 1;
    String? error;
    final result = await _ownedControllerDialog<Duration>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, redraw) => AlertDialog(
          title: const Text('Shift original times'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Use negative numbers to move back. Each file keeps its offsets. Missing dates stay empty. This replaces the current date edits.',
                ),
                TextField(
                  key: const Key('shiftAmount'),
                  controller: value,
                  decoration: InputDecoration(
                    labelText: 'Time adjustment',
                    errorText: error,
                  ),
                ),
                DropdownButton<int>(
                  value: unit,
                  isExpanded: true,
                  onChanged: (v) => redraw(() => unit = v ?? unit),
                  items: [
                    for (final e in const {
                      1: 'Seconds',
                      60: 'Minutes',
                      3600: 'Hours',
                      86400: 'Days',
                    }.entries)
                      DropdownMenuItem(value: e.key, child: Text(e.value)),
                  ],
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final n = int.tryParse(value.text.trim());
                if (n == null ||
                    n == 0 ||
                    n < -(3153600000 ~/ unit) ||
                    n > 3153600000 ~/ unit) {
                  redraw(() => error = 'Use a whole number up to 100 years.');
                  return;
                }
                final amount = Duration(seconds: n * unit);
                try {
                  if (!_sources.any(
                    (s) =>
                        shiftOriginals(s, amount, supported).values.isNotEmpty,
                  )) {
                    redraw(
                      () =>
                          error = 'No supported source timestamps were found.',
                    );
                    return;
                  }
                  Navigator.pop(ctx, amount);
                } on FormatException catch (e) {
                  redraw(() => error = e.message);
                }
              },
              child: const Text('Apply shift'),
            ),
          ],
        ),
      ),
    );
    value.dispose();
    if (!mounted || result == null) return;
    _updateDraft(() {
      _clearDateDrafts();
      settings = settings.withAutomaticDates(false);
      _batchStaggerSeconds = 0;
      _relativeShift = result;
      formError = null;
    });
  }
}
