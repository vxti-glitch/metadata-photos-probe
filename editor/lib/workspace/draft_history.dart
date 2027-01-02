// Dart · draft_history.dart · Flutter · undoable edits and per-source timestamp corrections
part of '../metadata_form.dart';

typedef _Snapshot = ({
  String signature,
  String? presetId,
  String? appliedSignature,
  String? defaultIssue,
  bool nameAdjusted,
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
    appliedSignature: _appliedSignature,
    defaultIssue: _defaultIssue,
    nameAdjusted: _nameAdjusted,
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
      _defaultIssue = s.defaultIssue;
      _appliedSignature = s.appliedSignature;
      _nameAdjusted = s.nameAdjusted || !mapEquals(names, s.names);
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
    final problemKey = GlobalKey();
    String? error;
    final result = await _ownedControllerDialog<Duration>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, redraw) {
          void reject(String problem) {
            FocusScope.of(ctx).unfocus();
            redraw(() => error = problem);
            WidgetsBinding.instance.addPostFrameCallback((_) {
              final label = problemKey.currentContext;
              if (label != null && label.mounted) {
                Scrollable.ensureVisible(label, alignment: .4);
              }
            });
          }

          void submit() {
            if (!mounted || widget.controller.busy) return;
            final n = int.tryParse(value.text.trim(), radix: 10);
            if (n == null ||
                n == 0 ||
                n < -(3153600000 ~/ unit) ||
                n > 3153600000 ~/ unit) {
              reject('Enter a nonzero whole number within 100 years.');
              return;
            }
            final amount = Duration(seconds: n * unit);
            var changed = false;
            final sources = _sources;
            for (final (i, source) in sources.indexed) {
              final kind = source.inspection.kind;
              try {
                final patch = shiftOriginals(
                  source,
                  amount,
                  widget.controller.capabilities!.fieldsFor(kind),
                );
                if (patch.values.isEmpty) continue;
                if (!kind.isImage) resolveMovieHeaderDates(patch);
                changed = true;
              } on FormatException catch (e) {
                reject(
                  sources.length == 1
                      ? e.message
                      : 'File ${i + 1} of ${sources.length}. ${e.message}',
                );
                return;
              }
            }
            if (!changed) {
              reject('No supported source timestamps were found.');
              return;
            }
            Navigator.pop(ctx, amount);
          }

          return Dialog(
            insetPadding: const EdgeInsets.symmetric(
              horizontal: 16,
              vertical: 12,
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(18),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Semantics(
                      header: true,
                      namesRoute: true,
                      child: const Text(
                        'Shift original times',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    const SizedBox(height: 18),
                    TextField(
                      key: const Key('shiftAmount'),
                      controller: value,
                      onSubmitted: (_) => submit(),
                      onChanged: (_) {
                        if (error != null) redraw(() => error = null);
                      },
                      decoration: const InputDecoration(
                        labelText: 'Time adjustment',
                        floatingLabelBehavior: FloatingLabelBehavior.always,
                      ),
                    ),
                    if (error != null)
                      Padding(
                        key: problemKey,
                        padding: const EdgeInsets.only(top: 8),
                        child: Semantics(
                          liveRegion: true,
                          child: Text(
                            error!,
                            style: TextStyle(color: AppTheme.of(ctx).error),
                          ),
                        ),
                      ),
                    const SizedBox(height: 6),
                    DropdownButton<int>(
                      value: unit,
                      isExpanded: true,
                      onChanged: (v) => redraw(() {
                        unit = v ?? unit;
                        error = null;
                      }),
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
                    const SizedBox(height: 10),
                    const Text(
                      'Negative numbers move times back. This replaces date edits. Time zones stay the same and missing dates stay empty.',
                    ),
                    const SizedBox(height: 14),
                    Wrap(
                      alignment: WrapAlignment.end,
                      spacing: 8,
                      children: [
                        TextButton(
                          onPressed: () => Navigator.pop(ctx),
                          child: const Text('Cancel'),
                        ),
                        FilledButton(
                          onPressed: submit,
                          child: const Text('Apply shift'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
        },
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
