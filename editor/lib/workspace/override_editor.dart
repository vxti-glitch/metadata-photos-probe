// Dart · override_editor.dart · Flutter · override one file without regenerating its siblings
import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../app_theme.dart';
import '../camera_profiles.dart';
import '../components/controls.dart';
import '../media_models.dart';
import '../media_preview.dart';
import '../metadata_dates.dart';
import '../metadata_patch.dart';
import 'generation.dart';
import 'field_input.dart';
import 'inspection.dart';
import 'review.dart';

class FileOverride {
  const FileOverride(this.patch, this.keep, {this.presetId});
  final MetadataPatch patch;
  final Set<String> keep;
  final String? presetId;
  bool get empty =>
      patch.values.isEmpty && patch.removals.isEmpty && keep.isEmpty;
  Map<String, Object?> toMap() => {
    'patch': patch.toMap(),
    'keep': keep.toList()..sort(),
    if (presetId != null) 'presetId': presetId,
  };
  MetadataPatch applyTo(
    MetadataPatch shared, {
    required bool video,
    Map<String, String> originals = const {},
    Set<String>? allowed,
  }) {
    final result = overridePatch(shared, patch, keep: keep);
    if (!video) {
      // A per-file ISO instant must use the offset that will be in this
      // particular photo after the shared changes and exceptions are merged.
      if (!sharedDateOffsets.keys.any(
        (k) =>
            result.values[k] is String &&
            isStrictISODate(result.values[k] as String),
      )) {
        return result;
      }
      return datesForMedia(
        result,
        image: true,
        keptOffsets: originals,
        keepFields: {
          ...keep,
          if (allowed != null)
            ...sharedDateOffsets.values.where((key) => !allowed.contains(key)),
        },
      );
    }
    final targeted = {...patch.values.keys, ...patch.removals};
    // A preset keeps every field outside its scope. A supplied alias takes
    // precedence over that implicit Keep for the very same header.
    final implicit = {for (final k in targeted) ...movieDatePeers(k)};
    final retained = keep.difference(implicit);
    return resolveMovieHeaderDates(
      result,
      explicit: {...targeted, ...retained},
      keep: retained,
    );
  }

  FileOverride restore(String key, {bool video = false}) {
    final keys = {'latitude', 'longitude'}.contains(key)
        ? {'latitude', 'longitude'}
        : video
        ? movieDatePeers(key)
        : {key};
    return FileOverride(overridePatch(patch, MetadataPatch(), keep: keys), {
      ...keep,
      ...keys,
    });
  }
}

class OverrideEditor extends StatefulWidget {
  const OverrideEditor({
    super.key,
    required this.source,
    this.displayLabel,
    required this.allowed,
    required this.shared,
    required this.initial,
    required this.presets,
    required this.resolvePreset,
  });
  final String? displayLabel;
  final MediaSession source;
  final Set<String> allowed;
  final MetadataPatch shared;
  final FileOverride? initial;
  final List<SavedPreset> presets;
  final Future<MetadataPatch> Function(SavedPreset) resolvePreset;
  @override
  State<OverrideEditor> createState() => _OverrideEditorState();
}

class _OverrideEditorState extends State<OverrideEditor> {
  late final report = Inspection(widget.source, widget.allowed);
  final text = <String, TextEditingController>{};
  final modes = <String, String>{};
  final search = TextEditingController();
  String? notice, error, presetId, skippedNotice;
  bool loading = false;
  @override
  void initState() {
    super.initState();
    for (final k in widget.allowed) {
      text[k] = TextEditingController();
    }
    apply(widget.initial);
  }

  @override
  void dispose() {
    search.dispose();
    for (final c in text.values) {
      c.dispose();
    }
    super.dispose();
  }

  void apply(FileOverride? value) {
    presetId = value?.presetId;
    for (final key in widget.allowed) {
      final v = value?.patch.values[key];
      final textValue =
          v?.toString() ??
          widget.shared.values[key]?.toString() ??
          report.canonicalValues[key] ??
          '';
      text[key]!.text = key == 'exposureTime'
          ? MetadataField.readable(key, textValue)
          : textValue;
      modes[key] = value?.keep.contains(key) == true
          ? 'keep'
          : v != null
          ? 'set'
          : value?.patch.removals.contains(key) == true
          ? 'remove'
          : 'shared';
    }
    error = null;
  }

  void markManual() {
    error = null;
    presetId = null;
    notice = skippedNotice;
  }

  Future<void> choosePreset(SavedPreset p) async {
    if (loading) return;
    setState(() => loading = true);
    try {
      final raw = await widget.resolvePreset(p);
      if (!mounted) return;
      final patch = datesForMedia(
        raw,
        image: widget.source.inspection.kind.isImage,
        keptOffsets: widget.source.inspection.metadata,
        keepFields: p.recipe?.keepFields ?? {},
      );
      final fields = {...patch.values.keys, ...patch.removals};
      final supported = fields.intersection(widget.allowed);
      if (supported.isEmpty) {
        throw const FormatException(
          'Choose a preset with fields this file supports.',
        );
      }
      final unsupported = fields.difference(widget.allowed);
      if (report.timedLocation &&
          supported.any(linkedLocationFields.contains)) {
        throw const FormatException(
          'This file has a location track. Keep the original location.',
        );
      }
      setState(() {
        apply(
          FileOverride(
            MetadataPatch(
              values: {
                for (final e in patch.values.entries)
                  if (supported.contains(e.key)) e.key: e.value,
              },
              removals: patch.removals.where(supported.contains),
            ),
            widget.allowed.difference(supported),
            presetId: p.id,
          ),
        );
        skippedNotice = unsupported.isEmpty
            ? null
            : 'Skipped: ${unsupported.map((k) => Inspection.fieldIndex[k]?.label ?? k).join(', ')}.';
        notice = skippedNotice == null
            ? 'This file uses only the preset.'
            : 'This file uses only compatible preset fields. $skippedNotice';
      });
    } on FormatException catch (e) {
      if (mounted) setState(() => error = e.message);
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  void save() {
    try {
      final overrides = MetadataPatch(
        values: {
          for (final f in metadataFields)
            if (modes[f.key] == 'set')
              f.key: MetadataPatch.parseField(f, text[f.key]!.text),
        },
        removals: modes.keys.where((k) => modes[k] == 'remove'),
      );
      final keep = modes.keys.where((k) => modes[k] == 'keep').toSet();
      final decision = FileOverride(overrides, keep, presetId: presetId);
      final finalPatch = decision.applyTo(
        widget.shared,
        video: !widget.source.inspection.kind.isImage,
        originals: widget.source.inspection.metadata,
        allowed: widget.allowed,
      );
      if (finalPatch.values.isNotEmpty || finalPatch.removals.isNotEmpty) {
        final message = finalPatch.validate(
          image: widget.source.inspection.kind.isImage,
        );
        if (message != null) throw FormatException(message);
      }
      Navigator.pop(context, decision);
    } on FormatException catch (e) {
      FocusScope.of(context).unfocus();
      setState(() => error = e.message);
    }
  }

  Widget field(MetadataField f) {
    final k = f.key, initial = report.canonicalValues[k] ?? 'Not present';
    final raw = widget.shared.values[k];
    final effective = raw != null
        ? MetadataField.readable(k, displayField(raw))
        : widget.shared.removals.contains(k)
        ? 'Remove'
        : 'Keep original';
    final blocked = report.timedLocation && linkedLocationFields.contains(k);
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            f.label,
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
          ),
          Footnote(
            'Original · ${MetadataField.readable(k, initial)}\nShared · $effective',
          ),
          if (blocked) const Footnote('A location track must stay intact.'),
          DropdownButton<String>(
            key: Key('exceptionMode-$k'),
            itemHeight: null,
            isExpanded: true,
            value: modes[k],
            items: [
              for (final m in const {
                'shared': 'Use shared change',
                'keep': 'Keep original',
                'set': 'Set value',
                'remove': 'Remove',
              }.entries)
                DropdownMenuItem(
                  value: m.key,
                  enabled: !blocked || m.key == 'keep' || m.key == 'shared',
                  child: Text(m.value),
                ),
            ],
            onChanged: loading
                ? null
                : (mode) {
                    if (mode == null) return;
                    setState(() {
                      if (!widget.source.inspection.kind.isImage) {
                        final peers = movieDatePeers(k)
                            .intersection(widget.allowed);
                        for (final peer in peers) {
                          if (peer != k) modes[peer] = 'shared';
                        }
                      }
                      for (final key
                          in {'latitude', 'longitude'}.contains(k)
                              ? {'latitude', 'longitude'}
                              : {k}) {
                        if (widget.allowed.contains(key)) modes[key] = mode;
                      }
                      markManual();
                    });
                  },
          ),
          if (modes[k] == 'set')
            FieldInput(
              field: f,
              controlKey: Key('exceptionValue-$k'),
              controller: text[k]!,
              image: widget.source.inspection.kind.isImage,
              enabled: !loading,
              onChanged: () => setState(markManual),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context);
    final fields = metadataFields
        .where(
          (f) =>
              widget.allowed.contains(f.key) &&
              '${f.label} ${f.group} ${f.key}'.toLowerCase().contains(
                search.text.trim().toLowerCase(),
              ),
        )
        .toList();
    return Scaffold(
      appBar: AppBar(title: const Text('Edit this file')),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (error != null)
                Semantics(
                  liveRegion: true,
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: MediaQuery.sizeOf(context).height * .29,
                      ),
                      child: SingleChildScrollView(
                        key: ValueKey(error),
                        child: Text(error!, style: TextStyle(color: c.error)),
                      ),
                    ),
                  ),
                ),
              MainAction(
                key: const Key('useExceptions'),
                label: MediaQuery.textScalerOf(context).scale(16) > 24
                    ? 'Apply'
                    : 'Apply to this file',
                onPressed: loading ? null : save,
              ),
            ],
          ),
        ),
      ),
      body: SafeArea(
        top: false,
        child: ListView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
          children: [
            ListTile(
              leading: MediaPreview(
                session: widget.source,
                height: 54,
                width: 54,
                borderRadius: BorderRadius.circular(10),
              ),
              title: FileLabel(
                widget.displayLabel ?? widget.source.displayName,
              ),
              subtitle: const Text('Other files keep their changes.'),
            ),
            InsetGroup(
              children: [
                if (widget.presets.isNotEmpty)
                  ActionRow(
                    icon: CupertinoIcons.bookmark,
                    title: 'Use a different preset',
                    detail: widget.presets
                        .where((p) => p.id == presetId)
                        .firstOrNull
                        ?.name,
                    onTap: loading
                        ? null
                        : () async {
                            final p = await showModalBottomSheet<SavedPreset>(
                              context: context,
                              showDragHandle: true,
                              builder: (ctx) => SafeArea(
                                child: ListView.builder(
                                  shrinkWrap: true,
                                  itemCount: widget.presets.length,
                                  itemBuilder: (ctx, i) => ListTile(
                                    title: Text(widget.presets[i].name),
                                    onTap: () =>
                                        Navigator.pop(ctx, widget.presets[i]),
                                  ),
                                ),
                              ),
                            );
                            if (p != null && mounted) await choosePreset(p);
                          },
                  ),
                ActionRow(
                  icon: CupertinoIcons.arrow_counterclockwise,
                  title: 'Use all shared changes',
                  onTap: loading
                      ? null
                      : () => setState(() {
                          apply(null);
                          skippedNotice = notice = null;
                        }),
                ),
              ],
            ),
            if (notice != null) Footnote(notice!),
            const SizedBox(height: 12),
            TextField(
              controller: search,
              decoration: const InputDecoration(
                prefixIcon: Icon(CupertinoIcons.search),
                hintText: 'Find a field',
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 12),
            if (fields.isEmpty)
              const Footnote('No matching fields.')
            else
              InsetGroup(children: fields.map(field).toList()),
          ],
        ),
      ),
    );
  }
}
