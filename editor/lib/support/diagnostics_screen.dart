// Dart · diagnostics_screen.dart · Flutter · recovery, support and revalidation
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_brand.dart';
import '../app_theme.dart';
import '../components/controls.dart';
import '../editor_controller.dart';
import '../license_gate.dart';
import '../settings_destinations.dart';
import '../workspace/documents.dart';
import '../workspace/storage.dart';
import 'access_help.dart';
import 'check_panel.dart';
import 'diagnostics.dart';

void openSupportPage(
  BuildContext context,
  Widget page, {
  required Widget from,
}) {
  final navigator = Navigator.of(context);
  final previous = ModalRoute.of(context)?.settings.arguments;
  if (previous is SettingsOrigin &&
      previous.page == page.runtimeType &&
      navigator.canPop()) {
    navigator.pop();
    return;
  }
  // Linked guides can lead back to each other. Remember the immediate
  // source without retaining the page or its controller.
  final title =
      context.findAncestorWidgetOfExactType<SettingsDestination>()?.title ??
      'Home';
  final origin = SettingsOrigin(page: from.runtimeType, title: title);
  navigator.push<void>(
    MaterialPageRoute<void>(
      settings: RouteSettings(arguments: origin),
      builder: (_) => page,
    ),
  );
}

Future<void> copyError(BuildContext context, String id, String title) async {
  String message;
  try {
    final code = shortCode(id);
    await Clipboard.setData(ClipboardData(text: '$code · $id · $title'));
    message = 'Error copied. No files or details included.';
  } catch (_) {
    message = 'Couldn’t copy. Use ${shortCode(id)} when contacting support.';
  }
  if (context.mounted) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }
}

String _when(DateTime? date) {
  if (date == null) return 'No record';
  final d = date.toLocal();
  return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')} at ${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
}

Future<void> openOfficialUpdate(
  BuildContext context,
  EditorController c,
) async {
  bool opened = false;
  try {
    final api = c.bridge;
    if (api is SupportService) {
      opened = await (api as SupportService).openUpdate();
    }
  } catch (_) {}
  if (!context.mounted || opened) return;
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Open in Safari'),
      scrollable: true,
      content: const SelectableText(
        'https://zlarp.com/apps/metadata-editor/update',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Done'),
        ),
      ],
    ),
  );
}

class LicenseDetails extends StatelessWidget {
  const LicenseDetails({super.key, required this.controller});
  final EditorController controller;
  @override
  Widget build(BuildContext context) {
    final access = ZlarpLicenseGate.current(context);
    final valid = access?.validAt(DateTime.now()) ?? false;
    final cached = access?.reason == 'offline';
    return SettingsDestination(
      controller: controller,
      title: 'License',
      builder: (ctx) => [
        SettingsGroup(
          children: [
            SettingsItem(
              icon: Icons.verified_user_outlined,
              title: 'This installation',
              subtitle: valid
                  ? (cached
                        ? 'Using saved verification'
                        : 'Activated on this iPhone')
                  : 'Verification needed',
              trailing: Icon(
                valid ? Icons.check_circle : Icons.info_outline,
                color: valid
                    ? AppTheme.of(ctx).success
                    : AppTheme.of(ctx).muted,
              ),
            ),
            SettingsItem(
              icon: Icons.credit_card_outlined,
              title: 'Subscription',
              subtitle: valid
                  ? 'Entitled at last check. Manage billing and device slots in your Zlarp account.'
                  : accessHelp(access?.reason).detail,
            ),
            SettingsItem(
              icon: Icons.history,
              title: 'Last successful check',
              subtitle: _when(access?.verifiedAt),
            ),
            SettingsItem(
              icon: Icons.schedule,
              title: 'Offline access until',
              subtitle: _when(access?.expiresAt),
            ),
          ],
        ),
        settingsParagraph(
          ctx,
          'Offline access ends when the saved verification expires. Your billing date is in Zlarp.',
        ),
        if (cached && access?.condition != null)
          SettingsMessage(message: accessHelp(access?.condition).detail),
        SettingsGroup(
          children: [
            SettingsItem(
              key: const Key('restoreHere'),
              title: 'Restore license',
              icon: Icons.sync_rounded,
              subtitle: 'Verify this installation using your saved key.',
              onTap: controller.busy
                  ? null
                  : () async {
                      final status = await ZlarpLicenseGate.restore(ctx);
                      if (ctx.mounted && ModalRoute.isCurrentOf(ctx) == true) {
                        final messenger = ScaffoldMessenger.of(ctx);
                        messenger.removeCurrentSnackBar();
                        if (status?.validAt(DateTime.now()) == true) {
                          messenger.showSnackBar(
                            SnackBar(
                              content: Text(
                                status?.reason == 'offline'
                                    ? 'No new verification. Using saved access.'
                                    : 'License verified.',
                              ),
                            ),
                          );
                        }
                      }
                    },
            ),
            SettingsItem(
              title: 'Open my purchase',
              subtitle: 'Sign in to Zlarp to view your download and account.',
              icon: Icons.open_in_new,
              onTap: controller.busy
                  ? null
                  : () => openOfficialUpdate(ctx, controller),
            ),
            SettingsItem(
              title: 'Troubleshooting',
              icon: Icons.monitor_heart_outlined,
              onTap: () => openSupportPage(
                ctx,
                DiagnosticsSettingsPage(controller: controller),
                from: this,
              ),
            ),
            SettingsItem(
              title: 'Remove saved key',
              destructive: true,
              icon: Icons.key_off_outlined,
              onTap: controller.busy
                  ? null
                  : () async {
                      final remove = await showDialog<bool>(
                        context: ctx,
                        builder: (dialog) => AlertDialog(
                          title: const Text('Remove saved key?'),
                          scrollable: true,
                          content: const Text(
                            'This locks the editor until you activate again. Projects and presets stay here. Your subscription and device slots on Zlarp are unchanged.',
                          ),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.pop(dialog, false),
                              child: const Text('Cancel'),
                            ),
                            TextButton(
                              onPressed: () => Navigator.pop(dialog, true),
                              child: const Text('Remove key'),
                            ),
                          ],
                        ),
                      );
                      if (remove == true && ctx.mounted) {
                        await ZlarpLicenseGate.changeKey(ctx);
                      }
                    },
            ),
          ],
        ),
      ],
    );
  }
}

class DiagnosticsSettingsPage extends StatelessWidget {
  const DiagnosticsSettingsPage({super.key, required this.controller});
  final EditorController controller;
  @override
  Widget build(BuildContext context) {
    final c = controller;
    final api = c.bridge;
    final license = ZlarpLicenseGate.current(context);
    return SettingsDestination(
      title: 'Diagnostics',
      controller: c,
      builder: (ctx) => [
        SettingsGroup(
          children: [
            SettingsItem(
              title: 'Swift Media Engine',
              icon: Icons.memory_rounded,
              subtitle:
                  '${AppBrand.engineCore} · ${c.ready ? 'Ready' : 'Not ready'} · Startup',
              trailing: Icon(
                c.ready ? Icons.check_rounded : Icons.hourglass_empty,
                color: c.ready
                    ? AppTheme.of(ctx).success
                    : AppTheme.of(ctx).muted,
              ),
            ),
            if (!c.ready)
              SettingsItem(
                key: const Key('retryStartupFromSettings'),
                title: 'Retry startup',
                icon: Icons.refresh_rounded,
                onTap: c.busy ? null : c.initialize,
              ),
            if (c.recentFailures.isNotEmpty)
              SettingsItem(
                title: 'Recent errors',
                subtitle: c.recentFailures.map(shortCode).join(' · '),
                icon: Icons.history,
                trailing: TextButton(
                  onPressed: () =>
                      copyError(ctx, c.recentFailures.first, AppBrand.name),
                  child: const Text('Copy error'),
                ),
              ),
          ],
        ),
        if (api is SupportService)
          CheckPanel(
            key: const Key('deviceChecks'),
            service: api as SupportService,
            disabled: c.busy,
            exporter: api is DocumentExchange ? api as DocumentExchange : null,
            sharing: api is DocumentSharing ? api as DocumentSharing : null,
            report: (checks) => DiagnosticReport(
              checks: checks,
              startup: c.ready,
              activated: license?.validAt(DateTime.now()),
              reason: license?.reason,
              lastVerified: license?.verifiedAt,
              recent: c.recentFailures,
              batch: c.queueFailedCount > 0,
              recovery:
                  c.queueAttentionCount > 0 ||
                  c.receiptIssue ||
                  c.unconfirmedSaves.isNotEmpty ||
                  c.isolatedSessions > 0,
            ),
          ),
        const SizedBox(height: 12),
        SettingsGroup(
          children: [
            SettingsItem(
              icon: Icons.help_outline,
              title: 'Help & common questions',
              onTap: () =>
                  openSupportPage(ctx, HelpPage(controller: c), from: this),
            ),
            if (license != null)
              SettingsItem(
                icon: Icons.key_rounded,
                title: 'License & restore',
                onTap: () => openSupportPage(
                  ctx,
                  LicenseDetails(controller: c),
                  from: this,
                ),
              ),
            if (c.ready && api is WorkspaceStorage)
              SettingsItem(
                key: const Key('resetTemporary'),
                icon: Icons.cleaning_services_outlined,
                title: 'Reset temporary data',
                subtitle: 'Clear disposable previews and staging files.',
                onTap: c.busy
                    ? null
                    : () => confirmSettingsAction(
                        ctx,
                        c,
                        title: 'Clear temporary data?',
                        body: 'Originals, edited copies, receipts, unfinished work, settings and licenses stay in place.',
                        action: 'Clear temporary data',
                        onConfirm: () => c.inspectSpace(clean: true),
                      ),
              ),
            SettingsItem(
              title: 'Contact support',
              icon: Icons.mail_outline,
              onTap: c.busy ? null : c.openSupportEmail,
            ),
            const SettingsItem(
              key: Key('privacyGuaranteeRow'),
              title: 'Privacy Guarantee',
              icon: Icons.shield_outlined,
              subtitle: 'On-device processing · No analytics · Cloud-backed imports may download',
            ),
          ],
        ),
        settingsParagraph(
          ctx,
          '${AppBrand.name} ${AppBrand.version} (Build ${AppBrand.buildNumber}) · by ${AppBrand.developer}',
        ),
      ],
    );
  }
}

class HelpPage extends StatelessWidget {
  const HelpPage({super.key, required this.controller});
  final EditorController controller;
  @override
  Widget build(BuildContext context) => SettingsDestination(
    controller: controller,
    title: 'Help & questions',
    builder: (ctx) => [
      const SectionLabel('Common questions'),
      SettingsGroup(
        children: [
          for (final pair in const [
            (
              'How do I start?',
              'Select one or more items from Photos or Files. Check the generated settings, change your camera or location, then create a copy. Originals stay intact.',
            ),
            (
              'Why is a file unavailable?',
              'Download its original in Photos or Files first. Check space and Photos access. For a paired Live Photo, select a separate still image.',
            ),
            (
              'Did my save finish?',
              'Open the folder or Photos and check the name and content. If asked, mark a confirmed copy as saved. Retry only if you cannot find it.',
            ),
            (
              'What if a batch stops?',
              'Use Resume on Home. Continue pending items or retry a failed file. If the original is missing, locate the matching file. Completed copies stay ready.',
            ),
            (
              'Why do my details look different?',
              'Photos chooses what to display. Reopen the exported file in Info to compare its fields. Editing metadata keeps the encoded resolution, frame rate and codec.',
            ),
            (
              'Can I edit offline?',
              'Local files work while your saved license is valid. Cloud downloads, place search, license renewal and update checks need a connection.',
            ),
            (
              'Where do I find my license?',
              'Open your purchase in Zlarp. Use the same key after renewal. Never send a key to support.',
            ),
            (
              'What if the app closes?',
              'Keep the app installed. Note the last action and version. Reopen, check unfinished work, and run diagnostics. If it closes before activation, contact support by email.',
            ),
          ])
            ExpansionTile(
              title: Text(pair.$1),
              childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 18),
              children: [Text(pair.$2, style: const TextStyle(height: 1.4))],
            ),
        ],
      ),
      SettingsGroup(
        children: [
          SettingsItem(
            title: 'Saving to Photos',
            icon: Icons.photo_library_outlined,
            onTap: () => openSupportPage(
              ctx,
              PhotosGuideSettingsPage(controller: controller),
              from: this,
            ),
          ),
          SettingsItem(
            title: 'Installation help',
            icon: Icons.install_mobile,
            onTap: () => openSupportPage(
              ctx,
              AppInformationSettingsPage(controller: controller),
              from: this,
            ),
          ),
          SettingsItem(
            title: 'Contact support',
            subtitle: AppBrand.supportEmail,
            icon: Icons.mail_outline,
            onTap: controller.busy ? null : controller.openSupportEmail,
          ),
        ],
      ),
    ],
  );
}

class AppInformationSettingsPage extends StatelessWidget {
  const AppInformationSettingsPage({super.key, required this.controller});
  final EditorController controller;
  @override
  Widget build(BuildContext context) {
    final c = controller;
    return SettingsDestination(
      title: 'App information',
      controller: c,
      builder: (ctx) => [
        SettingsGroup(
          children: const [
            SettingsItem(
              title: AppBrand.name,
              subtitle: 'by ${AppBrand.developer}',
              icon: Icons.info_outline_rounded,
            ),
            SettingsItem(
              title: 'Version',
              subtitle: '${AppBrand.version} · Build ${AppBrand.buildNumber}',
            ),
            SettingsItem(title: 'Native engine', subtitle: AppBrand.engineCore),
            SettingsItem(
              title: 'Local processing',
              subtitle: 'Media processing stays on your device. Zlarp verifies your license online.',
            ),
          ],
        ),
        if (c.bridge is SupportService) ...[
          settingsHeading(ctx, 'UPDATES'),
          SettingsGroup(
            children: [
              if (c.ready) ...[
                SettingsItem(
                  key: const Key('checkUpdates'),
                  title: c.checkingUpdate ? 'Checking…' : 'Check for updates',
                  icon: Icons.refresh,
                  subtitle:
                      c.release?.summary ??
                      'Read the public version from GitHub.',
                  onTap: c.checkingUpdate || c.busy ? null : c.findUpdates,
                ),
                SettingsItem(
                  title: 'Notify me in the app',
                  subtitle: 'Check the public GitHub release on launch, at most once per day.',
                  icon: Icons.notifications_none,
                  trailing: Switch.adaptive(
                    value: c.checkForUpdates,
                    onChanged: c.busy ? null : c.updateNotifications,
                  ),
                ),
              ],
              SettingsItem(
                title: 'Download from Zlarp',
                key: const Key('officialUpdate'),
                icon: Icons.open_in_new,
                subtitle: 'Sign in to your purchase.',
                onTap: c.busy ? null : () => openOfficialUpdate(ctx, c),
              ),
            ],
          ),
        ],
        const SectionLabel('What’s new in 2.0'),
        settingsParagraph(
          ctx,
          'Resume interrupted batches, retry individual files and verify saved copies. Explore the lens guide, compare edits, and back up presets. Diagnostics let you check the app before contacting support.',
        ),
        const SectionLabel('Installation & renewal'),
        settingsParagraph(
          ctx,
          '1. Export personal presets and keep originals and edited copies in Files before an upgrade. Keep the existing app installed.',
        ),
        settingsParagraph(
          ctx,
          '2. Download the IPA from Zlarp. Renew and sign with your existing authorized sideloading tool. Check that it keeps the same team, app identifier and keychain access. Stop if it asks to erase the app.',
        ),
        settingsParagraph(
          ctx,
          '3. Install in place. Open the editor, let it restore your data and check presets and unfinished work. Select Restore license if prompted.',
        ),
        settingsParagraph(
          ctx,
          'If iOS refuses to launch the app, check the signing expiry and device authorization in your signing tool. If a migration fails, keep the original installation and contact support.',
        ),
        SettingsGroup(
          children: [
            SettingsItem(
              title: 'Installation help & FAQ',
              icon: Icons.help_outline,
              onTap: () =>
                  openSupportPage(ctx, HelpPage(controller: c), from: this),
            ),
            SettingsItem(
              title: 'Contact support',
              icon: Icons.mail_outline,
              onTap: c.busy ? null : c.openSupportEmail,
            ),
          ],
        ),
      ],
    );
  }
}
