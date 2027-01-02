import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_brand.dart';
import 'components/metadata_mark.dart' show LaunchCover;
import 'workspace/home.dart';
import 'workspace/import_feedback.dart';
import 'app_theme.dart';
import 'editor_controller.dart';
import 'license_gate.dart';
import 'media_bridge.dart';

import 'metadata_form.dart';
import 'settings_screen.dart';

export 'components/metadata_mark.dart';

class MetadataEditorApp extends StatefulWidget {
  const MetadataEditorApp({
    super.key,
    this.controller,
    this.applicationBuilder,
  });
  final EditorController? controller;
  final TransitionBuilder? applicationBuilder;

  @override
  State<MetadataEditorApp> createState() => _MetadataEditorAppState();
}

class _MetadataEditorAppState extends State<MetadataEditorApp>
    with WidgetsBindingObserver {
  late final EditorController controller;

  // Home and each routed editor observe their own progress. Only invalidate
  // the theme and application host when their inputs have changed.
  (String, bool, bool) get _presentation => (
    controller.appearance,
    controller.preferences.reduceMotion,
    controller.starting,
  );
  late (String, bool, bool) _lastPresentation;

  void _updatePresentation() {
    final next = _presentation;
    if (next == _lastPresentation) return;
    setState(() => _lastPresentation = next);
  }

  @override
  void initState() {
    super.initState();
    controller = widget.controller ?? EditorController(NativeMediaBridge());
    _lastPresentation = _presentation;
    controller.addListener(_updatePresentation);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didHaveMemoryPressure() =>
      controller.pauseForResources(memoryPressure: true);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) controller.pauseForResources();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    controller.removeListener(_updatePresentation);
    if (widget.controller == null) controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: AppBrand.name,
    debugShowCheckedModeBanner: false,
    themeAnimationDuration:
        controller.preferences.reduceMotion ||
            controller.starting ||
            MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : kThemeAnimationDuration,
    builder: (context, child) {
      final media = MediaQuery.of(context);
      final reduce =
          controller.preferences.reduceMotion ||
          media.disableAnimations ||
          media.accessibleNavigation;
      final content =
          widget.applicationBuilder?.call(context, child) ??
          child ??
          const SizedBox.shrink();
      return MediaQuery(
        data: media.copyWith(disableAnimations: reduce),
        child: Theme(
          data: reduce
              ? Theme.of(context).copyWith(
                  pageTransitionsTheme: PageTransitionsTheme(
                    builders: {
                      for (final platform in TargetPlatform.values)
                        platform: const _StaticPageTransition(),
                    },
                  ),
                )
              : Theme.of(context),
          child: content,
        ),
      );
    },
    theme: AppTheme.lightTheme(),
    darkTheme: AppTheme.darkTheme(),
    themeMode: switch (controller.appearance) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    },
    home: EditorHome(controller: controller),
  );
}

class _StaticPageTransition extends PageTransitionsBuilder {
  const _StaticPageTransition();
  @override
  Duration get transitionDuration => Duration.zero;
  @override
  Duration get reverseTransitionDuration => Duration.zero;
  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => child;
}

class EditorHome extends StatefulWidget {
  const EditorHome({super.key, this.controller});
  final EditorController? controller;
  @override
  State<EditorHome> createState() => _EditorHomeState();
}

class _EditorHomeState extends State<EditorHome> {
  late final EditorController controller;
  int _selectedTabIndex = 0;
  DraftStatus? _draft;
  bool _confirming = false;
  void _draftChanged(DraftStatus next) {
    if (mounted && next != _draft) setState(() => _draft = next);
  }

  @override
  void initState() {
    super.initState();
    controller = widget.controller ?? EditorController(NativeMediaBridge());
    controller.addListener(_update);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) controller.initialize();
    });
  }

  void _update() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    controller.removeListener(_update);
    if (widget.controller == null) controller.dispose();
    super.dispose();
  }

  Future<bool> _canLeaveEditor() async {
    if (controller.busy ||
        !controller.ready ||
        _confirming ||
        _draft?.preparing == true) {
      return false;
    }
    if (controller.selected != null && _draft?.edited == true) {
      _confirming = true;
      final session = controller.selected?.id;
      final discard = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          scrollable: true,
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 18,
            vertical: 16,
          ),
          title: const Text('Leave this edit?'),
          content: const Text(
            'Changes you haven’t processed will be lost. Your originals and saved copies will stay the same.',
          ),
          actions: [
            TextButton(
              key: const Key('continueEditing'),
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Keep editing'),
            ),
            TextButton(
              key: const Key('discardDraft'),
              onPressed: () => Navigator.pop(ctx, true),
              style: TextButton.styleFrom(
                foregroundColor: AppTheme.of(ctx).error,
              ),
              child: const Text('Discard edits'),
            ),
          ],
        ),
      );
      _confirming = false;
      if (!mounted ||
          discard != true ||
          controller.busy ||
          !controller.ready ||
          session != controller.selected?.id) {
        return false;
      }
    }
    return true;
  }

  Future<void> _returnHome() async {
    if (!await _canLeaveEditor() || !mounted) return;
    _draft = null;
    for (final item in controller.sessions) {
      if (controller.batchSelection.contains(item.id)) {
        controller.toggleBatch(item, false);
      }
    }
    controller.select(null);
  }

  void _openErrorCodes() {
    setState(() => _selectedTabIndex = 1);
    openErrorGuidePage(
      context,
      controller: controller,
      onOpenEditor: () => setState(() => _selectedTabIndex = 0),
    );
  }

  @override
  Widget build(BuildContext context) {
    final session = controller.selected;
    final batchSources = controller.sessions
        .where((item) => controller.batchSelection.contains(item.id))
        .toList();
    final isBatch = controller.isBatchMode && batchSources.isNotEmpty;

    final isEditing = session != null || isBatch;
    // Don't assume the system theme while reading an existing preference.
    // Keep Settings reachable during delayed loads or after a read failure.
    if (controller.awaitingAppearance && _selectedTabIndex == 0) {
      final themed = ZlarpLicenseGate.openedFromActivation(context);
      return Scaffold(
        resizeToAvoidBottomInset: false,
        body: Stack(
          fit: StackFit.expand,
          children: [
            LaunchCover(message: 'Opening your projects…', themed: themed),
            SafeArea(
              child: Align(
                alignment: Alignment.topRight,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(0, 12, 20, 0),
                  child: IconButton(
                    key: const Key('openSettings'),
                    tooltip: 'Settings',
                    color: themed ? AppTheme.of(context).text : Colors.white,
                    icon: const Icon(Icons.tune_rounded),
                    onPressed: () => setState(() => _selectedTabIndex = 1),
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }
    final appBar = _selectedTabIndex == 0 && isEditing
        ? AppBar(
            leading: !isEditing
                ? null
                : IconButton(
                    key: const Key('backToHome'),
                    tooltip: 'Back to Home',
                    onPressed: controller.busy || !controller.ready
                        ? null
                        : _returnHome,
                    icon: const Icon(
                      Icons.arrow_back_ios_new_rounded,
                      size: 20,
                    ),
                  ),
            title: isEditing
                ? Text(
                    isBatch
                        ? '${_draft?.count ?? batchSources.length} selected'
                        : 'Edit metadata',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  )
                : null,
            actions: [
              IconButton(
                key: const Key('openSettings'),
                tooltip: 'Settings',
                icon: const Icon(Icons.tune_rounded),
                onPressed: () => setState(() => _selectedTabIndex = 1),
              ),
              const SizedBox(width: 8),
            ],
          )
        : null;

    final header = !isEditing
        ? Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 6),
            child: HomeHeader(
              onSettings: () => setState(() => _selectedTabIndex = 1),
            ),
          )
        : null;
    final retrying =
        isEditing &&
        !isBatch &&
        _draft?.result == true &&
        controller.operation == EditorOperation.processing;
    final workspace = LayoutBuilder(
      builder: (context, constraints) => Column(
        children: [
          ?header,
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: constraints.maxHeight * (retrying ? 1.0 : 0.42),
            ),
            child: SingleChildScrollView(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (controller.error != null)
                      _DiagnosticErrorBanner(
                        rawError: controller.error!,
                        errorCode: controller.lastErrorCode,
                        onViewFix: _openErrorCodes,
                        onDismiss: controller.dismissMessage,
                      ),
                    if (controller.pendingImport != null)
                      ImportFeedback(
                        controller: controller,
                        protectDraft: isEditing && _draft?.edited == true,
                      ),
                    if (!controller.finalizing &&
                        controller.notice != null &&
                        !(isBatch && controller.showingBatchTotals) &&
                        !(isEditing &&
                            !isBatch &&
                            session?.processing != null &&
                            controller.notice ==
                                EditorController.copyReadyNotice))
                      _Message(
                        text: controller.notice!,
                        dismiss: controller.dismissMessage,
                      ),
                    if (controller.statePersistenceError != null)
                      const _HistoryWarning(),
                    if (controller.busy || controller.starting)
                      _Progress(controller: controller),
                  ],
                ),
              ),
            ),
          ),
          Expanded(
            child: controller.starting
                ? const SizedBox.shrink()
                : isBatch
                ? MetadataForm(
                    onDraftStatus: _draftChanged,
                    key: ValueKey(
                      'batch_editor-${controller.batchEditorRevision}-'
                      '${(controller.batchSelection.toList()..sort()).join(',')}',
                    ),
                    controller: controller,
                    session: batchSources.firstWhere(
                      (source) => source.id == session?.id,
                      orElse: () => batchSources.first,
                    ),
                    batch: true,
                    fillAvailableSpace: true,
                  )
                : session == null
                ? ListView(
                    key: const ValueKey('projects'),
                    padding: const EdgeInsets.fromLTRB(20, 4, 20, 32),
                    children: [ImportHome(controller: controller)],
                  )
                : MetadataForm(
                    onDraftStatus: _draftChanged,
                    key: ValueKey(session.id),
                    controller: controller,
                    session: session,
                    fillAvailableSpace: true,
                  ),
          ),
        ],
      ),
    );
    final editorBody = SafeArea(
      top: !isEditing,
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: !controller.ready && !controller.starting
              ? _StartupRecovery(
                  controller: controller,
                  header: header,
                  onDetails: _openErrorCodes,
                )
              : workspace,
        ),
      ),
    );

    return PopScope(
      canPop: _selectedTabIndex == 0 && !isEditing,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_selectedTabIndex == 1) {
          setState(() => _selectedTabIndex = 0);
        } else if (!controller.busy && controller.ready) {
          _returnHome();
        }
      },
      child: Scaffold(
        appBar: appBar,
        body: IndexedStack(
          index: _selectedTabIndex,
          children: [
            !isEditing
                ? AnnotatedRegion<SystemUiOverlayStyle>(
                    value: Theme.of(context).brightness == Brightness.dark
                        ? SystemUiOverlayStyle.light
                        : SystemUiOverlayStyle.dark,
                    child: DecoratedBox(
                      key: const Key('homeGlow'),
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomCenter,
                          stops: const [0, 0.24, 0.55],
                          colors:
                              Theme.of(context).brightness == Brightness.dark
                              ? const [
                                  Color(0xFF07090C),
                                  Color(0xFF020204),
                                  Color(0xFF000000),
                                ]
                              : const [
                                  Color(0xFFF1F3F8),
                                  Color(0xFFF2F2F7),
                                  Color(0xFFF2F2F7),
                                ],
                        ),
                      ),
                      child: editorBody,
                    ),
                  )
                : editorBody,
            SettingsScreen(
              controller: controller,
              isTab: true,
              canLeaveEditor: _canLeaveEditor,
              onBack: () => setState(() => _selectedTabIndex = 0),
              onOpenEditor: () => setState(() => _selectedTabIndex = 0),
            ),
          ],
        ),
      ),
    );
  }
}

class _HistoryWarning extends StatelessWidget {
  const _HistoryWarning();
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Semantics(
      liveRegion: true,
      child: Text(
        'Local history could not be saved. Recent settings might reset on restart.',
        style: TextStyle(color: AppTheme.of(context).error, fontSize: 13),
      ),
    ),
  );
}

/// The failure, retry and secondary messages have one scroll position. A
/// blocked editor must never compete with a separately scrolling error banner.
class _StartupRecovery extends StatelessWidget {
  const _StartupRecovery({
    required this.controller,
    required this.header,
    required this.onDetails,
  });

  final EditorController controller;
  final Widget? header;
  final VoidCallback onDetails;

  @override
  Widget build(BuildContext context) {
    final colors = AppTheme.of(context);
    final startup = controller.startupIssue;
    final message = switch (startup) {
      StartupIssue.open => 'Couldn’t open local projects.',
      StartupIssue.read => 'Couldn’t read local projects.',
      StartupIssue.diskFull => 'Free up space on your iPhone.',
      StartupIssue.timedOut => 'Opening projects took too long.',
      StartupIssue.busy => 'The editor is still busy.',
      StartupIssue.unavailable => 'The editor couldn’t start.',
      null => 'Reopen local projects to continue.',
    };
    return SingleChildScrollView(
      key: const Key('startupRecovery'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ?header,
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(
                  liveRegion: true,
                  header: true,
                  child: Text(
                    message,
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w600,
                      color: colors.text,
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                FilledButton(
                  onPressed: controller.busy ? null : controller.initialize,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 48),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                  ),
                  child: const Text(
                    'Retry startup',
                    textAlign: TextAlign.center,
                  ),
                ),
                if (startup == null && controller.error != null) ...[
                  const SizedBox(height: 12),
                  _DiagnosticErrorBanner(
                    rawError: controller.error!,
                    errorCode: controller.lastErrorCode,
                    onViewFix: onDetails,
                    onDismiss: controller.dismissMessage,
                  ),
                ] else
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton(
                      key: const Key('viewSolutionButton'),
                      onPressed: onDetails,
                      style: TextButton.styleFrom(
                        minimumSize: const Size(48, 48),
                      ),
                      child: const Text('Details'),
                    ),
                  ),
                if (controller.busy) _Progress(controller: controller),
                if (controller.notice != null)
                  _Message(
                    text: controller.notice!,
                    dismiss: controller.dismissMessage,
                  ),
                if (controller.statePersistenceError != null)
                  const _HistoryWarning(),
                Text(
                  'Your originals are unchanged.',
                  style: TextStyle(fontSize: 14, color: colors.muted),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Panel extends StatelessWidget {
  const _Panel({required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => Card(
    child: Padding(padding: const EdgeInsets.all(20), child: child),
  );
}

class WorkflowNote extends StatelessWidget {
  const WorkflowNote({super.key});
  @override
  Widget build(BuildContext context) {
    final colors = AppTheme.of(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF132720) : const Color(0xFFEAF5EE),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: dark ? const Color(0xFF224436) : const Color(0xFFBEDAC7),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Using your copy in Apple Photos',
            style: TextStyle(
              color: dark ? const Color(0xFF84E4C7) : colors.success,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            '1  Save the processed copy to Files.\n2  Upload that file at iCloud.com/Photos in Safari.\n3  Let it sync, then check it in Apple Photos.',
            style: TextStyle(fontSize: 13, height: 1.65),
          ),
          const SizedBox(height: 8),
          Text(
            'Requires iCloud Photos and an internet connection. Use Safari for upload, then check the result in Photos. Source labels and Photos display are controlled by Apple and are not guaranteed.',
            style: TextStyle(color: colors.muted, fontSize: 11, height: 1.4),
          ),
        ],
      ),
    );
  }
}

class _DiagnosticErrorBanner extends StatelessWidget {
  const _DiagnosticErrorBanner({
    required this.rawError,
    required this.errorCode,
    required this.onViewFix,
    required this.onDismiss,
  });

  final String rawError;
  final String? errorCode;
  final VoidCallback onViewFix;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final colors = AppTheme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Container(
        key: const Key('diagnosticErrorBanner'),
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 4),
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: colors.errorBorder.withValues(alpha: 0.6)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 5, right: 10),
              child: Icon(
                Icons.error_outline_rounded,
                color: colors.error,
                size: 20,
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      errorCode == 'ERR_NAME_IN_USE'
                          ? 'Filename in use.'
                          : errorCode == 'ERR_MEDIA_INTEGRITY'
                          ? 'This copy failed preservation checks.'
                          : errorCode == 'ERR_EXPORT_UNREADY' &&
                                rawError.startsWith('Check the destination')
                          ? 'Check your last save.'
                          : simplifyUserError(rawError),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colors.text,
                        fontSize: 13,
                        height: 1.4,
                      ),
                    ),
                  ),
                  TextButton(
                    key: const Key('viewSolutionButton'),
                    onPressed: onViewFix,
                    style: TextButton.styleFrom(
                      padding: EdgeInsets.zero,
                      minimumSize: const Size(44, 40),
                      alignment: Alignment.centerLeft,
                      foregroundColor: colors.accent,
                    ),
                    child: const Text(
                      'Details',
                      style: TextStyle(fontSize: 13),
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              key: const Key('dismissErrorBannerButton'),
              tooltip: 'Dismiss error',
              onPressed: onDismiss,
              icon: Icon(Icons.close_rounded, size: 18, color: colors.muted),
            ),
          ],
        ),
      ),
    );
  }
}

class _Message extends StatelessWidget {
  const _Message({required this.text, required this.dismiss});
  final String text;
  final VoidCallback dismiss;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 4, 10),
      decoration: BoxDecoration(
        color: AppTheme.of(context).surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppTheme.of(context).border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Semantics(
              liveRegion: true,
              child: Text(
                text,
                style: const TextStyle(fontSize: 13, height: 1.5),
              ),
            ),
          ),
          IconButton(
            tooltip: 'Dismiss message',
            onPressed: dismiss,
            icon: const Icon(Icons.close, size: 18),
          ),
        ],
      ),
    ),
  );
}

class _Progress extends StatelessWidget {
  const _Progress({required this.controller});
  final EditorController controller;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: _Panel(child: TransferProgress(controller: controller)),
  );
}
