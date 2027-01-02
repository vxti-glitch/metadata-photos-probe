import 'dart:async';
import 'dart:ui' show SemanticsRole;

import 'package:flutter/material.dart';

import 'app_theme.dart';
import 'editor_controller.dart';
import 'workspace/batch_screen.dart';
import 'workspace/import_feedback.dart';
import 'media_models.dart';

class SettingsOrigin {
  const SettingsOrigin({required this.page, required this.title});
  final Type page;
  final String title;

  static String backLabel(BuildContext context) {
    final source = ModalRoute.of(context)?.settings.arguments;
    return source is SettingsOrigin
        ? 'Back to ${source.title}'
        : 'Back to Settings';
  }
}

/// A normal grouped Settings destination that keeps the editor mounted beneath it.
class SettingsDestination extends StatelessWidget {
  const SettingsDestination({
    super.key,
    required this.title,
    required this.controller,
    required this.builder,
    this.actions,
    this.localError,
    this.listKey,
  });
  final String title;
  final EditorController controller;
  final Key? listKey;
  final List<Widget> Function(BuildContext context) builder;
  final List<Widget>? actions;
  final String? localError;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(title, style: const TextStyle(fontSize: 18)),
      leading: IconButton(
        key: const Key('settingsDestinationBack'),
        tooltip: SettingsOrigin.backLabel(context),
        onPressed: () => Navigator.of(context).pop(),
        icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20),
      ),
      actions: actions,
    ),
    body: SafeArea(
      top: false,
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: AnimatedBuilder(
            animation: controller,
            builder: (context, _) => Semantics(
              container: true,
              explicitChildNodes: true,
              role: SemanticsRole.region,
              label: '$title options',
              child: PreferenceProgress(
                controller: controller,
                child: ListView(
                  key: listKey,
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
                  children: [
                    if (localError != null ||
                        controller.statePersistenceError != null)
                      SettingsMessage(
                        message: localError ?? 'This preference could not be saved. Try again before closing the app.',
                        isError: true,
                        key: const Key('settingsPersistenceWarning'),
                      ),
                    if (controller.error != null)
                      SettingsMessage(
                        message: controller.error!,
                        isError: true,
                      ),
                    if (controller.operation == EditorOperation.importing)
                      TransferProgress(controller: controller)
                    else if (controller.busy &&
                        controller.operation != EditorOperation.preferences)
                      SettingsMessage(message: controller.progressLabel)
                    else if (controller.notice != null)
                      SettingsMessage(message: controller.notice!),
                    ...builder(context),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// Keep controls under the same fingertip while settings are persisted.
/// Avoid a transient banner for writes that finish inside one interaction.
class PreferenceProgress extends StatefulWidget {
  const PreferenceProgress({
    super.key,
    required this.controller,
    required this.child,
  });
  final EditorController controller;
  final Widget child;
  @override
  State<PreferenceProgress> createState() => _PreferenceProgressState();
}

class _PreferenceProgressState extends State<PreferenceProgress> {
  Timer? wait;
  bool show = false;
  bool get saving => widget.controller.operation == EditorOperation.preferences;
  @override
  void initState() {
    super.initState();
    update();
  }

  @override
  void didUpdateWidget(PreferenceProgress oldWidget) {
    super.didUpdateWidget(oldWidget);
    update();
  }

  void update() {
    if (!saving) {
      wait?.cancel();
      wait = null;
      show = false;
    } else {
      wait ??= Timer(const Duration(milliseconds: 180), () {
        if (mounted && saving) setState(() => show = true);
      });
    }
  }

  @override
  void dispose() {
    wait?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      widget.child,
      if (show && saving)
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: IgnorePointer(
            child: Semantics(
              liveRegion: true,
              child: LinearProgressIndicator(
                minHeight: 2,
                semanticsLabel: widget.controller.progressLabel,
              ),
            ),
          ),
        ),
    ],
  );
}

class SettingsMessage extends StatelessWidget {
  const SettingsMessage({
    super.key,
    required this.message,
    this.isError = false,
  });
  final String message;
  final bool isError;
  @override
  Widget build(BuildContext context) {
    final theme = AppTheme.of(context);
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isError ? theme.errorSurface : theme.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: isError ? theme.errorBorder : theme.border),
      ),
      child: Text(
        message,
        style: TextStyle(
          color: isError ? theme.error : theme.text,
          height: 1.4,
        ),
      ),
    );
  }
}

class SettingsGroup extends StatelessWidget {
  const SettingsGroup({super.key, required this.children});
  final List<Widget> children;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: Material(
      color: AppTheme.of(context).surface,
      borderRadius: BorderRadius.circular(20),
      type: MaterialType.canvas,
      textStyle: DefaultTextStyle.of(context).style,
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          for (var index = 0; index < children.length; index++) ...[
            if (index > 0)
              Divider(
                height: 1,
                indent: 54,
                color: AppTheme.of(context).border,
              ),
            children[index],
          ],
        ],
      ),
    ),
  );
}

class SettingsItem extends StatelessWidget {
  const SettingsItem({
    super.key,
    required this.title,
    this.subtitle,
    this.icon,
    this.onTap,
    this.trailing,
    this.destructive = false,
  });
  final String title;
  final String? subtitle;
  final IconData? icon;
  final VoidCallback? onTap;
  final Widget? trailing;
  final bool destructive;
  @override
  Widget build(BuildContext context) {
    final theme = AppTheme.of(context);
    final toggle = trailing is Switch ? trailing as Switch : null;
    final change = toggle?.onChanged;
    final row = InkWell(
      onTap: onTap ?? (change == null ? null : () => change(!toggle!.value)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        child: LayoutBuilder(
          builder: (context, constraints) {
            // A fixed icon or checkmark stays aligned even at Dynamic Type
            // sizes. Only variable-width content may need a separate line.
            final scale = MediaQuery.textScalerOf(context).scale(15) / 15;
            final stackTrailing = switch (trailing) {
              Row() => constraints.maxWidth < 70 + 155 * scale,
              TextButton() => constraints.maxWidth < 72 + 175 * scale,
              Switch() => constraints.maxWidth < 103 + 124 * scale,
              _ => false,
            };
            final details = Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                if (icon != null) ...[
                  Icon(
                    icon,
                    size: 21,
                    color: destructive ? theme.error : theme.muted,
                  ),
                  const SizedBox(width: 14),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w500,
                          color: destructive ? theme.error : theme.text,
                        ),
                      ),
                      if (subtitle != null) ...[
                        const SizedBox(height: 4),
                        Text(
                          subtitle!,
                          style: TextStyle(
                            fontSize: 12,
                            color: theme.muted,
                            height: 1.4,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (trailing != null && !stackTrailing) ...[
                  const SizedBox(width: 10),
                  trailing!,
                ] else if (trailing == null && onTap != null) ...[
                  const SizedBox(width: 10),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 20,
                    color: theme.subtle,
                  ),
                ],
              ],
            );
            if (!stackTrailing) return details;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                details,
                const SizedBox(height: 8),
                Padding(
                  padding: EdgeInsets.only(left: icon == null ? 0 : 35),
                  child: trailing,
                ),
              ],
            );
          },
        ),
      ),
    );
    if (toggle != null) return MergeSemantics(child: row);
    if (onTap == null) return row;
    // Expose the whole navigation row as one button. Controls that carry
    // their own actions (such as a trailing menu) keep a separate node.
    return Semantics(container: true, button: true, enabled: true, child: row);
  }
}

Widget settingsHeading(BuildContext context, String text) => Padding(
  padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
  child: Text(
    text,
    style: TextStyle(
      color: AppTheme.of(context).muted,
      fontSize: 12,
      fontWeight: FontWeight.w600,
    ),
  ),
);

Widget settingsParagraph(BuildContext context, String text) => Padding(
  padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
  child: Text(
    text,
    style: TextStyle(
      color: AppTheme.of(context).muted,
      height: 1.5,
      fontSize: 13,
    ),
  ),
);

Future<void> confirmSettingsAction(
  BuildContext context,
  EditorController controller, {
  required String title,
  required String body,
  required String action,
  required Future<void> Function() onConfirm,
  Key? confirmKey,
}) => showDialog<void>(
  context: context,
  builder: (context) => AnimatedBuilder(
    animation: controller,
    builder: (context, _) => AlertDialog(
      title: Text(title),
      content: Text(body),
      scrollable: true,
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        TextButton(
          key: confirmKey,
          style: TextButton.styleFrom(
            foregroundColor: AppTheme.of(context).error,
          ),
          onPressed: controller.busy || !controller.ready
              ? null
              : () async {
                  Navigator.of(context).pop();
                  await onConfirm();
                },
          child: Text(action),
        ),
      ],
    ),
  ),
);

class AppearanceSettingsPage extends StatelessWidget {
  const AppearanceSettingsPage({super.key, required this.controller});
  final EditorController controller;
  @override
  Widget build(BuildContext context) => SettingsDestination(
    title: 'Appearance',
    controller: controller,
    builder: (context) => [
      SettingsGroup(
        children: [
          for (final value in const ['system', 'light', 'dark'])
            SettingsItem(
              key: Key('appearance_$value'),
              title: switch (value) {
                'system' => 'System',
                'light' => 'Light',
                _ => 'Dark',
              },
              subtitle: value == 'system'
                  ? 'Follow your phone’s appearance'
                  : null,
              icon: switch (value) {
                'system' => Icons.brightness_auto_outlined,
                'light' => Icons.light_mode_outlined,
                _ => Icons.dark_mode_outlined,
              },
              onTap: () => controller.setAppearance(value),
              trailing: Semantics(
                selected: controller.appearance == value,
                child: Icon(
                  controller.appearance == value ? Icons.check_rounded : null,
                  color: AppTheme.of(context).accent,
                  size: 22,
                ),
              ),
            ),
        ],
      ),
      settingsParagraph(
        context,
        'Your choice is remembered. Changing appearance keeps your current edit and prepared files.',
      ),
      if (controller.ready)
        SettingsGroup(
          children: [
            SettingsItem(
              title: 'Haptics',
              icon: Icons.vibration,
              subtitle: 'Light feedback when processing finishes.',
              trailing: Switch.adaptive(
                key: const Key('haptics'),
                value: controller.preferences.haptics,
                onChanged: controller.busy
                    ? null
                    : (v) => controller.changePreference('haptics', v),
              ),
            ),
            SettingsItem(
              title: 'Reduce motion',
              icon: Icons.motion_photos_paused_outlined,
              subtitle: 'Reduce transitions. Your phone’s accessibility setting also applies.',
              trailing: Switch.adaptive(
                key: const Key('reduceMotion'),
                value: controller.preferences.reduceMotion,
                onChanged: controller.busy
                    ? null
                    : (v) => controller.changePreference('reduceMotion', v),
              ),
            ),
          ],
        ),
    ],
  );
}

class LocalProjectsSettingsPage extends StatelessWidget {
  const LocalProjectsSettingsPage({
    super.key,
    required this.controller,
    this.onOpenEditor,
    this.canLeaveEditor,
  });
  final EditorController controller;
  final VoidCallback? onOpenEditor;
  final Future<bool> Function()? canLeaveEditor;

  bool _belongsToEdit(String id) => controller.isBatchMode
      ? controller.batchSelection.contains(id)
      : controller.selected?.id == id;

  Future<void> _openProject(BuildContext context, {String? id}) async {
    final c = controller;
    if (!c.ready || c.busy || onOpenEditor == null) return;
    // Missing items have no editor session. The recovery list can reconnect
    // them without closing another edit or dropping rows from a mixed job.
    if (id == null && c.queue.any((q) => q.stage == WorkStage.missing)) {
      await BatchScreen.open(context, c);
      return;
    }
    if (id == null || c.isBatchMode || c.selected?.id != id) {
      if (canLeaveEditor != null && !await canLeaveEditor!()) return;
      if (!context.mounted ||
          !c.ready ||
          c.busy ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      if (id == null) {
        if (!c.hasWorkToResume) return;
        c.resumeStoredBatch();
      } else {
        final session = c.sessions.where((s) => s.id == id).firstOrNull;
        if (session == null) return;
        c.batchSelection
          ..clear()
          ..add(id);
        c.select(session);
      }
    }
    if (!context.mounted) return;
    Navigator.of(context).pop();
    onOpenEditor!();
  }

  Widget _projects(BuildContext context) {
    final sessions = controller.sessions;
    final labels = projectLabels(sessions);
    return SettingsGroup(
      children: [
        for (final session in sessions)
          SettingsItem(
            key: Key('localProject_${session.id}'),
            title: labels[session.id]!,
            subtitle: [
              if (labels[session.id] != session.displayName)
                '${MaterialLocalizations.of(context).formatCompactDate(session.createdAt.toLocal())} · ${session.inspection.sizeLabel}',
              '${session.inspection.kind.label} · ${session.processing == null ? 'Original working copy' : 'Edited copy available. Check before exporting.'}',
            ].join('\n'),
            icon:
                session.inspection.kind == MediaKind.mp4 ||
                    session.inspection.kind == MediaKind.mov
                ? Icons.movie_outlined
                : Icons.image_outlined,
            onTap: controller.busy || !controller.ready || onOpenEditor == null
                ? null
                : () => _openProject(context, id: session.id),
            trailing: IconButton(
              key: Key('deleteLocalProject_${session.id}'),
              tooltip: 'Delete ${labels[session.id]}',
              icon: Icon(
                Icons.delete_outline_rounded,
                color: AppTheme.of(context).error,
              ),
              onPressed: controller.busy || !controller.ready
                  ? null
                  : () => confirmSettingsAction(
                      context,
                      controller,
                      title: 'Delete Local Project?',
                      body:
                          '${labels[session.id]}\n\n'
                          '${_belongsToEdit(session.id) ? 'The open edit will lose unsaved changes. ' : ''}'
                          'Originals and exported copies stay unchanged.',
                      action: 'Delete project',
                      onConfirm: () => controller.delete(session),
                    ),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => SettingsDestination(
    title: 'Local projects',
    controller: controller,
    builder: (context) => [
      settingsParagraph(
        context,
        'Private working copies stay on this device. Deleting a project does not delete Photos originals, provider files or copies you already exported.',
      ),
      // Keep recovery ahead of a potentially long list and the destructive action.
      if (controller.hasWorkToResume)
        SettingsGroup(
          children: [
            SettingsItem(
              key: const Key('resumeStoredBatch'),
              title: controller.queueTotal == 1
                  ? 'Unfinished edit'
                  : 'Unfinished batch',
              subtitle: 'Review the saved results and retry unfinished files.',
              icon: Icons.refresh_rounded,
              onTap:
                  controller.busy || !controller.ready || onOpenEditor == null
                  ? null
                  : () => _openProject(context),
            ),
          ],
        ),
      if (controller.sessions.isEmpty)
        const SettingsGroup(
          children: [
            SettingsItem(
              title: 'No local projects',
              subtitle: 'Select photos or files on Home to start.',
            ),
          ],
        )
      else
        _projects(context),
      SettingsGroup(
        children: [
          SettingsItem(
            key: const Key('clearCacheButton'),
            title: 'Clear all local projects',
            icon: Icons.delete_sweep_outlined,
            destructive: true,
            onTap: controller.busy || !controller.ready
                ? null
                : () => confirmSettingsAction(
                    context,
                    controller,
                    title: 'Clear Local Projects?',
                    body: 'Remove local projects, unsaved changes, unfinished jobs and project history. Photos originals, provider files, previous version backups, files in Processed Media and already exported copies remain unchanged.',
                    action: 'Clear projects',
                    confirmKey: const Key('confirmClearCacheButton'),
                    onConfirm: controller.clear,
                  ),
          ),
        ],
      ),
    ],
  );
}

class PhotosGuideSettingsPage extends StatelessWidget {
  const PhotosGuideSettingsPage({super.key, required this.controller});
  final EditorController controller;
  @override
  Widget build(BuildContext context) => SettingsDestination(
    title: 'Photos guide',
    controller: controller,
    builder: (context) => [
      SettingsGroup(
        children: const [
          SettingsItem(
            title: '1. Create an edited copy',
            subtitle: 'Review your changes, then create the copy. Originals remain unchanged.',
          ),
          SettingsItem(
            title: '2. Export to Files',
            subtitle: 'Choose a folder you can find again. Warnings about other file details allow export. Incomplete checks require your acknowledgment; failed media or requested-edit checks block export.',
          ),
          SettingsItem(
            title: '3. Upload through Safari',
            subtitle: 'On your phone, open iCloud Photos in Safari, sign in yourself and upload the exported file using the available upload control. You can also upload through iCloud Photos from your computer.',
          ),
          SettingsItem(
            title: '4. Wait for Photos to sync',
            subtitle: 'Use the same Apple Account with iCloud Photos enabled. Confirm the copy appears, then check its information on your phone.',
          ),
        ],
      ),
      settingsHeading(context, 'Photos labels'),
      settingsParagraph(
        context,
        'Embedded metadata and Photos app-origin labels are separate. Editing camera fields does not prove that a Photos attribution label is absent. Apple controls the resulting Photos presentation. Save to Photos adds a new asset if you allow it. Use Files if you prefer to choose when and how to import.',
      ),
      SettingsGroup(
        children: [
          SettingsItem(
            key: const Key('openICloudFromSettings'),
            title: 'Open iCloud Photos',
            icon: Icons.open_in_browser_rounded,
            onTap: controller.busy ? null : controller.openICloud,
          ),
        ],
      ),
    ],
  );
}

class MediaExportSettingsPage extends StatelessWidget {
  const MediaExportSettingsPage({super.key, required this.controller});
  final EditorController controller;
  @override
  Widget build(BuildContext context) => SettingsDestination(
    title: 'Media & export',
    controller: controller,
    builder: (context) => [
      SettingsGroup(
        children: [
          SettingsItem(
            key: const Key('supportedContainersRow'),
            title: 'Supported formats',
            icon: Icons.perm_media_outlined,
            subtitle: controller.ready
                ? '${controller.capabilities!.formats.map((f) => f.toUpperCase()).join(' · ')}\nField and file-layout limits apply.'
                : 'Format support is available after startup.',
          ),
          const SettingsItem(
            key: Key('preserveOriginalsRow'),
            title: 'Originals stay unchanged',
            icon: Icons.lock_outline_rounded,
            subtitle: 'Edits create a separate local copy. Source media remains bit-for-bit identical; conversion or re-encoding is not used as a fallback.',
          ),
          const SettingsItem(
            title: 'Verification before export',
            icon: Icons.verified_outlined,
            subtitle: 'Each copy is checked before export. Changes to other file details show a warning and allow export. Failed media or requested-edit checks block export. Limited checks still require your acknowledgment.',
          ),
          const SettingsItem(
            title: 'Where your copy goes',
            icon: Icons.folder_outlined,
            subtitle: 'Fully verified copies may appear in the app’s Files folder. Export to Files lets you choose a destination. Share opens the system share sheet; neither action confirms a Photos upload.',
          ),
          const SettingsItem(
            title: 'Live Photos',
            icon: Icons.motion_photos_off_outlined,
            subtitle: 'Paired Live Photos are outside the editor’s scope. Use a still image with Live turned off. The app does not flatten Live Photos or drop video tracks.',
          ),
        ],
      ),
    ],
  );
}
