// Dart · preferences_actions.dart · Flutter · transactional preference updates
part of '../editor_controller.dart';

extension PreferenceActions on EditorController {
  SavedPreset? get defaultPreset => presets
      .where(
        (p) => p.id == preferences.preset && !PresetBundle.includesLocation(p),
      )
      .firstOrNull;

  Future<void> changePreference(String field, Object? value) =>
      _run(EditorOperation.preferences, (_) async {
        final prior = preferences;
        final updated = prior.changing(field, value);
        if (field == 'preset' &&
            value != null &&
            !presets.any(
              (p) =>
                  p.id == updated.preset && !PresetBundle.includesLocation(p),
            )) {
          throw const FormatException(
            'Choose a preset without saved coordinates.',
          );
        }
        preferences = updated;
        try {
          await _persist();
        } catch (_) {
          preferences = prior;
          rethrow;
        }
        if (field == 'haptics') _feedback();
      });

  void _feedback() {
    if (_disposed || !preferences.haptics) return;
    unawaited(
      HapticFeedback.selectionClick().catchError((Object _) {
        /* Optional hardware feedback. */
      }),
    );
  }

  Future<void> resetPreferences() => _run(EditorOperation.preferences, (
    _,
  ) async {
    final prior = (
      options: preferences,
      appearance: appearance,
      automatic: automaticSave,
      updates: checkForUpdates,
      cameras: cameras,
      brand: selectedBrand,
      profile: selectedProfileId,
      camera: selectedCameraId,
      last: lastGeneration,
      workflows: disabledWorkflows,
      lastCheck: _lastUpdateCheck,
      dismissed: _dismissedUpdate,
    );
    // Discard any in-flight response that predates this reset.
    _updateRequest = null;
    preferences = const EditorPreferences();
    appearance = 'system';
    automaticSave = true;
    checkForUpdates = false;
    _lastUpdateCheck = null;
    _dismissedUpdate = null;
    cameras = cameras.setDefault(null, null);
    selectedBrand = null;
    selectedProfileId = null;
    selectedCameraId = null;
    lastGeneration = null;
    disabledWorkflows = {};
    // Retention also controls whether history is recorded. Keep that choice.
    try {
      await _persist();
    } catch (_) {
      preferences = prior.options;
      appearance = prior.appearance;
      automaticSave = prior.automatic;
      checkForUpdates = prior.updates;
      _lastUpdateCheck = prior.lastCheck;
      _dismissedUpdate = prior.dismissed;
      cameras = prior.cameras;
      selectedBrand = prior.brand;
      selectedProfileId = prior.profile;
      selectedCameraId = prior.camera;
      lastGeneration = prior.last;
      disabledWorkflows = prior.workflows;
      rethrow;
    }
    release = null;
    notice = 'Preferences reset. Your projects and presets are unchanged.';
  });
}
