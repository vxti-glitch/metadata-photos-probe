// Dart · selection_card.dart · Flutter · file and batch preview
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../media_models.dart';
import '../media_preview.dart';

class SelectionCard extends StatelessWidget {
  const SelectionCard({
    super.key,
    required this.sources,
    required this.inspect,
    required this.change,
    required this.batch,
    this.batchDetail,
  });
  final List<MediaSession> sources;
  final VoidCallback? inspect;
  final VoidCallback? change;
  final bool batch;
  final String? batchDetail;

  @override
  Widget build(BuildContext context) {
    final first = sources.first;
    final multiple = sources.length > 1;
    final count = sources.length;
    final view = View.of(context);
    final usableHeight =
        (view.physicalSize.height -
            view.viewPadding.top -
            view.viewPadding.bottom) /
        view.devicePixelRatio;
    final shortBatch = multiple && usableHeight < 760;
    final edited = sources.where((s) => s.origin == 'Photos edit').length;
    final showScope = multiple && edited > 0 && batchDetail != null;
    // A thumbnail divider can otherwise run through the controls and caption.
    final surface = multiple
        ? const Color(0xff38383c)
        : const Color(0xaa000000);
    final caption = multiple
        ? const Color(0xff1e1e21)
        : const Color(0xa8000000);
    const detailStyle = TextStyle(fontSize: 12, fontWeight: FontWeight.w500);
    final compact =
        showScope ||
        MediaQuery.textScalerOf(context).scale(15) > 19 ||
        MediaQuery.sizeOf(context).width < 350;
    // Reserve one band between the buttons and the caption for missing
    // thumbnails. The buttons must still fit in one row at larger text sizes.
    final iconOnly = MediaQuery.textScalerOf(context).scale(14) > 18;
    final title = multiple ? '$count files selected' : first.displayName;
    final detail = edited > 0
        ? (multiple
              ? '$edited edited in Photos'
              : 'Photos edit · ${first.inspection.kind.label}')
        : multiple
        ? batchDetail ?? 'One shared metadata plan'
        : '${first.inspection.kind.label} · ${first.inspection.sizeLabel}';
    return ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: ColoredBox(
        color: const Color(0xff101113),
        child: Stack(
          alignment: Alignment.bottomLeft,
          children: [
            Positioned.fill(
              child: Row(
                children: [
                  for (final source in sources.take(3))
                    Expanded(
                      child: Padding(
                        padding: EdgeInsets.only(left: source == first ? 0 : 2),
                        child: MediaPreview(
                          session: source,
                          height: double.infinity,
                          fallbackTop: multiple ? 64 : 12,
                          fallbackSize: shortBatch
                              ? 26
                              : multiple
                              ? 34
                              : null,
                          fit: BoxFit.cover,
                          borderRadius: BorderRadius.zero,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            ConstrainedBox(
              // Leave room for the collapsed manual controls above the toolbar.
              // Let the preview grow naturally for larger text and long names.
              constraints: BoxConstraints(
                minHeight: multiple
                    ? (shortBatch ? 144 : 156)
                    : (usableHeight - 618).clamp(128.0, 200.0),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.all(10),
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      alignment: multiple
                          ? WrapAlignment.end
                          : WrapAlignment.spaceBetween,
                      children: [
                        if (!multiple || iconOnly)
                          IconButton(
                            key: const Key('changeSources'),
                            tooltip: batch
                                ? 'Change selection'
                                : 'Choose different files',
                            style: IconButton.styleFrom(
                              backgroundColor: surface,
                              foregroundColor: Colors.white,
                              minimumSize: const Size.square(44),
                            ),
                            onPressed: change,
                            icon: Icon(
                              batch
                                  ? CupertinoIcons.rectangle_stack
                                  : CupertinoIcons.arrow_left_right,
                              size: 22,
                            ),
                          )
                        else
                          TextButton(
                            key: const Key('changeSources'),
                            style: TextButton.styleFrom(
                              backgroundColor: surface,
                              foregroundColor: Colors.white,
                              minimumSize: const Size(44, 44),
                            ),
                            onPressed: change,
                            child: const Text('Change selection'),
                          ),
                        IconButton(
                          key: const Key('mediaInfo'),
                          tooltip: 'View file information',
                          style: IconButton.styleFrom(
                            backgroundColor: surface,
                            foregroundColor: Colors.white,
                            minimumSize: const Size.square(44),
                            side: const BorderSide(
                              color: Color(0x66ffffff),
                              width: .5,
                            ),
                          ),
                          onPressed: inspect,
                          icon: const Icon(CupertinoIcons.info, size: 22),
                        ),
                      ],
                    ),
                  ),
                  if (multiple) SizedBox(height: shortBatch ? 33 : 42),
                  // Anchor the scrim to the actual caption, including wrapped
                  // filenames. A fixed percentage of the image can leave the
                  // first line white on white at larger accessibility sizes.
                  Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Positioned(
                        top: -22,
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: IgnorePointer(
                          child: Column(
                            children: [
                              SizedBox(
                                height: 34,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      begin: Alignment.topCenter,
                                      end: Alignment.bottomCenter,
                                      colors: [
                                        const Color(0x00000000),
                                        caption,
                                      ],
                                    ),
                                  ),
                                  child: const SizedBox.expand(),
                                ),
                              ),
                              Expanded(
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      begin: Alignment.topCenter,
                                      end: Alignment.bottomCenter,
                                      colors: [
                                        caption,
                                        multiple
                                            ? const Color(0xff161618)
                                            : const Color(0xd8000000),
                                      ],
                                    ),
                                  ),
                                  child: const SizedBox.expand(),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
                        child: DefaultTextStyle(
                          style: TextStyle(
                            fontFamily: Theme.of(context)
                                .textTheme
                                .bodyMedium
                                ?.fontFamily,
                            fontFamilyFallback: Theme.of(context)
                                .textTheme
                                .bodyMedium
                                ?.fontFamilyFallback,
                            color: Colors.white,
                            fontSize: 14.5,
                            fontWeight: FontWeight.w600,
                            shadows: [
                              Shadow(color: Colors.black, blurRadius: 5),
                            ],
                          ),
                          child: Flex(
                            direction: compact
                                ? Axis.vertical
                                : Axis.horizontal,
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: compact
                                ? CrossAxisAlignment.start
                                : CrossAxisAlignment.center,
                            children: [
                              if (compact)
                                Text(
                                  title,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                )
                              else
                                Expanded(
                                  child: Text(
                                    title,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              SizedBox(width: 8, height: compact ? 3 : null),
                              if (showScope)
                                Wrap(
                                  spacing: 12,
                                  runSpacing: 3,
                                  children: [
                                    Text(detail, style: detailStyle),
                                    Text(batchDetail!, style: detailStyle),
                                  ],
                                )
                              else
                                Text(detail, style: detailStyle),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
