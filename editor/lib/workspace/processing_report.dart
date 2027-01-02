// Dart · processing_report.dart · Flutter · integrity checks and metadata comparison
part of '../metadata_form.dart';

extension _ProcessingReport on _MetadataFormState {
  bool _activeReport(Processing report) =>
      mounted &&
      _selectionMatchesSource &&
      (widget.batch || !widget.controller.isBatchMode) &&
      !widget.controller.busy &&
      widget.controller.ready &&
      widget.controller.selected?.processing?.id == report.id;

  Widget _buildProcessingResults(BuildContext context, Processing output) {
    final controller = widget.controller;
    if (output.needsRecheck && !output.integrity.hasMismatch) {
      return const Padding(
        padding: EdgeInsets.all(16),
        child: Text(
          'Open Save options to check this copy again before saving.',
        ),
      );
    }
    final isMismatch = output.integrity.hasMismatch;
    final needsAck = output.integrity.needsAcknowledgment && !isMismatch;
    final hasWarning = output.integrity.hasAdditionalDetailsWarning;
    final showStorage =
        !isMismatch &&
        (output.autoExportFolder != null ||
            (!controller.receiptIssue &&
                !controller.hasUnconfirmedDelivery(output.id) &&
                !controller
                    .receiptsFor(output.id)
                    .any((r) => r.pending || r.duplicateRisk)));
    final title = isMismatch
        ? 'Integrity Check Failed'
        : (output.outputDisplayName ?? 'Processing Succeeded');
    final label = Text(
      title,
      style: TextStyle(
        fontSize: 16,
        fontWeight: FontWeight.w700,
        color: isMismatch
            ? AppTheme.of(context).error
            : AppTheme.of(context).text,
      ),
    );
    return Container(
      margin: const EdgeInsets.only(top: 20),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: isMismatch
            ? AppTheme.of(context).errorSurface
            : AppTheme.of(context).surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isMismatch
              ? AppTheme.of(context).errorBorder
              : AppTheme.of(context).border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                isMismatch
                    ? Icons.error_outline_rounded
                    : hasWarning || needsAck
                    ? Icons.info_outline_rounded
                    : Icons.check_circle_outline_rounded,
                color: isMismatch
                    ? AppTheme.of(context).error
                    : hasWarning || needsAck
                    ? AppTheme.of(context).warning
                    : AppTheme.of(context).accent,
                size: 22,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: RegExp(r'^IMG_\d{4}\.[a-zA-Z]{3,4}$').hasMatch(title)
                    ? FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: AlignmentDirectional.centerStart,
                        child: label,
                      )
                    : label,
              ),
            ],
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppTheme.of(context).raised,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${output.inspection.kind.label} · ${output.inspection.sizeLabel}',
                  style: TextStyle(
                    color: AppTheme.of(context).muted,
                    fontSize: 12,
                  ),
                ),
                if (isMismatch && output.outputDisplayName != null)
                  Text(output.outputDisplayName!),
                if (showStorage) ...[
                  const SizedBox(height: 8),
                  Divider(height: 1, color: AppTheme.of(context).border),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Icon(
                        output.autoExportFolder == null
                            ? Icons.phone_iphone_outlined
                            : Icons.folder_outlined,
                        size: 16,
                        color: AppTheme.of(context).accent,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          output.autoExportFolder == null
                              ? needsAck && !controller.acknowledged
                                    ? 'Held in the app. Review the checks, then choose where to save.'
                                    : 'Held in the app. Choose where to save your copy.'
                              : 'Saved to: ${output.autoExportFolder}',
                          style: TextStyle(
                            fontSize: 11,
                            color: AppTheme.of(context).muted,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          _buildMetadataDiffCard(context, widget.session, output),
          if (widget.fillAvailableSpace)
            _openComparison(widget.session, output),
          if (hasWarning) ...[
            const SizedBox(height: 12),
            Text(
              'Some other file details may have changed. You can export this copy. Your original is unchanged.',
              key: const Key('additionalDetailsWarning'),
              style: TextStyle(
                color: AppTheme.of(context).warning,
                fontSize: 13,
              ),
            ),
          ],
          if (isMismatch) ...[
            const SizedBox(height: 12),
            Text(
              'A preservation check failed. Export blocked.',
              style: TextStyle(color: AppTheme.of(context).error, fontSize: 13),
            ),
          ],
          if (hasWarning ||
              needsAck ||
              isMismatch ||
              controller.preferences.expandChecks)
            _integritySummary(output.integrity, output.id),
          if (needsAck) ...[
            if (output.integrity.limitations.isEmpty)
              const Footnote(
                'Some checks couldn’t run. Review the details before saving.',
              ),
            for (final text in output.integrity.limitations)
              Footnote(output.integrity.limitationSummary(text)),
            Material(
              key: _checkAnchor,
              color: Colors.transparent,
              child: CheckboxListTile(
                key: const Key('acknowledge'),
                contentPadding: EdgeInsets.zero,
                value: controller.acknowledged,
                onChanged: controller.busy
                    ? null
                    : (v) {
                        if (_activeReport(output)) {
                          controller.acknowledge(v ?? false);
                        }
                      },
                title: const Text(
                  'I accept these limitations',
                  style: TextStyle(fontSize: 13),
                ),
              ),
            ),
          ],
          const SizedBox(height: 16),
          if (!widget.fillAvailableSpace) ...[
            FilledButton.icon(
              key: const Key('exportFiles'),
              onPressed: controller.canExport
                  ? () {
                      if (_activeReport(output)) controller.exportFiles();
                    }
                  : null,
              icon: const Icon(Icons.folder_shared_outlined, size: 18),
              label: const Text('Export to Files', textAlign: TextAlign.center),
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              key: const Key('shareFiles'),
              onPressed: controller.canExport
                  ? () {
                      if (_activeReport(output)) controller.shareFiles();
                    }
                  : null,
              icon: const Icon(Icons.ios_share_rounded, size: 18),
              label: const Text('Share copy', textAlign: TextAlign.center),
            ),
          ],
          const SizedBox(height: 10),
          OutlinedButton.icon(
            key: const Key('openICloud'),
            onPressed: controller.busy ? null : controller.openICloud,
            icon: const Icon(Icons.cloud_upload_outlined, size: 18),
            label: const Text('Open iCloud Photos'),
          ),
          const SizedBox(height: 6),
          Text(
            'Upload the exported file in Safari, then let it sync to Photos.',
            textAlign: TextAlign.center,
            style: TextStyle(color: AppTheme.of(context).muted, fontSize: 11),
          ),
          const SizedBox(height: 14),
          const WorkflowNote(),
          const SizedBox(height: 12),
          TextButton.icon(
            onPressed: controller.busy ? null : () => controller.select(null),
            icon: const Icon(Icons.add_photo_alternate_outlined, size: 18),
            label: const Text('Process another file'),
          ),
        ],
      ),
    );
  }

  String _fieldLabel(String key) =>
      metadataFields
          .where((field) => field.key == key)
          .map((field) => field.label)
          .firstOrNull ??
      key;

  Widget _openComparison(MediaSession source, Processing result) {
    final service = widget.controller.bridge;
    return ActionRow(
      key: Key('compare-${result.id}'),
      icon: CupertinoIcons.rectangle_on_rectangle,
      title: 'Compare original and copy',
      detail: 'Changed fields and remaining details',
      onTap: widget.controller.busy
          ? null
          : () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => CompareCopy(
                  source: source,
                  output: result,
                  store: service is WorkspaceStorage
                      ? service as WorkspaceStorage
                      : null,
                ),
              ),
            ),
    );
  }

  String _integrityStatusLabel(IntegrityReport report) => report.hasMismatch
      ? 'Verification failed'
      : report.hasAdditionalDetailsWarning
      ? 'Some other file details may have changed'
      : report.needsAcknowledgment
      ? 'Verification limited'
      : 'Verification passed';

  Widget _integritySummary(IntegrityReport report, String outputId) =>
      ExpansionTile(
        key: ValueKey('batchIntegrityDetails-$outputId'),
        initiallyExpanded: widget.controller.preferences.expandChecks,
        title: const Text('Details', style: TextStyle(fontSize: 13)),
        tilePadding: const EdgeInsets.symmetric(horizontal: 16),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        shape: const Border(),
        collapsedShape: const Border(),
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final check in report.checks)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    '${check.consumerName}: ${check.status} — ${check.detail}',
                    style: TextStyle(
                      color: AppTheme.of(context).muted,
                      fontSize: 12,
                    ),
                  ),
                ),
              for (final limitation in report.limitations)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    'Limitation: $limitation',
                    style: TextStyle(
                      color: AppTheme.of(context).warning,
                      fontSize: 12,
                    ),
                  ),
                ),
            ],
          ),
        ],
      );

  Widget _buildMetadataDiffCard(
    BuildContext context,
    MediaSession source,
    Processing output,
  ) {
    final original = source.inspection.metadata;
    final processed = output.inspection.metadata;
    final removals = output.metadataPatch?.removals ?? <String>[];

    final changed = <String, (String, String)>{};
    for (final entry in processed.entries) {
      final origVal = original[entry.key];
      if (origVal != null && origVal != entry.value) {
        changed[entry.key] = (origVal, entry.value);
      } else if (origVal == null &&
          (output.metadataPatch?.values.containsKey(entry.key) ?? false)) {
        changed[entry.key] = ('(none)', entry.value);
      }
    }

    final preserved = <String>[];
    for (final entry in processed.entries) {
      if (!changed.containsKey(entry.key) &&
          original[entry.key] == entry.value) {
        preserved.add(entry.key);
      }
    }

    return Container(
      margin: const EdgeInsets.only(top: 12),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppTheme.of(context).border),
      ),
      child: Material(
        color: AppTheme.of(context).raised,
        child: Theme(
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            key: const Key('metadataDiffTile'),
            tilePadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 2,
            ),
            title: Row(
              children: [
                Icon(
                  Icons.compare_arrows_rounded,
                  color: AppTheme.of(context).accent,
                  size: 18,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Metadata changes',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.of(context).text,
                    ),
                  ),
                ),
              ],
            ),
            subtitle: Text(
              '${changed.length} changed · ${removals.length} removed · ${preserved.length} preserved',
              style: TextStyle(fontSize: 11, color: AppTheme.of(context).muted),
            ),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Divider(color: AppTheme.of(context).border, height: 1),
                    const SizedBox(height: 8),
                    if (changed.isNotEmpty) ...[
                      Text(
                        'CHANGED / ADDED',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.5,
                          color: AppTheme.of(context).accent,
                        ),
                      ),
                      const SizedBox(height: 4),
                      for (final entry in changed.entries)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${entry.key}: ',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: AppTheme.of(context).muted,
                                ),
                              ),
                              Expanded(
                                child: Text(
                                  '${entry.value.$1}  ➔  ${entry.value.$2}',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontFamily: 'monospace',
                                    color: AppTheme.of(context).success,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      const SizedBox(height: 8),
                    ],
                    if (removals.isNotEmpty) ...[
                      Text(
                        'REMOVED',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.5,
                          color: AppTheme.of(context).error,
                        ),
                      ),
                      const SizedBox(height: 4),
                      for (final key in removals)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Row(
                            children: [
                              Icon(
                                Icons.remove_circle_outline,
                                size: 12,
                                color: AppTheme.of(context).error,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                key,
                                style: TextStyle(
                                  fontSize: 11,
                                  color: AppTheme.of(context).error,
                                ),
                              ),
                            ],
                          ),
                        ),
                      const SizedBox(height: 8),
                    ],
                    if (preserved.isNotEmpty) ...[
                      Text(
                        'PRESERVED (${preserved.length} tags unchanged)',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.5,
                          color: AppTheme.of(context).muted,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        preserved.join(', '),
                        style: TextStyle(
                          fontSize: 11,
                          color: AppTheme.of(context).muted,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
