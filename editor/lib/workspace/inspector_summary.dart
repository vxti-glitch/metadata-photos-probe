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
    final hasGps =
        meta.containsKey('latitude') && meta.containsKey('longitude');
    final dimensions =
        source.details['Dimensions'] ??
        source.inspection.structure['resolution'] ??
        (meta['pixelWidth'] != null && meta['pixelHeight'] != null
            ? '${meta['pixelWidth']}×${meta['pixelHeight']}'
            : null);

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
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              OutlinedButton.icon(
                key: const Key('quickPrivacyScrubButton'),
                onPressed: widget.controller.busy
                    ? null
                    : () => _editPrivacy(context),
                icon: const Icon(Icons.shield_outlined, size: 14),
                label: const Text(
                  'Quick Scrub',
                  style: TextStyle(fontSize: 11),
                ),
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  side: BorderSide(color: AppTheme.of(context).border),
                ),
              ),
            ],
          ),
          if (lens != null && lens.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              lens,
              style: TextStyle(fontSize: 11, color: AppTheme.of(context).muted),
              maxLines: 1,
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
                        ? AppTheme.of(context).success.withValues(alpha: 0.12)
                        : AppTheme.of(context).border,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      hasGps ? Icons.location_on : Icons.location_off_outlined,
                      size: 12,
                      color: hasGps
                          ? AppTheme.of(context).success
                          : AppTheme.of(context).muted,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      hasGps ? 'GPS Tagged' : 'No Geotag',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: hasGps
                            ? AppTheme.of(context).success
                            : AppTheme.of(context).muted,
                      ),
                    ),
                  ],
                ),
              ),
            ],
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
