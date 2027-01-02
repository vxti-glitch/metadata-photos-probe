// Dart · edit_stage.dart · Flutter · native editing layout and source selection
part of '../metadata_form.dart';

extension _EditStage on _MetadataFormState {
  String _quickSummary(BuildContext context) {
    if (_preparingDraft) return 'Checking supported fields…';
    final activeDate = [
      'dateTimeOriginal',
      'movieCreateDate',
      'createDate',
    ].where((key) => modes[key] == 'set').firstOrNull;
    final stamp = activeDate == null ? '' : inputs[activeDate]!.text;
    final local = isStrictISODate(stamp)
        ? DateTime.parse(stamp).toLocal()
        : null;
    final match = RegExp(r'[ T](\d\d):(\d\d)').firstMatch(stamp);
    final hour = local?.hour ?? int.tryParse(match?[1] ?? '');
    final minute = local?.minute ?? int.tryParse(match?[2] ?? '');
    final t = hour == null || minute == null || hour > 23 || minute > 59
        ? null
        : TimeOfDay(hour: hour, minute: minute);
    final parts = [
      if (modes.containsValue('remove'))
        '${modes.values.where((mode) => mode == 'remove').length} to remove',
      if (_reviewedNames.isNotEmpty)
        widget.batch
            ? (_sources.length == 1
                  ? '1 filename'
                  : '${_sources.length} filenames')
            : _reviewedNames.values.first.replaceFirst(RegExp(r'\.[^.]+$'), ''),
      if (modes['iso'] == 'set' && inputs['iso']!.text.isNotEmpty)
        'ISO ${inputs['iso']!.text}',
      if (t != null) t.format(context).replaceAll(' ', '\u00a0'),
    ];
    if (parts.isEmpty) return 'Choose what changes';
    final large = MediaQuery.textScalerOf(context).scale(14) > 21;
    return parts.join(large ? '\n' : '\u00a0· ');
  }

  String? _batchDetail(List<MediaSession> sources) {
    if (!widget.batch || sources.length < 2) return null;
    final custom = sources
        .where((item) => _exceptions.containsKey(item.id))
        .length;
    if (custom > 0) {
      return custom == 1 ? '1 file customized' : '$custom files customized';
    }
    if (_batchStaggerSeconds != 0) {
      return 'Time spacing · ${_batchStaggerSeconds}s';
    }
    if (_relativeShift != null) return 'Shift original dates';
    return null;
  }

  Widget _minimalEditContent(BuildContext context) {
    final controller = widget.controller;
    final view = View.of(context);
    final height =
        (view.physicalSize.height -
            view.viewPadding.top -
            view.viewPadding.bottom) /
        view.devicePixelRatio;
    final tight =
        height < 820 && MediaQuery.textScalerOf(context).scale(16) <= 18;
    final gap = SizedBox(height: tight ? 10 : 14);
    final sources = _sources;
    final colors = AppTheme.of(context);
    final enabled = !controller.busy && !_preparingDraft && !_startingCopy;
    final location = _hasTimedMetadata
        ? 'Keep · timed track'
        : modes['latitude'] == 'set' && modes['longitude'] == 'set'
        ? controller.preferences.compass && _currentPoint != null
              ? _currentPoint!.cardinal
              : '${inputs['latitude']!.text}, ${inputs['longitude']!.text}'
        : modes['latitude'] == 'remove' || modes['longitude'] == 'remove'
        ? 'Remove'
        : 'Choose on map';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_catalogUnavailable)
          const Footnote(_MetadataFormState._catalogMessage),
        if (_locationReview) const Footnote(_MetadataFormState._keptLocation),
        if (_defaultIssue != null) Footnote(_defaultIssue!),
        if (_nameAdjusted)
          const Footnote(_MetadataFormState._adjustedNameMessage),
        if (_presetId != null && _presetId == controller.defaultPreset?.id)
          Footnote('Default preset · ${controller.defaultPreset!.name}'),
        if (sources.isNotEmpty)
          SelectionCard(
            sources: sources,
            batch: widget.batch,
            batchDetail: _batchDetail(sources),
            inspect: !enabled ? null : () => _inspectSources(sources),
            change: !enabled
                ? null
                : () => _showSelectionInfo(context, sources),
          ),
        gap,
        InsetGroup(
          children: [
            ActionRow(
              key: const Key('randomizationSummary'),
              compact: tight,
              icon: CupertinoIcons.shuffle,
              title: _preparingDraft
                  ? 'Preparing edits'
                  : modes.containsValue('remove') && !modes.containsValue('set')
                  ? 'Remove metadata'
                  : profileBaseline != null || _generatedDateFamily != null
                  ? 'Randomized'
                  : 'Edit settings',
              detail: _quickSummary(context),
              onTap: enabled ? _configureRandomization : null,
            ),
          ],
        ),
        gap,
        InsetGroup(
          children: [
            ActionRow(
              key: const Key('chooseHostProfile'),
              compact: tight,
              icon: CupertinoIcons.device_phone_portrait,
              title: 'Your phone',
              iconColor: colors.text,
              detail: _preparingDraft
                  ? 'Checking model…'
                  : _autoMatched
                  ? 'Auto-matched'
                  : null,
              detailColor: _preparingDraft ? colors.muted : colors.success,
              value: _preparingDraft
                  ? null
                  : profile == null
                  ? 'Choose a model'
                  : '${profile!.brand} · ${profile!.model}',
              valueColor: colors.text,
              onTap: !enabled
                  ? null
                  : () async {
                      final profiles = widget.controller.cameras.all(
                        await catalog,
                      );
                      if (mounted && context.mounted) {
                        await _openModelSearchSheet(context, profiles);
                      }
                    },
            ),
            ActionRow(
              key: const Key('chooseMainCamera'),
              compact: tight,
              icon: CupertinoIcons.camera,
              title: 'Camera',
              value: _preparingDraft
                  ? null
                  : camera?.name ?? 'Choose a model first',
              iconColor: colors.text,
              valueColor: colors.text,
              onTap: !enabled || profile == null
                  ? null
                  : () => _openCameraPickerSheet(context),
            ),
            if (supported.contains('latitude') &&
                supported.contains('longitude'))
              ActionRow(
                key: const Key('pickLocationMap'),
                compact: tight,
                icon: CupertinoIcons.location,
                title: 'Location',
                value: _preparingDraft ? null : location,
                trailing: !enabled || _hasTimedMetadata
                    ? null
                    : IconButton(
                        key: const Key('locationOptions'),
                        tooltip: 'Coordinates and saved places',
                        icon: const Icon(
                          CupertinoIcons.ellipsis_circle,
                          size: 22,
                        ),
                        onPressed: _locationOptions,
                      ),
                iconColor: colors.text,
                valueColor: colors.text,
                onTap: !enabled || _hasTimedMetadata
                    ? null
                    : _selectLocationOnMap,
              ),
          ],
        ),
        gap,
        Card(
          margin: EdgeInsets.zero,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(17),
          ),
          child: ExpansionTile(
            key: const Key('manualEditing'),
            maintainState: true,
            shape: const Border(),
            leading: const Icon(CupertinoIcons.slider_horizontal_3, size: 21),
            title: const Text(
              'Manual editing',
              style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w500),
            ),
            enabled: enabled,
            childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            children: [
              if (controller.bridge is NamedCopies)
                ActionRow(
                  key: const Key('editFilenames'),
                  icon: CupertinoIcons.doc,
                  title: 'Filenames',
                  detail: widget.batch
                      ? _nameOptions.style.label
                      : _reviewedNames[widget.session.id],
                  onTap: enabled && !controller.hasWorkToResume
                      ? _editNames
                      : null,
                ),
              _quickPresets(),
              const SizedBox(height: 12),
              _manual(context),
              if (widget.batch) _batchTimestampControl(),
              ListTile(
                key: const Key('privacyScrubFromManual'),
                leading: const Icon(Icons.delete_outline),
                title: const Text('Remove selected metadata'),
                trailing: const Icon(Icons.chevron_right),
                onTap: controller.busy ? null : () => _editPrivacy(context),
              ),
              _metadataDetails(context),
              if (!widget.batch && widget.session.processing != null)
                ListTile(
                  key: const Key('viewExistingCopy'),
                  leading: const Icon(Icons.file_present_outlined),
                  title: const Text('View saved copy'),
                  onTap: controller.busy
                      ? null
                      : () => _updateDraft(() {
                          _viewingExistingCopy = true;
                          _processingIdsBefore = {widget.session.id: null};
                          _stage = _FormStage.result;
                        }),
                ),
            ],
          ),
        ),
        const SizedBox(height: 2),
        if (_preparingDraft) const LinearProgressIndicator(minHeight: 2),
        TextButton(
          key: const Key('savingGuide'),
          onPressed: _showSavingGuide,
          child: const Text('How saving works', style: TextStyle(fontSize: 13)),
        ),
        if (profile == null &&
            !_catalogUnavailable &&
            !_preparingDraft &&
            _presetId == null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              'This phone could not be matched. Choose a profile, or use Manual editing.',
              style: TextStyle(color: colors.muted),
            ),
          ),
        // Filename repair already has a persistent action. Its editor
        // explains the rejected pattern without scrolling past the preview.
        if (formError != null &&
            (!_canRepairNames || formError != _nameFailure))
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Semantics(
              key: _issueAnchor,
              liveRegion: true,
              child: Text(formError!, style: TextStyle(color: colors.error)),
            ),
          ),
      ],
    );
  }

  Future<void> _inspectSources(
    List<MediaSession> sources, {
    bool canApply = true,
  }) async {
    final api = widget.controller.bridge;
    final ordered = [
      ...sources,
      for (final item in widget.controller.sessions)
        if (!sources.any((e) => e.id == item.id)) item,
    ];
    final fields = await Navigator.of(context).push<Map<String, Object>>(
      MaterialPageRoute(
        builder: (ctx) => InspectorScreen(
          sources: ordered,
          canApply: canApply,
          capabilities: widget.controller.capabilities!,
          allowed: {
            for (final key in supported)
              if (!_hasTimedMetadata ||
                  !{
                    'latitude',
                    'longitude',
                    'altitude',
                    'imageDirection',
                  }.contains(key))
                key,
          },
          documents: api is DocumentExchange ? api as DocumentExchange : null,
        ),
      ),
    );
    if (!mounted || fields == null || widget.controller.busy) return;
    _updateDraft(() {
      for (final e in fields.entries) {
        inputs[e.key]?.text = e.value.toString();
        _recordFieldIntent(e.key, mode: 'set');
      }
    });
  }

  Future<void> _replaceSource(bool photos) async {
    if (widget.controller.busy || _preparingDraft || _startingCopy) return;
    if (_history.canUndo || _named) {
      final replace = await confirmReplacement(context, picking: true);
      if (!replace ||
          !mounted ||
          widget.controller.busy ||
          !widget.controller.ready) {
        return;
      }
    }
    await widget.controller.importBatch(photos: photos);
  }

  void _showSelectionInfo(BuildContext context, List<MediaSession> sources) {
    if (widget.batch) {
      unawaited(_editSelection());
      return;
    }
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(
              title: Text(
                'Current file',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
            for (final source in sources)
              ListTile(
                title: FileLabel(source.displayName),
                subtitle: Text(source.inspection.kind.label),
              ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Choose from Photos'),
              onTap: () {
                Navigator.of(context).pop();
                _replaceSource(true);
              },
            ),
            ListTile(
              leading: const Icon(Icons.folder_outlined),
              title: const Text('Choose from Files'),
              onTap: () {
                Navigator.of(context).pop();
                _replaceSource(false);
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _batchTimestampControl() => ListTile(
    title: const Text('Timestamp spacing'),
    subtitle: const Text('Add time to each successive file’s edited dates.'),
    trailing: DropdownButton<int>(
      key: const Key('batchTimestampStagger'),
      value: _batchStaggerSeconds,
      onChanged: widget.controller.busy
          ? null
          : (value) => _updateDraft(() => _batchStaggerSeconds = value ?? 0),
      items: [
        for (final seconds in [0, 1, 5, 10, 30, 60])
          DropdownMenuItem(
            value: seconds,
            child: Text(seconds == 0 ? 'Off' : '+${seconds}s'),
          ),
      ],
    ),
  );

  void _showSavingGuide() => showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (context) => const SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.all(20),
        child: WorkflowNote(),
      ),
    ),
  );
}
