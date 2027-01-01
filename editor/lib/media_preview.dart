import 'dart:io';

import 'package:flutter/material.dart';

import 'app_theme.dart';
import 'media_models.dart';

/// Displays only the engine's small PNG derivative, never the original media.
class MediaPreview extends StatelessWidget {
  const MediaPreview({
    super.key,
    required this.session,
    this.height = 220,
    this.width,
    this.fallbackTop,
    this.fallbackSize,
    this.fit = BoxFit.contain,
    this.borderRadius = const BorderRadius.all(Radius.circular(20)),
  });

  final MediaSession session;
  final double height;
  final double? width;
  final double? fallbackTop;
  final double? fallbackSize;
  final BoxFit fit;
  final BorderRadius borderRadius;

  @override
  Widget build(BuildContext context) {
    final colors = AppTheme.of(context);
    final previewPath = session.previewPath;
    // Bound small square rows even when hundreds of previews have been visited.
    final decodeEdge = height <= 56 && width != null && width! <= 56
        ? 168
        : 512;
    Widget fallback() => ColoredBox(
      color: colors.raised,
      child: Padding(
        padding: EdgeInsets.only(top: fallbackTop ?? 0),
        child: Align(
          alignment: fallbackTop == null
              ? Alignment.center
              : Alignment.topCenter,
          child: Icon(
            !session.inspection.kind.isImage
                ? Icons.videocam_outlined
                : Icons.photo_outlined,
            size: fallbackSize ?? (height < 100 ? 24 : 44),
            color: colors.muted,
          ),
        ),
      ),
    );

    return Semantics(
      image: true,
      label: 'Preview of ${session.displayName}',
      child: ClipRRect(
        borderRadius: borderRadius,
        child: SizedBox(
          height: height,
          width: width ?? double.infinity,
          child: previewPath == null || previewPath.isEmpty
              ? fallback()
              : Image(
                  image: ResizeImage(
                    FileImage(File(previewPath)),
                    width: decodeEdge,
                    height: decodeEdge,
                    policy: ResizeImagePolicy.fit,
                  ),
                  fit: fit,
                  errorBuilder: (context, error, stackTrace) => fallback(),
                ),
        ),
      ),
    );
  }
}
