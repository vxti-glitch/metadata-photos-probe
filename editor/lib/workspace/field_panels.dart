// Dart · field_panels.dart · Flutter · inspector and expanded field layouts
part of '../metadata_form.dart';

extension _FieldPanels on _MetadataFormState {
  Widget _stageContent(BuildContext context) {
    if (_stage == _FormStage.review && _reviewedPatches != null) {
      return _reviewContent(context);
    }
    if (_stage == _FormStage.result) return _resultContent(context);
    if (widget.fillAvailableSpace) return _minimalEditContent(context);
    final controller = widget.controller;
    final source = widget.session;
    final output = source.processing;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.batch) ...[
          Text(
            'Batch Editor',
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          const SizedBox(height: 4),
          Text(
            '${controller.batchSelection.length} files selected · Settings apply across all batch items',
            style: TextStyle(
              color: AppTheme.of(context).accent,
              fontSize: 13,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: AppTheme.of(context).surface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppTheme.of(context).border),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.auto_awesome_motion_outlined,
                  color: AppTheme.of(context).accent,
                  size: 20,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Selected files: ${controller.sessions.where((s) => controller.batchSelection.contains(s.id)).map((s) => s.displayName).take(3).join(', ')}${controller.batchSelection.length > 3 ? ' +${controller.batchSelection.length - 3} more' : ''}',
                    style: TextStyle(
                      fontSize: 12,
                      color: AppTheme.of(context).muted,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(
              color: AppTheme.of(context).surface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppTheme.of(context).border),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.schedule_rounded,
                  color: AppTheme.of(context).accent,
                  size: 18,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Timestamp Spacing',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.of(context).text,
                    ),
                  ),
                ),
                DropdownButton<int>(
                  key: const Key('batchTimestampStagger'),
                  value: _batchStaggerSeconds,
                  dropdownColor: AppTheme.of(context).surface,
                  underline: const SizedBox(),
                  style: TextStyle(
                    color: AppTheme.of(context).accent,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                  items: const [
                    DropdownMenuItem(value: 0, child: Text('Simultaneous')),
                    DropdownMenuItem(value: 1, child: Text('+1s stagger')),
                    DropdownMenuItem(value: 5, child: Text('+5s stagger')),
                    DropdownMenuItem(value: 10, child: Text('+10s stagger')),
                    DropdownMenuItem(value: 30, child: Text('+30s stagger')),
                    DropdownMenuItem(value: 60, child: Text('+1m stagger')),
                  ],
                  onChanged: controller.busy
                      ? null
                      : (val) =>
                            _updateDraft(() => _batchStaggerSeconds = val ?? 0),
                ),
              ],
            ),
          ),
        ] else ...[
          Text(
            source.displayName,
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          const SizedBox(height: 8),
          Text(
            '${source.inspection.kind.label} · ${source.inspection.sizeLabel}',
            style: TextStyle(color: AppTheme.of(context).muted),
          ),
          const SizedBox(height: 12),
          if (!widget.fillAvailableSpace)
            _buildMediaInspectorHUD(context, source),
        ],
        if (formError != null)
          Container(
            margin: const EdgeInsets.symmetric(vertical: 12),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: AppTheme.of(context).errorSurface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppTheme.of(context).errorBorder),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.error_outline_rounded,
                  color: AppTheme.of(context).error,
                  size: 20,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Attention Needed',
                        style: TextStyle(
                          color: AppTheme.of(context).error,
                          fontWeight: FontWeight.w700,
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        simplifyUserError(formError!),
                        style: TextStyle(
                          color: AppTheme.of(context).error,
                          fontSize: 12.5,
                          height: 1.35,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: Icon(
                    Icons.close_rounded,
                    size: 16,
                    color: AppTheme.of(context).error,
                  ),
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 24,
                    minHeight: 24,
                  ),
                  tooltip: 'Dismiss',
                  onPressed: () => _updateDraft(() => formError = null),
                ),
              ],
            ),
          ),
        const SizedBox(height: 20),
        if (widget.fillAvailableSpace) ...[
          ExpansionTile(
            key: const Key('profilesAndPresets'),
            title: const Text('Profiles & presets'),
            subtitle: const Text('Optional camera profile and saved recipes'),
            children: [_presets(context)],
          ),
          _manual(context),
        ] else ...[
          TabBar(
            controller: _tabController,
            onTap: (index) {
              if (_tabIndex != index) {
                _updateDraft(() => _tabIndex = index);
              }
            },
            indicatorColor: AppTheme.of(context).accent,
            labelColor: AppTheme.of(context).accent,
            unselectedLabelColor: AppTheme.of(context).muted,
            tabs: const [
              Tab(text: 'Profile & presets'),
              Tab(text: 'Edit'),
            ],
          ),
          const SizedBox(height: 16),
          _tabIndex == 0 ? _presets(context) : _manual(context),
        ],
        const SizedBox(height: 16),
        if (!widget.fillAvailableSpace)
          FilledButton.icon(
            key: const Key('process'),
            onPressed: controller.busy ? null : _process,
            icon: const Icon(Icons.auto_fix_high_outlined),
            label: Text(
              widget.batch
                  ? 'Process ${controller.batchSelection.length} selected files'
                  : 'Process file',
            ),
          ),
        if (!widget.batch && output != null && !widget.fillAvailableSpace)
          _buildProcessingResults(context, output),
        const SizedBox(height: 12),
        ExpansionTile(
          title: const Text('Details'),
          children: [
            const ListTile(title: Text('Original metadata')),
            for (final e in {
              ...source.inspection.metadata,
              ...source.inspection.structure,
              ...source.details,
            }.entries)
              ListTile(
                dense: true,
                title: Text(e.key),
                subtitle: SelectableText(e.value),
              ),
            for (final note in [...source.notes, ...source.inspection.notes])
              Padding(padding: const EdgeInsets.all(8), child: Text(note)),
            if (output != null) ...[
              const Divider(),
              const ListTile(title: Text('Requested changes')),
              for (final e
                  in (output.metadataPatch?.values ??
                          <String, Object>{
                            'make': output.patch.make,
                            'model': output.patch.model,
                            if (output.patch.lens != null)
                              'lensModel': output.patch.lens!,
                          })
                      .entries)
                ListTile(
                  dense: true,
                  title: Text('Requested · ${e.key}'),
                  subtitle: SelectableText(e.value.toString()),
                ),
              for (final key in output.metadataPatch?.removals ?? <String>{})
                ListTile(dense: true, title: Text('Removed · $key')),
              const ListTile(title: Text('Processed metadata read back')),
              for (final e in output.inspection.metadata.entries)
                ListTile(
                  dense: true,
                  title: Text('Read back · ${e.key}'),
                  subtitle: SelectableText(e.value),
                ),
              for (final e in output.inspection.structure.entries)
                ListTile(
                  dense: true,
                  title: Text('Processed structure · ${e.key}'),
                  subtitle: SelectableText(e.value),
                ),
              for (final check in output.integrity.checks)
                ListTile(
                  dense: true,
                  title: Text('${check.consumerName}: ${check.status}'),
                  subtitle: Text(check.detail),
                ),
              for (final limitation in output.integrity.limitations)
                Padding(
                  padding: const EdgeInsets.all(8),
                  child: Text(limitation),
                ),
              TextButton(
                onPressed: controller.busy ? null : controller.verifyOriginal,
                child: const Text('Verify downloaded iCloud original'),
              ),
            ],
            if (profile != null && camera != null) ...[
              const ListTile(title: Text('Camera profile evidence')),
              for (final e in camera!.evidence.entries)
                ListTile(
                  dense: true,
                  title: Text(e.key),
                  subtitle: Text(e.value),
                ),
              for (final url in profile!.sources)
                Padding(
                  padding: const EdgeInsets.all(8),
                  child: SelectableText(url),
                ),
            ],
          ],
        ),
      ],
    );
  }

  Widget _metadataDetails(BuildContext context) {
    final controller = widget.controller;
    final source = widget.session;
    final output = source.processing;
    return ExpansionTile(
      title: const Text('Details'),
      children: [
        const ListTile(title: Text('Original metadata')),
        for (final e in {
          ...source.inspection.metadata,
          ...source.inspection.structure,
          ...source.details,
        }.entries)
          ListTile(
            dense: true,
            title: Text(e.key),
            subtitle: SelectableText(e.value),
          ),
        for (final note in [...source.notes, ...source.inspection.notes])
          Padding(padding: const EdgeInsets.all(8), child: Text(note)),
        if (output != null) ...[
          const Divider(),
          const ListTile(title: Text('Requested changes')),
          for (final e
              in (output.metadataPatch?.values ??
                      <String, Object>{
                        'make': output.patch.make,
                        'model': output.patch.model,
                        if (output.patch.lens != null)
                          'lensModel': output.patch.lens!,
                      })
                  .entries)
            ListTile(
              dense: true,
              title: Text('Requested · ${e.key}'),
              subtitle: SelectableText(e.value.toString()),
            ),
          for (final key in output.metadataPatch?.removals ?? <String>{})
            ListTile(dense: true, title: Text('Removed · $key')),
          const ListTile(title: Text('Processed metadata read back')),
          for (final e in output.inspection.metadata.entries)
            ListTile(
              dense: true,
              title: Text('Read back · ${e.key}'),
              subtitle: SelectableText(e.value),
            ),
          for (final e in output.inspection.structure.entries)
            ListTile(
              dense: true,
              title: Text('Processed structure · ${e.key}'),
              subtitle: SelectableText(e.value),
            ),
          for (final check in output.integrity.checks)
            ListTile(
              dense: true,
              title: Text('${check.consumerName}: ${check.status}'),
              subtitle: Text(check.detail),
            ),
          for (final limitation in output.integrity.limitations)
            Padding(padding: const EdgeInsets.all(8), child: Text(limitation)),
          TextButton(
            onPressed: controller.busy ? null : controller.verifyOriginal,
            child: const Text('Verify downloaded iCloud original'),
          ),
        ],
        if (profile != null && camera != null) ...[
          const ListTile(title: Text('Camera profile evidence')),
          for (final e in camera!.evidence.entries)
            ListTile(dense: true, title: Text(e.key), subtitle: Text(e.value)),
          for (final url in profile!.sources)
            Padding(
              padding: const EdgeInsets.all(8),
              child: SelectableText(url),
            ),
        ],
      ],
    );
  }

  Widget _profileSummary(BuildContext context) => Container(
    margin: const EdgeInsets.only(bottom: 12),
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
    decoration: BoxDecoration(
      color: AppTheme.of(context).surface,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: AppTheme.of(context).border),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(Icons.camera_alt_outlined, color: AppTheme.of(context).accent),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Camera profile',
                style: TextStyle(
                  color: AppTheme.of(context).muted,
                  fontSize: 12,
                ),
              ),
            ),
            IconButton(
              key: const Key('configureProfileFromEdit'),
              tooltip: 'Choose camera profile',
              onPressed: widget.controller.busy
                  ? null
                  : () async {
                      final profiles = widget.controller.cameras.all(
                        await catalog,
                      );
                      if (mounted && context.mounted) {
                        _openModelSearchSheet(context, profiles);
                      }
                    },
              icon: const Icon(Icons.search_rounded),
            ),
            IconButton(
              key: const Key('configureRandomizationFromEdit'),
              tooltip: 'Randomization settings',
              onPressed: widget.controller.busy
                  ? null
                  : _configureRandomization,
              icon: const Icon(Icons.tune_rounded),
            ),
          ],
        ),
        Text(
          profile == null
              ? 'No profile selected'
              : '${profile!.model} · ${camera?.name ?? 'Select camera'}',
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
      ],
    ),
  );

  Widget _manual(BuildContext context) {
    final groups = metadataFields
        .where((f) => supported.contains(f.key))
        .map((f) => f.group)
        .toSet();
    return Column(
      children: [
        _profileSummary(context),
        if (widget.fillAvailableSpace) ...[
          _automaticDates(),
          if (supported.any(linkedDateFields.contains))
            ActionRow(
              key: const Key('shiftTime'),
              title: 'Shift original times',
              icon: CupertinoIcons.clock,
              detail: _relativeShift == null
                  ? 'Apply an offset to each original'
                  : '${_relativeShift!.inSeconds} seconds',
              onTap: widget.controller.busy ? null : _shiftTime,
            ),
          const SizedBox(height: 12),
          if (supported.contains('software'))
            SwitchListTile(
              key: const Key('quickRemoveSoftware'),
              contentPadding: EdgeInsets.zero,
              value: modes['software'] == 'remove',
              onChanged: widget.controller.busy
                  ? null
                  : (remove) => _updateDraft(() {
                      modes['software'] = remove ? 'remove' : 'keep';
                      explicitOverrides.add('software');
                    }),
              title: const Text('Remove software tag'),
              subtitle: Text(switch (modes['software']) {
                'remove' => 'Current plan removes the original software tag.',
                'set' =>
                  'Current plan sets “${inputs['software']!.text}”; turning this on removes it.',
                _ => 'Current plan keeps the original value unchanged.',
              }),
            ),
        ],
        Text(
          'Keep retains the original. Set changes a value. Remove deletes the selected field.',
          style: TextStyle(color: AppTheme.of(context).muted, fontSize: 12),
        ),
        if (widget.fillAvailableSpace)
          ExpansionTile(
            key: const Key('advancedMetadata'),
            title: const Text('Advanced metadata'),
            subtitle: const Text(
              'Camera, exposure, location, and individual fields',
            ),
            children: [for (final group in groups) _metadataGroup(group)],
          )
        else
          for (final group in groups) _metadataGroup(group),
        if (groups.isEmpty)
          const Text(
            'This format currently has no supported metadata operations.',
          ),
      ],
    );
  }
}
