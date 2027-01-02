// Dart · batch_screen.dart · Flutter · restart, recovery and early delivery
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../app_theme.dart';
import '../components/controls.dart';
import '../editor_controller.dart';
import '../media_bridge.dart' show changedSourceMessage;
import '../media_models.dart';
import '../media_preview.dart';
import 'save_screen.dart';
import 'delivery.dart';
import '../metadata_patch.dart';

String _summary(QueueItem item) {
  if (item.message != null && item.message!.isNotEmpty) return item.message!;
  return switch (item.stage) {
    WorkStage.pending => 'Waiting',
    WorkStage.running => 'Processing…',
    WorkStage.interrupted => 'Ready to resume',
    WorkStage.completed => item.reservedName ?? 'Ready to export',
    WorkStage.missing => 'Original unavailable',
    WorkStage.failed => 'Processing stopped',
    WorkStage.review => 'Check the previous copy',
    WorkStage.skipped => 'Skipped',
  };
}

// Processing is separate from delivery. Only a matching manual receipt can
// replace the review prompt. An automatic copy never counts as an export.
class _Handoff {
  const _Handoff(
    this.label, {
    this.uncertain = false,
    this.completed = false,
    this.failedSaves = 0,
    this.missing = false,
    this.canceled = false,
  });
  final String label;
  final bool uncertain;
  final bool completed;
  final int failedSaves;
  final bool missing;
  final bool canceled;

  bool get needsReview => uncertain || failedSaves > 0 || missing;

  static Map<String, _Handoff> fromQueue(
    EditorController c,
    Map<String, MediaSession> sessions,
  ) {
    if (c.bridge is! DeliveryService) return const {};
    final history = <String, List<SaveReceipt>>{};
    for (final r in c.receipts) {
      if (r.pending || r.destination != Destination.automatic) {
        (history[r.output] ??= []).add(r);
      }
    }
    final results = <String, _Handoff>{};
    for (final item in c.queue) {
      final s = sessions[item.sessionId];
      if (item.stage != WorkStage.completed ||
          s == null ||
          item.processingId == null ||
          !item.matches(s)) {
        continue;
      }
      final output = s.processing!;
      final entries = history[output.id] ?? const [];
      final name = output.outputDisplayName ?? item.reservedName;
      if (c.receiptIssue ||
          c.hasUnconfirmedDelivery(output.id) ||
          entries.any((r) => r.pending)) {
        results[s.id] = _Handoff(
          [?name, 'Check destination'].join('\n'),
          uncertain: true,
        );
        continue;
      }
      if (entries.isEmpty) continue;
      final recent = latestReceipts(entries);
      final completed = entries.any((r) => r.duplicateRisk);
      final label = [
        ?name,
        for (final receipt in recent) receipt.description,
        if (completed && recent.every((r) => !r.outcome.completed))
          'Earlier handoff confirmed',
        if (output.needsRecheck)
          'Check before saving again'
        else ...[
          if (output.integrity.needsAcknowledgment) 'Partially verified',
          if (output.integrity.hasAdditionalDetailsWarning)
            'Other details may have changed',
        ],
      ].join('\n');
      // A receipt can confirm an older save and still describe a failed
      // retry. Keep the duplicate guard independent of the latest badge.
      results[s.id] = _Handoff(
        label,
        completed: completed,
        failedSaves: recent
            .where((r) => r.outcome == SaveOutcome.failed)
            .length,
        missing: recent.any((r) => r.outcome == SaveOutcome.missing),
        canceled: recent.any((r) => r.outcome == SaveOutcome.canceled),
      );
    }
    return results;
  }
}

class BatchScreen extends StatelessWidget {
  const BatchScreen({super.key, required this.controller});
  final EditorController controller;

  static Future<void> open(BuildContext context, EditorController controller) =>
      Navigator.of(context).push<void>(
        MaterialPageRoute(builder: (_) => BatchScreen(controller: controller)),
      );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final c = controller, colors = AppTheme.of(context);
      final media = {for (final s in c.sessions) s.id: s};
      final rows = c.queue;
      final labels = projectLabels(rows.map((item) => media[item.sessionId]));
      final ready = c.queueCompletedCount;
      final handoffs = _Handoff.fromQueue(c, media);
      final review = handoffs.values.any((h) => h.uncertain);
      final failedSaves = handoffs.values.fold<int>(
        0,
        (count, row) => count + row.failedSaves,
      );
      final reviewIds = {
        for (final row in rows)
          if (row.stage == WorkStage.completed &&
              (handoffs[row.sessionId]?.needsReview == true ||
                  _copyNote(media[row.sessionId]?.processing) != null))
            row.sessionId,
      };
      final delivered =
          ready > 0 &&
          handoffs.values.where((h) => h.completed).length == ready;
      final mixedFormats =
          rows
              .map((r) => media[r.sessionId]?.inspection.kind.isImage)
              .whereType<bool>()
              .toSet()
              .length >
          1;
      Future<void> exportReady() async {
        if (c.bridge is DeliveryService ||
            c.completedCopies.any(
              (s) => s.processing!.integrity.needsAcknowledgment,
            )) {
          await SaveScreen.open(context, c, c.completedCopies);
        } else {
          await c.exportSelectedBatch(onlyReady: true);
        }
      }

      final attention = c.queueAttentionCount;
      final waiting = c.queueWaitingCount;
      final failed = c.queueFailedCount;
      final paused = waiting > 0;
      final changedSource =
          rows.length == 1 &&
          rows.single.canRetry &&
          rows.single.message == changedSourceMessage;
      final failure =
          c.statePersistenceError ??
          (failedSaves > 0 && c.error == 'The local media copy or session journal could not be accessed safely.'
              ? 'Couldn’t access local files. Check storage and try saving again.'
              : c.error);
      final working = c.operation == EditorOperation.processing;
      final available = !c.busy && c.ready;
      final status = working && c.cancellationRequested
          ? 'Stopping…'
          : working && c.finalizing
          ? 'Finishing…'
          : working
          ? (c.pauseRequested ? 'Pausing…' : 'Processing')
          : paused
          ? (rows.length == 1 ? 'Ready to resume' : 'Batch paused')
          : attention > 0
          ? (rows.length == 1 ? 'Check your file' : 'Check your files')
          : ready == 0
          ? (rows.length == 1 ? 'Edit stopped' : 'Batch stopped')
          : failedSaves > 0
          ? 'Review saves'
          : ready == 1
          ? 'Copy ready'
          : 'Copies ready';
      final key = waiting > 0
          ? 'resumeWaiting'
          : failed > 0
          ? 'retryFailures'
          : ready > 0
          ? 'saveReady'
          : 'closeQueue';
      final showPause =
          working &&
          !c.finalizing &&
          !c.cancellationRequested &&
          (c.canPause || c.pauseRequested);
      final label = working && c.cancellationRequested
          ? 'Stopping…'
          : working && c.finalizing
          ? c.progressLabel
          : working
          ? c.pauseRequested
                ? 'Pausing after this file'
                : c.canPause
                ? 'Pause after this file'
                : c.queueRunningCount == 1
                ? 'Processing last file…'
                : c.progressLabel
          : waiting > 0
          ? 'Resume $waiting ${waiting == 1 ? 'file' : 'files'}'
          : failed > 0
          ? 'Retry $failed failed ${failed == 1 ? 'file' : 'files'}'
          : ready > 0 && review
          ? 'Review save history'
          : delivered
          ? 'Save options'
          : ready > 0
          ? 'Export $ready ${ready == 1 ? 'copy' : 'copies'}'
          : 'Done';
      final attentionRows = rows.where((e) => e.needsHelp).toList();
      final regularRows = rows.where((e) => !e.needsHelp).toList();
      return Scaffold(
        appBar: AppBar(
          title: Text(rows.length == 1 ? 'Recovery' : 'Batch'),
          leading: IconButton(
            tooltip: 'Back',
            onPressed: () => Navigator.of(context).pop(),
            icon: const Icon(CupertinoIcons.chevron_back),
          ),
          actions: [
            PopupMenuButton<String>(
              tooltip: 'Batch options',
              icon: const Icon(CupertinoIcons.ellipsis_circle),
              onSelected: (choice) async {
                switch (choice) {
                  case 'ready':
                    await exportReady();
                  case 'retry':
                    await c.retryFailures();
                  case 'cancel':
                    await c.cancel();
                  case 'skip':
                    await _stop(context);
                  case 'refresh':
                    await c.initialize();
                  case 'review':
                    await _readPlan(context, rows);
                }
              },
              itemBuilder: (_) => [
                if (available && ready > 0)
                  PopupMenuItem(
                    value: 'ready',
                    child: Text('Export ready copies ($ready)'),
                  ),
                if (available && failed > 0)
                  const PopupMenuItem(
                    value: 'retry',
                    child: Text('Retry failures'),
                  ),
                if (rows.isNotEmpty)
                  const PopupMenuItem(
                    value: 'review',
                    child: Text('Review settings'),
                  ),
                if (working && !c.finalizing && !c.cancellationRequested)
                  const PopupMenuItem(
                    value: 'cancel',
                    child: Text('Interrupt current file'),
                  ),
                if (available && c.hasWorkToResume)
                  const PopupMenuItem(
                    value: 'skip',
                    child: Text('Skip unfinished files'),
                  ),
                if (!c.ready && !c.busy)
                  const PopupMenuItem(
                    value: 'refresh',
                    child: Text('Reload history'),
                  ),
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
                  if (failure != null &&
                      !(changedSource && failure == changedSourceMessage))
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: MediaQuery.sizeOf(context).height * .26,
                      ),
                      child: SingleChildScrollView(
                        primary: false,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 6,
                        ),
                        child: Semantics(
                          liveRegion: true,
                          child: Text(
                            failure,
                            style: TextStyle(fontSize: 14, color: colors.error),
                          ),
                        ),
                      ),
                    ),
                  Expanded(
                    child: ListView(
                      key: const PageStorageKey('work-items'),
                      padding: const EdgeInsets.fromLTRB(18, 10, 18, 24),
                      children: [
                        Semantics(
                          header: true,
                          liveRegion: true,
                          child: Text(
                            status,
                            style: const TextStyle(
                              fontSize: 25,
                              fontWeight: FontWeight.w700,
                              letterSpacing: -.6,
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        Wrap(
                          alignment: WrapAlignment.spaceBetween,
                          runSpacing: 6,
                          spacing: 8,
                          children: [
                            Text(
                              failedSaves > 0
                                  ? '$ready of ${rows.length} processed'
                                  : '$ready of ${rows.length} ready',
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              [
                                if (waiting > 0) '$waiting waiting',
                                if (failedSaves > 0)
                                  failedSaves == 1
                                      ? '1 save failed'
                                      : '$failedSaves saves failed',
                                if (attention > 0)
                                  attention == 1
                                      ? '1 needs help'
                                      : '$attention need help',
                                if (rows.any(
                                  (e) => e.stage == WorkStage.skipped,
                                ))
                                  '${rows.where((e) => e.stage == WorkStage.skipped).length} skipped',
                              ].join(' · '),
                              style: TextStyle(
                                color: colors.muted,
                                fontSize: 13,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        _BatchProgress(
                          items: rows,
                          reviewIds: reviewIds,
                          canceledIds: {
                            for (final e in handoffs.entries)
                              if (e.value.canceled) e.key,
                          },
                        ),
                        if (rows.isNotEmpty) ...[
                          const SizedBox(height: 18),
                          InsetGroup(
                            children: [
                              ActionRow(
                                icon: CupertinoIcons.shuffle,
                                title: rows.length == 1
                                    ? 'Saved edits'
                                    : mixedFormats
                                    ? 'Batch edits'
                                    : hasOverrides(rows)
                                    ? 'Per-file edits'
                                    : 'Shared edits',
                                detail: rows.length == 1
                                    ? 'Original file kept'
                                    : 'Original files kept',
                                value: 'View',
                                onTap: () => _readPlan(context, rows),
                              ),
                            ],
                          ),
                        ],
                        if (failure == null &&
                            !c.finalizing &&
                            !c.showingBatchTotals &&
                            c.notice != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 12),
                            child: Semantics(
                              liveRegion: true,
                              child: Text(
                                c.notice!,
                                style: TextStyle(
                                  fontSize: 14,
                                  color: colors.muted,
                                ),
                              ),
                            ),
                          ),
                        if (ready > 0 && (waiting + failed > 0) && available)
                          TextButton.icon(
                            key: const Key('exportPartial'),
                            onPressed: exportReady,
                            label: Text('Export ready copies ($ready)'),
                            icon: const Icon(CupertinoIcons.folder),
                          ),
                        if (attentionRows.isNotEmpty) ...[
                          const SectionLabel('Needs attention'),
                          for (final item in attentionRows)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 10),
                              child: BatchFileRow(
                                item: item,
                                source: media[item.sessionId],
                                controller: c,
                                displayLabel: labels[item.sessionId],
                                expanded: true,
                              ),
                            ),
                        ],
                        if (regularRows.isNotEmpty) ...[
                          const SectionLabel('Files'),
                          for (final (index, item) in regularRows.indexed)
                            _FileCell(
                              key: ValueKey(item.sessionId),
                              first: index == 0,
                              last: index == regularRows.length - 1,
                              child: BatchFileRow(
                                item: item,
                                source: media[item.sessionId],
                                controller: c,
                                displayLabel: labels[item.sessionId],
                                handoff: handoffs[item.sessionId]?.label,
                                checkHandoff:
                                    handoffs[item.sessionId]?.needsReview ??
                                    false,
                                canceled:
                                    handoffs[item.sessionId]?.canceled ?? false,
                              ),
                            ),
                        ],
                      ],
                    ),
                  ),
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: MediaQuery.sizeOf(context).height * .32,
                    ),
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(18, 10, 18, 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (!changedSource || working)
                            MainAction(
                              key: Key(
                                working
                                    ? (showPause
                                          ? 'pauseBatch'
                                          : 'processingBatch')
                                    : key,
                              ),
                              label: label,
                              icon: working && c.cancellationRequested
                                  ? CupertinoIcons.stop
                                  : working
                                  ? (showPause
                                        ? CupertinoIcons.pause
                                        : CupertinoIcons.hourglass)
                                  : waiting > 0
                                  ? CupertinoIcons.play
                                  : failed > 0
                                  ? CupertinoIcons.refresh
                                  : ready > 0
                                  ? CupertinoIcons.folder
                                  : CupertinoIcons.check_mark,
                              onPressed: working
                                  ? (c.canPause ? c.pauseAfterCurrent : null)
                                  : !available
                                  ? null
                                  : waiting > 0
                                  ? c.resumeWaiting
                                  : failed > 0
                                  ? c.retryFailures
                                  : ready > 0
                                  ? exportReady
                                  : () => Navigator.pop(context),
                            ),
                          Footnote(
                            c.statePersistenceError != null
                                ? 'Leave the app open until progress can be saved.'
                                : paused && ready > 0 && !working
                                ? 'Finished copies will stay unchanged.'
                                : 'Progress is saved on this iPhone.',
                            centered: true,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );

  bool hasOverrides(List<QueueItem> rows) =>
      rows.any((e) => !e.patch.equivalent(rows.first.patch));

  Future<void> _stop(BuildContext context) async {
    final confirm = await showCupertinoDialog<bool>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: const Text('Skip unfinished files?'),
        content: const Text(
          'Keep originals and finished copies. Skipped files need a new edit.',
        ),
        actions: [
          CupertinoDialogAction(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          CupertinoDialogAction(
            isDestructiveAction: true,
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Skip files'),
          ),
        ],
      ),
    );
    if (confirm == true) await controller.skipRemaining();
  }
}

Future<void> _readPlan(
  BuildContext context,
  List<QueueItem> rows,
) => showModalBottomSheet<void>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (context) => FractionallySizedBox(
    heightFactor: .74,
    child: SafeArea(
      child: ListView.builder(
        padding: const EdgeInsets.fromLTRB(20, 6, 20, 24),
        itemCount: rows.length + 1,
        itemBuilder: (context, position) {
          if (position == 0) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  rows.length == 1 ? 'Saved edits' : 'Batch settings',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const Footnote(
                  'These values stay the same when you resume or retry.',
                ),
              ],
            );
          }
          final index = position - 1;
          final item = rows[index];
          return ExpansionTile(
            key: PageStorageKey(item.sessionId),
            initiallyExpanded: rows.length == 1,
            title: FileLabel(item.reservedName ?? 'File ${index + 1}'),
            subtitle: Text(
              item.automaticSave
                  ? 'Auto-save verified copies'
                  : 'Save manually',
            ),
            children: [
              for (final entry in item.patch.values.entries)
                ListTile(
                  title: Text(fieldTitle(entry.key)),
                  // The text has its own scroll offset. Never read the parent
                  // expansion flag back as a scroll position.
                  subtitle: SelectableText(
                    entry.value.toString(),
                    key: PageStorageKey('value-${entry.key}'),
                  ),
                ),
              for (final key in item.patch.removals)
                ListTile(
                  title: Text(fieldTitle(key)),
                  subtitle: const Text('Remove'),
                ),
            ],
          );
        },
      ),
    ),
  ),
);

String fieldTitle(String key) =>
    metadataFields.where((e) => e.key == key).firstOrNull?.label ?? key;

/// One independently mounted row still looks like part of an inset group.
/// Large queues retain only the viewport and scroll cache of preview widgets.
class _FileCell extends StatelessWidget {
  const _FileCell({
    super.key,
    required this.first,
    required this.last,
    required this.child,
  });
  final bool first, last;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    const corner = Radius.circular(17);
    return Material(
      color: AppTheme.of(context).surface,
      borderRadius: BorderRadius.vertical(
        top: first ? corner : Radius.zero,
        bottom: last ? corner : Radius.zero,
      ),
      clipBehavior: first || last ? Clip.antiAlias : Clip.none,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!first) const Divider(height: 1, thickness: .5, indent: 70),
          child,
        ],
      ),
    );
  }
}

class _BatchProgress extends StatelessWidget {
  const _BatchProgress({
    required this.items,
    required this.reviewIds,
    required this.canceledIds,
  });
  final Set<String> reviewIds, canceledIds;
  final List<QueueItem> items;
  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context);
    if (items.isEmpty) return const SizedBox.shrink();
    final colors = <Color>[
      for (final row in items)
        row.stage == WorkStage.completed
            ? reviewIds.contains(row.sessionId)
                  ? c.warning
                  : canceledIds.contains(row.sessionId)
                  ? c.muted
                  : c.success
            : row.needsHelp
            ? c.warning
            : row.stage == WorkStage.running
            ? c.accent
            : c.border,
    ];
    return SizedBox(
      height: 7,
      width: double.infinity,
      child: CustomPaint(
        key: const Key('batchProgress'),
        painter: _ProgressSegments(colors),
      ),
    );
  }
}

class _ProgressSegments extends CustomPainter {
  const _ProgressSegments(this.colors);
  final List<Color> colors;

  @override
  void paint(Canvas canvas, Size size) {
    if (colors.isEmpty || size.isEmpty) return;
    final width = size.width / colors.length;
    final inset =
        (colors.length > 40
                ? 0.25
                : colors.length > 20
                ? 0.75
                : 1.5)
            .clamp(0.0, width / 4);
    final brush = Paint();
    for (final (index, color) in colors.indexed) {
      brush.color = color;
      final rect = Rect.fromLTWH(
        index * width + inset,
        0,
        width - 2 * inset,
        size.height,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, Radius.circular(size.height / 2)),
        brush,
      );
    }
  }

  @override
  bool shouldRepaint(_ProgressSegments oldDelegate) {
    if (colors.length != oldDelegate.colors.length) return true;
    for (var i = 0; i < colors.length; i++) {
      if (colors[i] != oldDelegate.colors[i]) return true;
    }
    return false;
  }
}

String? _copyNote(Processing? output) {
  if (output == null || output.needsRecheck || output.integrity.hasMismatch) {
    return 'Check copy';
  }
  if (output.integrity.needsAcknowledgment) return 'Check limitations';
  if (output.integrity.hasAdditionalDetailsWarning) return 'Review details';
  return null;
}

class BatchFileRow extends StatelessWidget {
  const BatchFileRow({
    super.key,
    required this.item,
    required this.source,
    required this.controller,
    this.expanded = false,
    this.handoff,
    this.displayLabel,
    this.checkHandoff = false,
    this.canceled = false,
  });
  final QueueItem item;
  final MediaSession? source;
  final EditorController controller;
  final bool expanded;
  final String? handoff, displayLabel;
  final bool checkHandoff, canceled;

  Future<void> _locate(BuildContext context) async {
    final photos = await showCupertinoModalPopup<bool>(
      context: context,
      builder: (ctx) => CupertinoActionSheet(
        title: const Text('Locate original'),
        message: const Text(
          'Select the unedited file. We’ll check that it matches before using the saved edits.',
        ),
        actions: [
          CupertinoActionSheetAction(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Photos'),
          ),
          CupertinoActionSheetAction(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Files'),
          ),
        ],
        cancelButton: CupertinoActionSheetAction(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Cancel'),
        ),
      ),
    );
    if (photos != null) {
      await controller.reconnectFile(item.sessionId, photos: photos);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context), s = source;
    final ready = item.stage == WorkStage.completed;
    final missing = item.stage == WorkStage.missing;
    final note = ready ? _copyNote(s?.processing) : null;
    final status = checkHandoff
        ? CupertinoIcons.exclamationmark_circle
        : note != null
        ? CupertinoIcons.info_circle
        : canceled
        ? CupertinoIcons.minus_circle
        : ready
        ? CupertinoIcons.checkmark_circle
        : item.needsHelp
        ? CupertinoIcons.exclamationmark_circle
        : item.stage == WorkStage.skipped
        ? CupertinoIcons.minus_circle
        : CupertinoIcons.clock;
    final available = !controller.busy && controller.ready;
    final name = FileLabel(
      displayLabel ?? s?.displayName ?? item.reservedName ?? 'Missing original',
      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
    );
    final summary = handoff ?? _summary(item);
    final detailStyle = TextStyle(color: c.muted, fontSize: 13, height: 1.3);
    final detail = ready && (handoff != null || summary == item.reservedName)
        ? FileLabel(summary, style: detailStyle)
        : Text(summary, style: detailStyle);
    final badge = item.stage == WorkStage.running
        ? const CupertinoActivityIndicator()
        : Icon(
            status,
            semanticLabel: ready && !checkHandoff && !canceled
                ? note ?? 'Ready'
                : null,
            size: 21,
            color: checkHandoff || note != null || item.needsHelp
                ? c.warning
                : ready && !canceled
                ? c.success
                : c.muted,
          );
    final main = InkWell(
      onTap: () => _readPlan(context, [item]),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: LayoutBuilder(
          builder: (context, box) {
            // Reserve a full line for the filename when preview, badge and
            // gaps leave less than twelve ems beside the thumbnail.
            final stack =
                box.maxWidth - 85 <
                12 * MediaQuery.textScalerOf(context).scale(15);
            final row = Row(
              children: [
                if (s != null)
                  MediaPreview(
                    session: s,
                    height: 44,
                    width: 44,
                    fit: BoxFit.cover,
                    borderRadius: BorderRadius.circular(10),
                  )
                else
                  SizedBox.square(
                    dimension: 44,
                    child: Icon(CupertinoIcons.folder, color: c.muted),
                  ),
                const SizedBox(width: 12),
                Expanded(
                  child: stack
                      ? detail
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [name, const SizedBox(height: 3), detail],
                        ),
                ),
                const SizedBox(width: 8),
                badge,
              ],
            );
            if (!stack) return row;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [name, const SizedBox(height: 6), row],
            );
          },
        ),
      ),
    );
    if (!expanded) return main;
    final canReconnect = item.canReconnect;
    final check =
        item.stage == WorkStage.review && s != null && item.matches(s);
    return InsetGroup(
      children: [
        main,
        if (!canReconnect && missing ||
            !check && item.stage == WorkStage.review)
          const Padding(
            padding: EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: Footnote(
              'This earlier edit can’t be matched automatically. Check Files for a saved copy before starting a new edit.',
            ),
          ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Wrap(
            alignment: WrapAlignment.spaceEvenly,
            children: [
              if (item.canRetry)
                TextButton(
                  key: ValueKey('retry-${item.sessionId}'),
                  onPressed: available
                      ? () => controller.retryFile(item.sessionId)
                      : null,
                  child: const Text('Retry this file'),
                ),
              if (canReconnect)
                TextButton(
                  key: ValueKey('locate-${item.sessionId}'),
                  onPressed: available ? () => _locate(context) : null,
                  child: const Text('Locate original'),
                ),
              if (check)
                TextButton(
                  onPressed: available
                      ? () => controller.useExistingCopy(item.sessionId)
                      : null,
                  child: const Text('Check copy'),
                ),
              TextButton(
                key: ValueKey('skip-${item.sessionId}'),
                onPressed: available
                    ? () async {
                        final confirm = await showCupertinoDialog<bool>(
                          context: context,
                          builder: (ctx) => CupertinoAlertDialog(
                            title: const Text('Skip this file?'),
                            content: const Text(
                              'The original will stay unchanged. You can edit it again separately.',
                            ),
                            actions: [
                              CupertinoDialogAction(
                                onPressed: () => Navigator.pop(ctx, false),
                                child: const Text('Cancel'),
                              ),
                              CupertinoDialogAction(
                                onPressed: () => Navigator.pop(ctx, true),
                                isDestructiveAction: true,
                                child: const Text('Skip file'),
                              ),
                            ],
                          ),
                        );
                        if (confirm == true) {
                          await controller.skipJob(item.sessionId);
                        }
                      }
                    : null,
                child: const Text('Skip'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
