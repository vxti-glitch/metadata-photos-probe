// Dart · preferences_screen.dart · Flutter · defaults for new edits
import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import 'camera/lens_picker.dart';
import 'camera/profile_browser.dart';
import 'camera_profiles.dart';
import 'editor_controller.dart';
import 'media_models.dart';
import 'settings_destinations.dart';
import 'workspace/delivery.dart';
import 'workspace/filenames.dart';
import 'workspace/naming_screen.dart';
import 'workspace/presets.dart';
import 'workspace/save_screen.dart';

class EditorDefaults extends StatefulWidget {
  const EditorDefaults({super.key, required this.controller});
  final EditorController controller;
  @override
  State<EditorDefaults> createState() => _EditorDefaultsState();
}

class _EditorDefaultsState extends State<EditorDefaults> {
  EditorController get c => widget.controller;
  late Future<List<CameraProfile>> models = loadCameraProfiles();
  bool busy = false;
  bool get disabled => busy || c.busy || !c.ready;
  String? problem;

  Future<void> _camera() async {
    if (disabled) return;
    setState(() {
      busy = true;
      problem = null;
      // The shared loader reuses successful data and retries failed reads.
      models = loadCameraProfiles();
    });
    try {
      final all = c.cameras.all(await models);
      final device = await c.getHostDevice();
      if (!mounted) return;
      final preferred = c.cameras.primary ?? device?['profileId'];
      var profile = all.where((entry) => entry.id == preferred).firstOrNull;
      profile ??= await Navigator.push<CameraProfile>(
        context,
        MaterialPageRoute(
          builder: (_) => ProfileBrowser(controller: c, catalog: all),
        ),
      );
      if (!mounted || profile == null) return;
      final lens =
          profile.cameras.where((e) => e.id == c.cameras.lens).firstOrNull ??
          profile.cameras.first;
      final initial = (profile: profile, camera: lens);
      final picked = await Navigator.push<LensChoice>(
        context,
        MaterialPageRoute(
          builder: (_) => LensPicker(
            controller: c,
            initial: initial,
            matched:
                c.cameras.primary == null &&
                initial.profile.id == device?['profileId'],
            catalog: all,
            choosingDefault: true,
          ),
        ),
      );
      if (!mounted || picked == null) return;
      if (!await c.saveCameras(
        c.cameras.setDefault(picked.profile, picked.camera),
      )) {
        problem = 'Couldn’t save this camera. Try again.';
      }
    } catch (_) {
      problem =
          'Couldn’t open the camera catalog. Tap Default camera to retry.';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _names() async {
    final examples = [
      for (var i = 1; i <= 2; i++)
        MediaSession(
          id: 'example$i',
          displayName: i == 1 ? 'City.jpg' : 'Harbor.mov',
          origin: 'Preview',
          createdAt: DateTime.now(),
          notes: const [],
          inspection: MediaInspection(
            kind: i == 1 ? MediaKind.jpeg : MediaKind.mov,
            byteCount: 0,
            metadata: const {},
            structure: const {},
            notes: const [],
          ),
        ),
    ];
    final result = await Navigator.push<NameOptions>(
      context,
      MaterialPageRoute(
        builder: (_) => NamingScreen(
          controller: c,
          initial: c.preferences.names,
          sources: examples,
          current: const {},
          setDefault: true,
        ),
      ),
    );
    if (result != null && mounted) {
      await c.changePreference('names', result.toMap());
    }
  }

  Future<void> _select<T>({
    required String title,
    required List<(String, String?, T)> items,
    required T current,
    required Future<void> Function(T) save,
  }) async {
    final selected = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * .68,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 2, 18, 12),
                child: Text(title, style: Theme.of(ctx).textTheme.titleLarge),
              ),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: items.length,
                  itemBuilder: (ctx, i) {
                    final (name, detail, value) = items[i];
                    return ListTile(
                      selected: value == current,
                      key: Key('choice_$i'),
                      title: Text(name),
                      subtitle: detail == null ? null : Text(detail),
                      trailing: value == current
                          ? const Icon(Icons.check)
                          : null,
                      onTap: () => Navigator.pop(ctx, i),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || selected == null || disabled) return;
    await save(items[selected].$3);
  }

  Widget option(
    String field,
    String title,
    IconData icon,
    bool value, {
    String? detail,
  }) => SettingsItem(
    key: Key('setting_$field'),
    icon: icon,
    title: title,
    subtitle: detail,
    trailing: Switch.adaptive(
      key: Key('toggle_$field'),
      value: value,
      onChanged: disabled ? null : (v) => c.changePreference(field, v),
    ),
  );

  Widget either(
    String field,
    String title,
    IconData icon,
    bool value,
    String first,
    String second,
  ) => SettingsItem(
    title: title,
    key: Key('setting_$field'),
    subtitle: value ? second : first,
    icon: icon,
    onTap: disabled
        ? null
        : () => _select<bool>(
            title: title,
            items: [(first, null, false), (second, null, true)],
            current: value,
            save: (v) => c.changePreference(field, v),
          ),
  );

  @override
  Widget build(BuildContext context) => SettingsDestination(
    controller: c,
    title: 'Editing & saving',
    localError: problem,
    builder: (ctx) {
      final p = c.preferences;
      final preset = c.defaultPreset;
      final choices = c.presets
          .where((e) => !PresetBundle.includesLocation(e))
          .toList();
      return [
        settingsHeading(ctx, 'NEW EDITS'),
        SettingsGroup(
          children: [
            FutureBuilder<List<CameraProfile>>(
              future: models,
              builder: (ctx, snapshot) {
                final model = c.cameras
                    .all(snapshot.data ?? const [])
                    .where((e) => e.id == c.cameras.primary)
                    .firstOrNull;
                final lens = model?.cameras
                    .where((e) => e.id == c.cameras.lens)
                    .firstOrNull;
                return SettingsItem(
                  key: const Key('defaultCamera'),
                  title: 'Default camera',
                  icon: CupertinoIcons.camera,
                  subtitle: busy
                      ? 'Opening…'
                      : c.cameras.primary == null
                      ? 'Match this phone'
                      : model == null
                      ? 'Choose a model'
                      : '${model.model} · ${lens?.name ?? 'Choose a lens'}',
                  onTap: disabled ? null : _camera,
                );
              },
            ),
            if (c.cameras.primary != null)
              SettingsItem(
                title: 'Match this phone',
                icon: CupertinoIcons.device_phone_portrait,
                key: const Key('useMatchedPhone'),
                onTap: disabled
                    ? null
                    : () => c.saveCameras(c.cameras.setDefault(null, null)),
              ),
            SettingsItem(
              title: 'Default preset',
              icon: CupertinoIcons.bookmark,
              key: const Key('defaultPreset'),
              subtitle: preset?.name ?? 'Randomize automatically',
              onTap: disabled
                  ? null
                  : () => _select<String?>(
                      title: 'Default preset',
                      current: preset?.id,
                      items: [
                        (
                          'Randomize automatically',
                          'Location presets require a separate choice.',
                          null,
                        ),
                        for (final item in choices)
                          (
                            item.name,
                            item.folder.isEmpty ? null : item.folder,
                            item.id,
                          ),
                      ],
                      save: (value) => c.changePreference('preset', value),
                    ),
            ),
            either(
              'randomDates',
              'Date & time',
              CupertinoIcons.calendar,
              p.randomDates,
              'Keep original dates',
              'Randomize',
            ),
            option(
              'useLastRanges',
              'Use last ranges',
              Icons.tune,
              p.useLastRanges,
              detail: 'Reuse randomization settings without saved coordinates.',
            ),
            either(
              'removeLocation',
              'Location',
              CupertinoIcons.location,
              p.removeLocation,
              'Keep original',
              'Remove where supported',
            ),
          ],
        ),
        settingsParagraph(
          ctx,
          'A default preset uses its own camera and dates. Location removal still applies. Changes here leave your open drafts and interrupted batches intact.',
        ),
        settingsHeading(ctx, 'DISPLAY'),
        SettingsGroup(
          children: [
            either(
              'compass',
              'Coordinates',
              Icons.explore_outlined,
              p.compass,
              'Signed decimal degrees',
              'Compass directions',
            ),
            either(
              'imperial',
              'Measurements',
              Icons.straighten,
              p.imperial,
              'Meters',
              'Feet',
            ),
            option(
              'showUnchanged',
              'Show unchanged fields',
              Icons.compare_arrows,
              p.showUnchanged,
              detail: 'Include original values in Review.',
            ),
            option(
              'expandChecks',
              'Show verification details',
              Icons.verified_outlined,
              p.expandChecks,
              detail:
                  'Expand the checks after processing. All checks still run.',
            ),
          ],
        ),
        settingsHeading(ctx, 'SAVE COPIES'),
        SettingsGroup(
          children: [
            SettingsItem(
              key: const Key('defaultDestination'),
              title: 'Preferred destination',
              icon: p.destination.symbol,
              subtitle: p.destination.label,
              onTap: disabled
                  ? null
                  : () => _select<Destination>(
                      title: 'Preferred destination',
                      current: p.destination,
                      items: [
                        for (final d in Destination.values)
                          if (d != Destination.automatic &&
                              (d == Destination.files ||
                                  d == Destination.share ||
                                  c.bridge is DeliveryService))
                            (
                              d.label,
                              d == Destination.photos
                                  ? 'Always asks before adding an item.'
                                  : null,
                              d,
                            ),
                      ],
                      save: (d) => c.changePreference('destination', d.name),
                    ),
            ),
            if (c.bridge is NamedCopies)
              SettingsItem(
                key: const Key('defaultNames'),
                title: 'Filenames',
                subtitle: p.names.style.label,
                icon: Icons.text_fields,
                onTap: disabled ? null : _names,
              ),
            SettingsItem(
              title: 'Also save in Files',
              icon: Icons.folder_copy_outlined,
              subtitle: 'Put fully verified copies in Processed Media on this device.',
              trailing: Switch.adaptive(
                key: const Key('autoFiles'),
                value: c.automaticSave,
                onChanged: disabled ? null : c.setAutomaticSave,
              ),
            ),
            option(
              'reviewFirst',
              'Always review edits',
              Icons.fact_check_outlined,
              p.reviewFirst,
              detail: 'Show changes before processing.',
            ),
            option(
              'confirmSave',
              'Confirm every handoff',
              Icons.ios_share,
              p.confirmSave,
              detail: 'Ask before manual export or sharing. Photos and repeat saves always ask.',
            ),
            option(
              'pauseOnError',
              'Pause batch on error',
              Icons.pause_circle_outline,
              p.pauseOnError,
              detail: 'Keep remaining files waiting when one fails.',
            ),
          ],
        ),
        settingsParagraph(
          ctx,
          'Incomplete checks require review. A failed preservation or requested edit check blocks export.',
        ),
        SettingsGroup(
          children: [
            SettingsItem(
              key: const Key('resetPreferences'),
              title: 'Reset preferences',
              icon: Icons.restart_alt,
              destructive: true,
              onTap: disabled
                  ? null
                  : () => confirmSettingsAction(
                      ctx,
                      c,
                      title: 'Reset preferences?',
                      body: 'Restore automatic phone matching, random dates, original locations, Files saving, system appearance and built-ins. This keeps licenses, presets, personal cameras, saved places, current jobs, history, retention settings and exports.',
                      action: 'Reset preferences',
                      confirmKey: const Key('confirmResetPreferences'),
                      onConfirm: c.resetPreferences,
                    ),
            ),
          ],
        ),
      ];
    },
  );
}
