import 'dart:ui' show SemanticsRole;

import 'package:flutter/material.dart';

import 'app_brand.dart';
import 'app_theme.dart';
import 'components/word_title.dart';
import 'editor_app.dart';
import 'editor_controller.dart';
import 'legal_documents.dart';
import 'license_gate.dart';
import 'media_bridge.dart';
import 'settings_destinations.dart';
import 'preferences_screen.dart';
import 'support/access_help.dart' show accessHelp;
import 'support/diagnostics.dart' show shortCode;
import 'support/diagnostics_screen.dart';
import 'workspace/preset_library.dart';
import 'workspace/history_screen.dart';
part 'support/error_reference.dart';
part 'support/error_catalog.dart';
part 'support/legal_reader.dart';

/// Simple grouped Settings; every tool opens a focused destination.
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({
    super.key,
    required this.controller,
    this.isTab = false,
    this.canLeaveEditor,
    this.onOpenEditor,
    this.onBack,
  });
  final EditorController controller;
  final bool isTab;
  final Future<bool> Function()? canLeaveEditor;
  final VoidCallback? onOpenEditor;
  final VoidCallback? onBack;

  void _open(BuildContext context, Widget page) =>
      Navigator.of(context)
          .push<void>(MaterialPageRoute<void>(builder: (_) => page));

  void _legal(BuildContext context, String title, String content) =>
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (_) => _LegalDocumentSheet(title: title, content: content),
      );

  @override
  Widget build(BuildContext context) {
    final theme = AppTheme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Settings',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
        ),
        leading: isTab && onBack == null
            ? null
            : IconButton(
                key: const Key('settingsBackButton'),
                tooltip: 'Back to Home',
                icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20),
                onPressed: onBack ?? () => Navigator.of(context).pop(),
              ),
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
                label: 'App settings',
                child: PreferenceProgress(
                  controller: controller,
                  child: ListView(
                    key: const Key('settingsScroll'),
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
                    children: [
                      if (controller.statePersistenceError != null)
                        const SettingsMessage(
                          key: Key('settingsPersistenceWarning'),
                          message: 'Your latest preferences could not be saved. Try again before closing the app.',
                          isError: true,
                        ),
                      if (controller.error != null &&
                          !controller.supportHandoffFailed)
                        SettingsMessage(
                          key: const Key('settingsOperationError'),
                          message: controller.error!,
                          isError: true,
                        )
                      else if (controller.notice != null)
                        SettingsMessage(
                          key: const Key('settingsOperationNotice'),
                          message: controller.notice!,
                        ),
                      if (controller.busy &&
                          controller.operation != EditorOperation.preferences)
                        SettingsMessage(
                          key: const Key('settingsOperationProgress'),
                          message: controller.progressLabel,
                        ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
                        child: Column(
                          children: [
                            const MetadataMark(size: 80),
                            const SizedBox(height: 14),
                            const WordTitle(
                              AppBrand.name,
                              align: TextAlign.center,
                              style: TextStyle(
                                fontSize: 23,
                                fontWeight: FontWeight.w700,
                                letterSpacing: -0.5,
                              ),
                            ),
                            const SizedBox(height: 5),
                            Text(
                              'by ${AppBrand.developer}',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 13,
                                color: theme.muted,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              'Version ${AppBrand.version}',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 12,
                                color: theme.subtle,
                              ),
                            ),
                          ],
                        ),
                      ),
                      settingsHeading(context, 'GENERAL'),
                      SettingsGroup(
                        children: [
                          if (ZlarpLicenseGate.available(context))
                            SettingsItem(
                              key: const Key('licenseRow'),
                              title: 'License',
                              icon: Icons.key_outlined,
                              onTap: controller.busy
                                  ? null
                                  : () => _open(
                                      context,
                                      LicenseDetails(controller: controller),
                                    ),
                            ),
                          SettingsItem(
                            key: const Key('appearanceRow'),
                            title: 'Appearance',
                            icon: Icons.contrast_rounded,
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  switch (controller.appearance) {
                                    'light' => 'Light',
                                    'dark' => 'Dark',
                                    _ => 'System',
                                  },
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: theme.muted,
                                  ),
                                ),
                                const SizedBox(width: 4),
                                Icon(
                                  Icons.chevron_right_rounded,
                                  size: 20,
                                  color: theme.subtle,
                                ),
                              ],
                            ),
                            onTap: () => _open(
                              context,
                              AppearanceSettingsPage(controller: controller),
                            ),
                          ),
                          if (controller.ready)
                            SettingsItem(
                              key: const Key('editingDefaults'),
                              title: 'Editing & saving',
                              icon: Icons.tune_rounded,
                              onTap: () => _open(
                                context,
                                EditorDefaults(controller: controller),
                              ),
                            ),
                          SettingsItem(
                            key: const Key('localProjectsRow'),
                            title: 'Local projects',
                            icon: Icons.folder_outlined,
                            onTap: () => _open(
                              context,
                              LocalProjectsSettingsPage(
                                controller: controller,
                                canLeaveEditor: canLeaveEditor,
                                onOpenEditor: onOpenEditor,
                              ),
                            ),
                          ),
                          if (controller.ready)
                            SettingsItem(
                              key: const Key('activityRow'),
                              title: 'History & storage',
                              icon: Icons.history_rounded,
                              onTap: () => _open(
                                context,
                                HistoryScreen(
                                  controller: controller,
                                  onOpenEditor: onOpenEditor,
                                ),
                              ),
                            ),
                          SettingsItem(
                            key: const Key('savedPresetsRow'),
                            title: 'Saved presets',
                            icon: Icons.bookmark_outline_rounded,
                            onTap: () => _open(
                              context,
                              PresetLibrary(
                                controller: controller,
                                onOpenEditor: onOpenEditor,
                              ),
                            ),
                          ),
                        ],
                      ),
                      settingsHeading(context, 'HELP'),
                      if (controller.lastErrorCode != null)
                        _recentIssue(context),
                      SettingsGroup(
                        children: [
                          SettingsItem(
                            key: const Key('errorGuideRow'),
                            title: 'Error Codes & Fixes',
                            icon: Icons.menu_book_outlined,
                            onTap: () => openErrorGuidePage(
                              context,
                              controller: controller,
                              highlightedCode: controller.lastErrorCode,
                              onOpenEditor: onOpenEditor,
                            ),
                          ),
                          SettingsItem(
                            key: const Key('photosAttributionRow'),
                            title: 'Photos guide',
                            icon: Icons.photo_library_outlined,
                            onTap: () => _open(
                              context,
                              PhotosGuideSettingsPage(controller: controller),
                            ),
                          ),
                          SettingsItem(
                            key: const Key('contactSupportRow'),
                            title: 'Contact support',
                            subtitle: controller.supportHandoffFailed
                                ? controller.error
                                : null,
                            icon: Icons.mail_outline_rounded,
                            onTap: controller.busy
                                ? null
                                : controller.openSupportEmail,
                          ),
                        ],
                      ),
                      settingsHeading(context, 'ABOUT'),
                      SettingsGroup(
                        children: [
                          SettingsItem(
                            key: const Key('mediaExportDetails'),
                            title: 'Media & export',
                            icon: Icons.perm_media_outlined,
                            onTap: () => _open(
                              context,
                              MediaExportSettingsPage(controller: controller),
                            ),
                          ),
                          SettingsItem(
                            key: const Key('engineDetails'),
                            title: 'Diagnostics',
                            icon: Icons.monitor_heart_outlined,
                            onTap: () => _open(
                              context,
                              DiagnosticsSettingsPage(controller: controller),
                            ),
                          ),
                          SettingsItem(
                            key: const Key('appInformationRow'),
                            title: 'App information',
                            icon: Icons.info_outline_rounded,
                            onTap: () => _open(
                              context,
                              AppInformationSettingsPage(
                                controller: controller,
                              ),
                            ),
                          ),
                          SettingsItem(
                            key: const Key('visitWebsiteRow'),
                            title: 'Visit Website',
                            icon: Icons.language_rounded,
                            onTap: controller.busy
                                ? null
                                : controller.openWebsite,
                          ),
                        ],
                      ),
                      SettingsGroup(
                        children: [
                          SettingsItem(
                            key: const Key('privacyPolicyRow'),
                            title: 'Privacy Policy',
                            icon: Icons.shield_outlined,
                            onTap: () => _legal(
                              context,
                              'Privacy Policy',
                              LegalDocuments.privacyPolicy,
                            ),
                          ),
                          SettingsItem(
                            key: const Key('termsOfUseRow'),
                            title: 'Terms of Use',
                            icon: Icons.description_outlined,
                            onTap: () => _legal(
                              context,
                              'Terms of Use',
                              LegalDocuments.termsOfUse,
                            ),
                          ),
                        ],
                      ),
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

  Widget _recentIssue(BuildContext context) {
    final theme = AppTheme.of(context);
    final code = controller.lastErrorCode!;
    final entry = kErrorGuideCatalog
        .where((entry) => entry.code == code)
        .firstOrNull;
    return Container(
      key: const Key('recentErrorBanner'),
      padding: const EdgeInsets.fromLTRB(16, 12, 6, 12),
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: theme.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: theme.border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Last recorded issue',
                  style: TextStyle(color: theme.muted, fontSize: 13),
                ),
                const SizedBox(height: 4),
                Text(
                  entry?.title ?? 'Unknown issue',
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: theme.text,
                  ),
                ),
                const SizedBox(height: 4),
                if (controller.lastErrorTime case final time?) ...[
                  Text(
                    formatActivityTime(context, time),
                    style: TextStyle(color: theme.muted, fontSize: 13),
                  ),
                  const SizedBox(height: 4),
                ],
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    code,
                    key: const Key('recentErrorCodeBadge'),
                    style: TextStyle(
                      fontSize: 11,
                      color: theme.muted,
                      fontFamily: 'monospace',
                    ),
                  ),
                ),
                TextButton(
                  key: const Key('viewRecentErrorFixButton'),
                  onPressed: () => openErrorGuidePage(
                    context,
                    controller: controller,
                    highlightedCode: code,
                    onOpenEditor: onOpenEditor,
                  ),
                  child: const Text('View diagnostic steps'),
                ),
              ],
            ),
          ),
          IconButton(
            key: const Key('dismissRecentErrorButton'),
            tooltip: 'Clear error history',
            onPressed: controller.clearLastError,
            icon: Icon(Icons.close_rounded, color: theme.muted, size: 18),
          ),
        ],
      ),
    );
  }
}
