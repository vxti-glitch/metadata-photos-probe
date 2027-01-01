// Dart · draft_time.dart · Flutter · capture times, related fields and original offsets
part of '../metadata_form.dart';

// Space for the weekday competes with the calendar's input-mode button.
// The full localized date remains on the selected day's accessibility label.
class _CompactCalendar extends GregorianCalendarDelegate {
  const _CompactCalendar();

  @override
  String formatMediumDate(DateTime date, MaterialLocalizations localizations) =>
      localizations.formatShortMonthDay(date);

  @override
  String formatMonthYear(DateTime date, MaterialLocalizations localizations) {
    if (localizations is! DefaultMaterialLocalizations) {
      return super.formatMonthYear(date, localizations);
    }
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    return '${months[date.month - 1]} ${localizations.formatYear(date)}';
  }
}

extension _DraftTime on _MetadataFormState {
  String get _dateIntent {
    if (_relativeShift != null) return 'custom';
    if (_MetadataFormState._dateFieldKeys.any(
      (key) =>
          explicitOverrides.contains(key) &&
          (modes[key] == 'set' || modes[key] == 'remove'),
    )) {
      return _quickDateSelected ? 'set' : 'custom';
    }
    if (settings.randomizeDates) return 'randomize';
    if (_quickDateSelected) return 'set';
    if (_MetadataFormState._dateFieldKeys.any(
      (key) => modes[key] == 'set' || modes[key] == 'remove',
    )) {
      return 'custom';
    }
    return 'keep';
  }

  void _clearDateDrafts() {
    _relativeShift = null;
    _calendarFields.clear();
    _generatedDateFamily = null;
    _locks.removeAll(linkedDateFields);
    _quickDateSelected = false;
    for (final key in _MetadataFormState._dateFieldKeys) {
      if (!inputs.containsKey(key)) continue;
      modes[key] = 'keep';
      inputs[key]!.text =
          widget.session.inspection.metadata[key] ??
          (key == 'lensModel'
              ? widget.session.inspection.metadata['lens']
              : null) ??
          '';
      explicitOverrides.remove(key);
    }
  }

  Future<void> _setDateIntent(String intent) async {
    if (widget.controller.busy) return;
    if (intent == 'keep' || intent == 'randomize') {
      try {
        final next = settings.withAutomaticDates(intent == 'randomize');
        final family = next.randomizeDates
            ? _completeGeneratedDateFamily(
                captureDatePatch(
                  next.selectDate(random, DateTime.now()),
                  image: widget.session.inspection.kind.isImage,
                ),
              )
            : null;
        _updateDraft(() {
          _clearDateDrafts();
          settings = next;
          _generatedDateFamily = family;
          for (final e
              in family?.values.entries ?? <MapEntry<String, Object>>[]) {
            if (!supported.contains(e.key)) continue;
            modes[e.key] = 'set';
            inputs[e.key]?.text = e.value.toString();
          }
          formError = null;
        });
      } on FormatException catch (e) {
        _updateDraft(() => formError = e.message);
      }
      return;
    }
    await _pickCaptureDate();
  }

  Widget _automaticDates() {
    if (!widget.fillAvailableSpace) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          CheckboxListTile(
            key: const Key('automaticDates'),
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: settings.randomizeDates,
            onChanged: widget.controller.busy
                ? null
                : (enabled) => _settingsChanged(
                    settings.withAutomaticDates(enabled ?? false),
                  ),
            title: const Text('Randomize date & time'),
            subtitle: const Text(
              'Off keeps original dates unless you set them manually.',
            ),
          ),
          if (!settings.randomizeDates)
            OutlinedButton.icon(
              key: const Key('setCaptureDate'),
              onPressed: widget.controller.busy ? null : _pickCaptureDate,
              icon: const Icon(Icons.event_outlined),
              label: const Text('Set date & time'),
            ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Align(
          alignment: Alignment.centerLeft,
          child: Text(
            'Date & time',
            style: TextStyle(fontWeight: FontWeight.w600),
          ),
        ),
        const SizedBox(height: 8),
        LayoutBuilder(
          builder: (context, box) => SegmentedButton<String>(
            key: const Key('dateIntentSegment'),
            direction:
                box.maxWidth <
                    3 * (MediaQuery.textScalerOf(context).scale(14) * 5.5 + 24)
                ? Axis.vertical
                : Axis.horizontal,
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: 'keep', label: Text('Keep original')),
              ButtonSegment(value: 'set', label: Text('Set')),
              ButtonSegment(value: 'randomize', label: Text('Randomize')),
            ],
            emptySelectionAllowed: true,
            selected: _dateIntent == 'custom' ? {} : {_dateIntent},
            onSelectionChanged: widget.controller.busy
                ? null
                : (selection) {
                    if (selection.isNotEmpty) _setDateIntent(selection.first);
                  },
          ),
        ),
        const SizedBox(height: 6),
        Text(switch (_dateIntent) {
          'set' =>
            'Choose a capture time; supported date fields update together.',
          'randomize' =>
            'Create a randomized capture time within your date settings.',
          'custom' when _relativeShift != null => 'Shift existing times except fields you edit separately. Missing dates stay empty.',
          'custom' =>
            'Custom date edits or removals are staged in Advanced metadata.',
          _ => 'Preserve each original date and time.',
        }, style: TextStyle(color: AppTheme.of(context).muted, fontSize: 12)),
        if (_dateIntent == 'set')
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const Key('changeCaptureDate'),
              onPressed: widget.controller.busy ? null : _pickCaptureDate,
              icon: const Icon(Icons.edit_calendar_outlined, size: 16),
              label: const Text('Change date & time'),
            ),
          ),
      ],
    );
  }

  Future<bool> _pickCaptureDate() async {
    final text = inputs['dateTimeOriginal']!.text;
    final exif = RegExp(r'^(\d{4}):(\d{2}):(\d{2}) (\d{2}):(\d{2}):(\d{2})$')
        .firstMatch(text);
    final parsed = exif == null
        ? DateTime.tryParse(text)
        : DateTime(
            int.parse(exif.group(1)!),
            int.parse(exif.group(2)!),
            int.parse(exif.group(3)!),
            int.parse(exif.group(4)!),
            int.parse(exif.group(5)!),
            int.parse(exif.group(6)!),
          );
    final initial = parsed?.toLocal() ?? DateTime.now();
    final hasVideo = _sources.any((s) => !s.inspection.kind.isImage);
    final first = DateTime(hasVideo ? 1904 : 1900);
    final last = DateTime(hasVideo ? 2039 : 2100, 12, 31);
    final size = MediaQuery.sizeOf(context);
    final compact =
        size.width < 375 || MediaQuery.textScalerOf(context).scale(16) > 17;
    final date = await showDatePicker(
      calendarDelegate: compact
          ? const _CompactCalendar()
          : const GregorianCalendarDelegate(),
      builder: (context, child) {
        if (!compact) return child!;
        final theme = Theme.of(context);
        return MediaQuery.withClampedTextScaling(
          maxScaleFactor: size.width < 360 || size.height < 640 ? 1.4 : 1.65,
          child: Theme(
            data: theme.copyWith(
              datePickerTheme: theme.datePickerTheme.copyWith(
                headerHeadlineStyle: theme.textTheme.headlineSmall,
                dayStyle: theme.textTheme.bodyLarge?.copyWith(height: 1.15),
                weekdayStyle: theme.textTheme.bodyLarge?.copyWith(height: 1.15),
              ),
            ),
            child: child!,
          ),
        );
      },
      context: context,
      initialDate: initial.year >= first.year && initial.year <= last.year
          ? initial
          : DateTime.now(),
      firstDate: first,
      lastDate: last,
    );
    if (date == null || !mounted || widget.controller.busy) return false;
    final time = await showTimePicker(
      builder: AppTheme.clockDialog,
      context: context,
      initialTime: TimeOfDay.fromDateTime(initial),
    );
    if (time == null || !mounted || widget.controller.busy) return false;
    final selection = checkedLocalTime(date, time.hour, time.minute);
    if (selection == null) {
      _updateDraft(
        () => formError = 'This time is missing or repeats during a clock change. Enter the timestamp and offset in Manual editing.',
      );
      return false;
    }
    final patch = _completeGeneratedDateFamily(
      captureDatePatch(
        selection,
        image: widget.session.inspection.kind.isImage,
      ),
    );
    _updateDraft(() {
      final manualZones = {
        for (final key in sharedDateOffsets.values)
          if (explicitOverrides.contains(key) &&
              !_calendarFields.contains(key) &&
              modes[key] == 'set')
            key: inputs[key]!.text,
      };
      _clearDateDrafts();
      settings = settings.withAutomaticDates(false);
      _quickDateSelected = true;
      final allowed = supported;
      for (final e in patch.values.entries) {
        if (!allowed.contains(e.key)) continue;
        if (!manualZones.containsKey(e.key)) {
          _calendarFields.add(e.key);
        }
        inputs[e.key]!.text = manualZones[e.key] ?? e.value.toString();
        modes[e.key] = 'set';
        explicitOverrides.add(e.key);
      }
      formError = null;
    });
    return true;
  }
}
