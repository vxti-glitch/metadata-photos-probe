// Dart · inspector_screen.dart · Flutter · inspect original, compare and copy
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_theme.dart';
import '../components/controls.dart';
import '../media_models.dart';
import '../media_preview.dart';
import 'documents.dart';
import 'inspection.dart';
import 'observation.dart';

enum _View { summary, tags, privacy, compare }

class InspectorScreen extends StatefulWidget {
  InspectorScreen({
    super.key,
    required List<MediaSession> sources,
    required this.capabilities,
    required this.allowed,
    this.documents,
    this.canApply = true,
    this.startPrivacy = false,
  }) : assert(capabilities != null && sources.isNotEmpty),
       sources = sources.map(InspectionSubject.project).toList(growable: false);

  InspectorScreen.observations({
    super.key,
    required List<FileObservation> files,
    this.documents,
  }) : assert(files.isNotEmpty && files.length <= 2),
       sources = files.map(InspectionSubject.file).toList(growable: false),
       capabilities = null,
       allowed = const {},
       canApply = false,
       startPrivacy = false;

  final List<InspectionSubject> sources;
  final MediaCapabilities? capabilities;
  final Set<String> allowed;
  final DocumentExchange? documents;
  final bool canApply, startPrivacy;
  @override
  State<InspectorScreen> createState() => _InspectorScreenState();
}

class _InspectorScreenState extends State<InspectorScreen> {
  late InspectionSubject current;
  InspectionSubject? comparison;
  late _View view;
  bool pending = false;
  String query = '';
  String? issue;
  final picked = <String>{};
  final search = TextEditingController();
  final scroll = ScrollController();
  final extra = <String, List<InspectedTag>>{};
  final failed = <String>{};
  int request = 0;

  Inspection reportFor(InspectionSubject s) {
    if (s.readOnly) return Inspection.observe(s.observation!);
    final project = s.session!;
    if (failed.contains(s.id)) return Inspection.incomplete(project, const {});
    return Inspection(
      project,
      widget.capabilities!.fieldsFor(project.inspection.kind),
      extra[s.id] ?? const [],
    );
  }

  // Keep import positions stable across a swap, without changing exported names.
  String _name(InspectionSubject s) {
    final name = s.displayName.trim().toLowerCase();
    if (!widget.sources.any(
      (other) =>
          other.id != s.id && other.displayName.trim().toLowerCase() == name,
    )) {
      return s.displayName;
    }
    return '${widget.sources.indexWhere((e) => e.id == s.id) + 1} · ${s.displayName}';
  }

  Widget _preview(InspectionSubject s, {bool small = false}) {
    final height = small ? 44.0 : 180.0;
    final radius = BorderRadius.circular(small ? 10 : 20);
    if (s.session != null) {
      return MediaPreview(
        session: s.session!,
        height: height,
        width: small ? 44 : null,
        fit: small ? BoxFit.cover : BoxFit.contain,
        borderRadius: radius,
      );
    }
    final bytes = s.observation!.preview;
    Widget fallback() => Center(
      child: Icon(s.image ? CupertinoIcons.photo : CupertinoIcons.videocam),
    );
    return ClipRRect(
      borderRadius: radius,
      child: SizedBox(
        width: small ? 44 : double.infinity,
        height: height,
        child: ColoredBox(
          color: AppTheme.of(context).raised,
          child: bytes == null
              ? fallback()
              : Image.memory(
                  bytes,
                  semanticLabel: 'Preview of ${_name(s)}',
                  fit: small ? BoxFit.cover : BoxFit.contain,
                  errorBuilder: (context, error, stack) => fallback(),
                ),
        ),
      ),
    );
  }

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
    scroll.dispose();
    search.dispose();
    super.dispose();
  }

  Future<void> _read() async {
    final api = widget.documents;
    if (api == null || current.readOnly) return;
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
    final selected = await showModalBottomSheet<InspectionSubject>(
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
                  leading: _preview(s, small: true),
                  title: Text(s.observation?.component ?? _name(s)),
                  subtitle: Text(
                    s.observation?.fromPhotos == true
                        ? '${_name(s)} · ${s.sizeLabel}'
                        : '${s.format} · ${s.sizeLabel}',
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
    // The standard sheet handle consumes a full line of the report on a
    // short landscape screen. Cancel stays alongside the title there.
    final showHandle =
        MediaQuery.sizeOf(context).height -
            MediaQuery.paddingOf(context).vertical >=
        440;
    final confirmed = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: showHandle,
      builder: (ctx) => SafeArea(
        child: LayoutBuilder(
          builder: (context, limits) {
            final compact = !showHandle || limits.maxHeight < 440;
            final confirmLabel = action == 'copy'
                ? 'Copy report'
                : 'Save report to Files';
            void accept() => Navigator.of(ctx).pop(true);
            final cancel = TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            );
            return FractionallySizedBox(
              heightFactor: compact ? 1 : .78,
              child: Padding(
                padding: EdgeInsets.fromLTRB(18, showHandle ? 0 : 8, 18, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: SingleChildScrollView(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    'Review report',
                                    style: TextStyle(
                                      fontSize: compact ? 18 : 22,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                                if (compact) cancel,
                              ],
                            ),
                            const Footnote(
                              'Includes the filename and any readable names or locations.',
                            ),
                            if (data.warning case final String warning)
                              Footnote(warning),
                            SizedBox(height: compact ? 5 : 14),
                            SelectableText(
                              action == 'json'
                                  ? data.jsonText()
                                  : lines.join('\n'),
                              style: const TextStyle(
                                fontSize: 13.5,
                                height: 1.45,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    SizedBox(height: compact ? 5 : 8),
                    MainAction(
                      label: confirmLabel,
                      onPressed: accept,
                      compact: compact,
                    ),
                    if (!compact) cancel,
                  ],
                ),
              ),
            );
          },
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
        !pending &&
        data.canTransfer(e.key, widget.allowed) &&
        !(data.timedLocation && e.category == 'Location');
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
                    : selectable
                    ? 'Editable'
                    : 'Read only',
                style: TextStyle(
                  fontSize: 12,
                  color: conflict
                      ? color.warning
                      : selectable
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

  Widget _switchViews(bool multiple) {
    final available = [
      for (final part in _View.values)
        if (part != _View.compare || multiple) part,
    ];
    final colors = AppTheme.of(context);
    return LayoutBuilder(
      builder: (context, limits) {
        final scale = MediaQuery.textScalerOf(context).scale(13.5);
        final columns = limits.maxWidth >= available.length * scale * 6.4
            ? available.length
            : limits.maxWidth >= 13 * scale
            ? 2
            : 1;
        final width = (limits.maxWidth - 8 - (columns - 1) * 2) / columns;
        return DecoratedBox(
          decoration: BoxDecoration(
            color: colors.raised,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: Wrap(
              spacing: 2,
              runSpacing: 2,
              children: [
                for (final part in available)
                  SizedBox(
                    width: width,
                    child: Semantics(
                      selected: view == part,
                      button: true,
                      child: Material(
                        color: view == part
                            ? colors.surface
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(10),
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          key: ValueKey('inspect-${part.name}'),
                          onTap: pending
                              ? null
                              : () {
                                  if (view == part) return;
                                  if (scroll.hasClients) scroll.jumpTo(0);
                                  setState(() => view = part);
                                  _read();
                                },
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 44),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 3,
                                vertical: 6,
                              ),
                              child: Center(
                                child: Text(
                                  switch (part) {
                                    _View.summary => 'Simple',
                                    _View.tags => 'Advanced',
                                    _View.privacy => 'Privacy',
                                    _View.compare => 'Compare',
                                  },
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    letterSpacing: -.25,
                                    fontWeight: view == part
                                        ? FontWeight.w600
                                        : FontWeight.w500,
                                    color: view == part
                                        ? colors.text
                                        : colors.muted,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _detail(
    (String, String) key,
    List<String>? first,
    List<String>? second,
  ) async {
    final id = Inspection.canonical(key.$2);
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '${key.$1} · ${key.$2}',
                style: const TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (Inspection.explanations[id]
                  case final String description) ...[
                const SizedBox(height: 8),
                Footnote(description),
              ],
              for (final pair in [
                ('A', current, first),
                ('B', comparison!, second),
              ]) ...[
                SectionLabel('${pair.$1} · ${_name(pair.$2)}'),
                if (pair.$3 == null) Footnote(_absent(reportFor(pair.$2))),
                if (pair.$3 != null)
                  for (final entry in pair.$3!)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: SelectableText(entry),
                      trailing: IconButton(
                        icon: const Icon(CupertinoIcons.doc_on_doc),
                        tooltip: 'Copy ${pair.$1} value',
                        onPressed: () {
                          Navigator.pop(ctx);
                          _copy(entry);
                        },
                      ),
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
    );
  }

  String _absent(Inspection data) =>
      data.partial ? 'Not verified' : 'Not found';

  List<Widget> _comparison(Inspection a, Inspection b) {
    Map<(String, String), List<String>> values(Inspection x) {
      final grouped = <(String, String), List<String>>{};
      for (final e in x.fields) {
        if (e.tag.group == 'Inspection' || x.isPresentationDetail(e)) continue;
        (grouped[(e.tag.group, e.tag.name)] ??= []).add(e.tag.value);
      }
      for (final entries in grouped.values) {
        entries.sort();
      }
      return grouped;
    }

    String heading((String, String) key) {
      final field = Inspection.fieldIndex[Inspection.canonical(key.$2)];
      final name = field?.label ?? key.$2;
      if (key.$1 == 'File') return name;
      return '${key.$1} · $name';
    }

    String readable(List<String>? data, Inspection file) {
      if (data == null) return _absent(file);
      if (data.length == 1) return data.single;
      return data.indexed.map((e) => '${e.$1 + 1}. ${e.$2}').join('\n');
    }

    final first = values(a), second = values(b);
    final keys =
        {...first.keys, ...second.keys}
            .where(
              (k) =>
                  !listEquals(first[k], second[k]) &&
                  '${heading(k)} ${k.$2} ${readable(first[k], a)} ${readable(second[k], b)}'
                      .toLowerCase()
                      .contains(query.toLowerCase()),
            )
            .toList()
          ..sort((a, b) => heading(a).compareTo(heading(b)));
    final pair = widget.sources.length == 2;
    final colors = AppTheme.of(context);
    void swap() => setState(() {
      final old = current;
      current = comparison!;
      comparison = old;
      picked.clear();
      issue = null;
    });
    return [
      InsetGroup(
        children: [
          ActionRow(
            icon: a.source.image
                ? CupertinoIcons.photo
                : CupertinoIcons.videocam,
            title: 'A · ${_name(a.source)}',
            onTap: pending || pair ? null : () => _choose(false),
          ),
          ActionRow(
            icon: b.source.image
                ? CupertinoIcons.photo_on_rectangle
                : CupertinoIcons.videocam,
            title: 'B · ${_name(b.source)}',
            onTap: pending || pair ? null : () => _choose(true),
            trailing: pair
                ? IconButton(
                    tooltip: 'Swap files',
                    onPressed: pending ? null : swap,
                    icon: Icon(
                      CupertinoIcons.arrow_up_arrow_down,
                      color: colors.accent,
                      size: 19,
                    ),
                  )
                : null,
          ),
        ],
      ),
      SectionLabel(query.isEmpty ? 'Differences' : 'Matching differences'),
      if (keys.isEmpty && !pending)
        Footnote(
          query.isEmpty
              ? 'No differences found in the displayed fields.'
              : 'No differences match this search.',
        ),
      for (final key in keys)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: InsetGroup(
            children: [
              ListTile(
                title: Text(
                  heading(key),
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 15,
                  ),
                ),
                subtitle: Text(
                  'A   ${readable(first[key], a)}\nB   ${readable(second[key], b)}',
                  maxLines: 6,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15,
                    height: 1.4,
                    color: colors.muted,
                  ),
                ),
                trailing: Icon(
                  CupertinoIcons.chevron_forward,
                  size: 15,
                  color: colors.subtle,
                ),
                onTap: () => _detail(key, first[key], second[key]),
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
          report.isPresentationDetail(e)) {
        continue;
      }
      if (query.isEmpty &&
          view == _View.summary &&
          !(current.readOnly && Inspection.fieldIndex.containsKey(e.key)) &&
          !{
            'File',
            'Camera',
            'Photos library',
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
    final other = view == _View.compare && comparison != null
        ? reportFor(comparison!)
        : null;
    final limitation = report.scanFailed || other?.scanFailed == true;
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
                    controller: scroll,
                    padding: const EdgeInsets.fromLTRB(18, 8, 18, 28),
                    children: [
                      if (view == _View.summary && query.isEmpty) ...[
                        _preview(current),
                        const SizedBox(height: 10),
                        if (current.readOnly) ...[
                          Footnote(
                            current.observation!.fromPhotos && multiple
                                ? 'Read only · Both parts of this Live Photo are available. Switch between them or compare their details.'
                                : 'Read only · This selection stays out of your projects. You can save a report without changing the files.',
                          ),
                          const SizedBox(height: 10),
                        ],
                      ],
                      if (multiple && view != _View.compare) ...[
                        InsetGroup(
                          children: [
                            ActionRow(
                              icon: current.image
                                  ? CupertinoIcons.photo_on_rectangle
                                  : CupertinoIcons.video_camera,
                              title:
                                  current.observation?.component ??
                                  _name(current),
                              detail: current.observation?.fromPhotos == true
                                  ? _name(current)
                                  : null,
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
                        style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                          color: AppTheme.of(context).text,
                          fontSize: 16,
                        ),
                        placeholderStyle: Theme.of(context).textTheme.bodyLarge
                            ?.copyWith(
                              color: AppTheme.of(context).muted,
                              fontSize: 16,
                            ),
                        backgroundColor: AppTheme.of(context).raised,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 12,
                        ),
                        placeholder: 'Search names or values',
                        onChanged: (v) => setState(() => query = v.trim()),
                      ),
                      const SizedBox(height: 10),
                      _switchViews(multiple),
                      if (pending) const LinearProgressIndicator(minHeight: 2),
                      if (report.limited || other?.limited == true)
                        const Footnote(
                          'Additional tags were omitted. Only the available readings are shown.',
                        ),
                      if (limitation) ...[
                        const Footnote(
                          'Some tags could not be inspected. The report may be incomplete.',
                        ),
                        TextButton(
                          onPressed: pending ? null : _read,
                          child: const Text('Try again'),
                        ),
                      ],
                      if (view != _View.compare &&
                          view != _View.privacy &&
                          query.isEmpty &&
                          (report.repeated.isNotEmpty || report.competing)) ...[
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
                        ..._comparison(report, other!),
                      ] else ...[
                        if (view == _View.privacy) ...[
                          const SizedBox(height: 12),
                          Footnote(
                            current.readOnly
                                ? 'Reports may contain location, names and timestamps. Review them before sharing.'
                                : report.timedLocation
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
                      Footnote(
                        view == _View.compare
                            ? 'Tap a difference for the original tag and both values. Report options use file A.'
                            : 'Tap a field for details. Tags describe a file and cannot prove its origin.',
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
