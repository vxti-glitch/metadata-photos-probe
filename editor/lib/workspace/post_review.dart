// Dart · post_review.dart · Flutter · receipt and embedded tags read from the actual output
import 'dart:typed_data';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../app_theme.dart';
import '../components/controls.dart';
import '../media_models.dart';
import '../media_preview.dart';
import '../metadata_patch.dart';
import 'inspection.dart';
import 'review.dart';
import 'storage.dart';

class CompareCopy extends StatefulWidget {
  const CompareCopy({
    super.key,
    required this.source,
    required this.output,
    required this.store,
  });
  final MediaSession source;
  final Processing output;
  final WorkspaceStorage? store;
  @override
  State<CompareCopy> createState() => _CompareCopyState();
}

class _CompareCopyState extends State<CompareCopy> {
  OutputReview? actual;
  bool busy = false, failed = false, changed = true;
  final filter = TextEditingController();

  @override
  void dispose() {
    filter.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    read();
  }

  Future<void> read() async {
    if (busy || widget.store == null) return;
    setState(() {
      busy = true;
      failed = false;
    });
    try {
      final info = await widget.store!.inspectOutput(
        widget.source.id,
        widget.output.id,
      );
      if (mounted) setState(() => actual = info);
    } catch (_) {
      if (mounted) setState(() => failed = true);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget copyPreview(Uint8List? picture) {
    Widget missing() => ColoredBox(
      color: AppTheme.of(context).raised,
      child: Center(
        child: Text(
          'No preview',
          textAlign: TextAlign.center,
          style: TextStyle(color: AppTheme.of(context).muted),
        ),
      ),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: SizedBox(
        height: 145,
        child: picture == null
            ? (busy
                  ? const Center(child: CircularProgressIndicator.adaptive())
                  : missing())
            : Image.memory(
                picture,
                fit: BoxFit.contain,
                semanticLabel: 'Edited copy',
                errorBuilder: (_, _, _) => missing(),
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppTheme.of(context);
    final original = widget.source, output = widget.output;
    final fields = changesFor(
      original,
      output.metadataPatch ?? MetadataPatch(),
      Inspection.fieldIndex.keys.toSet(),
      result: output.inspection,
    );
    final checks = output.integrity;
    final tags = actual?.tags ?? [];
    final query = filter.text.trim().toLowerCase();
    final shown = tags
        .where(
          (e) =>
              '${e.group} ${e.name} ${e.value}'.toLowerCase().contains(query),
        )
        .toList();
    final remaining = {
      for (final tag in tags) Inspection.privacyCategory(tag.group, tag.name),
    }.whereType<String>();
    final status = checks.hasMismatch
        ? 'Checks failed'
        : checks.hasAdditionalDetailsWarning
        ? 'Check other file details'
        : checks.needsAcknowledgment
        ? 'Verification limited'
        : 'Verification passed';
    return Scaffold(
      appBar: AppBar(title: const Text('Compare copies')),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
          children: [
            LayoutBuilder(
              builder: (context, box) {
                final left = Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    MediaPreview(session: original, height: 145),
                    const SectionLabel('Original'),
                    Text(original.displayName),
                    Footnote(original.inspection.sizeLabel),
                  ],
                );
                final right = Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    copyPreview(actual?.preview),
                    const SectionLabel('Edited'),
                    Text(output.outputDisplayName ?? 'Edited copy'),
                    Footnote(output.inspection.sizeLabel),
                  ],
                );
                if (box.maxWidth <
                    MediaQuery.textScalerOf(context).scale(16) * 15) {
                  return Column(
                    children: [left, const SizedBox(height: 12), right],
                  );
                }
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: left),
                    const SizedBox(width: 12),
                    Expanded(child: right),
                  ],
                );
              },
            ),
            const SizedBox(height: 12),
            InsetGroup(
              children: [
                ExpansionTile(
                  title: Text(status),
                  shape: const Border(),
                  subtitle: const Text('Checks at processing time'),
                  children: [
                    for (final check in checks.checks)
                      ListTile(
                        title: Text(check.consumerName),
                        subtitle: Text(switch (check.status) {
                          'passed' => 'Passed',
                          'failed' => 'Failed',
                          'warning' => 'Review',
                          'notChecked' => 'Not checked',
                          _ => 'Unknown',
                        }),
                      ),
                    for (final text in checks.limitations) Footnote(text),
                  ],
                ),
              ],
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: FilterChip(
                label: const Text('Changes only'),
                selected: changed,
                onSelected: (v) => setState(() => changed = v),
              ),
            ),
            InsetGroup(
              children: [
                for (final delta in fields)
                  if (!changed || delta.kind != ChangeKind.retained)
                    ListTile(
                      title: Text(delta.label),
                      subtitle: Text(delta.description),
                    ),
                if (fields.every(
                  (e) => changed && e.kind == ChangeKind.retained,
                ))
                  const ListTile(
                    title: Text('No differences reported in these fields.'),
                  ),
              ],
            ),
            const SectionLabel('Remaining file details'),
            const Footnote(
              'The file still needs details such as dimensions and color. Previews, private tags and unsupported metadata can remain. The list covers readable tags only.',
            ),
            if (busy) const LinearProgressIndicator(),
            if (failed)
              ActionRow(
                icon: CupertinoIcons.arrow_clockwise,
                title: 'Read the copy again',
                detail: 'Readback failed. The comparison above uses the saved receipt.',
                onTap: read,
              ),
            if (widget.store == null)
              const Footnote('Only saved inspection results are available.'),
            if (actual != null) ...[
              if (remaining.isNotEmpty)
                Footnote(
                  'Check these categories before sharing · ${remaining.join(', ')}',
                ),
              if (tags.isEmpty)
                const Footnote('No additional readable tags reported.'),
              if (tags.isNotEmpty) ...[
                TextField(
                  controller: filter,
                  decoration: InputDecoration(
                    hintText: MediaQuery.textScalerOf(context).scale(16) > 25
                        ? 'Search'
                        : 'Search tags',
                    prefixIcon: const Icon(CupertinoIcons.search),
                  ),
                  onChanged: (_) => setState(() {}),
                ),
                if (shown.isEmpty) const Footnote('No matches.'),
                for (final tag in shown)
                  ListTile(
                    title: Text(tag.name),
                    subtitle: SelectableText(tag.value),
                    leading:
                        Inspection.privacyCategory(tag.group, tag.name) == null
                        ? null
                        : Icon(CupertinoIcons.eye, color: colors.accent),
                  ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}
