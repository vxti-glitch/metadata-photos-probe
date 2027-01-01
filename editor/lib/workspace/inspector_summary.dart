// Dart · inspector_summary.dart · Flutter · source and capture summary
part of '../metadata_form.dart';

extension _InspectorSummary on _MetadataFormState {
  Widget _buildMediaInspectorHUD(BuildContext context, MediaSession source) {
    final meta = source.inspection.metadata;
    final make = meta['make'];
    final model = meta['model'];
    final parts = <String>[];
    if (make != null && make != 'Apple') parts.add(make);
    if (model != null) parts.add(model);
    final cameraName = parts.join(' ');
    final lens = meta['lensModel'] ?? meta['lens'];
    final fNumber = meta['fNumber'];
    final shutter = meta['exposureTime'];
    final iso = meta['iso'];
    final focal = meta['focalLength35mm'] ?? meta['focalLength'];
    final data = source.inspection;
    final state = data.location?['state'];
    // Native readers report embedded GPS separately from editable tags.
    bool coordinate(String name, double limit) {
      final parsed = double.tryParse(meta[name] ?? '');
      return parsed != null && parsed.isFinite && parsed.abs() <= limit;
    }

    final complete =
        state == 'present' ||
        state == null &&
            coordinate('latitude', 90) &&
            coordinate('longitude', 180);
    final hasGps =
        complete ||
        state == 'incomplete' ||
        meta.keys.any((k) => Inspection.privacyCategory('', k) == 'Location');
    final locationLabel = complete
        ? 'GPS found'
        : hasGps
        ? 'Location tags'
        : state == 'notFound'
        ? 'No GPS found'
        : 'GPS unknown';
    final width =
        int.tryParse(data.structure['width'] ?? meta['pixelWidth'] ?? '') ?? 0;
    final height =
        int.tryParse(data.structure['height'] ?? meta['pixelHeight'] ?? '') ??
        0;
    final locationColor = hasGps
        ? AppTheme.of(context).accent
        : AppTheme.of(context).muted;
    final dimensions =
        source.details['Dimensions'] ??
        data.structure['resolution'] ??
        (width > 0 && height > 0 ? '${width}×$height' : null);

    return Container(
      key: const Key('mediaInspectorHUD'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppTheme.of(context).surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppTheme.of(context).border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                source.inspection.kind.isImage
                    ? Icons.camera_alt_outlined
                    : Icons.videocam_outlined,
                color: AppTheme.of(context).accent,
                size: 16,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  cameraName.isNotEmpty
                      ? cameraName
                      : 'Original Hardware Unspecified',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.of(context).text,
                  ),
                  maxLines: 6,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          if (lens != null && lens.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              lens,
              style: TextStyle(fontSize: 11, color: AppTheme.of(context).muted),
              maxLines: 5,
              overflow: TextOverflow.ellipsis,
            ),
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              _buildHUDChip(
                label: fNumber != null ? 'ƒ/$fNumber' : 'ƒ/--',
                active: fNumber != null,
              ),
              _buildHUDChip(
                label: shutter != null ? '${shutter}s' : '--s',
                active: shutter != null,
              ),
              _buildHUDChip(
                label: iso != null ? 'ISO $iso' : 'ISO --',
                active: iso != null,
              ),
              _buildHUDChip(
                label: focal != null ? '${focal}mm' : '--mm',
                active: focal != null,
              ),
              if (dimensions != null)
                _buildHUDChip(label: dimensions, active: true),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: hasGps
                      ? AppTheme.of(context).surface
                      : AppTheme.of(context).raised,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: hasGps
                        ? locationColor.withValues(alpha: 0.12)
                        : AppTheme.of(context).border,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      complete
                          ? Icons.location_on
                          : state == 'notFound' && !hasGps
                          ? Icons.location_off_outlined
                          : Icons.location_searching,
                      size: 12,
                      color: locationColor,
                    ),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        locationLabel,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: locationColor,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: OutlinedButton.icon(
              key: const Key('quickPrivacyScrubButton'),
              onPressed: widget.controller.busy
                  ? null
                  : () => _editPrivacy(context),
              icon: const Icon(Icons.shield_outlined, size: 14),
              label: const Text('Quick Scrub', style: TextStyle(fontSize: 11)),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(44, 44),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                side: BorderSide(color: AppTheme.of(context).border),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHUDChip({required String label, required bool active}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: AppTheme.of(context).raised,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: AppTheme.of(context).border),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontFamily: 'monospace',
          fontWeight: FontWeight.w600,
          color: active
              ? AppTheme.of(context).text
              : AppTheme.of(context).muted,
        ),
      ),
    );
  }
}
