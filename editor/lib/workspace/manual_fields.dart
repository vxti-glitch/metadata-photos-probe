// Dart · manual_fields.dart · Flutter · explicit intent, support and original values
part of '../metadata_form.dart';

extension _ManualFields on _MetadataFormState {
  void _intent(String key, {String? mode}) =>
      _updateDraft(() => _recordFieldIntent(key, mode: mode));

  // The inspector and the input controls both make explicit edits. Process
  // a multi-field copy in one update so Undo restores the complete draft.
  void _recordFieldIntent(String key, {String? mode}) {
    _calendarFields.remove(key);
    if (_MetadataFormState._dateFieldKeys.contains(key)) {
      _quickDateSelected = false;
    }
    if (mode != null) modes[key] = mode;
    explicitOverrides.add(key);
    if (_sources.every((s) => !s.inspection.kind.isImage)) {
      // These are alternate labels for one movie field. The most recently
      // edited one owns it. Do not change a different photo field in mixed mode.
      for (final peer in movieDatePeers(key).where((p) => p != key)) {
        if (!supported.contains(peer)) continue;
        _calendarFields.remove(peer);
        modes[peer] = modes[key]!;
        inputs[peer]!.text = inputs[key]!.text;
        explicitOverrides.add(peer);
      }
    }
    formError = null;
  }

  Widget _metadataGroup(String group) {
    final allowed = supported;
    final sources = widget.batch
        ? widget.controller.sessions
              .where(
                (s) =>
                    widget.controller.batchSelection.contains(s.id) &&
                    !_excluded.contains(s.id),
              )
              .toList()
        : [widget.session];
    final images = sources.any((s) => s.inspection.kind.isImage);
    final blocked = _hasCompetingMetadata;
    final available = metadataFields
        .where((f) => f.group == group && allowed.contains(f.key))
        .toList();
    final missing = metadataFields
        .where((f) => f.group == group && !allowed.contains(f.key))
        .map((f) => f.label)
        .toList();
    final busy = widget.controller.busy;
    final colors = AppTheme.of(context);
    return ExpansionTile(
      initiallyExpanded: group == 'Camera',
      title: Text(group),
      children: [
        if (!widget.fillAvailableSpace &&
            (group == 'Dates' || group == 'Video dates'))
          _automaticDates(),
        if (!widget.fillAvailableSpace && group == 'Location')
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: OutlinedButton.icon(
              key: const Key('pickLocationMap'),
              onPressed: busy ? null : _selectLocationOnMap,
              icon: const Icon(Icons.map_outlined, size: 18),
              label: const Text('Select Location on Map'),
            ),
          ),
        if (blocked)
          const Footnote(
            'Another metadata store may hold a second copy. Removal is unavailable for this selection.',
          ),
        for (final field in available)
          Builder(
            builder: (context) {
              final k = field.key;
              final originals = <String?>{};
              var supportedCount = 0;
              for (final source in sources) {
                final capabilities = widget.controller.capabilities!.fieldsFor(
                  source.inspection.kind,
                );
                if (!capabilities.contains(k)) continue;
                supportedCount++;
                originals.add(
                  source.inspection.metadata[k] ??
                      (k == 'lensModel'
                          ? source.inspection.metadata['lens']
                          : null) ??
                      source.details[k],
                );
              }
              final original = originals.length > 1
                  ? 'Varies by file'
                  : originals.firstOrNull ?? 'Not present';
              final shifting =
                  _relativeShift != null &&
                  (sharedDateOffsets.containsKey(k) ||
                      movieDateKeys.contains(k)) &&
                  !explicitOverrides.contains(k) &&
                  originals.any((value) => value != null);
              final mode = DropdownButton<String>(
                key: Key('${k}Mode'),
                value: shifting ? 'shift' : modes[k],
                isExpanded: true,
                items: [
                  if (shifting)
                    const DropdownMenuItem(
                      value: 'shift',
                      enabled: false,
                      child: Text('Shift'),
                    ),
                  const DropdownMenuItem(value: 'keep', child: Text('Keep')),
                  const DropdownMenuItem(value: 'set', child: Text('Set')),
                  DropdownMenuItem(
                    value: 'remove',
                    enabled: !blocked,
                    child: const Text('Remove'),
                  ),
                ],
                onChanged: busy ? null : (value) => _intent(k, mode: value),
              );
              final controls = Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    key: Key('restore-$k'),
                    tooltip: 'Restore original ${field.label}',
                    onPressed: busy ? null : () => _restoreOriginal(k),
                    icon: const Icon(
                      CupertinoIcons.arrow_counterclockwise,
                      size: 18,
                    ),
                  ),
                  Flexible(
                    child: Semantics(
                      label: '${field.label} action',
                      child: mode,
                    ),
                  ),
                ],
              );
              return Padding(
                padding: const EdgeInsets.only(top: 8, bottom: 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    LayoutBuilder(
                      builder: (context, box) {
                        final title = Text(
                          field.label,
                          style: const TextStyle(fontWeight: FontWeight.w500),
                        );
                        final size = MediaQuery.textScalerOf(context).scale(16);
                        if (box.maxWidth < 260 || size > 19) {
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [title, controls],
                          );
                        }
                        return Row(
                          children: [
                            Expanded(child: title),
                            SizedBox(width: 152, child: controls),
                          ],
                        );
                      },
                    ),
                    Text(
                      'Original · ${MetadataField.readable(k, original)}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: colors.muted, fontSize: 13),
                    ),
                    if (supportedCount < sources.length)
                      Footnote(
                        'Applies to $supportedCount of ${sources.length} files.',
                      ),
                    if (modes[k] == 'set') ...[
                      const SizedBox(height: 10),
                      FieldInput(
                        field: field,
                        controlKey: Key(k == 'lensModel' ? 'lens' : k),
                        controller: inputs[k]!,
                        enabled: !busy,
                        image: images,
                        onChanged: () => _intent(k),
                      ),
                    ],
                  ],
                ),
              );
            },
          ),
        if (missing.isNotEmpty)
          Footnote(
            'These fields cannot be written in the selected format · ${missing.join(', ')}.',
          ),
      ],
    );
  }
}
