// Dart · history_screen.dart · Flutter · private projects and recovery
import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../app_theme.dart';
import '../components/controls.dart';
import '../editor_controller.dart';
import '../media_models.dart';
import '../metadata_patch.dart';
import '../settings_destinations.dart';
import 'batch_screen.dart';
import 'delivery.dart';
import 'history.dart';
import 'import_feedback.dart';
import 'post_review.dart';
import 'review.dart';
import 'save_screen.dart';
import 'storage.dart';

/// Shared by project history and the last recorded issue in Settings.
String formatActivityTime(BuildContext context, DateTime time) {
  final local = time.toLocal();
  final date = MaterialLocalizations.of(context).formatShortDate(local);
  final clock = TimeOfDay.fromDateTime(local)
      .format(context)
      .replaceAll(' ', '\u00a0');
  return '$date, $clock';
}

String _title(BuildContext context, ProcessingRun entry) {
  final count = entry.files.length;
  final separator = MediaQuery.textScalerOf(context).scale(16) > 21
      ? '\n'
      : ' · ';
  return '$count ${count == 1 ? 'file' : 'files'}$separator${formatActivityTime(context, entry.started)}';
}

class HistoryScreen extends StatelessWidget {
  const HistoryScreen({super.key, required this.controller, this.onOpenEditor});
  final EditorController controller;
  final VoidCallback? onOpenEditor;
  @override
  Widget build(BuildContext context) {
    final c = controller;
    return SettingsDestination(
      title: 'History & storage',
      controller: c,
      builder: (context) {
        final entries = c.activity.entries;
        final enabled = c.ready && !c.busy;
        return [
          if (c.hasWorkToResume || c.hasPendingDestination) ...[
            const SectionLabel('Needs attention'),
            InsetGroup(
              children: [
                if (c.hasPendingDestination)
                  ActionRow(
                    icon: CupertinoIcons.exclamationmark_circle,
                    title: 'Check a save',
                    detail: 'Look for the copy before sending it again.',
                    onTap: enabled
                        ? () async {
                            if (c.receiptIssue) await c.refreshDeliveries();
                            if (!context.mounted ||
                                c.receiptIssue ||
                                c.unconfirmedSaves.isEmpty) {
                              return;
                            }
                            final ids = c.unconfirmedSaves
                                .map((s) => s.output)
                                .toSet();
                            final items = c.sessions
                                .where((s) => ids.contains(s.processing?.id))
                                .toList();
                            await SaveScreen.open(
                              context,
                              c,
                              items,
                              start: c.unconfirmedSaves.first.destination,
                            );
                          }
                        : null,
                  ),
                if (c.hasWorkToResume)
                  ActionRow(
                    key: const Key('resumeActivity'),
                    icon: CupertinoIcons.arrow_clockwise_circle,
                    title: 'Continue previous work',
                    detail:
                        '${c.queueCompletedCount} ready · ${c.queueWaitingCount} waiting · ${c.queueAttentionCount} to check',
                    onTap: enabled ? () => BatchScreen.open(context, c) : null,
                  ),
              ],
            ),
          ],
          const SectionLabel('On this iPhone'),
          InsetGroup(
            children: [
              if (c.bridge is WorkspaceStorage)
                ActionRow(
                  key: const Key('storageDetails'),
                  icon: CupertinoIcons.device_phone_portrait,
                  title: 'Storage',
                  detail: 'Space, previews and temporary files',
                  onTap: enabled
                      ? () => Navigator.push<void>(
                          context,
                          MaterialPageRoute(
                            builder: (_) => StorageDetails(controller: c),
                          ),
                        )
                      : null,
                ),
              ActionRow(
                key: const Key('retentionDetails'),
                icon: CupertinoIcons.time,
                title: 'What to keep',
                detail: c.activity.limit == 0
                    ? 'History off · recovery on'
                    : '${c.activity.limit} recent edits · ${c.activity.versions} previous ${c.activity.versions == 1 ? 'copy' : 'copies'} per file',
                onTap: enabled
                    ? () => Navigator.push<void>(
                        context,
                        MaterialPageRoute(
                          builder: (_) => RetentionScreen(controller: c),
                        ),
                      )
                    : null,
              ),
              if (c.bridge is VersionStore &&
                  c.sessions.any((s) => s.previous.isNotEmpty))
                ActionRow(
                  key: const Key('versionDetails'),
                  icon: CupertinoIcons.doc_on_doc,
                  title: 'Earlier copies',
                  detail: 'Reopen a previous edit after checking it.',
                  onTap: enabled
                      ? () => Navigator.push<void>(
                          context,
                          MaterialPageRoute(
                            builder: (_) => VersionsScreen(controller: c),
                          ),
                        )
                      : null,
                ),
            ],
          ),
          const SectionLabel('Recent edits'),
          if (c.activity.damaged > 0)
            const Footnote(
              'An earlier entry could not be read. Other edits are still available.',
            ),
          if (entries.isEmpty)
            Footnote(
              c.activity.limit == 0
                  ? 'History is off. Unfinished work is still recoverable.'
                  : 'Your recent edits and save results will appear here.',
            ),
          for (final entry in entries)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: InsetGroup(
                children: [
                  ActionRow(
                    key: Key('run_${entry.id}'),
                    icon: entry.issues > 0 || entry.pending > 0
                        ? CupertinoIcons.exclamationmark_circle
                        : entry.files.length > 1
                        ? CupertinoIcons.square_stack
                        : CupertinoIcons.photo,
                    title: _title(context, entry),
                    detail: [
                      ?entry.presetLabel(c.presets),
                      entry.summary,
                    ].join('\n'),
                    iconColor: entry.issues > 0 || entry.pending > 0
                        ? AppTheme.of(context).warning
                        : null,
                    onTap: enabled
                        ? () async {
                            final open = await Navigator.push<bool>(
                              context,
                              MaterialPageRoute(
                                builder: (_) =>
                                    RunDetails(controller: c, id: entry.id),
                              ),
                            );
                            if (open == true && context.mounted) {
                              Navigator.pop(context);
                              onOpenEditor?.call();
                            }
                          }
                        : null,
                  ),
                ],
              ),
            ),
          if (entries.isNotEmpty)
            TextButton(
              key: const Key('clearHistory'),
              onPressed: enabled
                  ? () => confirmSettingsAction(
                      context,
                      c,
                      title: 'Clear history?',
                      body: 'Remove recent edit summaries. Your private files, exports, presets and unfinished work stay in place.',
                      action: 'Clear history',
                      confirmKey: const Key('clearHistoryConfirm'),
                      onConfirm: () => c.preferencesForHistory(clear: true),
                    )
                  : null,
              child: Text(
                'Clear history',
                style: TextStyle(color: AppTheme.of(context).error),
              ),
            ),
        ];
      },
    );
  }
}

class RunDetails extends StatelessWidget {
  const RunDetails({super.key, required this.controller, required this.id});
  final EditorController controller;
  final String id;
  Future<void> _reuse(BuildContext context, ProcessingRun entry) async {
    final c = controller;
    final choose = c.selected == null || c.selected?.processing != null;
    final choice = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(18, 0, 18, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SectionLabel('Reuse shared settings'),

              InsetGroup(
                children: [
                  if (!choose)
                    ActionRow(
                      key: const Key('reuseCurrent'),
                      icon: CupertinoIcons.pencil,
                      title: 'Use in current edit',
                      onTap: () => Navigator.pop(ctx, 'here'),
                    ),
                  if (c.selected == null) ...[
                    ActionRow(
                      key: const Key('reusePhotos'),
                      icon: CupertinoIcons.photo,
                      title: 'Choose from Photos',
                      onTap: () => Navigator.pop(ctx, 'photos'),
                    ),
                    ActionRow(
                      key: const Key('reuseFiles'),
                      icon: CupertinoIcons.folder,
                      title: 'Browse Files',
                      onTap: () => Navigator.pop(ctx, 'files'),
                    ),
                  ] else if (choose)
                    const Padding(
                      padding: EdgeInsets.all(14),
                      child: Footnote(
                        'Return to Home after reviewing your current copy.',
                      ),
                    ),
                ],
              ),
              const Footnote(
                'Reuses shared changes and removals. Location and description values stay out. Review dates and camera details.',
              ),
            ],
          ),
        ),
      ),
    );
    if (!context.mounted || choice == null) return;
    final rev = c.presetRevision;
    await c.useRun(entry, photos: choice == 'here' ? null : choice == 'photos');
    if (context.mounted && c.presetRevision != rev) {
      Navigator.pop(context, true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = controller;
    return SettingsDestination(
      title: 'Edit details',
      controller: c,
      builder: (context) {
        final entry = c.activity.entries.where((e) => e.id == id).firstOrNull;
        if (entry == null) {
          return [const Footnote('This entry is no longer in history.')];
        }
        final copies = c.currentResults(entry);
        final ready = c.ready && !c.busy;
        final live = entry.id == c.activity.active;
        final restorable = entry.reusable;
        final involved = entry.files.map((f) => f.session).toSet();
        final items = {
          for (final s in c.sessions)
            if (involved.contains(s.id)) s.id: s,
        };
        final labels = projectLabels(entry.files.map((f) => items[f.session]));
        return [
          if (c.pendingImport?.intent?.run == entry.id &&
              c.selected == null &&
              entry.reusable != null)
            ImportFeedback(
              controller: c,
              onOpened: () async {
                final rev = c.presetRevision;
                await c.useRun(entry);
                if (context.mounted && c.presetRevision != rev) {
                  Navigator.pop(context, true);
                }
              },
            ),
          SectionLabel(_title(context, entry)),
          InsetGroup(
            children: [
              ActionRow(
                icon: CupertinoIcons.square_stack,
                title: entry.summary,
                detail: [
                  ?entry.presetLabel(c.presets),
                  entry.mixed ? 'Individual edits' : 'Shared settings',
                  entry.automatic
                      ? 'Automatic Files save enabled'
                      : 'Manual saving',
                ].join(' · '),
              ),
              if (live && c.hasWorkToResume)
                ActionRow(
                  icon: CupertinoIcons.arrow_clockwise,
                  title: 'Review unfinished files',
                  onTap: ready ? () => BatchScreen.open(context, c) : null,
                ),
              if (copies.isNotEmpty)
                ActionRow(
                  key: const Key('runSaveOptions'),
                  icon: CupertinoIcons.square_arrow_down,
                  title: 'Save options',
                  detail:
                      '${copies.length} current ${copies.length == 1 ? 'copy' : 'copies'}',
                  onTap: ready
                      ? () => SaveScreen.open(context, c, copies)
                      : null,
                ),
            ],
          ),
          const SectionLabel('Configuration'),
          InsetGroup(
            children: [
              _ActivityFields(entry),
              if (restorable != null &&
                  !c.hasWorkToResume &&
                  c.selected?.processing == null)
                ActionRow(
                  key: const Key('reuseRun'),
                  icon: CupertinoIcons.arrow_uturn_right,
                  title: 'Reuse settings',
                  detail: 'Excludes location values and descriptions.',
                  onTap: ready ? () => _reuse(context, entry) : null,
                ),
            ],
          ),
          if (restorable != null &&
              (c.hasWorkToResume || c.selected?.processing != null))
            const Footnote(
              'Finish the open edit and return to Home before reusing these settings.',
            ),
          const SectionLabel('Files'),
          for (final (index, file) in entry.files.indexed)
            _EntryItem(
              file: file,
              label: labels[file.session],
              index: index,
              session: items[file.session],
              controller: c,
              live: live,
            ),
        ];
      },
    );
  }
}

class _ActivityFields extends StatelessWidget {
  const _ActivityFields(this.entry);
  final ProcessingRun entry;

  @override
  Widget build(BuildContext context) {
    final plan = entry.reusable;
    final theme = AppTheme.of(context);
    final available = (plan?.values.length ?? 0) + (plan?.removals.length ?? 0);
    final count = entry.fields.length;
    final keys = entry.fields.toSet();
    return ExpansionTile(
      key: const Key('activityFields'),
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      shape: const Border(),
      collapsedShape: const Border(),
      tilePadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      title: Text(
        count == 1 ? '1 field' : '$count fields',
        style: TextStyle(
          color: theme.text,
          fontSize: 16.5,
          fontWeight: FontWeight.w500,
        ),
      ),
      subtitle: Text(
        available == 0
            ? 'No reusable settings.'
            : available == count
            ? 'All reusable'
            : '$available reusable',
        style: TextStyle(color: theme.muted, fontSize: 14),
      ),
      children: [
        for (final field in metadataFields)
          if (keys.contains(field.key)) _field(context, field, plan),
        if (available < count)
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 4, 16, 16),
            child: Footnote(
              'History omits location and description values. Only changes shared by all files can be reused.',
            ),
          ),
      ],
    );
  }

  Widget _field(
    BuildContext context,
    MetadataField field,
    MetadataPatch? plan,
  ) {
    final theme = AppTheme.of(context);
    final raw = plan?.values[field.key];
    final remove = plan?.removals.contains(field.key) == true;
    final value = raw != null
        ? friendlyValue(field.key, raw)
        : remove
        ? 'Remove'
        : entry.mixed &&
              !const {'Location', 'Description'}.contains(field.group)
        ? 'Varies by file'
        : 'Not saved';
    return MergeSemantics(
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(
            top: BorderSide(color: Theme.of(context).dividerColor, width: .5),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
          child: LayoutBuilder(
            builder: (context, box) {
              final key = Text(
                field.label,
                style: TextStyle(
                  fontWeight: FontWeight.w500,
                  color: theme.text,
                  fontSize: 15,
                ),
              );
              final detail = Text(
                value,
                style: TextStyle(color: theme.muted, fontSize: 15),
              );
              if (MediaQuery.textScalerOf(context).scale(15) > 19 ||
                  box.maxWidth < 284 ||
                  value.length > 18 ||
                  field.label.length > 20) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [key, const SizedBox(height: 3), detail],
                );
              }
              return Row(
                children: [
                  Expanded(child: key),
                  const SizedBox(width: 12),
                  Flexible(child: detail),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _EntryItem extends StatelessWidget {
  const _EntryItem({
    required this.file,
    required this.label,
    required this.session,
    required this.index,
    required this.controller,
    required this.live,
  });
  final RunFile file;
  final String? label;
  final MediaSession? session;
  final int index;
  final EditorController controller;
  final bool live;
  @override
  Widget build(BuildContext context) {
    final c = controller, s = session;
    final current =
        s != null &&
        readyToSave(s) &&
        !c.needsPlanReview(s.processing) &&
        file.output == s.processing!.id;
    final older = s?.previous.any((v) => v.id == file.output) == true;
    final status = switch (file.stage) {
      WorkStage.completed =>
        current
            ? 'Ready to review'
            : older
            ? 'Earlier copy'
            : 'Completed · copy unavailable',
      WorkStage.review => 'Review needed',
      WorkStage.failed => 'Couldn’t process',
      WorkStage.missing => 'Original missing',
      WorkStage.skipped => 'Skipped',
      WorkStage.pending => 'Waiting',
      WorkStage.interrupted || WorkStage.running => 'Interrupted',
    };
    final failed = live
        ? c.queue
              .where((e) => e.sessionId == file.session && e.canRetry)
              .firstOrNull
        : null;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: InsetGroup(
        children: [
          ActionRow(
            icon: CupertinoIcons.doc,
            title: label ?? 'File ${index + 1}',
            detail: [
              status,
              for (final e in file.saves.entries)
                '${e.key.label} · ${e.value.label}',
              if (file.attempt > 1) '${file.attempt} attempts',
              if (failed?.message != null) failed!.message!,
            ].join('\n'),
            onTap: !c.ready || c.busy
                ? null
                : current
                ? () => Navigator.push<void>(
                    context,
                    MaterialPageRoute(
                      builder: (_) => CompareCopy(
                        source: s,
                        output: s.processing!,
                        store: c.bridge is WorkspaceStorage
                            ? c.bridge as WorkspaceStorage
                            : null,
                      ),
                    ),
                  )
                : older && c.bridge is VersionStore
                ? () => Navigator.push<void>(
                    context,
                    MaterialPageRoute(
                      builder: (_) =>
                          VersionsScreen(controller: c, only: file.output),
                    ),
                  )
                : null,
          ),
          if (failed != null)
            ActionRow(
              key: Key('historyRetry_${failed.sessionId}'),
              icon: CupertinoIcons.arrow_clockwise,
              title: 'Retry this file',
              accent: true,
              onTap: c.busy || !c.ready
                  ? null
                  : () => c.retryFile(failed.sessionId),
            ),
        ],
      ),
    );
  }
}

class VersionsScreen extends StatelessWidget {
  const VersionsScreen({super.key, required this.controller, this.only});
  final EditorController controller;
  final String? only;
  @override
  Widget build(BuildContext context) {
    final c = controller;
    return SettingsDestination(
      title: 'Earlier copies',
      controller: c,
      builder: (context) {
        final choices = [
          for (final s in c.sessions)
            for (final v in s.previous)
              if (only == null || only == v.id) (s, v),
        ];
        final locked = c.hasPendingDestination || c.hasWorkToResume;
        final labels = projectLabels(c.sessions);
        return [
          Footnote(
            locked
                ? 'Resolve unconfirmed saves and finish active work before switching copies.'
                : choices.isEmpty
                ? 'There are no earlier copies to open.'
                : choices.every((choice) => c.earlierCopyBlocked(choice.$2.id))
                ? 'These copies are unavailable. Your original is unchanged.'
                : 'Review an earlier copy after checking it. Your current edit stays available here. Nothing is sent to Photos or Files.',
          ),
          for (final (s, v) in choices)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: InsetGroup(
                children: [
                  ActionRow(
                    key: Key('version_${v.id}'),
                    icon: CupertinoIcons.doc_on_doc,
                    title: labels[s.id]!,
                    detail: c.earlierCopyBlocked(v.id)
                        ? "${formatActivityTime(context, v.date)}\nCouldn't verify this copy. Edit the original again."
                        : formatActivityTime(context, v.date),
                    onTap:
                        !c.ready ||
                            locked ||
                            c.busy ||
                            c.earlierCopyBlocked(v.id)
                        ? null
                        : () => confirmSettingsAction(
                            context,
                            c,
                            title: 'Reopen earlier copy?',
                            body:
                                '${labels[s.id]}\n\nChecks the copy from ${formatActivityTime(context, v.date)} and keeps your current copy under Earlier copies. Any reserved name for this file will be released.',
                            action: 'Check and reopen',
                            onConfirm: () async {
                              await c.restoreVersion(s.id, v.id);
                              final next = c.sessions
                                  .where((e) => e.id == s.id)
                                  .firstOrNull;
                              if (!context.mounted ||
                                  next?.processing?.id != v.id ||
                                  c.error != null) {
                                return;
                              }
                              await Navigator.push<void>(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => CompareCopy(
                                    source: next!,
                                    output: next.processing!,
                                    store: c.bridge is WorkspaceStorage
                                        ? c.bridge as WorkspaceStorage
                                        : null,
                                  ),
                                ),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
        ];
      },
    );
  }
}

class RetentionScreen extends StatelessWidget {
  const RetentionScreen({super.key, required this.controller});
  final EditorController controller;
  @override
  Widget build(BuildContext context) {
    final c = controller;
    return SettingsDestination(
      title: 'What to keep',
      controller: c,
      builder: (context) {
        final h = c.activity;
        Future<void> save(int n, bool versions) async {
          Future<void> apply() => c.preferencesForHistory(
            keep: versions ? null : n,
            versions: versions ? n : null,
          );
          if ((versions && n < h.versions) ||
              (!versions && n < h.entries.length)) {
            await confirmSettingsAction(
              context,
              c,
              title: versions
                  ? 'Keep fewer earlier copies?'
                  : 'Remove older summaries?',
              body: versions
                  ? 'At the next edit of a file, only the last $n earlier private copies of that file will be kept. Originals, current edits and exports stay in place.'
                  : 'Only the newest $n summaries will remain. Projects, unfinished work and exported files stay in place.',
              action: 'Change retention',
              confirmKey: const Key('confirmRetention'),
              onConfirm: apply,
            );
          } else {
            await apply();
          }
        }

        Widget options(List<int> choices, int current, bool versions) =>
            InsetGroup(
              children: [
                for (final count in choices)
                  Semantics(
                    selected: count == current,
                    child: ActionRow(
                      key: Key('${versions ? 'versions' : 'summaries'}_$count'),
                      title: count == 0
                          ? 'Off'
                          : versions
                          ? '$count previous ${count == 1 ? 'copy' : 'copies'}'
                          : '$count recent edits',
                      icon: current == count
                          ? CupertinoIcons.check_mark_circled_solid
                          : CupertinoIcons.circle,
                      accent: current == count,
                      accessory: false,
                      onTap: c.busy || !c.ready || current == count
                          ? null
                          : () => save(count, versions),
                    ),
                  ),
              ],
            );
        return [
          const SectionLabel('History'),
          options(historyLimits, h.limit, false),
          const Footnote(
            'History keeps edit summaries. Turning it off leaves unfinished work recoverable.',
          ),
          const SectionLabel('Recovery per file'),
          options(versionLimits, h.versions, true),
          const Footnote(
            'Applies when you edit that file again. Remove private originals and working copies under Local projects. Copies already saved to Photos and Files are separate.',
          ),
        ];
      },
    );
  }
}

class StorageDetails extends StatefulWidget {
  const StorageDetails({super.key, required this.controller});
  final EditorController controller;
  @override
  State<StorageDetails> createState() => _StorageDetailsState();
}

class _StorageDetailsState extends State<StorageDetails> {
  EditorController get c => widget.controller;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) c.inspectSpace();
    });
  }

  @override
  Widget build(BuildContext context) => SettingsDestination(
    title: 'Storage',
    controller: c,
    builder: (context) {
      final d = c.disk;
      final ready = !c.busy && c.ready;
      Widget row(String label, IconData icon, int? bytes) => ActionRow(
        title: label,
        icon: icon,
        value: bytes == null ? 'Unavailable' : readableSize(bytes),
      );
      return [
        if (d != null) ...[
          const SectionLabel('On this iPhone'),
          InsetGroup(
            children: [
              row(
                'Available',
                CupertinoIcons.device_phone_portrait,
                d.available,
              ),
              row('Private originals', CupertinoIcons.photo, d.sources),
              row(
                'Current edits',
                CupertinoIcons.wand_stars,
                d.history - d.previous,
              ),
              row('Earlier copies', CupertinoIcons.doc_on_doc, d.previous),
              row('History records', CupertinoIcons.clock, d.summaries),
              row('Temporary files', CupertinoIcons.folder, d.temporary),
              row(
                'Cached previews',
                CupertinoIcons.photo_on_rectangle,
                d.previews,
              ),
            ],
          ),
          Footnote(
            '${d.count} private ${d.count == 1 ? 'project' : 'projects'}. File sizes exclude copies saved outside the app and shared data may use less space.',
          ),
        ],
        const SizedBox(height: 18),
        InsetGroup(
          children: [
            ActionRow(
              key: const Key('refreshStorage'),
              icon: CupertinoIcons.arrow_clockwise,
              title: 'Refresh',
              onTap: ready ? () => c.inspectSpace() : null,
            ),
            ActionRow(
              key: const Key('cleanTemporary'),
              icon: CupertinoIcons.trash,
              title: 'Clear temporary data',
              detail:
                  'Keeps your projects, history, settings and exported copies.',
              onTap: ready
                  ? () => confirmSettingsAction(
                      context,
                      c,
                      title: 'Clear temporary data?',
                      body: 'Remove preview images and temporary export files. Your original files, edited copies and unfinished work stay in place.',
                      action: 'Clear temporary data',
                      confirmKey: const Key('confirmTemporary'),
                      onConfirm: () => c.inspectSpace(clean: true),
                    )
                  : null,
            ),
          ],
        ),
      ];
    },
  );
}
