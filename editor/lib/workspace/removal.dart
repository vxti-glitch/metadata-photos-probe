// Dart · removal.dart · Flutter · removable fields and retained metadata
import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../app_theme.dart';
import '../components/controls.dart';
import '../media_models.dart';
import '../metadata_patch.dart';
import 'documents.dart';
import 'generation.dart';
import 'inspection.dart';
import 'inspector_screen.dart';

class RemovalPlan {
  RemovalPlan(this.fields, {required this.onlyRemove});
  final Set<String> fields;
  final bool onlyRemove;
}

class RemovalInventory {
  RemovalInventory(List<MediaSession> sources, MediaCapabilities capabilities) {
    for (final source in sources) {
      final supported = capabilities.fieldsFor(source.inspection.kind);
      final inspection = Inspection(source, supported);
      if (inspection.competing) conflicting++;
      if (inspection.timedLocation) timed++;
      for (final key in supported) {
        if (!Inspection.fieldIndex.containsKey(key)) continue;
        files[key] = (files[key] ?? 0) + 1;
        if (inspection.canonicalValues.containsKey(key)) {
          found[key] = (found[key] ?? 0) + 1;
        }
      }
    }
    for (final field in metadataFields) {
      if (!files.containsKey(field.key)) continue;
      final category = switch (field.group) {
        'Exposure' => 'Exposure and optics',
        'Dates' || 'Video dates' => 'Dates and time zones',
        'Description' => 'Descriptions and credits',
        'Camera' => 'Camera and software',
        _ => field.group,
      };
      groups.putIfAbsent(category, () => <String>{}).add(field.key);
      if (conflicting == 0 &&
          (timed == 0 || !linkedLocationFields.contains(field.key))) {
        allowed.add(field.key);
      }
    }
    if (!allowed.containsAll({'latitude', 'longitude'})) {
      allowed.removeAll({'latitude', 'longitude'});
    }
  }
  final Map<String, Set<String>> groups = {};
  final Map<String, int> files = {}, found = {};
  final Set<String> allowed = {};
  int conflicting = 0, timed = 0;

  // GPS is one tuple in ISO 6709. Date header aliases describe the same bytes.
  Set<String> tied(String key) {
    for (final group in [
      linkedLocationFields,
      {'createDate', 'movieCreateDate'},
      {'modifyDate', 'movieModifyDate'},
    ]) {
      if (group.contains(key)) return group.intersection(allowed);
    }
    return allowed.contains(key) ? {key} : {};
  }

  Set<String> select(Iterable<String> fields) => {
    for (final k in fields.where(allowed.contains)) ...tied(k),
  };
}

class RemovalScreen extends StatefulWidget {
  const RemovalScreen({
    super.key,
    required this.sources,
    required this.capabilities,
    required this.current,
    this.documents,
    this.initialOnly = false,
    this.hasExceptions = false,
  });
  final List<MediaSession> sources;
  final MediaCapabilities capabilities;
  final Set<String> current;
  final DocumentExchange? documents;
  final bool initialOnly, hasExceptions;
  @override
  State<RemovalScreen> createState() => _RemovalScreenState();
}

class _RemovalScreenState extends State<RemovalScreen> {
  late final data = RemovalInventory(widget.sources, widget.capabilities);
  late final selected = data.select(widget.current);
  late bool only = widget.initialOnly;

  void choose(Set<String> keys, bool value) {
    setState(() {
      if (value) {
        selected.addAll(keys);
      } else {
        selected.removeAll(keys);
      }
    });
  }

  Widget group(String name, Set<String> fields) {
    final allowed = data.select(fields);
    final count = allowed.where(selected.contains).length;
    final present = fields.where(data.found.containsKey).length;
    final flag = count == 0
        ? false
        : count == allowed.length
        ? true
        : null;
    final on = allowed.isNotEmpty;
    return ExpansionTile(
      shape: const Border(),
      tilePadding: const EdgeInsets.fromLTRB(6, 4, 14, 4),
      leading: Checkbox.adaptive(
        key: Key('category-$name'),
        semanticLabel: 'Remove $name',
        tristate: true,
        value: flag,
        onChanged: on ? (_) => choose(allowed, flag != true) : null,
      ),
      title: Text(
        name,
        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w500),
      ),
      subtitle: Text(
        on
            ? '$count of ${allowed.length} selected · $present detected'
            : 'Removal unavailable',
      ),
      children: [
        if (name == 'Location')
          const Footnote(
            'Coordinates, altitude and direction are removed together to avoid an incomplete location.',
          ),
        if (name == 'Dates and time zones')
          const Footnote(
            'Embedded dates can change. The system manages file and library dates separately.',
          ),
        for (final key in fields)
          CheckboxListTile.adaptive(
            key: Key('remove-$key'),
            value: selected.contains(key),
            title: Text(Inspection.fieldIndex[key]!.label),
            subtitle: Text(
              [
                data.found.containsKey(key)
                    ? (widget.sources.length == 1
                          ? 'Detected'
                          : 'Found in ${data.found[key]} files')
                    : 'Remove if present',
                if (data.files[key] != widget.sources.length)
                  'Supported in ${data.files[key]} of ${widget.sources.length}',
              ].join(' · '),
            ),
            onChanged: !allowed.contains(key)
                ? null
                : (v) => choose(data.tied(key), v == true),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppTheme.of(context);
    final all =
        data.allowed.isNotEmpty && data.allowed.length == selected.length;
    final enabled =
        data.allowed.isNotEmpty &&
        (selected.isNotEmpty || widget.current.isNotEmpty);
    return Scaffold(
      appBar: AppBar(title: const Text('Privacy')),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 20),
                children: [
                  InsetGroup(
                    children: [
                      ActionRow(
                        key: const Key('checkOriginalTags'),
                        icon: CupertinoIcons.eye,
                        title: 'Inspect originals',
                        detail: 'See details that could identify you',
                        onTap: () => Navigator.push<void>(
                          context,
                          MaterialPageRoute(
                            builder: (_) => InspectorScreen(
                              sources: widget.sources,
                              capabilities: widget.capabilities,
                              allowed: const {},
                              documents: widget.documents,
                              canApply: false,
                              startPrivacy: true,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (data.conflicting > 0)
                    const Footnote(
                      'Multiple metadata stores could keep a second copy. Removal is unavailable for this selection. Check each original or select a different file.',
                    ),
                  if (data.timed > 0)
                    const Footnote(
                      'A timed track may contain location. Removing a single pin cannot clear that track.',
                    ),
                  const SectionLabel('Choose what to remove'),
                  InsetGroup(
                    inset: 15,
                    children: [
                      ListTile(
                        key: const Key('allRemovable'),
                        enabled: data.allowed.isNotEmpty,
                        title: Text(
                          all ? 'Deselect all' : 'Select all supported fields',
                          style: TextStyle(
                            color: data.allowed.isEmpty
                                ? colors.muted
                                : colors.accent,
                          ),
                        ),
                        onTap: data.allowed.isEmpty
                            ? null
                            : () => choose(data.allowed, !all),
                      ),
                      for (final e in data.groups.entries)
                        group(e.key, e.value),
                    ],
                  ),
                  const Footnote(
                    'A field can be missing from the preview. Selected fields are checked again when the copy is created.',
                  ),
                  if (data.allowed.isNotEmpty) ...[
                    const SectionLabel('Other edits'),
                    InsetGroup(
                      children: [
                        SwitchListTile.adaptive(
                          key: const Key('removalOnly'),
                          title: const Text('Remove only'),
                          value: only,
                          subtitle: Text(
                            only
                                ? 'Replace all draft changes with these removals. Keep the reserved filenames.'
                                : 'Keep compatible edits and remove the selected fields.',
                          ),
                          onChanged: (v) => setState(() => only = v),
                        ),
                      ],
                    ),
                    if (widget.hasExceptions)
                      const Footnote(
                        'These removals take priority over changes for individual files. Undo restores the previous draft.',
                      ),
                  ],
                  const SectionLabel('What may remain'),
                  const Footnote(
                    'Rendering needs dimensions, orientation, color and playback data. Private tags, extra images, thumbnails, visible content and unsupported fields may still identify you. Check Compare copies before sharing.',
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: MainAction(
                key: const Key('applyPrivacyScrub'),
                label: selected.isEmpty
                    ? 'Clear removals'
                    : 'Apply to draft (${selected.length})',
                onPressed: !enabled
                    ? null
                    : () => Navigator.pop(
                        context,
                        RemovalPlan(
                          Set.unmodifiable(selected),
                          onlyRemove: only && selected.isNotEmpty,
                        ),
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
