// Dart · import_feedback.dart · Flutter · progress and partial selection recovery
import 'package:flutter/material.dart';

import '../app_theme.dart';
import '../editor_controller.dart';
import 'acquisition.dart';

class TransferProgress extends StatelessWidget {
  const TransferProgress({super.key, required this.controller});
  final EditorController controller;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      LinearProgressIndicator(
        minHeight: 2,
        value: controller.progressFraction,
        semanticsLabel: controller.progressLabel,
      ),
      const SizedBox(height: 12),
      Semantics(
        liveRegion: true,
        child: Text(
          controller.progressLabel,
          style: const TextStyle(fontSize: 14),
        ),
      ),
      if (!controller.finalizing &&
          [
            EditorOperation.importing,
            EditorOperation.processing,
            EditorOperation.exporting,
          ].contains(controller.operation))
        TextButton(
          key: const Key('cancel'),
          onPressed: controller.cancellationRequested
              ? null
              : controller.cancel,
          child: const Text('Cancel operation'),
        ),
    ],
  );
}

Future<bool> confirmReplacement(
  BuildContext context, {
  required bool picking,
  bool retry = false,
}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
      scrollable: true,
      title: const Text(
        'Replace this edit?',
        style: TextStyle(fontSize: 19, fontWeight: FontWeight.w600),
      ),
      content: Text(
        picking
            ? 'New files replace unsaved changes. Cancel the picker to keep this edit.'
            : 'Opening the prepared files will discard your unsaved changes.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Keep editing'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(ctx, true),
          style: TextButton.styleFrom(foregroundColor: AppTheme.of(ctx).error),
          child: Text(picking && !retry ? 'Choose files' : 'Continue'),
        ),
      ],
    ),
  );
  return result == true;
}

class ImportFeedback extends StatelessWidget {
  const ImportFeedback({
    super.key,
    required this.controller,
    this.onOpened,
    this.actionLabel,
    this.protectDraft = false,
  });
  final bool protectDraft;
  final EditorController controller;
  final VoidCallback? onOpened;
  final String? actionLabel;

  Future<void> _show(BuildContext context, PendingImport pending) async {
    final c = controller;
    // Progress can remove this list tile during a retry. Its containing
    // page still owns the action unless navigation has left that route.
    final owner = ModalRoute.of(context);
    final result = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                pending.summary,
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 21,
                ),
              ),
              if (actionLabel != null) ...[
                const SizedBox(height: 6),
                Text('Apply $actionLabel to the prepared files.'),
              ],
              const SizedBox(height: 8),
              if (pending.additional > 0)
                Text(
                  'This selection would exceed $maxImportCount files. The ${pending.additional} new files are separate in Settings → Local projects. Continue with the earlier files or select up to ${maxImportCount - pending.ids.length} more.',
                )
              else if (pending.errors.isEmpty && !pending.canceled)
                const Text(
                  'Your files are ready. Try opening them again without selecting them a second time.',
                )
              else
                Text(
                  pending.ids.isEmpty ? 'Select files again to retry.' : 'Your prepared files are safe. Select only the remaining items to add them to this selection.',
                ),
              const SizedBox(height: 14),
              if (pending.ids.isNotEmpty)
                FilledButton(
                  key: const Key('openPrepared'),
                  onPressed: () => Navigator.pop(ctx, 'open'),
                  child: Text('Continue with ${pending.ids.length}'),
                ),
              if (pending.ids.length < maxImportCount) ...[
                OutlinedButton(
                  key: const Key('retryAcquisition'),
                  onPressed: () => Navigator.pop(ctx, 'retry'),
                  child: Text(
                    pending.source == ImportSource.files
                        ? 'Select again in Files'
                        : 'Select again in Photos',
                  ),
                ),
                if (pending.source != ImportSource.files)
                  TextButton(
                    key: const Key('retryAsFiles'),
                    onPressed: () => Navigator.pop(ctx, 'files'),
                    child: const Text('Choose from Files'),
                  ),
                if (pending.source == ImportSource.edited)
                  TextButton(
                    key: const Key('retryOriginal'),
                    onPressed: () => Navigator.pop(ctx, 'original'),
                    child: const Text('Choose originals in Photos'),
                  ),
              ],
              if (pending.errors.isNotEmpty) ...[
                const Divider(height: 28),
                for (final item in pending.errors)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(item),
                  ),
              ],
              if (pending.ids.isNotEmpty) ...[
                const Divider(height: 28),
                const Text(
                  'Ready',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                for (final item in c.sessions.where(
                  (s) => pending.ids.contains(s.id),
                ))
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Text(item.displayName),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
    if (!context.mounted ||
        result == null ||
        !c.ready ||
        c.busy ||
        pending != c.pendingImport) {
      return;
    }
    if (protectDraft) {
      final old = c.selected?.id;
      final confirmed = await confirmReplacement(
        context,
        picking: result != 'open',
        retry: true,
      );
      if (!context.mounted ||
          !confirmed ||
          c.busy ||
          !c.ready ||
          old != c.selected?.id ||
          pending != c.pendingImport) {
        return;
      }
    }
    final before = c.batchEditorRevision;
    if (result == 'open') {
      await c.openPrepared(pending);
    } else {
      await c.importSelection(switch (result) {
        'files' => ImportSource.files,
        'original' => ImportSource.original,
        _ => pending.source,
      }, retry: pending);
    }
    if ((owner?.isCurrent ?? context.mounted) &&
        c.ready &&
        c.batchEditorRevision != before &&
        c.pendingImport == null &&
        c.selected != null) {
      onOpened?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    final pending = controller.pendingImport;
    if (pending == null || controller.busy || !controller.ready) {
      return const SizedBox.shrink();
    }
    final colors = AppTheme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8, top: 6),
      child: Material(
        color: colors.surface,
        borderRadius: BorderRadius.circular(16),
        child: Row(
          children: [
            Expanded(
              child: InkWell(
                key: const Key('incompleteImport'),
                borderRadius: BorderRadius.circular(16),
                onTap: () => _show(context, pending),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 11, 0, 11),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          pending.summary,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        pending.ids.isEmpty
                            ? 'See why and retry'
                            : actionLabel == null
                            ? 'Review import'
                            : 'Review import · $actionLabel',
                        style: TextStyle(color: colors.accent),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            IconButton(
              tooltip: 'Dismiss import summary',
              onPressed: controller.dismissImport,
              icon: const Icon(Icons.close_rounded, size: 20),
            ),
          ],
        ),
      ),
    );
  }
}
