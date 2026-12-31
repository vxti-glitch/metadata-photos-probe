// Dart · preset_panel.dart · Flutter · saved recipes, defaults and import controls
part of '../metadata_form.dart';

extension _PresetPanel on _MetadataFormState {
  Widget _presets(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      ExpansionTile(
        key: const Key('profileSettingsExpansion'),
        initiallyExpanded: !widget.fillAvailableSpace,
        title: const Text('Camera profile & randomization'),
        subtitle: Text(
          profile == null
              ? 'Choose a researched device profile'
              : '${profile!.model} · ${camera?.name ?? 'Select camera'}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        children: [
          FutureBuilder<List<CameraProfile>>(
            future: catalog,
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return const Text(
                  'Camera catalog unavailable. Manual editing and saved presets remain available.',
                );
              }
              final profiles = snapshot.data;
              if (profiles == null) return const LinearProgressIndicator();
              final brands = profiles.map((p) => p.brand).toSet().toList()
                ..sort();
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          'Device Profile',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: AppTheme.of(context).muted,
                          ),
                        ),
                      ),
                      TextButton.icon(
                        key: const Key('matchDeviceButton'),
                        style: TextButton.styleFrom(
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          foregroundColor: AppTheme.of(context).accent,
                        ),
                        onPressed: widget.controller.busy
                            ? null
                            : () async {
                                final host = await widget.controller
                                    .getHostDevice();
                                if (!mounted) return;
                                if (host != null && host['profileId'] != null) {
                                  final matched = profiles
                                      .where((p) => p.id == host['profileId'])
                                      .firstOrNull;
                                  if (matched != null) {
                                    _updateDraft(() {
                                      brand = matched.brand;
                                      profile = matched;
                                      camera = matched.cameras.firstOrNull;
                                      profileBaseline = null;
                                      _appliedFeedback = false;
                                      if (camera != null) {
                                        _apply(
                                          _profilePatch(widget.session),
                                          fromProfile: true,
                                        );
                                      }
                                    });
                                    widget.controller.rememberSelectedProfile(
                                      brand: matched.brand,
                                      profileId: matched.id,
                                      cameraId: camera?.id,
                                    );
                                  }
                                }
                              },
                        icon: const Icon(Icons.phone_iphone_rounded, size: 15),
                        label: const Text(
                          'Match iPhone',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  _buildSelectorField(
                    key: const Key('profileBrand'),
                    label: 'Brand',
                    value: brand ?? 'Select brand',
                    enabled: true,
                    onTap: () => _openBrandPickerSheet(
                      context,
                      brands,
                      profiles: profiles,
                    ),
                  ),
                  const SizedBox(height: 8),
                  _buildSelectorField(
                    key: ValueKey('model-${brand ?? "none"}'),
                    label: 'Model',
                    value:
                        profile?.model ??
                        (brand == null
                            ? 'Choose a brand first'
                            : 'Select model'),
                    enabled: brand != null,
                    onTap: brand == null
                        ? null
                        : () => _openModelSearchSheet(
                            context,
                            profiles.where((p) => p.brand == brand).toList(),
                          ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (brand != null)
                          IconButton(
                            key: const Key('searchModels'),
                            tooltip: 'Search models',
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(
                              minWidth: 26,
                              minHeight: 26,
                            ),
                            visualDensity: VisualDensity.compact,
                            splashRadius: 16,
                            icon: Icon(
                              Icons.search_rounded,
                              size: 18,
                              color: AppTheme.of(context).accent,
                            ),
                            onPressed: widget.controller.busy
                                ? null
                                : () => _openModelSearchSheet(
                                    context,
                                    profiles
                                        .where((p) => p.brand == brand)
                                        .toList(),
                                  ),
                          ),
                        Icon(
                          Icons.keyboard_arrow_down_rounded,
                          size: 18,
                          color: brand != null
                              ? AppTheme.of(context).accent
                              : AppTheme.of(context).subtle,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  _buildSelectorField(
                    key: ValueKey(
                      'camera-${profile?.id ?? "none"}${camera != null ? "-${camera!.id}" : ""}',
                    ),
                    label: 'Camera',
                    value:
                        camera?.name ??
                        (profile == null
                            ? 'Choose a model first'
                            : 'Select camera'),
                    enabled: profile != null,
                    onTap: profile == null
                        ? null
                        : () => _openCameraPickerSheet(context),
                  ),
                  const SizedBox(height: 8),
                  FilledButton(
                    key: const Key('applyProfile'),
                    style: FilledButton.styleFrom(
                      backgroundColor: _appliedFeedback
                          ? AppTheme.of(context).border
                          : AppTheme.of(context).surface,
                      foregroundColor: _appliedFeedback
                          ? AppTheme.of(context).accent
                          : AppTheme.of(context).text,
                    ),
                    onPressed:
                        profile == null ||
                            camera == null ||
                            widget.controller.busy
                        ? null
                        : () {
                            try {
                              _apply(
                                _profilePatch(widget.session),
                                fromProfile: true,
                              );
                              _appliedTimer?.cancel();
                              _updateDraft(() {
                                _appliedFeedback = true;
                                formError = null;
                              });
                              _appliedTimer = Timer(
                                const Duration(seconds: 2),
                                () {
                                  if (mounted) {
                                    _updateDraft(
                                      () => _appliedFeedback = false,
                                    );
                                  }
                                },
                              );
                            } catch (e) {
                              _appliedTimer?.cancel();
                              final err = e is FormatException
                                  ? e.message
                                  : e.toString();
                              widget.controller.recordError(err);
                              _updateDraft(() {
                                _appliedFeedback = false;
                                formError = err;
                              });
                            }
                          },
                    child: _appliedFeedback
                        ? const Row(
                            mainAxisSize: MainAxisSize.min,
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(Icons.check_circle_rounded, size: 18),
                              SizedBox(width: 8),
                              Text(
                                'Applied',
                                style: TextStyle(fontWeight: FontWeight.w600),
                              ),
                            ],
                          )
                        : Text(
                            widget.fillAvailableSpace
                                ? 'Apply camera profile'
                                : 'Apply & randomize',
                          ),
                  ),
                  if (_appliedFeedback) ...[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: AppTheme.of(context).surface,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: AppTheme.of(context).success
                              .withValues(alpha: 0.12),
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.check_circle_outline_rounded,
                            size: 16,
                            color: AppTheme.of(context).success,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              widget.fillAvailableSpace
                                  ? 'Profile values staged. Review changes before creating a copy.'
                                  : 'Settings applied. Press "Process" below to generate your file.',
                              style: TextStyle(
                                fontSize: 12,
                                color: AppTheme.of(context).success,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  _automaticDates(),
                  TextButton(
                    onPressed: widget.controller.busy
                        ? null
                        : _configureRandomization,
                    child: const Text('Randomization settings'),
                  ),
                  if (camera?.evidence.values.contains('descriptive-label') ??
                      false)
                    Text(
                      'Lens label is descriptive; exact capture wording has not been verified.',
                      style: TextStyle(
                        color: AppTheme.of(context).muted,
                        fontSize: 12,
                      ),
                    ),
                  Text(
                    '${profiles.length} researched models. Unknown hardware fields are cleared rather than invented.',
                    style: TextStyle(
                      color: AppTheme.of(context).muted,
                      fontSize: 12,
                    ),
                  ),
                ],
              );
            },
          ),
        ],
      ),
      const SizedBox(height: 20),
      const Text('Saved presets'),
      const SizedBox(height: 10),
      if (widget.controller.presets.isEmpty)
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: AppTheme.of(context).surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppTheme.of(context).border),
          ),
          child: Center(
            child: Text(
              'No saved presets. Save current edits or import a recipe.',
              style: TextStyle(color: AppTheme.of(context).muted, fontSize: 13),
            ),
          ),
        )
      else
        Container(
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AppTheme.of(context).border),
          ),
          child: Material(
            color: AppTheme.of(context).surface,
            child: Column(
              children: [
                for (var i = 0; i < widget.controller.presets.length; i++) ...[
                  if (i > 0)
                    Divider(
                      height: 1,
                      thickness: 1,
                      color: AppTheme.of(context).border,
                      indent: 52,
                    ),
                  ListTile(
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 2,
                    ),
                    leading: Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        color: widget.controller.presets[i].recipe == null
                            ? AppTheme.of(context).border
                            : AppTheme.of(context).accent
                                  .withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Icon(
                        widget.controller.presets[i].recipe == null
                            ? Icons.tune_rounded
                            : Icons.auto_awesome_rounded,
                        size: 16,
                        color: widget.controller.presets[i].recipe == null
                            ? AppTheme.of(context).muted
                            : AppTheme.of(context).accent,
                      ),
                    ),
                    title: Text(
                      widget.controller.presets[i].name,
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                      ),
                    ),
                    subtitle: Text(
                      widget.controller.presets[i].recipe == null
                          ? 'Fixed metadata values'
                          : 'Camera & randomization recipe',
                      style: TextStyle(
                        fontSize: 12,
                        color: AppTheme.of(context).muted,
                      ),
                    ),
                    onTap: widget.controller.busy
                        ? null
                        : () => _loadPreset(widget.controller.presets[i]),
                    trailing: PopupMenuButton<String>(
                      onSelected: (v) {
                        if (v == 'export') {
                          widget.controller.exportPreset(
                            widget.controller.presets[i],
                          );
                        } else {
                          final preset = widget.controller.presets[i];
                          confirmSettingsAction(
                            context,
                            widget.controller,
                            title: 'Delete Preset?',
                            body: 'Remove this preset from this phone?',
                            action: 'Delete preset',
                            onConfirm: () =>
                                widget.controller.deletePreset(preset),
                          );
                        }
                      },
                      itemBuilder: (_) => [
                        const PopupMenuItem(
                          value: 'export',
                          child: Text('Export preset'),
                        ),
                        const PopupMenuItem(
                          value: 'delete',
                          child: Text('Delete preset'),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      const SizedBox(height: 8),
      ExpansionTile(
        key: const Key('advancedPresetActions'),
        initiallyExpanded: !widget.fillAvailableSpace,
        title: const Text('Advanced preset tools'),
        subtitle: const Text('Save edits or import a preset recipe'),
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: widget.controller.busy ? null : _savePreset,
                icon: const Icon(Icons.bookmark_add_outlined, size: 16),
                label: const Text('Save current edits'),
              ),
              OutlinedButton.icon(
                onPressed: widget.controller.busy
                    ? null
                    : widget.controller.importPreset,
                icon: const Icon(Icons.file_download_outlined, size: 16),
                label: const Text('Import preset'),
              ),
            ],
          ),
        ],
      ),
    ],
  );
}
