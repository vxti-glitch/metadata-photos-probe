// Dart · camera_choices.dart · Flutter · choose a device and lens
part of '../metadata_form.dart';

extension _CameraChoices on _MetadataFormState {
  Future<void> _openModelSearchSheet(
    BuildContext context,
    List<CameraProfile> availableProfiles,
  ) async {
    final selected = await Navigator.push<CameraProfile>(
      context,
      MaterialPageRoute(
        builder: (_) => ProfileBrowser(
          controller: widget.controller,
          catalog: availableProfiles,
          selected: profile,
          protectedLenses: settings.sampling.lenses,
        ),
      ),
    );
    if (selected != null && mounted && !widget.controller.busy) {
      // A second tap on the active model must preserve the lens, locks and
      // draft origin. Only an actual model switch needs a new camera.
      if (selected.id != profile?.id ||
          camera == null ||
          (!widget.fillAvailableSpace && profileBaseline == null)) {
        _updateDraft(() {
          final previous = profile?.id;
          brand = selected.brand;
          _matchUnavailable = false;
          profile = selected;
          _autoMatched = false;
          camera = profile!.cameras.first;
          _appliedFeedback = false;
          _applySelectedProfile(previousProfileId: previous);
        });
      }
      await widget.controller.rememberSelectedProfile(
        brand: selected.brand,
        profileId: selected.id,
        cameraId: camera?.id,
      );
    }
  }

  Future<void> _openBrandPickerSheet(
    BuildContext context,
    List<String> brands, {
    List<CameraProfile>? profiles,
  }) async {
    final selected = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppTheme.of(context).raised,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (ctx) => _BrandPickerSheet(
        brands: brands,
        selectedBrand: brand,
        profiles: profiles,
      ),
    );
    if (selected != null && mounted) {
      _updateDraft(() {
        brand = selected;
        _matchUnavailable = false;
        _autoMatched = false;
        profile = null;
        camera = null;
        profileBaseline = null;
        _appliedFeedback = false;
      });
      widget.controller.rememberSelectedProfile(
        brand: selected,
        profileId: null,
        cameraId: null,
      );
    }
  }

  Future<void> _openCameraPickerSheet(BuildContext context) async {
    final profiles = await catalog;
    if (!mounted || !context.mounted || profile == null || camera == null) {
      return;
    }
    final choice = await Navigator.push<LensChoice>(
      context,
      MaterialPageRoute(
        builder: (_) => LensPicker(
          controller: widget.controller,
          catalog: profiles,
          matched: _autoMatched,
          initial: (profile: profile!, camera: camera!),
          protectedLenses: settings.sampling.lenses,
        ),
      ),
    );
    if (!mounted ||
        widget.controller.busy ||
        choice == null ||
        (choice.profile.id == profile?.id && choice.camera.id == camera?.id)) {
      return;
    }
    _updateDraft(() {
      final previous = profile?.id;
      _autoMatched = _autoMatched && choice.profile.id == previous;
      profile = choice.profile;
      brand = choice.profile.brand;
      camera = choice.camera;
      _appliedFeedback = false;
      _applySelectedProfile(previousProfileId: previous);
    });
    await widget.controller.rememberSelectedProfile(
      brand: brand,
      profileId: profile?.id,
      cameraId: camera?.id,
    );
  }

  Widget _buildSelectorField({
    required Key key,
    required String label,
    required String value,
    required bool enabled,
    required VoidCallback? onTap,
    Widget? trailing,
  }) {
    final isPlaceholder =
        !enabled || value.startsWith('Select') || value.startsWith('Choose');
    return Container(
      constraints: const BoxConstraints(minHeight: 52.0),
      decoration: BoxDecoration(
        color: AppTheme.of(context).surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.of(context).border, width: 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: key,
          onTap: enabled && !widget.controller.busy ? onTap : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        label,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 0.2,
                          color: AppTheme.of(context).muted,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        value,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                          color: enabled
                              ? (isPlaceholder
                                    ? AppTheme.of(context).subtle
                                    : AppTheme.of(context).text)
                              : AppTheme.of(context).subtle,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                trailing ??
                    Icon(
                      Icons.keyboard_arrow_down_rounded,
                      size: 20,
                      color: enabled
                          ? AppTheme.of(context).accent
                          : AppTheme.of(context).subtle,
                    ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
