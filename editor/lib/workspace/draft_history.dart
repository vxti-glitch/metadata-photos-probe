// Dart · draft_history.dart · Flutter · undoable edits and per-source timestamp corrections
part of '../metadata_form.dart';

class FileOverride {
  const FileOverride(this.patch, this.keep);
  final MetadataPatch patch;
  final Set<String> keep;
  Map<String, Object?> toMap() => {
    'patch': patch.toMap(),
    'keep': keep.toList()..sort(),
  };
}

typedef _Snapshot = ({
  String signature,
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
  bool matched,
  bool chosen,
  int stagger,
  Duration? shift,
});

extension _History on _MetadataFormState {
  _Snapshot _snapshot() => (
    signature: _draftSignature(),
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
    exceptions: Map.of(_exceptions),
    stagger: _batchStaggerSeconds,
    shift: _relativeShift,
  );
  void _step(bool redo) {
    final s = _history.step(redo: redo);
    if (s == null) return;
    FocusScope.of(context).unfocus();
    _updateDraft(() {
      for (final e in s.text.entries) {
        inputs[e.key]!.text = e.value;
      }
      modes
        ..clear()
        ..addAll(s.modes);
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
      _batchStaggerSeconds = s.stagger;
      _relativeShift = s.shift;
      _exceptions = Map.of(s.exceptions);
      formError = null;
      _reviewedPatches = null;
      _reviewedDraftSignature = null;
    });
  }

  void _restoreOriginal(String key) {
    _updateDraft(() {
      final keys = key == 'latitude' || key == 'longitude'
          ? {'latitude', 'longitude'}
          : {key};
      if (linkedDateFields.contains(key)) {
        _relativeShift = null;
        _quickDateSelected = false;
      }
      for (final k in keys) {
        modes[k] = 'keep';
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
