// Dart · home.dart · Flutter · native selection and recovery
import 'package:flutter/cupertino.dart';

import 'dart:ui' show SemanticsRole;

import 'package:flutter/material.dart';

import '../app_brand.dart';
import '../app_theme.dart';
import '../components/controls.dart';
import '../components/metadata_mark.dart';
import '../editor_controller.dart';
import '../support/diagnostics_screen.dart';
import 'acquisition.dart';
import 'batch_screen.dart';
import 'save_screen.dart';
import 'inspector_screen.dart';
import 'documents.dart';

enum _InspectionAction { report, photos }

class HomeHeader extends StatelessWidget {
  const HomeHeader({super.key, required this.onSettings});
  final VoidCallback onSettings;
  @override
  Widget build(BuildContext context) {
    final colors = AppTheme.of(context);
    final narrow = MediaQuery.sizeOf(context).width < 360;
    return Row(
      key: const Key('homeBrandHeader'),
      children: [
        MetadataMark(size: narrow ? 44 : 52),
        SizedBox(width: narrow ? 9 : 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              const SemanticsTitle(AppBrand.name),
              const SizedBox(height: 3),
              Text(
                'by ${AppBrand.developer}',
                style: TextStyle(
                  fontSize: 13.5,
                  color: colors.muted,
                  letterSpacing: -.1,
                ),
              ),
            ],
          ),
        ),
        IconButton(
          key: const Key('openSettings'),
          tooltip: 'Settings',
          constraints: const BoxConstraints.tightFor(width: 48, height: 48),
          icon: const Icon(Icons.tune_rounded, size: 23),
          onPressed: onSettings,
        ),
      ],
    );
  }
}

class SemanticsTitle extends StatelessWidget {
  const SemanticsTitle(this.name, {super.key});
  final String name;
  @override
  Widget build(BuildContext context) => Semantics(
    header: true,
    child: LayoutBuilder(
      builder: (context, box) {
        const title = TextStyle(
          fontWeight: FontWeight.w700,
          fontSize: 22,
          height: 1.19,
          letterSpacing: -.65,
        );
        final scale = MediaQuery.textScalerOf(context);
        // Let the title wrap at spaces. Fit only when a single word would split.
        final measure = TextPainter(
          text: TextSpan(
            text: name,
            style: DefaultTextStyle.of(context).style.merge(title),
          ),
          textDirection: Directionality.of(context),
          textScaler: scale,
        )..layout();
        final widest = measure.minIntrinsicWidth.ceilToDouble();
        measure.dispose();
        return Text(
          name,
          style: title,
          textScaler: widest > box.maxWidth
              ? TextScaler.linear(
                  scale.scale(22) / 22 * box.maxWidth / widest * .99,
                )
              : scale,
        );
      },
    ),
  );
}

class ImportHome extends StatelessWidget {
  const ImportHome({super.key, required this.controller});
  final EditorController controller;

  Future<void> _chooseSource(BuildContext context) async {
    final source = await showModalBottomSheet<Object>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (context) => SafeArea(
        child: Semantics(
          container: true,
          explicitChildNodes: true,
          role: SemanticsRole.region,
          label: 'Import options',
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 2, 20, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Choose a source',
                  style: TextStyle(
                    fontSize: 23,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -.45,
                  ),
                ),
                const SizedBox(height: 18),
                InsetGroup(
                  children: [
                    ActionRow(
                      key: const Key('importPhotos'),
                      title: 'Photos',
                      detail: 'Original photos and videos',
                      icon: CupertinoIcons.photo_on_rectangle,
                      onTap: () =>
                          Navigator.pop(context, ImportSource.original),
                    ),
                    ActionRow(
                      key: const Key('importFiles'),
                      title: 'Files',
                      detail: 'Choose from your device or iCloud Drive',
                      icon: CupertinoIcons.folder,
                      onTap: () => Navigator.pop(context, ImportSource.files),
                    ),
                    if (controller.canImportEdits)
                      ActionRow(
                        key: const Key('importEdited'),
                        title: 'Edits from Photos',
                        detail: 'Use a full-size edited version when available',
                        icon: CupertinoIcons.slider_horizontal_3,
                        onTap: () =>
                            Navigator.pop(context, ImportSource.edited),
                      ),
                  ],
                ),
                const Footnote('Edit JPEG, HEIC, PNG, MOV and MP4.'),
                if (controller.canInspectFiles ||
                    controller.canInspectPhotos) ...[
                  const SizedBox(height: 14),
                  InsetGroup(
                    children: [
                      if (controller.canInspectPhotos)
                        ActionRow(
                          key: const Key('inspectPhotos'),
                          icon: CupertinoIcons.photo,
                          title: 'Inspect in Photos',
                          detail:
                              'Read one original or both parts of a Live Photo',
                          onTap: () =>
                              Navigator.pop(context, _InspectionAction.photos),
                        ),
                      if (controller.canInspectFiles)
                        ActionRow(
                          key: const Key('inspectFiles'),
                          icon: CupertinoIcons.doc_text_search,
                          title: 'Inspect files',
                          detail: 'Read or compare two files, including supported RAW, TIFF and M4V',
                          onTap: () =>
                              Navigator.pop(context, _InspectionAction.report),
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 8),
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Cancel'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (source != null &&
        context.mounted &&
        controller.ready &&
        !controller.busy) {
      if (source is ImportSource) {
        await controller.importSelection(source);
      } else if (source is _InspectionAction) {
        final observations = await controller.inspectFiles(
          photos: source == _InspectionAction.photos,
        );
        if (!context.mounted || observations.isEmpty) return;
        final bridge = controller.bridge;
        await Navigator.of(context).push<void>(
          MaterialPageRoute(
            builder: (_) => InspectorScreen.observations(
              files: observations,
              documents: bridge is DocumentExchange
                  ? bridge as DocumentExchange
                  : null,
            ),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppTheme.of(context);
    final canOpen = controller.ready && !controller.busy;
    final attention = controller.queueAttentionCount,
        ready = controller.queueCompletedCount,
        total = controller.queueTotal;
    final compact = MediaQuery.sizeOf(context).height < 700;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(height: compact ? 18 : 34),
        Semantics(
          button: true,
          child: Material(
            color: colors.surface,
            borderRadius: BorderRadius.circular(24),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              key: const Key('selectMedia'),
              onTap: canOpen ? () => _chooseSource(context) : null,
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: compact ? 36 : 62,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CustomPaint(
                      size: const Size.square(44),
                      painter: _ImportSymbol(colors.accent),
                    ),
                    const SizedBox(height: 19),
                    const Text(
                      'Select photos or videos',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w600,
                        letterSpacing: -.5,
                        height: 1.22,
                      ),
                    ),
                    const SizedBox(height: 7),
                    Text(
                      'Choose more than one for a batch',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 14,
                        height: 1.25,
                        color: colors.muted,
                        letterSpacing: -.15,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Center(
          child: TextButton.icon(
            key: const Key('browseFiles'),
            onPressed: canOpen
                ? () => controller.importBatch(photos: false)
                : null,
            icon: const Icon(CupertinoIcons.folder, size: 19),
            label: const Text('Browse Files', style: TextStyle(fontSize: 16)),
          ),
        ),
        if (controller.showUpdate) ...[
          const SizedBox(height: 12),
          InsetGroup(
            children: [
              ActionRow(
                title: 'An update is available',
                detail: controller.release!.summary,
                icon: Icons.system_update_outlined,
                onTap: canOpen
                    ? () => openSupportPage(
                        context,
                        AppInformationSettingsPage(controller: controller),
                      )
                    : null,
                trailing: IconButton(
                  tooltip: 'Dismiss this update',
                  onPressed: canOpen ? controller.hideUpdate : null,
                  icon: const Icon(Icons.close),
                ),
              ),
            ],
          ),
        ],
        if (controller.unconfirmedSaves.isNotEmpty ||
            controller.receiptIssue) ...[
          SizedBox(height: compact ? 12 : 22),
          InsetGroup(
            children: [
              ActionRow(
                key: const Key('checkSaveHome'),
                icon: CupertinoIcons.exclamationmark_circle,
                iconColor: colors.warning,
                title: controller.receiptIssue
                    ? 'Reload save history'
                    : 'Check destination',
                detail: controller.receiptIssue
                    ? 'Save history is unavailable.'
                    : 'A previous save was not confirmed.',
                onTap: !canOpen
                    ? null
                    : controller.receiptIssue
                    ? controller.refreshDeliveries
                    : () {
                        final pending = controller.unconfirmedSaves
                            .map((r) => r.output)
                            .toSet();
                        final copies = controller.sessions
                            .where((s) => pending.contains(s.processing?.id))
                            .toList();
                        SaveScreen.open(context, controller, copies);
                      },
              ),
            ],
          ),
        ],
        if (controller.hasWorkToResume) ...[
          SizedBox(height: compact ? 14 : 30),
          InsetGroup(
            children: [
              InkWell(
                key: const Key('resumeHome'),
                onTap: canOpen
                    ? () => BatchScreen.open(context, controller)
                    : null,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    children: [
                      SizedBox.square(
                        dimension: 34,
                        child: Stack(
                          alignment: Alignment.center,
                          children: [
                            CircularProgressIndicator(
                              value: ready / total,
                              backgroundColor: colors.border,
                              strokeWidth: 3.5,
                              color: colors.accent,
                            ),
                            Icon(
                              CupertinoIcons.pause_fill,
                              color: colors.accent,
                              size: 14,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              total == 1 ? 'Resume edit' : 'Resume batch',
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 16,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              '$ready of $total ready · ${attention == 0 ? 'Ready to resume' : '$attention ${attention == 1 ? 'needs' : 'need'} attention'}',
                              style: TextStyle(
                                fontSize: 13.5,
                                color: colors.muted,
                                height: 1.32,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 10),
                      Icon(
                        CupertinoIcons.chevron_forward,
                        color: colors.subtle,
                        size: 16,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

class _ImportSymbol extends CustomPainter {
  const _ImportSymbol(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final stroke = Paint()
      ..color = color
      ..strokeWidth = 2.55
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    canvas.drawPath(
      Path()
        ..moveTo(23, 6)
        ..lineTo(10, 6)
        ..quadraticBezierTo(6, 6, 6, 10)
        ..lineTo(6, 34)
        ..quadraticBezierTo(6, 38, 10, 38)
        ..lineTo(33, 38)
        ..quadraticBezierTo(37, 38, 37, 34)
        ..lineTo(37, 21)
        ..moveTo(10, 37)
        ..lineTo(24, 23)
        ..quadraticBezierTo(27, 20, 30, 23)
        ..lineTo(37, 30)
        ..moveTo(28, 9)
        ..lineTo(40, 9)
        ..moveTo(34, 3)
        ..lineTo(34, 15),
      stroke,
    );
    canvas.drawCircle(const Offset(16, 16.5), 3.5, stroke);
  }

  @override
  bool shouldRepaint(_ImportSymbol oldDelegate) => color != oldDelegate.color;
}
