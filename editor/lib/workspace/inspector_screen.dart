// Dart · inspector_screen.dart · Flutter · inspect original, compare and copy
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_theme.dart';
import '../components/controls.dart';
import '../media_models.dart';
import '../media_preview.dart';
import 'documents.dart';
import 'inspection.dart';

enum _View { summary, tags, privacy, compare }

class InspectorScreen extends StatefulWidget {
  const InspectorScreen({
    super.key,
    required this.sources,
    required this.capabilities,
    required this.allowed,
    this.documents,
    this.canApply = true,
    this.startPrivacy = false,
  });
  final List<MediaSession> sources;
  final MediaCapabilities capabilities;
  final Set<String> allowed;
  final DocumentExchange? documents;
  final bool canApply, startPrivacy;
  @override
  State<InspectorScreen> createState() => _InspectorScreenState();
}

class _InspectorScreenState extends State<InspectorScreen> {
  late MediaSession current;
  MediaSession? comparison;
  late _View view;
  bool pending = false;
  String query = '';
  String? issue;
  final picked = <String>{};
  final search = TextEditingController();
  final extra = <String, List<InspectedTag>>{};
  final failed = <String>{};
  int request = 0;

  Inspection reportFor(MediaSession s) => Inspection(
    s,
    widget.capabilities.fieldsFor(s.inspection.kind),
    extra[s.id] ?? const [],
  );
  @override
  void initState() {
    super.initState();
    current = widget.sources.first;
    comparison = widget.sources.skip(1).firstOrNull;
    view = widget.startPrivacy ? _View.privacy : _View.summary;
    _read();
  }

  @override
  void dispose() {
    request++;
    search.dispose();
    super.dispose();
  }

  Future<void> _read() async {
    final api = widget.documents;
    if (api == null) return;
    final id = ++request;
    final items = [
      current,
      if (view == _View.compare && comparison != null) comparison!,
    ];
    setState(() {
      pending = true;
      issue = null;
    });
    for (final source in items) {
      if (extra.containsKey(source.id)) continue;
      try {
        final tags = await api.inspectTags(source.id);
        if (!mounted || id != request) return;
        extra[source.id] = tags;
        failed.remove(source.id);
      } catch (_) {
        if (!mounted || id != request) return;
        failed.add(source.id);
      }
    }
    if (mounted && id == request) setState(() => pending = false);
  }

  Future<void> _choose(bool right) async {
    final selected = await showModalBottomSheet<MediaSession>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(title: Text('Choose a file')),
            for (final s in widget.sources)
              if (!right || s.id != current.id)
                ListTile(
                  leading: MediaPreview(
                    session: s,
                    width: 44,
                    height: 44,
                    fit: BoxFit.cover,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  title: Text(s.displayName),
                  subtitle: Text(
                    '${s.inspection.kind.label} · ${s.inspection.sizeLabel}',
                  ),
                  trailing: s.id == (right ? comparison : current)?.id
                      ? const Icon(CupertinoIcons.check_mark)
                      : null,
                  onTap: () => Navigator.pop(ctx, s),
                ),
          ],
        ),
      ),
    );
    if (selected == null || !mounted) return;
    setState(() {
      if (right) {
        comparison = selected;
      } else {
        if (selected.id == comparison?.id) comparison = current;
        current = selected;
        picked.clear();
      }
      issue = null;
    });
    await _read();
  }

  void _message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(text), behavior: SnackBarBehavior.floating),
      );
  }

  Future<void> _copy(String text) async {
    try {
      await Clipboard.setData(ClipboardData(text: text));
      _message('Copied to the clipboard.');
    } catch (_) {
      _message('Could not copy this value.');
    }
  }

  Future<void> _export(Inspection data, String action) async {
    final lines = data.lines;
    final confirmed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: FractionallySizedBox(
          heightFactor: .78,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 0, 18, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Review report',
                  style: TextStyle(fontWeight: FontWeight.w700, fontSize: 22),
                ),
                const SizedBox(height: 8),
                const Footnote(
                  'This includes the original filename and any readable personal or location tags. Only share it with someone you trust.',
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: SingleChildScrollView(
                    child: SelectableText(
                      action == 'json' ? data.jsonText() : lines.join('\n'),
                      style: const TextStyle(fontSize: 13.5, height: 1.45),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                MainAction(
                  label: action == 'copy'
                      ? 'Copy report'
                      : 'Save report to Files',
                  onPressed: () => Navigator.of(ctx).pop(true),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Cancel'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (!mounted || confirmed != true) return;
    if (action == 'copy') {
      await _copy(lines.join('\n'));
      return;
    }
    setState(() => pending = true);
    try {
      final saved = await widget.documents!.exportDocument(
        action == 'json' ? DocumentKind.reportJSON : DocumentKind.reportText,
        action == 'json' ? data.report : {'lines': lines},
      );
      _message(saved ? 'Report saved to Files.' : 'Save canceled.');
    } catch (_) {
      _message(
        'The report save could not be confirmed. Check Files before trying again.',
      );
    } finally {
      if (mounted) setState(() => pending = false);
    }
  }

  void _apply(Inspection report) {
    try {
      final values = report.copyValues(picked, widget.allowed);
      Navigator.of(context).pop(values);
    } on FormatException catch (e) {
      setState(() => issue = e.message);
    }
  }

  void _toggle(String key, bool add) {
    setState(() {
      issue = null;
      final keys = {'latitude', 'longitude'}.contains(key)
          ? {'latitude', 'longitude'}
          : {key};
      if (add) {
        picked.addAll(keys);
      } else {
        picked.removeAll(keys);
      }
    });
  }

  Widget _field(TagEvidence e, Inspection data) {
    final conflict = data.differs(e.key);
    final color = AppTheme.of(context);
    final selectable =
        e.editable &&
        widget.canApply &&
        widget.allowed.contains(e.key) &&
        !conflict &&
        !pending &&
        !failed.contains(data.source.id) &&
        !(data.timedLocation && e.category == 'Location') &&
        (!{'latitude', 'longitude'}.contains(e.key) ||
            data.canonicalValues.keys.toSet().containsAll({
              'latitude',
              'longitude',
            }));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          dense: false,
          contentPadding: const EdgeInsets.fromLTRB(14, 3, 4, 3),
          title: Text(
            e.tag.name == e.key ? e.label : e.tag.name,
            style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600),
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                e.tag.value,
                style: TextStyle(color: color.text, fontSize: 15, height: 1.35),
              ),
              const SizedBox(height: 4),
              Text(
                conflict
                    ? 'Different values found'
                    : e.editable
                    ? 'Editable'
                    : 'Read only',
                style: TextStyle(
                  fontSize: 12,
                  color: conflict
                      ? color.warning
                      : e.editable
                      ? color.accent
                      : color.muted,
                ),
              ),
            ],
          ),
          trailing: IconButton(
            tooltip: 'Copy ${e.tag.name}',
            icon: const Icon(CupertinoIcons.doc_on_doc, size: 18),
            onPressed: () => _copy(e.tag.value),
          ),
          onTap: () => showModalBottomSheet<void>(
            context: context,
            showDragHandle: true,
            builder: (ctx) => SafeArea(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      e.label,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 20,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Footnote(e.description),
                    const SizedBox(height: 16),
                    SelectableText(e.tag.value),
                    if (data.repeated.containsKey(e.key)) ...[
                      const SectionLabel('Other readings'),
                      for (final item in data.repeated[e.key]!)
                        if (item != e)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text('${item.tag.group} · ${item.tag.name}'),
                            subtitle: Text(item.tag.value),
                          ),
                    ],
                    if (selectable) ...[
                      const SizedBox(height: 16),
                      MainAction(
                        label: picked.contains(e.key)
                            ? 'Deselect from edits'
                            : 'Select for edits',
                        onPressed: () {
                          _toggle(e.key, !picked.contains(e.key));
                          Navigator.pop(ctx);
                        },
                      ),
                    ],
                    TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('Done'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (selectable)
          CheckboxListTile(
            key: ValueKey('copyField-${e.key}'),
            dense: true,
            controlAffinity: ListTileControlAffinity.leading,
            value: picked.contains(e.key),
            title: Text(
              picked.contains(e.key) ? 'Selected for edits' : 'Copy to edits',
              style: const TextStyle(fontSize: 14),
            ),
            onChanged: (v) => _toggle(e.key, v == true),
          ),
      ],
    );
  }

  List<Widget> _comparison(Inspection a, Inspection b) {
    Map<String, String> values(Inspection x) => {
      for (final entry in x.fields)
        if (entry.tag.group != 'Inspection')
          '${entry.tag.group} · ${entry.tag.name}': entry.tag.value,
    };
    final first = values(a), second = values(b);
    final keys =
        {...first.keys, ...second.keys}
            .where(
              (k) =>
                  first[k] != second[k] &&
                  '$k ${first[k] ?? ''} ${second[k] ?? ''}'
                      .toLowerCase()
                      .contains(query.toLowerCase()),
            )
            .toList()
          ..sort();
    return [
      InsetGroup(
        children: [
          ActionRow(
            icon: CupertinoIcons.photo,
            title: 'A · ${a.source.displayName}',
            onTap: pending ? null : () => _choose(false),
          ),
          ActionRow(
            icon: CupertinoIcons.photo_on_rectangle,
            title: 'B · ${b.source.displayName}',
            onTap: pending ? null : () => _choose(true),
          ),
        ],
      ),
      const SectionLabel('Differences'),
      if (keys.isEmpty && !pending)
        const Footnote('No differences found in the displayed fields.'),
      for (final key in keys)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: InsetGroup(
            children: [
              ListTile(
                title: Text(key),
                subtitle: Text(
                  'A   ${first[key] ?? 'Not found'}\nB   ${second[key] ?? 'Not found'}',
                ),
              ),
            ],
          ),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final report = reportFor(current);
    final multiple = widget.sources.length > 1;
    final fields = report.fields.where((e) => e.contains(query));
    final byGroup = <String, List<TagEvidence>>{};
    for (final e in fields) {
      if (query.isEmpty &&
          view == _View.summary &&
          !{
            'File',
            'Camera',
            'Dates',
            'Video dates',
            'Location',
            'Exposure',
            'Description',
            'Video',
          }.contains(e.tag.group) &&
          !{'Nominal frame rate', 'Codec', 'Dimensions'}.contains(e.tag.name)) {
        continue;
      }
      final category = view == _View.privacy ? e.category : e.tag.group;
      if (category != null) (byGroup[category] ??= []).add(e);
    }
    final limitation =
        failed.contains(current.id) ||
        (view == _View.compare && failed.contains(comparison?.id));
    return Scaffold(
      appBar: AppBar(
        title: const Text('File information'),
        leading: IconButton(
          tooltip: 'Back',
          onPressed: () => Navigator.pop(context),
          icon: const Icon(CupertinoIcons.chevron_back),
        ),
        actions: [
          PopupMenuButton<String>(
            enabled: !pending,
            icon: const Icon(CupertinoIcons.ellipsis_circle),
            tooltip: 'Report options',
            onSelected: (s) => _export(report, s),
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'copy', child: Text('Copy report')),
              if (widget.documents != null) ...[
                const PopupMenuItem(value: 'json', child: Text('Export JSON')),
                const PopupMenuItem(value: 'text', child: Text('Export text')),
              ],
            ],
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 700),
            child: Column(
              children: [
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(18, 8, 18, 28),
                    children: [
                      if (view == _View.summary && query.isEmpty) ...[
                        MediaPreview(session: current, height: 180),
                        const SizedBox(height: 10),
                      ],
                      if (multiple && view != _View.compare) ...[
                        InsetGroup(
                          children: [
                            ActionRow(
                              icon: CupertinoIcons.photo_on_rectangle,
                              title: current.displayName,
                              value: 'Change',
                              onTap: pending ? null : () => _choose(false),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                      ],
                      CupertinoSearchTextField(
                        key: const Key('tagSearch'),
                        controller: search,
                        placeholder: 'Search names or values',
                        onChanged: (v) => setState(() => query = v.trim()),
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          for (final part in _View.values)
                            if (part != _View.compare || multiple)
                              ChoiceChip(
                                key: ValueKey('inspect-${part.name}'),
                                showCheckmark: false,
                                label: Text(switch (part) {
                                  _View.summary => 'Simple',
                                  _View.tags => 'Advanced',
                                  _View.privacy => 'Privacy',
                                  _View.compare => 'Compare',
                                }),
                                selected: view == part,
                                onSelected: pending
                                    ? null
                                    : (_) {
                                        setState(() => view = part);
                                        _read();
                                      },
                              ),
                        ],
                      ),
                      if (pending) const LinearProgressIndicator(minHeight: 2),
                      if (limitation) ...[
                        const Footnote(
                          'Some tags could not be inspected. The report may be incomplete.',
                        ),
                        TextButton(
                          onPressed: pending ? null : _read,
                          child: const Text('Try again'),
                        ),
                      ],
                      if (report.repeated.isNotEmpty || report.competing) ...[
                        const SizedBox(height: 10),
                        InsetGroup(
                          children: [
                            ExpansionTile(
                              title: Text(
                                report.competing
                                    ? 'Additional metadata found'
                                    : 'Repeated fields (${report.repeated.length})',
                              ),
                              subtitle: const Text(
                                'Compare values from different sources.',
                              ),
                              children: [
                                if (report.competing)
                                  const Padding(
                                    padding: EdgeInsets.all(12),
                                    child: Footnote(
                                      'Some copies of these tags may remain. Check the review before removing fields.',
                                    ),
                                  ),
                                for (final e in report.repeated.entries)
                                  ListTile(
                                    title: Text(
                                      '${e.value.first.label} · ${report.differs(e.key) ? 'Check values' : 'Repeated'}',
                                    ),
                                    subtitle: Text(
                                      e.value
                                          .map(
                                            (v) =>
                                                '${v.tag.group}   ${v.tag.value}',
                                          )
                                          .join('\n'),
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ],
                      if (view == _View.compare && comparison != null) ...[
                        const SizedBox(height: 12),
                        ..._comparison(report, reportFor(comparison!)),
                      ] else ...[
                        if (view == _View.privacy) ...[
                          const SizedBox(height: 12),
                          Footnote(
                            report.timedLocation
                                ? 'Timed metadata was found. Removing a location tag may leave a location track.'
                                : 'These tags can reveal information. Technical or unreadable data may remain. Open Manual editing to choose what to remove.',
                          ),
                        ],
                        if (byGroup.isEmpty && !pending)
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 24),
                            child: Footnote('No matching readable fields.'),
                          ),
                        for (final group in byGroup.entries) ...[
                          const SizedBox(height: 13),
                          InsetGroup(
                            inset: 14,
                            children: [
                              ExpansionTile(
                                key: PageStorageKey(
                                  '${current.id}-${view.name}-${group.key}-${query.isEmpty}',
                                ),
                                shape: const Border(),
                                title: Text(group.key),
                                initiallyExpanded:
                                    query.isNotEmpty ||
                                    view == _View.summary &&
                                        group.key == 'File',
                                subtitle: Text(
                                  '${group.value.length} ${group.value.length == 1 ? 'field' : 'fields'}',
                                ),
                                children: [
                                  for (final e in group.value)
                                    _field(e, report),
                                ],
                              ),
                            ],
                          ),
                        ],
                      ],
                      const SizedBox(height: 16),
                      const Footnote(
                        'These values come from the original. Tap a field for its meaning. Tags describe the file and cannot prove its origin.',
                      ),
                    ],
                  ),
                ),
                if (picked.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 8, 18, 8),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (issue != null)
                          Text(
                            issue!,
                            style: TextStyle(color: AppTheme.of(context).error),
                          ),
                        MainAction(
                          key: const Key('useTagValues'),
                          label:
                              'Apply ${picked.length} ${picked.length == 1 ? 'field' : 'fields'} to edits',
                          onPressed: pending || limitation
                              ? null
                              : () => _apply(report),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
