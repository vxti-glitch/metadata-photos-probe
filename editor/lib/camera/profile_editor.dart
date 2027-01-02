// Dart · profile_editor.dart · Flutter · create independent local camera profiles
import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../app_theme.dart';
import '../camera_profiles.dart';
import '../components/controls.dart';
import 'library.dart';

class ProfileEditor extends StatefulWidget {
  const ProfileEditor({super.key, this.initial});
  final CameraProfile? initial;
  @override
  State<ProfileEditor> createState() => _ProfileEditorState();
}

class _LensDraft {
  _LensDraft([ProfileCamera? item])
    : nameEdited =
          item != null && item.name != _ProfileEditorState.positions[item.id],
      position = item?.id ?? 'main',
      name = item?.name ?? 'Main Camera',
      model = item?.fields['lensModel']?.toString() ?? '',
      focal = item?.fields['focalLength']?.toString() ?? '',
      equivalent = item?.fields['focalLength35mm']?.toString() ?? '',
      aperture = item?.fields['fNumber']?.toString() ?? '';

  String position, name, model, focal, equivalent, aperture;
  bool nameEdited;
  num _read(String input) {
    final n = num.tryParse(input.trim().replaceAll(',', '.'));
    if (n == null || !n.isFinite) {
      throw const FormatException('Check the lens measurements.');
    }
    return n;
  }

  Map<String, Object?> encode(int number) {
    if (name.trim().isEmpty) {
      throw FormatException('Camera $number needs a name.');
    }
    if (model.trim().isEmpty) {
      throw FormatException('Camera $number needs a lens description.');
    }
    return {
      'name': name,
      'position': position,
      'fields': <String, Object>{
        'lensModel': model.trim(),
        if (focal.trim().isNotEmpty) 'focalLength': _read(focal),
        if (equivalent.trim().isNotEmpty) 'focalLength35mm': _read(equivalent),
        if (aperture.trim().isNotEmpty) 'fNumber': _read(aperture),
      },
    };
  }
}

class _ProfileEditorState extends State<ProfileEditor> {
  late String brand = widget.initial?.brand ?? '',
      make = widget.initial?.make ?? '',
      model = widget.initial?.model ?? '',
      lensMake = widget.initial?.lensMake ?? '';
  late final lenses =
      widget.initial?.cameras.map(_LensDraft.new).toList() ?? [_LensDraft()];
  final actions = GlobalKey();
  String? error;
  static const positions = {
    'main': 'Main Camera',
    'ultra': 'Ultra Wide',
    'front': 'Front Camera',
    'tele': 'Telephoto',
    'tele-3x': 'Telephoto 3x',
    'tele-5x': 'Telephoto 5x',
    'fixed': 'Fixed lens',
  };
  void finish() {
    FocusScope.of(context).unfocus();
    try {
      if (brand.trim().isEmpty) {
        throw const FormatException('Enter a manufacturer.');
      }
      if (model.trim().isEmpty) {
        throw const FormatException('Enter a model.');
      }
      final profile = customCamera({
        'brand': brand,
        'model': model,
        'make': make.trim().isEmpty ? brand : make,
        'lensMake': lensMake.trim().isEmpty ? brand : lensMake,
        'cameras': [
          for (final (index, lens) in lenses.indexed) lens.encode(index + 1),
        ],
      });
      Navigator.pop(context, profile);
    } on FormatException catch (e) {
      setState(() => error = e.message);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final target = actions.currentContext;
        if (target != null && error != null) {
          Scrollable.ensureVisible(target, alignment: 1);
        }
      });
    }
  }

  Widget _input(
    String label,
    String value,
    ValueChanged<String> update, {
    bool number = false,
    Key? key,
  }) {
    final media = MediaQuery.of(context);
    final externalLabel =
        media.textScaler.scale(16) > 20 || media.size.width < 355;
    final input = TextFormField(
      key: key,
      initialValue: value,
      onChanged: (text) {
        update(text);
        if (error != null) setState(() => error = null);
      },
      maxLength: number ? 14 : 96,
      autocorrect: false,
      textInputAction: TextInputAction.next,
      keyboardType: number
          ? const TextInputType.numberWithOptions(decimal: true)
          : TextInputType.text,
      decoration: InputDecoration(
        labelText: externalLabel ? null : label,
        counterText: '',
        border: InputBorder.none,
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      child: externalLabel
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ExcludeSemantics(
                  child: Text(
                    label,
                    style: TextStyle(
                      color: AppTheme.of(context).muted,
                      fontSize: 14,
                    ),
                  ),
                ),
                const SizedBox(height: 5),
                Semantics(label: label, child: input),
              ],
            )
          : input,
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(
        widget.initial == null ? 'Custom profile' : 'Duplicate profile',
      ),
      leading: IconButton(
        tooltip: 'Cancel',
        onPressed: () => Navigator.pop(context),
        icon: const Icon(CupertinoIcons.xmark),
      ),
    ),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
        children: [
          const SectionLabel('Device'),
          // Re-read the draft when ListView remounts an off-screen group.
          Builder(
            builder: (_) => InsetGroup(
              children: [
                _input('Manufacturer', brand, (s) => brand = s),
                _input('Model', model, (s) => model = s),
                _input('Make, if different', make, (s) => make = s),
                _input(
                  'Lens maker, if different',
                  lensMake,
                  (s) => lensMake = s,
                ),
              ],
            ),
          ),
          const Footnote(
            'Custom entries are marked as personal. Leave measurements blank when you don’t know them.',
          ),
          for (final (index, l) in lenses.indexed)
            KeyedSubtree(
              key: ObjectKey(l),
              child: Builder(
                builder: (_) => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(child: SectionLabel('Camera ${index + 1}')),
                        if (lenses.length > 1)
                          IconButton(
                            tooltip: 'Remove this lens',
                            onPressed: () => setState(() {
                              error = null;
                              lenses.remove(l);
                            }),
                            icon: const Icon(CupertinoIcons.minus_circle),
                          ),
                      ],
                    ),
                    InsetGroup(
                      children: [
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 4,
                          ),
                          child: DropdownButtonHideUnderline(
                            child: DropdownButton<String>(
                              value: l.position,
                              isExpanded: true,
                              items: [
                                for (final e in positions.entries)
                                  DropdownMenuItem(
                                    value: e.key,
                                    enabled: !lenses.any(
                                      (other) =>
                                          other != l && other.position == e.key,
                                    ),
                                    child: Text(e.value),
                                  ),
                              ],
                              onChanged: (value) {
                                if (value != null) {
                                  setState(() {
                                    error = null;
                                    if (!l.nameEdited) {
                                      l.name = positions[value]!;
                                    }
                                    l.position = value;
                                  });
                                }
                              },
                            ),
                          ),
                        ),
                        _input('Camera name', l.name, (s) {
                          l.name = s;
                          l.nameEdited = true;
                        }, key: ValueKey(l.position)),
                        _input('Lens description', l.model, (s) => l.model = s),
                        _input(
                          'Aperture (ƒ-number)',
                          l.aperture,
                          (s) => l.aperture = s,
                          number: true,
                        ),
                        _input(
                          'Actual focal length (mm)',
                          l.focal,
                          (s) => l.focal = s,
                          number: true,
                        ),
                        _input(
                          '35 mm equivalent (mm)',
                          l.equivalent,
                          (s) => l.equivalent = s,
                          number: true,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          if (lenses.length < positions.length)
            TextButton.icon(
              onPressed: () {
                final next = positions.keys.firstWhere(
                  (id) => !lenses.any((l) => l.position == id),
                );
                setState(() {
                  error = null;
                  lenses.add(
                    _LensDraft()
                      ..position = next
                      ..name = positions[next]!,
                  );
                });
              },
              icon: const Icon(CupertinoIcons.plus),
              label: const Text('Add another lens'),
            ),
          Column(
            key: actions,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (error != null)
                Semantics(
                  liveRegion: true,
                  child: Text(
                    error!,
                    style: TextStyle(color: AppTheme.of(context).error),
                  ),
                ),
              const SizedBox(height: 14),
              MainAction(label: 'Save profile', onPressed: finish),
              const SizedBox(height: 14),
            ],
          ),
        ],
      ),
    ),
  );
}
