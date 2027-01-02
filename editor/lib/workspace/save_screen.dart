// Dart · save_screen.dart · Flutter · explicit save destinations and lost handoffs
import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../app_theme.dart';
import '../components/controls.dart';
import '../editor_controller.dart';
import '../media_models.dart';
import 'delivery.dart';
import 'storage.dart';

extension DestinationPresentation on Destination {
  IconData get symbol => switch (this) {
    Destination.files => CupertinoIcons.folder,
    Destination.photos => CupertinoIcons.photo_on_rectangle,
    Destination.archive => CupertinoIcons.archivebox,
    Destination.share => CupertinoIcons.share,
    Destination.automatic => CupertinoIcons.tray_arrow_down,
  };
  String get verb => switch (this) {
    Destination.files => 'Export to Files',
    Destination.photos => 'Save to Photos',
    Destination.archive => 'Export ZIP to Files',
    Destination.share => 'Open share sheet',
    Destination.automatic => 'Check Processed Media',
  };
}

class SaveOptions extends StatelessWidget {
  const SaveOptions({
    super.key,
    required this.controller,
    required this.items,
    this.acknowledged = const {},
  });
  final EditorController controller;
  final List<MediaSession> items;
  final Set<String> acknowledged;
  @override
  Widget build(BuildContext context) {
    if (controller.bridge is! DeliveryService) return const SizedBox.shrink();
    final choices = items
        .where(
          (s) => readyToSave(s) && !controller.needsPlanReview(s.processing),
        )
        .toList();
    if (choices.isEmpty) return const SizedBox.shrink();
    final selected = choices.map((e) => e.processing!.id).toSet();
    final recent = controller.receipts.where(
      (e) => selected.contains(e.output),
    );
    final needsCheck =
        recent.any((e) => e.pending) ||
        controller.receiptIssue ||
        selected.any(controller.hasUnconfirmedDelivery);
    final detail = needsCheck
        ? 'Check the destination before saving again.'
        : recent.isEmpty
        ? (choices.length == 1
              ? 'Photos, Files, Share or ZIP'
              : 'Choose files and destination')
        : choices.length == 1
        ? latestReceipts(recent).map((r) => r.description).join('\n')
        : '${recent.map((e) => e.output).toSet().length} with save history';
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: InsetGroup(
        children: [
          ActionRow(
            key: const Key('saveOptions'),
            icon: needsCheck
                ? CupertinoIcons.exclamationmark_circle
                : CupertinoIcons.square_arrow_down,
            iconColor: needsCheck ? AppTheme.of(context).warning : null,
            title: needsCheck ? 'Check destination' : 'Save options',
            detail: detail,
            onTap: controller.busy
                ? null
                : () => SaveScreen.open(
                    context,
                    controller,
                    choices,
                    accepted: acknowledged,
                  ),
          ),
        ],
      ),
    );
  }
}

/// Keeps only the reviewed output IDs. Results of a new processing operation
/// cannot inherit the old selection or its acknowledgment.
class SaveScreen extends StatefulWidget {
  const SaveScreen({
    super.key,
    required this.controller,
    required this.copies,
    this.start = Destination.files,
    this.accepted = const {},
  });
  final EditorController controller;
  final List<MediaSession> copies;
  final Destination start;
  final Set<String> accepted;

  static Future<void> open(
    BuildContext context,
    EditorController c,
    List<MediaSession> copies, {
    Destination? start,
    Set<String> accepted = const {},
  }) => Navigator.push<void>(
    context,
    MaterialPageRoute(
      builder: (_) => SaveScreen(
        controller: c,
        copies: copies,
        start: start ?? c.preferences.destination,
        accepted: accepted,
      ),
    ),
  );
  @override
  State<SaveScreen> createState() => _SaveScreenState();
}

class _SaveScreenState extends State<SaveScreen> {
  EditorController get c => widget.controller;
  late final available = widget.copies.where(readyToSave).toList();
  late final chosen = available.map((e) => e.processing!.id).toSet();
  late final accepted = Set<String>.of(widget.accepted);
  late Destination destination = widget.start == Destination.automatic
      ? Destination.files
      : widget.start;
  bool submitted = false;
  bool confirming = false;
  List<MediaSession> get selected =>
      available.where((s) => chosen.contains(s.processing!.id)).toList();
  List<SaveReceipt> get receipts =>
      c.receipts.where((r) => chosen.contains(r.output)).toList();
  bool get busy => c.busy || confirming;

  Future<void> _destination() async {
    final picked = await showModalBottomSheet<Destination>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(18, 0, 18, 20),
          children: [
            Text('Save to', style: Theme.of(ctx).textTheme.titleLarge),
            const SizedBox(height: 12),
            InsetGroup(
              children: [
                for (final d in Destination.values.where(
                  (x) => x != Destination.automatic,
                ))
                  if (d == Destination.share ||
                      d == Destination.files ||
                      c.bridge is DeliveryService)
                    ActionRow(
                      key: Key('pick_${d.name}'),
                      icon: d.symbol,
                      title: d.label,
                      trailing: d == destination
                          ? Icon(
                              CupertinoIcons.check_mark,
                              color: AppTheme.of(ctx).accent,
                            )
                          : null,
                      accessory: false,
                      onTap: () => Navigator.pop(ctx, d),
                    ),
              ],
            ),
          ],
        ),
      ),
    );
    if (mounted && picked != null) {
      setState(() {
        destination = picked;
        submitted = false;
      });
    }
  }

  Future<void> _resolve(SaveReceipt r, MediaSession item) async {
    final video = item.inspection.kind.isImage ? 'photo' : 'video';
    final name = r.destination == Destination.archive
        ? 'Edited copies.zip'
        : item.processing!.outputDisplayName ?? 'this copy';
    final hint = switch (r.destination) {
      Destination.automatic =>
        'In Files, check On My iPhone → Metadata Editor → Processed Media for $name.',
      Destination.files =>
        'Check the folder you chose in Files for $name. A file provider may still be syncing.',
      Destination.share =>
        'Check the receiving app for $name. A handoff can finish after you leave the app.',
      Destination.photos =>
        'Open Photos and check Recently Saved for the $video. Check Info for $name. Your library can sort by capture date.',
      Destination.archive =>
        'Check Files for $name. Open it and check that ${item.processing!.outputDisplayName ?? "this file"} is inside.',
    };
    final found = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('Did you find the copy?'),
        content: Text(
          '$hint\n\nThis only updates your history. Nothing is sent again.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Check later'),
          ),
          TextButton(
            key: const Key('saveMissing'),
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Missing'),
          ),
          TextButton(
            key: const Key('saveFound'),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Found it'),
          ),
        ],
      ),
    );
    if (!mounted || found == null || busy) return;
    setState(() => submitted = true);
    await c.checkDestination(r, found);
  }

  Future<void> _submit() async {
    if (busy || chosen.isEmpty) return;
    final send = selected;
    if (send.any((s) => s.processing!.needsRecheck)) {
      setState(() {
        submitted = true;
        accepted.removeAll(
          send
              .where((s) => s.processing!.needsRecheck)
              .map((s) => s.processing!.id),
        );
      });
      await c.checkRecoveredCopies(send);
      if (!mounted) return;
      final current = {for (final s in c.sessions) s.id: s};
      setState(() {
        for (var i = 0; i < available.length; i++) {
          final before = available[i];
          final after = current[before.id];
          if (send.contains(before) &&
              before.processing!.needsRecheck &&
              after != null &&
              c.sameVerifiedCopy(before, after)) {
            available[i] = after;
          }
        }
      });
      return;
    }
    final previous = receipts.where(
      (r) => r.destination == destination && r.duplicateRisk,
    );
    final uncertain = chosen.any((id) => c.checkRepeat(id, destination));
    final repeat = uncertain || previous.isNotEmpty;
    final photos = destination == Destination.photos;
    if (repeat || photos || c.preferences.confirmSave) {
      setState(() => confirming = true);
      final decision = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(
            repeat
                ? 'Send another copy?'
                : photos
                ? 'Add to Photos?'
                : 'Continue with ${destination.label}?',
          ),
          scrollable: true,
          content: Text(
            [
              if (!repeat && !photos)
                'Send ${send.length} ${send.length == 1 ? 'copy' : 'copies'} to ${destination.label}? Your originals stay unchanged.',
              if (uncertain)
                'Check the destination first. Trying again can create duplicates.'
              else if (repeat)
                'A previous handoff was confirmed. This can create duplicates.',
              if (photos)
                'Photos will add ${send.length} new ${send.length == 1 ? "item" : "items"}. It can display the source app. The original stays unchanged.',
            ].join('\n\n'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            TextButton(
              key: const Key('confirmDelivery'),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(photos ? 'Add to Photos' : 'Continue'),
            ),
          ],
        ),
      );
      if (!mounted) return;
      setState(() => confirming = false);
      if (decision != true || c.busy) return;
    }
    setState(() => submitted = true);
    await c.deliverCopies(
      destination,
      send,
      acknowledgedIds: accepted,
      permitRepeat: repeat,
    );
  }

  Widget _file(MediaSession source) {
    final output = source.processing!;
    final history = c.receiptsFor(output.id);
    final active = chosen.contains(output.id);
    final needs = output.integrity.needsAcknowledgment;
    final warning = output.integrity.hasAdditionalDetailsWarning;
    final fullDetails = output.integrity.limitations.where(
      (text) => output.integrity.limitationSummary(text) != text,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        CheckboxListTile(
          key: Key('chooseOutput_${output.id}'),
          value: active,
          contentPadding: const EdgeInsets.fromLTRB(16, 4, 10, 4),
          onChanged: busy
              ? null
              : (bool? next) => setState(() {
                  if (next == true) {
                    chosen.add(output.id);
                  } else {
                    chosen.remove(output.id);
                    accepted.remove(output.id);
                  }
                  submitted = false;
                }),
          title: FileLabel(output.outputDisplayName ?? source.displayName),
          subtitle: Text(
            '${readableSize(output.inspection.byteCount)} · ${output.needsRecheck
                ? "Check before saving"
                : needs
                ? "Partially verified"
                : warning
                ? "Review other details"
                : "Verified"}',
          ),
        ),
        if (active &&
            !output.needsRecheck &&
            (needs || warning || c.preferences.expandChecks))
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (warning)
                  const Footnote('Other details may also have changed.'),
                for (final limitation in output.integrity.limitations)
                  Footnote(output.integrity.limitationSummary(limitation)),
                if (fullDetails.isNotEmpty)
                  ExpansionTile(
                    key: Key('technicalLimitations_${output.id}'),
                    initiallyExpanded: c.preferences.expandChecks,
                    tilePadding: EdgeInsets.zero,
                    expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                    title: const Text(
                      'Technical details',
                      style: TextStyle(fontSize: 14),
                    ),
                    children: [for (final text in fullDetails) Footnote(text)],
                  ),
                for (final check in output.integrity.checks.where(
                  (k) => c.preferences.expandChecks || k.status != 'passed',
                ))
                  Footnote('${check.consumerName} · ${check.detail}'),
                if (needs)
                  CheckboxListTile(
                    key: Key('acceptOutput_${output.id}'),
                    contentPadding: EdgeInsets.zero,
                    value: accepted.contains(output.id),
                    onChanged: busy
                        ? null
                        : (v) => setState(() {
                            if (v == true) {
                              accepted.add(output.id);
                            } else {
                              accepted.remove(output.id);
                            }
                          }),
                    title: const Text(
                      'I accept these limitations',
                      style: TextStyle(fontSize: 14),
                    ),
                  ),
              ],
            ),
          ),
        for (final receipt in history)
          if (receipt.pending)
            ActionRow(
              key: Key('resolve_${output.id}_${receipt.destination.name}'),
              title: 'Check destination',
              detail: '${receipt.destination.label} did not confirm this save.',
              icon: CupertinoIcons.exclamationmark_circle,
              iconColor: AppTheme.of(context).warning,
              onTap: busy ? null : () => _resolve(receipt, source),
            )
          else
            Padding(
              padding: const EdgeInsets.fromLTRB(17, 0, 16, 10),
              child: Footnote(
                '${receipt.description} · ${TimeOfDay.fromDateTime(receipt.time.toLocal()).format(context)}${receipt.earlier == null ? "" : " · Earlier handoff confirmed"}',
              ),
            ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: c,
    builder: (context, _) {
      final bytes = selected.fold<int>(
        0,
        (total, s) => total + s.processing!.inspection.byteCount,
      );
      final count = chosen.length;
      final large =
          destination == Destination.archive &&
          bytes + count * 436 + 22 >= 4294967295;
      final pending = receipts.any(
        (e) => e.pending && e.destination == destination,
      );
      final recheck = selected.any((s) => s.processing!.needsRecheck);
      final incomplete = selected.any(
        (s) =>
            s.processing!.integrity.needsAcknowledgment &&
            !accepted.contains(s.processing!.id),
      );
      final held = selected.any(
        (s) => c.needsPlanReview(s.processing) && !s.processing!.needsRecheck,
      );
      final deliver =
          !busy &&
          !held &&
          count > 0 &&
          (recheck || (!incomplete && !pending && !large && !c.receiptIssue));
      final retry = receipts.any(
        (r) => r.destination == destination && r.outcome.mayRetry,
      );
      final issues = c.receipts
          .where(
            (r) =>
                r.destination == destination &&
                available.any((s) => s.processing?.id == r.output) &&
                (r.outcome == SaveOutcome.failed ||
                    r.outcome == SaveOutcome.missing),
          )
          .toList();
      final uncertain = chosen.any((id) => c.checkRepeat(id, destination));
      final status = held
          ? 'Return to the editor to review the unfinished edit.'
          : recheck
          ? (submitted
                ? null
                : 'Check the selected copies again after reopening the app.')
          : large
          ? 'Choose fewer copies or export files separately. A ZIP must be under 4 GB.'
          : pending || uncertain
          ? 'Check your last save before trying again.'
          : incomplete
          ? 'Review the limitations for each selected file.'
          : null;
      return Scaffold(
        appBar: AppBar(
          title: const Text('Save copies', style: TextStyle(fontSize: 18)),
        ),
        body: SafeArea(
          top: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Column(
                children: [
                  Expanded(
                    child: ListView.builder(
                      padding: const EdgeInsets.fromLTRB(18, 12, 18, 16),
                      itemCount: available.length + 1,
                      itemBuilder: (ctx, i) {
                        if (i > 0) {
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child: InsetGroup(
                              children: [_file(available[i - 1])],
                            ),
                          );
                        }
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              '$count ${count == 1 ? "copy" : "copies"} selected',
                              style: Theme.of(context).textTheme.headlineSmall,
                            ),
                            const SizedBox(height: 5),
                            Footnote(
                              '${readableSize(bytes)} · Original formats',
                            ),
                            const SizedBox(height: 16),
                            InsetGroup(
                              children: [
                                ActionRow(
                                  key: const Key('chooseDestination'),
                                  title: 'Destination',
                                  icon: destination.symbol,
                                  value: destination.label,
                                  onTap: busy ? null : _destination,
                                ),
                                if (c.receiptIssue)
                                  ActionRow(
                                    title: 'Reload save history',
                                    detail: 'Check your last save before trying again.',
                                    icon: CupertinoIcons.refresh,
                                    onTap: busy ? null : c.refreshDeliveries,
                                  ),
                              ],
                            ),
                            const SizedBox(height: 9),
                            Footnote(switch (destination) {
                              Destination.files => 'Choose a folder in Files. You can upload from there in Safari.',
                              Destination.photos => 'Adds new items. Photos controls how camera details and the source app appear.',
                              Destination.share => 'The receiving app decides what it keeps. Check it after sharing.',
                              Destination.archive => 'One ZIP with the selected copies, checked before export. No format conversion.',
                              Destination.automatic =>
                                'Check Processed Media in Files.',
                            }),
                            if (available.length > 1)
                              Wrap(
                                alignment: WrapAlignment.spaceBetween,
                                children: [
                                  TextButton(
                                    onPressed: busy
                                        ? null
                                        : () => setState(() {
                                            if (count == available.length) {
                                              chosen.clear();
                                              accepted.clear();
                                            } else {
                                              chosen.addAll(
                                                available.map(
                                                  (e) => e.processing!.id,
                                                ),
                                              );
                                            }
                                            submitted = false;
                                          }),
                                    child: Text(
                                      count == available.length
                                          ? 'Clear selection'
                                          : 'Select all',
                                    ),
                                  ),
                                  if (issues.isNotEmpty)
                                    TextButton(
                                      onPressed: busy
                                          ? null
                                          : () => setState(() {
                                              chosen
                                                ..clear()
                                                ..addAll(
                                                  issues.map((r) => r.output),
                                                );
                                              accepted.retainAll(chosen);
                                              submitted = false;
                                            }),
                                      child: const Text('Select failed saves'),
                                    ),
                                ],
                              )
                            else
                              const SizedBox(height: 14),
                          ],
                        );
                      },
                    ),
                  ),
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: MediaQuery.sizeOf(context).height * .35,
                    ),
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(18, 8, 18, 10),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (submitted &&
                              (c.notice != null || c.error != null || c.busy))
                            Semantics(
                              liveRegion: true,
                              child: Padding(
                                padding: const EdgeInsets.only(bottom: 10),
                                child: Text(
                                  c.busy
                                      ? (c.finalizing ||
                                                c.operation ==
                                                    EditorOperation
                                                        .checkingCopies
                                            ? c.progressLabel
                                            : 'Preparing your copies…')
                                      : c.error ?? c.notice!,
                                  style: TextStyle(
                                    color: c.error == null
                                        ? AppTheme.of(context).text
                                        : AppTheme.of(context).error,
                                  ),
                                ),
                              ),
                            ),
                          if (status != null)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: Footnote(status, centered: true),
                            ),
                          MainAction(
                            key: const Key('deliverSelection'),
                            label: recheck
                                ? (count == 1
                                      ? 'Check copy'
                                      : 'Check selected copies')
                                : retry
                                ? 'Retry · ${destination.verb}'
                                : destination.verb,
                            icon: recheck
                                ? CupertinoIcons.checkmark_shield
                                : destination.symbol,
                            onPressed: deliver ? _submit : null,
                            busy: c.busy,
                          ),
                          if (c.busy &&
                              (c.operation == EditorOperation.exporting ||
                                  c.operation ==
                                      EditorOperation.checkingCopies) &&
                              !c.finalizing &&
                              !c.cancellationRequested)
                            TextButton(
                              onPressed: c.cancel,
                              child: const Text('Cancel'),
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
}
