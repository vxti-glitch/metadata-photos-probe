// Dart · lens_picker.dart · Flutter · explicit camera selection with an illustrated optical guide
import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../app_theme.dart';
import '../camera_profiles.dart';
import '../components/controls.dart';
import '../editor_controller.dart';
import 'profile_browser.dart';

typedef LensChoice = ({CameraProfile profile, ProfileCamera camera});

class LensPicker extends StatefulWidget {
  const LensPicker({
    super.key,
    required this.controller,
    required this.initial,
    this.choosingDefault = false,
    this.protectedLenses = const [],
    required this.matched,
    required this.catalog,
  });
  final EditorController controller;
  final LensChoice initial;
  final bool matched, choosingDefault;
  final List<String> protectedLenses;
  final List<CameraProfile> catalog;
  @override
  State<LensPicker> createState() => _LensPickerState();
}

class _LensPickerState extends State<LensPicker> {
  late CameraProfile model = widget.initial.profile;
  late ProfileCamera lens = widget.initial.camera;
  bool busy = false;
  Future<void> update({bool pin = false}) async {
    if (busy) return;
    setState(() => busy = true);
    final library = widget.controller.cameras;
    final reset = library.primary == model.id && library.lens == lens.id;
    final result = await widget.controller.saveCameras(
      pin
          ? library.setDefault(reset ? null : model, reset ? null : lens)
          : library.star(model.id),
    );
    if (!mounted) return;
    setState(() => busy = false);
    if (!result || pin) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              !result
                  ? 'Couldn’t save this preference. Try again.'
                  : reset
                  ? 'Automatic phone matching restored.'
                  : 'Default saved for future edits.',
            ),
          ),
        );
    }
  }

  Future<void> change() async {
    final other = await Navigator.push<CameraProfile>(
      context,
      MaterialPageRoute(
        builder: (_) => ProfileBrowser(
          controller: widget.controller,
          catalog: widget.catalog,
          selected: model,
          protectedLenses: [
            ...widget.protectedLenses,
            '${widget.initial.profile.id}/${widget.initial.camera.id}',
          ],
        ),
      ),
    );
    if (!mounted) return;
    setState(() {
      if (other != null && other.id != model.id) {
        model = other;
        lens = other.cameras.first;
      }
    });
  }

  String badge(ProfileCamera camera) {
    if (camera.id == 'front') return 'Front';
    if (camera.id == 'fixed') return 'Fixed';
    if (camera.id == 'main') return '1×';
    final f = camera.fields['focalLength35mm'];
    final base = model.cameras
        .where((c) => c.id == 'main')
        .firstOrNull
        ?.fields['focalLength35mm'];
    final fallback = camera.id == 'ultra' ? 'Wide' : 'Tele';
    if (f is num && base is num && base > 0) {
      final ratio = (f / base)
          .toStringAsFixed(1)
          .replaceFirst(RegExp(r'\.0$'), '');
      return ratio == '0' ? fallback : '$ratio×';
    }
    // With no measurements, accept only a single, complete zoom label.
    // A suffix of 0.5x or the dimensions 4x6 must never become 5× or 4×.
    final labels = RegExp(
      r'(?:^|[\s(])(\d{1,3}(?:[.,]\d{1,2})?|[.,]\d{1,2})\s*[xX×](?=$|[\s)])',
    ).allMatches(camera.name);
    if (labels.length != 1) return fallback;
    final zoom = num.parse(labels.single[1]!.replaceAll(',', '.'));
    if (zoom <= 0 || zoom > 999) return fallback;
    return '${zoom == zoom.toInt() ? zoom.toInt() : zoom}×';
  }

  Future<void> guide() => Navigator.push<void>(
    context,
    MaterialPageRoute(
      builder: (ctx) => Scaffold(
        appBar: AppBar(
          title: const Text('Lens guide'),
          leading: IconButton(
            tooltip: 'Back',
            onPressed: () => Navigator.pop(ctx),
            icon: const Icon(CupertinoIcons.chevron_back),
          ),
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 580),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(18, 8, 18, 24),
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(20),
                    child: ColoredBox(
                      color: AppTheme.of(ctx).raised,
                      child: LensArt(lens, large: true),
                    ),
                  ),
                  SectionLabel('${model.model}  ·  ${lens.name}'),
                  Text(switch (lens.id) {
                    'main' => 'The main camera is the reference view for the other lenses.',
                    'ultra' => 'The ultra wide camera covers a broader scene than the main camera.',
                    'front' =>
                      'The front camera faces you when you look at the screen.',
                    'fixed' => 'This profile describes a fixed lens. Its maximum aperture is a reference value.',
                    _ => 'A telephoto camera covers a narrower field of view than the main camera.',
                  }),
                  const SizedBox(height: 14),
                  LensFacts(model, lens),
                  const Footnote(
                    'The illustration shows a typical layout. Positions vary by model. The 35 mm equivalent describes field of view. Actual focal length is a physical lens measurement.',
                  ),
                  const Footnote(
                    'Device and lens tags describe the selected profile. They don’t alter the original capture, framing, zoom or video quality. Unknown measurements stay unset. Review the changes for each file before saving.',
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
  @override
  Widget build(BuildContext context) {
    final colors = AppTheme.of(context);
    final library = widget.controller.cameras;
    final marked = library.favorites.contains(model.id);
    final pinned = library.primary == model.id && library.lens == lens.id;
    final matched =
        !pinned && widget.matched && model.id == widget.initial.profile.id;
    final tint = Color.alphaBlend(
      colors.accent.withValues(alpha: .16),
      colors.surface,
    );
    return Scaffold(
      appBar: AppBar(
        title: const Text('Camera'),
        leading: IconButton(
          tooltip: 'Back',
          onPressed: () => Navigator.pop(context),
          icon: const Icon(CupertinoIcons.chevron_back),
        ),
        actions: [
          IconButton(
            tooltip: marked ? 'Remove from favorites' : 'Add to favorites',
            onPressed: busy ? null : () => update(),
            icon: Icon(
              marked ? CupertinoIcons.star_fill : CupertinoIcons.star,
              color: marked ? colors.accent : colors.text,
            ),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 8, 18, 12),
          child: MainAction(
            key: const Key('useCamera'),
            label: widget.choosingDefault
                ? 'Set as default'
                : 'Use ${lens.name}',
            icon: CupertinoIcons.check_mark,
            onPressed: busy
                ? null
                : () => Navigator.pop<LensChoice>(context, (
                    profile: model,
                    camera: lens,
                  )),
          ),
        ),
      ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 580),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(18, 10, 18, 24),
              children: [
                Material(
                  borderRadius: BorderRadius.circular(17),
                  clipBehavior: Clip.antiAlias,
                  color: tint,
                  child: InkWell(
                    key: const Key('lensGuide'),
                    onTap: guide,
                    child: LayoutBuilder(
                      builder: (ctx, size) {
                        final narrow =
                            size.maxWidth < 288 ||
                            MediaQuery.textScalerOf(ctx).scale(16) > 22;
                        final art = SizedBox(
                          width: narrow
                              ? size.maxWidth * .68
                              : size.maxWidth * .45,
                          child: LensArt(lens),
                        );
                        final name = Padding(
                          padding: const EdgeInsets.fromLTRB(12, 14, 12, 14),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                lens.name,
                                style: TextStyle(
                                  color: colors.muted,
                                  fontSize: 14,
                                ),
                              ),
                              const SizedBox(height: 3),
                              Text(
                                lensSpecification(lens),
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 19,
                                  letterSpacing: -.5,
                                ),
                              ),
                              const SizedBox(height: 14),
                              Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      'Lens guide',
                                      style: TextStyle(
                                        color: colors.accent,
                                        fontSize: 15,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                  Icon(
                                    CupertinoIcons.chevron_forward,
                                    size: 14,
                                    color: colors.accent,
                                  ),
                                ],
                              ),
                            ],
                          ),
                        );
                        return narrow
                            ? Column(children: [art, name])
                            : Row(
                                children: [
                                  art,
                                  Expanded(child: name),
                                ],
                              );
                      },
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                InsetGroup(
                  children: [
                    ActionRow(
                      icon: CupertinoIcons.device_phone_portrait,
                      iconColor: colors.text,
                      title: model.model,
                      detail:
                          '${model.brand}${matched
                              ? ' · Auto-matched'
                              : pinned
                              ? ' · Default'
                              : ''}',
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (MediaQuery.textScalerOf(context).scale(16) < 20 &&
                              MediaQuery.sizeOf(context).width >= 370)
                            Text(
                              'Change',
                              style: TextStyle(
                                color: colors.muted,
                                fontSize: 15,
                              ),
                            ),
                          const SizedBox(width: 4),
                          Icon(
                            CupertinoIcons.chevron_forward,
                            size: 14,
                            color: colors.muted,
                          ),
                        ],
                      ),
                      onTap: busy ? null : change,
                    ),
                  ],
                ),
                const SectionLabel('Available cameras'),
                InsetGroup(
                  inset: 68,
                  children: [
                    for (final camera in model.cameras)
                      Semantics(
                        selected: lens.id == camera.id,
                        button: true,
                        child: Material(
                          color: lens.id == camera.id ? tint : colors.surface,
                          child: InkWell(
                            onTap: busy
                                ? null
                                : () => setState(() => lens = camera),
                            key: Key('lens-${camera.id}'),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 12,
                              ),
                              child: Row(
                                children: [
                                  CircleAvatar(
                                    radius: 22,
                                    backgroundColor: lens.id == camera.id
                                        ? colors.button
                                        : colors.raised,
                                    child: Padding(
                                      padding: const EdgeInsets.all(4),
                                      child: FittedBox(
                                        child: Text(
                                          badge(camera),
                                          style: TextStyle(
                                            fontSize: 14,
                                            fontWeight: FontWeight.bold,
                                            color: lens.id == camera.id
                                                ? Colors.white
                                                : colors.text,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          camera.name,
                                          style: const TextStyle(
                                            fontSize: 16,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                        const SizedBox(height: 3),
                                        Text(
                                          lensSpecification(camera),
                                          style: TextStyle(
                                            color: colors.muted,
                                            fontSize: 14,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Icon(
                                    lens.id == camera.id
                                        ? CupertinoIcons.check_mark_circled
                                        : CupertinoIcons.circle,
                                    color: lens.id == camera.id
                                        ? colors.accent
                                        : colors.muted,
                                    size: 21,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                const Footnote(
                  'Changes camera tags only. The image and perspective stay the same. Lens positions are illustrative.',
                ),
                if (!widget.choosingDefault)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: busy ? null : () => update(pin: true),
                      icon: Icon(
                        pinned
                            ? CupertinoIcons.check_mark_circled
                            : CupertinoIcons.pin,
                      ),
                      label: Text(
                        pinned
                            ? 'Restore automatic matching'
                            : 'Use as default for future edits',
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class LensArt extends StatelessWidget {
  const LensArt(this.lens, {super.key, this.large = false});
  final ProfileCamera lens;
  final bool large;
  @override
  Widget build(BuildContext context) {
    final front = lens.id == 'front';
    final (x, y, d) = switch (lens.id) {
      'main' => (.30134, .75026, .25718),
      'ultra' => (.3358, .39026, .25718),
      'front' => (.55365, .45799, .13139),
      _ => (.58013, .59823, .25718),
    };
    return ExcludeSemantics(
      child: AspectRatio(
        aspectRatio: 1650 / 1350,
        child: LayoutBuilder(
          builder: (context, box) {
            final w = box.maxWidth;
            if (lens.id == 'fixed') {
              return Icon(
                CupertinoIcons.camera_circle,
                size: w * .62,
                color: AppTheme.of(context).accent,
              );
            }
            final size = w * d;
            final fallback = Icon(
              CupertinoIcons.camera,
              size: large ? 52 : 36,
              color: AppTheme.of(context).muted,
            );
            return Image.asset(
              'assets/guide-${front ? 'front' : 'rear'}-hd.png',
              fit: BoxFit.contain,
              cacheWidth: large ? 1650 : 594,
              filterQuality: FilterQuality.high,
              errorBuilder: (_, _, _) => fallback,
              frameBuilder: (context, image, frame, _) {
                // The marker only has meaning on the decoded lens image.
                if (frame == null) return fallback;
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    image,
                    Positioned(
                      left: x * w - size / 2,
                      top: y * box.maxHeight - size / 2,
                      width: size,
                      height: size,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: const Color(0xff61c9ff),
                            width: large ? 3 : 2,
                          ),
                          color: Colors.transparent,
                        ),
                      ),
                    ),
                  ],
                );
              },
            );
          },
        ),
      ),
    );
  }
}
