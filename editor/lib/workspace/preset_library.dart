// Dart · preset_library.dart · Flutter · portable, previewable workflows
import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import 'acquisition.dart';
import 'filenames.dart';
import 'import_feedback.dart';
import '../camera_profiles.dart';
import '../components/controls.dart';
import '../editor_controller.dart';
import '../settings_destinations.dart'
    show
        SettingsDestination,
        SettingsGroup,
        SettingsItem,
        confirmSettingsAction;
import 'documents.dart';
import 'inspection.dart';
import 'presets.dart';

class PresetChoice {
  const PresetChoice.saved(SavedPreset saved) : preset = saved, workflow = null;
  const PresetChoice.builtIn(Workflow builtIn)
    : workflow = builtIn,
      preset = null;
  final SavedPreset? preset;
  final Workflow? workflow;
}

String fieldName(String k) => Inspection.fieldIndex[k]?.label ?? k;

class PresetPreview extends StatelessWidget {
  const PresetPreview({super.key, required this.item});
  final SavedPreset item;
  @override
  Widget build(BuildContext context) {
    final recipe = item.recipe;
    final fixed = recipe?.overrides;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (PresetBundle.includesLocation(item))
          const Footnote(
            'Includes a location. Check coordinates before using or sharing this preset.',
          ),
        if (recipe != null) ...[
          const SectionLabel('Camera recipe'),
          Text('${recipe.profileId} · ${recipe.cameraId}'),
          Footnote(
            '${recipe.settings.randomizeDates ? "Generates new dates. " : ""}${recipe.settings.randomizeExposure ? "Generates exposure. " : ""}Review the new draft before processing.',
          ),
          if (recipe.keepFields.isNotEmpty)
            Footnote(
              'Keep original · ${recipe.keepFields.map(fieldName).join(', ')}',
            ),
          if (recipe.settings.latitude != null)
            Footnote(
              '${recipe.settings.latitude}, ${recipe.settings.longitude} · ${recipe.settings.locationRadiusMeters} m',
            ),
        ],
        if (fixed != null) ...[
          const SectionLabel('Fixed edits'),
          for (final e in fixed.values.entries)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(fieldName(e.key)),
              subtitle: Text(e.value.toString()),
            ),
          if (fixed.removals.isNotEmpty)
            Text('Remove · ${fixed.removals.map(fieldName).join(', ')}'),
        ],
        SectionLabel(recipe == null ? 'Changes' : 'Saved example'),
        for (final e in item.patch.values.entries)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(fieldName(e.key)),
            subtitle: Text(e.value.toString()),
          ),
        if (item.patch.removals.isNotEmpty)
          Text('Remove · ${item.patch.removals.map(fieldName).join(', ')}'),
      ],
    );
  }
}

Future<String?> presetPrompt(
  BuildContext context,
  String title,
  String label, {
  String initial = '',
  bool optional = false,
  String? Function(String)? validate,
}) async {
  var value = initial;
  return showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, update) {
        final issue = optional && value.trim().isEmpty
            ? null
            : validatePresetName(value) ?? validate?.call(value);
        return AlertDialog(
          scrollable: true,
          title: Text(title),
          content: TextFormField(
            key: const Key('presetPrompt'),
            autofocus: true,
            initialValue: initial,
            onChanged: (s) => update(() => value = s),
            decoration: InputDecoration(
              labelText: label,
              errorText: value.isEmpty ? null : issue,
              errorMaxLines: 4,
              helperMaxLines: 3,
              helperText: optional ? 'Leave empty to remove the folder' : null,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            TextButton(
              key: const Key('confirmPresetName'),
              onPressed: issue == null
                  ? () => Navigator.pop(ctx, value.trim())
                  : null,
              child: const Text('Save'),
            ),
          ],
        );
      },
    ),
  );
}

Future<bool> confirmPresetFile(
  BuildContext context,
  List<SavedPreset> items,
  String action, {
  String? detail,
}) async {
  return await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 20,
            vertical: 20,
          ),
          contentPadding: const EdgeInsets.fromLTRB(24, 20, 24, 12),
          content: SizedBox(
            width: 400,
            child: ListView(
              shrinkWrap: true,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    items.length == 1
                        ? items.first.name
                        : '${items.length} presets',
                    style: items.length == 1 && items.first.name.length > 32
                        ? Theme.of(ctx).textTheme.titleMedium
                        : Theme.of(ctx).textTheme.titleLarge,
                  ),
                ),
                const SizedBox(height: 12),
                if (detail != null) Footnote(detail),
                if (items.length == 1)
                  PresetPreview(item: items.single)
                else
                  for (final p in items)
                    ExpansionTile(
                      title: Text(p.name),
                      subtitle: PresetBundle.includesLocation(p)
                          ? const Text('Includes a location')
                          : null,
                      children: [PresetPreview(item: p)],
                    ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            TextButton(
              key: const Key('acceptPresetFile'),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(action),
            ),
          ],
        ),
      ) ??
      false;
}

Future<void> importPresetFile(
  BuildContext context,
  EditorController controller, {
  int? replaceDamaged,
}) async {
  final items = await controller.readPresetFile();
  if (items.isEmpty || !context.mounted) return;
  if (replaceDamaged != null && items.length != 1) {
    controller.showPresetIssue(
      'Choose a single saved preset to recover this item.',
    );
    return;
  }
  final accepted = await confirmPresetFile(
    context,
    items,
    replaceDamaged == null ? 'Import' : 'Recover',
    detail: replaceDamaged == null
        ? 'Existing presets stay intact. Imports with matching names get a new name.'
        : 'Replace only this damaged record with your chosen copy.',
  );
  if (!accepted || !context.mounted) return;
  if (replaceDamaged == null) {
    await controller.addPresets(items);
  } else {
    await controller.resolvePreset(replaceDamaged, items.single);
  }
}

class PresetLibrary extends StatefulWidget {
  const PresetLibrary({
    super.key,
    required this.controller,
    this.picking = false,
    this.onOpenEditor,
  });
  final EditorController controller;
  final bool picking;
  final VoidCallback? onOpenEditor;
  @override
  State<PresetLibrary> createState() => _PresetLibraryState();
}

class _PresetLibraryState extends State<PresetLibrary> {
  EditorController get c => widget.controller;
  bool get enabled => c.ready && !c.busy;
  final search = TextEditingController();
  Key? _listing;

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  String? folder;
  bool favorites = false;
  PresetChoice? get waitingChoice {
    if (widget.picking || widget.onOpenEditor == null || c.selected != null) {
      return null;
    }
    final intent = c.pendingImport?.intent;
    if (intent?.preset case final id?) {
      final current = c.presets.where((item) => item.id == id).firstOrNull;
      if (current != null) return PresetChoice.saved(current);
    }
    if (intent?.workflow case final name?) {
      final flow = Workflow.values.where((w) => w.name == name).firstOrNull;
      if (flow != null && !c.disabledWorkflows.contains(name)) {
        return PresetChoice.builtIn(flow);
      }
    }
    return null;
  }

  Future<void> apply(PresetChoice choice) async {
    if (!mounted || !enabled) return;
    if (widget.picking) {
      Navigator.pop(context, choice);
      return;
    }
    if (c.selected == null) {
      final photos = await showModalBottomSheet<bool>(
        context: context,
        showDragHandle: true,
        useSafeArea: true,
        builder: (ctx) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
            child: InsetGroup(
              children: [
                ActionRow(
                  icon: CupertinoIcons.photo,
                  title: 'Choose from Photos',
                  onTap: () => Navigator.pop(ctx, true),
                ),
                ActionRow(
                  icon: CupertinoIcons.folder,
                  title: 'Browse Files',
                  onTap: () => Navigator.pop(ctx, false),
                ),
              ],
            ),
          ),
        ),
      );
      if (!mounted || photos == null || !enabled) return;
      final previous = c.pendingImport;
      await c.importSelection(
        photos ? ImportSource.original : ImportSource.files,
        intent: choice.preset == null
            ? ImportIntent.builtIn(choice.workflow!.name)
            : ImportIntent.saved(choice.preset!.id),
      );
      // A partial selection adds an action at the top. A fresh list starts
      // there even when the workflow was below the fold or motion is off.
      if (mounted && c.pendingImport != previous && waitingChoice != null) {
        setState(() => _listing = UniqueKey());
      }
      if (!mounted ||
          c.selected == null ||
          !enabled ||
          c.pendingImport != null) {
        return;
      }
    }
    if (c.selected?.processing != null || c.hasWorkToResume) {
      c.showPresetIssue(
        'Finish the current work or start a new edit before applying a preset.',
      );
      return;
    }
    c.stagePreset(preset: choice.preset, workflow: choice.workflow);
    if (!mounted) return;
    Navigator.pop(context);
    widget.onOpenEditor?.call();
  }

  Future<void> preview(SavedPreset p) async {
    final choose = await showModalBottomSheet<bool>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: FractionallySizedBox(
          heightFactor: .85,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: ListView(
                    children: [
                      Text(
                        p.name,
                        style: Theme.of(ctx).textTheme.headlineSmall,
                      ),
                      if (p.folder.isNotEmpty) Footnote(p.folder),
                      PresetPreview(item: p),
                    ],
                  ),
                ),
                if (widget.picking || widget.onOpenEditor != null)
                  MainAction(
                    key: const Key('usePreset'),
                    label: c.selected == null
                        ? 'Choose files'
                        : 'Apply to draft',
                    onPressed: () => Navigator.pop(ctx, true),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    if (mounted && choose == true) await apply(PresetChoice.saved(p));
  }

  Future<void> send(List<SavedPreset> items, bool share) async {
    final agreed = await confirmPresetFile(
      context,
      items,
      share ? 'Share' : 'Export',
      detail: 'The preset file contains your edit values and names. Original photos and videos stay here.',
    );
    if (mounted && agreed) await c.sendPresets(items, share: share);
  }

  Future<void> combine(SavedPreset p) async {
    final options = c.presets.where((e) => e.id != p.id).toList();
    final other = await showModalBottomSheet<SavedPreset>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.all(16),
          children: [
            Text(
              'Combine with ${p.name}',
              style: Theme.of(ctx).textTheme.titleLarge,
            ),
            const Footnote(
              'Combine separate fields into a new preset. Originals stay unchanged.',
            ),
            for (final item in options)
              ListTile(
                title: Text(item.name),
                onTap: () => Navigator.pop(ctx, item),
              ),
          ],
        ),
      ),
    );
    if (other == null || !mounted) return;
    final name = await presetPrompt(context, 'Combine presets', 'New name');
    if (!mounted || name == null) return;
    final next = PresetBundle.merge(p, other, name);
    if (await confirmPresetFile(context, [next], 'Save') && mounted) {
      await c.addPresets([next]);
    }
  }

  Future<void> handle(SavedPreset item, String action) async {
    if (!enabled) return;
    try {
      switch (action) {
        case 'preview':
          await preview(item);
        case 'favorite':
          await c.changePreset(item.revised(favorite: !item.favorite));
        case 'rename':
          final name = await presetPrompt(
            context,
            'Rename preset',
            'Name',
            initial: item.name,
            validate: (value) => c.renameIssue(item.id, value),
          );
          if (name != null && mounted) {
            await c.changePreset(item.revised(name: name));
          }
        case 'folder':
          final name = await presetPrompt(
            context,
            'Move to folder',
            'Folder name',
            initial: item.folder,
            optional: true,
          );
          if (name != null && mounted) {
            await c.changePreset(item.revised(folder: name));
          }
        case 'copy':
          await c.addPresets([item.revised(favorite: false)]);
        case 'combine':
          await combine(item);
        case 'up':
          await c.movePreset(item.id, -1);
        case 'down':
          await c.movePreset(item.id, 1);
        case 'export':
          if (c.bridge is DocumentExchange) {
            await send([item], false);
          } else {
            await c.exportPreset(item);
          }
        case 'share':
          await send([item], true);
        case 'delete':
          await confirmSettingsAction(
            context,
            c,
            title: 'Delete Preset?',
            body: 'Remove this saved preset. Your media and exported preset files stay unchanged.',
            action: 'Delete preset',
            onConfirm: () => c.deletePreset(item),
          );
      }
    } on FormatException catch (e) {
      if (mounted) c.showPresetIssue(e.message);
    }
  }

  Widget presetRow(SavedPreset item) {
    final index = c.presets.indexOf(item);
    final fields = item.patch.values.length + item.patch.removals.length;
    final detail = [
      if (item.folder.isNotEmpty) item.folder,
      if (item.recipe != null)
        'Camera recipe'
      else
        '$fields ${fields == 1 ? "field" : "fields"}',
      if (PresetBundle.includesLocation(item)) 'Location',
    ];
    return SettingsItem(
      key: Key('settingsPreset_${item.id}'),
      title: item.name,
      subtitle: detail.join(' · '),
      icon: item.favorite ? CupertinoIcons.star_fill : null,
      onTap: enabled ? () => preview(item) : null,
      trailing: PopupMenuButton<String>(
        key: Key('settingsPresetMenu_${item.id}'),
        tooltip: 'Preset actions',
        enabled: enabled,
        onSelected: (a) => handle(item, a),
        itemBuilder: (_) => [
          PopupMenuItem(
            value: 'favorite',
            child: Text(item.favorite ? 'Remove favorite' : 'Favorite'),
          ),
          const PopupMenuItem(value: 'rename', child: Text('Rename')),
          const PopupMenuItem(value: 'folder', child: Text('Move to folder')),
          const PopupMenuItem(value: 'copy', child: Text('Duplicate')),
          const PopupMenuItem(value: 'export', child: Text('Export to Files')),
          if (c.bridge is DocumentSharing)
            const PopupMenuItem(value: 'share', child: Text('Share')),
          if (c.presets.length > 1)
            const PopupMenuItem(value: 'combine', child: Text('Combine with…')),
          if (index > 0)
            const PopupMenuItem(value: 'up', child: Text('Move up')),
          if (index < c.presets.length - 1)
            const PopupMenuItem(value: 'down', child: Text('Move down')),
          PopupMenuItem(
            value: 'delete',
            child: Text(
              'Delete preset',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        ],
        icon: const Icon(CupertinoIcons.ellipsis_circle),
      ),
    );
  }

  Future<void> recover(int i, SavedPreset item) async {
    final accepted = await confirmPresetFile(
      context,
      [item],
      'Repair',
      detail: 'Recover only the valid edits below. The damaged recipe and any unrecognized settings will be discarded.',
    );
    if (accepted && mounted) await c.resolvePreset(i, item);
  }

  Widget damaged(int index) {
    final repair = c.repairPreview(index);
    return SettingsGroup(
      children: [
        ExpansionTile(
          key: Key('damagedPreset_$index'),
          title: Text('Damaged preset ${index + 1}'),
          subtitle: const Text('Other presets still work.'),
          children: [
            if (repair != null)
              SettingsItem(
                key: Key('repairPreset_$index'),
                title: 'Review recoverable edits',
                icon: CupertinoIcons.bandage,
                onTap: enabled ? () => recover(index, repair) : null,
              ),
            SettingsItem(
              title: 'Recover from a file',
              icon: CupertinoIcons.folder,
              onTap: enabled
                  ? () => importPresetFile(context, c, replaceDamaged: index)
                  : null,
            ),
            SettingsItem(
              title: 'Remove damaged preset',
              destructive: true,
              icon: CupertinoIcons.trash,
              onTap: enabled
                  ? () => confirmSettingsAction(
                      context,
                      c,
                      title: 'Remove damaged preset?',
                      body: 'Only this damaged record will be removed. Other presets and media stay unchanged.',
                      action: 'Remove',
                      onConfirm: () => c.resolvePreset(index, null),
                    )
                  : null,
            ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => SettingsDestination(
    title: 'Saved presets',
    controller: c,
    listKey: _listing,
    builder: (ctx) {
      final folders =
          c.presets
              .map((e) => e.folder)
              .where((e) => e.isNotEmpty)
              .toSet()
              .toList()
            ..sort();
      final current = folders.contains(folder) ? folder : null;
      bool matches(String s) =>
          s.toLowerCase().contains(search.text.toLowerCase().trim());
      final visible = c.presets
          .where(
            (p) =>
                (!favorites || p.favorite) &&
                (current == null || current == p.folder) &&
                (matches(p.name) ||
                    matches(p.folder) ||
                    p.patch.values.keys.any((k) => matches(fieldName(k)))),
          )
          .toList();
      final builtins = Workflow.values
          .where(
            (w) =>
                !c.disabledWorkflows.contains(w.name) &&
                matches('${w.title} ${w.hint}') &&
                (w != Workflow.rename || c.bridge is NamedCopies) &&
                (w != Workflow.inspect || c.bridge is DocumentExchange),
          )
          .toList();
      return [
        if (waitingChoice case final choice?)
          ImportFeedback(
            controller: c,
            actionLabel: choice.preset?.name ?? choice.workflow!.title,
            onOpened: () => apply(choice),
          ),
        if (c.damagedPresets > 0)
          for (var i = 0; i < c.damagedPresets; i++) damaged(i),
        TextField(
          key: const Key('presetSearch'),
          controller: search,
          onChanged: (_) => setState(() {}),
          textInputAction: TextInputAction.search,
          decoration: const InputDecoration(
            hintText: 'Search presets and workflows',
            prefixIcon: Icon(CupertinoIcons.search),
          ),
        ),
        if (c.presets.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  FilterChip(
                    label: const Text('Favorites'),
                    selected: favorites,
                    onSelected: (v) => setState(() => favorites = v),
                  ),
                  for (final f in folders)
                    Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: FilterChip(
                        label: Text(f),
                        selected: current == f,
                        onSelected: (v) =>
                            setState(() => folder = v ? f : null),
                      ),
                    ),
                ],
              ),
            ),
          ),
        const SizedBox(height: 14),
        SettingsGroup(
          children: [
            SettingsItem(
              key: const Key('importPresetFromSettings'),
              title: 'Import preset',
              icon: CupertinoIcons.square_arrow_down,
              onTap: enabled ? () => importPresetFile(ctx, c) : null,
            ),
            if (c.presets.length > 1 && c.bridge is DocumentExchange)
              SettingsItem(
                title: 'Export all presets',
                icon: CupertinoIcons.tray_arrow_up,
                onTap: enabled ? () => send(c.presets, false) : null,
              ),
          ],
        ),
        if (c.presets.isEmpty)
          const SettingsGroup(
            children: [
              SettingsItem(
                title: 'No saved presets',
                subtitle: 'Save your edits under Manual editing or import a preset file.',
              ),
            ],
          )
        else if (visible.isEmpty)
          const SettingsGroup(
            children: [
              SettingsItem(
                title: 'No matching presets',
                subtitle: 'Try a different name or clear a filter.',
              ),
            ],
          )
        else if (visible.length <= 12)
          SettingsGroup(children: visible.map(presetRow).toList())
        else
          for (var i = 0; i < visible.length; i += 12)
            SettingsGroup(
              children: visible.skip(i).take(12).map(presetRow).toList(),
            ),
        if (!widget.picking)
          SettingsGroup(
            children: [
              SettingsItem(
                key: const Key('resetPresetsButton'),
                title: 'Reset saved presets',
                icon: CupertinoIcons.arrow_counterclockwise,
                destructive: true,
                onTap: !enabled
                    ? null
                    : () => confirmSettingsAction(
                        ctx,
                        c,
                        title: 'Reset Saved Presets?',
                        body: 'Remove your saved presets and remembered camera choice. Your media and exported preset files remain unchanged.',
                        action: 'Reset presets',
                        confirmKey: const Key('confirmResetPresetsButton'),
                        onConfirm: c.resetPresets,
                      ),
              ),
            ],
          ),
        if (!favorites &&
            current == null &&
            builtins.isNotEmpty &&
            (widget.picking || widget.onOpenEditor != null)) ...[
          const SectionLabel('Built-in workflows'),
          SettingsGroup(
            children: [
              for (final w in builtins)
                SettingsItem(
                  key: Key('workflow_${w.name}'),
                  title: w.title,
                  subtitle: w.hint,
                  onTap: enabled ? () => apply(PresetChoice.builtIn(w)) : null,
                  trailing: widget.picking
                      ? null
                      : IconButton(
                          tooltip: 'Hide ${w.title}',
                          icon: const Icon(CupertinoIcons.minus_circle),
                          onPressed: enabled
                              ? () => c.workflows({
                                  ...c.disabledWorkflows,
                                  w.name,
                                })
                              : null,
                        ),
                ),
            ],
          ),
        ],
        if (c.disabledWorkflows.isNotEmpty)
          SettingsGroup(
            children: [
              SettingsItem(
                title: 'Restore built-in workflows',
                icon: CupertinoIcons.refresh,
                onTap: enabled ? () => c.workflows({}) : null,
              ),
            ],
          ),
      ];
    },
  );
}
