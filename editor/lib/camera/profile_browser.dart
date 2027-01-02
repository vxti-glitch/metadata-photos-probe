// Dart · profile_browser.dart · Flutter · camera search, defaults, confidence and transfer
import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../app_theme.dart';
import '../camera_profiles.dart';
import '../components/controls.dart';
import '../editor_controller.dart';
import '../workspace/documents.dart';
import 'library.dart';
import 'profile_editor.dart';

String lensSpecification(ProfileCamera c) {
  final f = c.fields;
  final parts = [
    if (f['focalLength35mm'] != null)
      '${f['focalLength35mm']} mm'
    else if (f['focalLength'] != null)
      '${f['focalLength']} mm actual',
    if (f['fNumber'] != null) 'ƒ/${f['fNumber']}',
  ];
  return parts.isEmpty ? 'Measurements unknown' : parts.join(' · ');
}

String confidence(String? key) => switch (key) {
  'official-spec' => 'Manufacturer specification',
  'user-script' => 'Prior preset value',
  'descriptive-label' => 'Descriptive name',
  'custom' => 'Personal entry',
  _ => 'Unspecified',
};

class LensFacts extends StatelessWidget {
  const LensFacts(this.profile, this.lens, {super.key});
  final CameraProfile profile;
  final ProfileCamera lens;
  @override
  Widget build(BuildContext context) => InsetGroup(
    inset: 16,
    children: [
      for (final entry in const {
        'lensModel': 'Lens tag',
        'fNumber': 'Aperture',
        'focalLength35mm': '35 mm equivalent',
        'focalLength': 'Actual focal length',
      }.entries)
        ListTile(
          title: Text(entry.value),
          subtitle: Text(
            lens.fields[entry.key] == null
                ? 'Unknown  ·  left unset'
                : '${entry.key == 'fNumber' ? 'ƒ/' : ''}${lens.fields[entry.key]}${entry.key.startsWith('focal') ? ' mm' : ''}  ·  ${confidence(lens.evidence[entry.key])}',
          ),
        ),
      if (profile.sources.isNotEmpty)
        Padding(
          padding: const EdgeInsets.all(16),
          child: SelectableText(
            profile.sources.join('\n'),
            style: TextStyle(color: AppTheme.of(context).muted, fontSize: 14),
          ),
        ),
    ],
  );
}

class ProfileBrowser extends StatefulWidget {
  const ProfileBrowser({
    super.key,
    required this.controller,
    required this.catalog,
    this.selected,
    this.protectedLenses = const [],
    this.selectOnly = false,
  });
  final EditorController controller;
  final List<CameraProfile> catalog;
  final CameraProfile? selected;
  final List<String> protectedLenses;
  final bool selectOnly;
  @override
  State<ProfileBrowser> createState() => _ProfileBrowserState();
}

class _ProfileBrowserState extends State<ProfileBrowser> {
  static const _categories = {'All', 'Favorites', 'Recent', 'Personal'};
  final filters = ScrollController();
  final selectedLabel = GlobalKey();

  void selectFilter(String value) {
    setState(() => filter = value);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !filters.hasClients || filter != value) return;
      final target = selectedLabel.currentContext?.findRenderObject();
      if (target == null) return;
      // Center the label in the horizontal strip only. Keep focus on the
      // same chip while its checkmark animates and leave the list in place.
      filters.position.ensureVisible(
        target,
        alignment: .5,
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
      );
    });
  }

  String query = '', filter = 'All';
  final search = TextEditingController();
  bool busy = false;
  CameraLibrary get library => widget.controller.cameras;
  List<CameraProfile> get entries => library.all(widget.catalog);
  DocumentExchange? get transfer {
    final bridge = widget.controller.bridge;
    return bridge is DocumentExchange ? bridge as DocumentExchange : null;
  }

  @override
  void dispose() {
    search.dispose();
    filters.dispose();
    super.dispose();
  }

  void feedback(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(text)));
    }
  }

  Future<void> run(Future<void> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await action();
    } on FormatException catch (e) {
      feedback(e.message);
    } catch (_) {
      feedback(
        'Couldn’t finish that change. Check available storage and try again.',
      );
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<bool> save(CameraLibrary next) async {
    final ok = await widget.controller.saveCameras(next);
    if (!ok) {
      feedback(
        'Couldn’t save your profiles. Try again after the current edit finishes.',
      );
    }
    return ok && mounted;
  }

  Future<bool> confirm(String title, String message, String button) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          content: SingleChildScrollView(child: Text(message)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(button),
            ),
          ],
        ),
      ) ??
      false;
  Future<void> add(List<CameraProfile> models) async {
    if (await save(library.add(models))) {
      search.clear();
      query = '';
      selectFilter('Personal');
    }
  }

  Future<void> menu(String action, [CameraProfile? p]) => run(() async {
    switch (action) {
      case 'new':
      case 'copy':
        final created = await Navigator.push<CameraProfile>(
          context,
          MaterialPageRoute(builder: (_) => ProfileEditor(initial: p)),
        );
        if (!mounted || created == null) return;
        await add([created]);
      case 'export':
        final models = p == null ? library.custom : [p];
        final result = await transfer!.exportDocument(
          DocumentKind.cameras,
          CameraLibrary.document(models),
        );
        if (result) feedback('Profile export completed.');
      case 'import':
        final payload = await transfer!.importDocument(DocumentKind.cameras);
        if (payload == null || !mounted) return;
        final list = CameraLibrary.read(payload);
        if (await confirm(
              'Import ${list.length} profile${list.length == 1 ? '' : 's'}?',
              '${list.map((m) => m.model).join('\n')}\n\nThese will be personal copies. Your existing profiles will stay unchanged.',
              'Import',
            ) &&
            mounted) {
          await add(list);
        }
      case 'compare':
        final other = await Navigator.push<CameraProfile>(
          context,
          MaterialPageRoute(
            builder: (_) => ProfileBrowser(
              controller: widget.controller,
              catalog: widget.catalog,
              selected: p,
              selectOnly: true,
            ),
          ),
        );
        if (other != null && mounted) await view([p!, other]);
      case 'preview':
        await view([p!]);
      case 'star':
        await save(library.star(p!.id));
      case 'reset':
        if (await save(library.setDefault(null, null))) {
          feedback('Automatic phone matching restored.');
        }
      case 'remove':
        if (widget.controller.presets.any((entry) {
          final recipe = entry.recipe;
          return recipe != null &&
              (recipe.profileId == p!.id ||
                  recipe.settings.sampling.lenses.any(
                    (key) => key.startsWith('${p.id}/'),
                  ));
        })) {
          feedback(
            'A saved preset uses this profile. Update the preset first.',
          );
          return;
        }
        if (await confirm(
              'Remove ${p!.model}?',
              'This removes only this personal profile. Copies already created stay unchanged.',
              'Remove',
            ) &&
            mounted) {
          if (await save(library.remove(p.id)) &&
              filter == 'brand:${p.brand}' &&
              !entries.any((camera) => camera.brand == p.brand)) {
            selectFilter('All');
          }
        }
    }
  });
  Future<void> view(
    List<CameraProfile> profiles,
  ) => Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (ctx) => Scaffold(
        appBar: AppBar(
          title: Text(
            profiles.length == 1 ? 'Camera profile' : 'Compare profiles',
          ),
        ),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
            children: [
              const Footnote(
                'Focal lengths in the summary use the 35 mm equivalent when available. Check the source for each measurement.',
              ),
              for (final key
                  in profiles
                      .expand((p) => p.cameras.map((c) => c.id))
                      .toSet()) ...[
                for (final p in profiles)
                  Builder(
                    builder: (_) {
                      final lens = p.cameras
                          .where((c) => c.id == key)
                          .firstOrNull;
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SectionLabel('${p.brand}  ·  ${p.model}'),
                          if (lens == null)
                            const Footnote('This position is unavailable.')
                          else ...[
                            Padding(
                              padding: const EdgeInsets.fromLTRB(6, 0, 6, 8),
                              child: Text(
                                '${lens.name}  ·  ${lensSpecification(lens)}',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            LensFacts(p, lens),
                          ],
                          const SizedBox(height: 12),
                        ],
                      );
                    },
                  ),
                const Divider(),
              ],
            ],
          ),
        ),
      ),
    ),
  );
  @override
  Widget build(BuildContext context) {
    final colors = AppTheme.of(context);
    final all = entries;
    // Imported manufacturers can have the same name as a built-in category.
    final choices = {for (final label in _categories) label: label};
    final brands = all.map((p) => p.brand).toSet();
    for (final brand in brands) {
      var label = brand;
      if (_categories.contains(label)) {
        do {
          label = '$label (brand)';
        } while (brands.contains(label));
      }
      choices['brand:$brand'] = label;
    }
    final items = all.where((p) {
      if (widget.selectOnly && p.id == widget.selected?.id) return false;
      final text = [
        p.model,
        p.brand,
        p.make,
        for (final c in p.cameras) '${c.name} ${c.fields['lensModel'] ?? ''}',
      ].join(' ').toLowerCase();
      return query
              .trim()
              .toLowerCase()
              .split(RegExp(r'\s+'))
              .every(text.contains) &&
          switch (filter) {
            'All' => true,
            'Favorites' => library.favorites.contains(p.id),
            'Recent' => library.recent.contains(p.id),
            'Personal' => p.isCustom,
            _ => filter == 'brand:${p.brand}',
          };
    }).toList();
    if (filter == 'Recent') {
      items.sort(
        (a, b) => library.recent
            .indexOf(a.id)
            .compareTo(library.recent.indexOf(b.id)),
      );
    }
    final list = <Object>[];
    if (filter == 'Recent') {
      list.addAll(items);
    } else {
      for (final brand in items.map((p) => p.brand).toSet()) {
        list.add(brand);
        list.addAll(items.where((p) => p.brand == brand));
      }
    }
    final heading = widget.selectOnly
        ? 'Choose another model'
        : 'Select Camera Model';
    final titleStyle =
        (AppBarTheme.of(context).titleTextStyle ??
                Theme.of(context).textTheme.titleMedium!)
            .copyWith(
              fontSize: 17,
              fontWeight: MediaQuery.boldTextOf(context)
                  ? FontWeight.bold
                  : null,
            );
    final screenWidth =
        MediaQuery.sizeOf(context).width -
        MediaQuery.paddingOf(context).horizontal;
    final measure = TextPainter(
      text: TextSpan(text: heading, style: titleStyle),
      textDirection: Directionality.of(context),
      // Match the framework's AppBar title limit when measuring wrapped lines.
      textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.34),
      locale: Localizations.maybeLocaleOf(context),
    )..layout(maxWidth: (screenWidth - 144).clamp(1.0, double.infinity));
    final titleHeight = measure.height.ceilToDouble();
    measure.dispose();
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: titleHeight > 42 ? titleHeight + 12 : null,
        leading: IconButton(
          tooltip: 'Back',
          onPressed: () => Navigator.pop(context),
          icon: const Icon(CupertinoIcons.chevron_back),
        ),
        title: Text(
          heading,
          maxLines: 3,
          textAlign: TextAlign.center,
          style: titleStyle,
        ),
        actions: [
          if (!widget.selectOnly)
            PopupMenuButton<String>(
              enabled: !busy,
              tooltip: 'Manage profiles',
              onSelected: (s) => menu(s),
              icon: const Icon(CupertinoIcons.ellipsis_circle),
              itemBuilder: (_) => [
                const PopupMenuItem(
                  value: 'new',
                  child: Text('Create profile'),
                ),
                if (transfer != null)
                  const PopupMenuItem(
                    value: 'import',
                    child: Text('Import profiles'),
                  ),
                if (transfer != null && library.custom.isNotEmpty)
                  const PopupMenuItem(
                    value: 'export',
                    child: Text('Export personal profiles'),
                  ),
                if (library.primary != null)
                  const PopupMenuItem(
                    value: 'reset',
                    child: Text('Restore automatic match'),
                  ),
              ],
            ),
        ],
      ),
      body: SafeArea(
        child: CustomScrollView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                child: TextField(
                  controller: search,
                  onChanged: (s) => setState(() => query = s),
                  decoration: InputDecoration(
                    hintText:
                        MediaQuery.textScalerOf(context).scale(16) * 14 <=
                            screenWidth - 116
                        ? 'Search models and lenses'
                        : 'Search',
                    prefixIcon: const Icon(CupertinoIcons.search),
                    filled: true,
                    fillColor: colors.surface,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: SingleChildScrollView(
                controller: filters,
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: [
                    for (final f in choices.entries)
                      Padding(
                        key: ValueKey(f.key),
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          label: ConstrainedBox(
                            key: filter == f.key ? selectedLabel : null,
                            constraints: BoxConstraints(
                              maxWidth: (screenWidth - 116).clamp(60.0, 360.0),
                            ),
                            child: Text(
                              f.value,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          selected: filter == f.key,
                          onSelected: (_) => selectFilter(f.key),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            if (library.isolated.isNotEmpty)
              const SliverToBoxAdapter(
                child: Footnote(
                  'Some saved profiles couldn’t be read. Their records have been kept.',
                ),
              ),
            if (list.isEmpty)
              const SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.all(24),
                  child: Footnote(
                    'No matching models. Try All or shorten your search.',
                  ),
                ),
              ),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 30),
              sliver: SliverList.builder(
                itemCount: list.length,
                itemBuilder: (ctx, index) {
                  final entry = list[index];
                  if (entry is String) return SectionLabel(entry);
                  final p = entry as CameraProfile;
                  final star = library.favorites.contains(p.id);
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Material(
                      color: colors.surface,
                      borderRadius: BorderRadius.circular(14),
                      clipBehavior: Clip.antiAlias,
                      child: ListTile(
                        enabled: !busy,
                        title: Text(p.model),
                        subtitle: Text(
                          [
                            if (star) 'Favorite',
                            if (p.isCustom) 'Personal',
                            if (library.primary == p.id) 'Default',
                            '${p.cameras.length} ${p.cameras.length == 1 ? 'lens' : 'lenses'}',
                          ].join(' · '),
                        ),
                        onTap: () => Navigator.pop(context, p),
                        trailing: widget.selectOnly
                            ? null
                            : PopupMenuButton<String>(
                                enabled: !busy,
                                tooltip: 'Options for ${p.model}',
                                onSelected: (s) => menu(s, p),
                                icon: Icon(
                                  p.id == widget.selected?.id
                                      ? CupertinoIcons.checkmark_circle_fill
                                      : CupertinoIcons.ellipsis_circle,
                                  color: colors.accent,
                                ),
                                itemBuilder: (_) => [
                                  const PopupMenuItem(
                                    value: 'preview',
                                    child: Text('View profile'),
                                  ),
                                  PopupMenuItem(
                                    value: 'star',
                                    child: Text(
                                      star ? 'Unfavorite' : 'Add to favorites',
                                    ),
                                  ),
                                  const PopupMenuItem(
                                    value: 'compare',
                                    child: Text('Compare with…'),
                                  ),
                                  const PopupMenuItem(
                                    value: 'copy',
                                    child: Text('Duplicate profile'),
                                  ),
                                  if (transfer != null)
                                    const PopupMenuItem(
                                      value: 'export',
                                      child: Text('Export profile'),
                                    ),
                                  if (p.isCustom &&
                                      widget.selected?.id != p.id &&
                                      !widget.protectedLenses.any(
                                        (key) => key.startsWith('${p.id}/'),
                                      ))
                                    const PopupMenuItem(
                                      value: 'remove',
                                      child: Text('Remove profile'),
                                    ),
                                ],
                              ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
