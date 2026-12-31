// Dart · naming_screen.dart · Flutter · live batch filename previews
import 'dart:math';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../app_theme.dart';
import '../components/controls.dart';
import '../editor_controller.dart';
import '../media_models.dart';
import 'filenames.dart';

typedef ReservedNames = ({NameOptions options, Map<String, String> names});

class NamingScreen extends StatefulWidget {
  const NamingScreen({
    super.key,
    required this.sources,
    required this.initial,
    required this.controller,
    required this.current,
    this.setDefault = false,
  });
  final bool setDefault;
  final List<MediaSession> sources;
  final NameOptions initial;
  final EditorController controller;
  final Map<String, String> current;
  @override
  State<NamingScreen> createState() => _NamingScreenState();
}

class _NamingScreenState extends State<NamingScreen> {
  late NamingStyle style = widget.initial.style;
  late int digits = widget.initial.padding;
  late final template = TextEditingController(text: widget.initial.template),
      start = TextEditingController(text: widget.initial.start.toString()),
      prefix = TextEditingController(text: widget.initial.prefix),
      suffix = TextEditingController(text: widget.initial.suffix);
  int seed = Random.secure().nextInt(1 << 31);
  DateTime date = DateTime.now();
  bool busy = false, modified = false;
  String? failure;
  @override
  void dispose() {
    for (final c in [template, start, prefix, suffix]) {
      c.dispose();
    }
    super.dispose();
  }

  void changed([VoidCallback? update]) {
    setState(() {
      modified = true;
      failure = null;
      update?.call();
    });
  }

  NameOptions get options => NameOptions(
    style: style,
    start: int.tryParse(start.text.trim()) ?? -1,
    padding: digits,
    prefix: prefix.text,
    suffix: suffix.text,
    template: template.text,
  );
  Future<void> apply(Map<String, String> proposed) async {
    if (busy) return;
    final value = options;
    if (widget.setDefault) {
      Navigator.of(context).pop<NameOptions>(value);
      return;
    }
    setState(() => busy = true);
    final names = await widget.controller.reserveOutputNames(
      proposed.keys.toList(),
      stems: proposed,
    );
    if (!mounted) return;
    if (names.length != proposed.length) {
      setState(() {
        busy = false;
        failure = widget.controller.error ?? 'Couldn’t reserve the filenames.';
      });
      return;
    }
    Navigator.of(context).pop<ReservedNames>((options: value, names: names));
  }

  Widget field(String label, TextEditingController c, {bool numeric = false}) =>
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        child: TextField(
          controller: c,
          onChanged: (_) => changed(),
          keyboardType: numeric ? TextInputType.number : TextInputType.text,
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(
            labelText: label,
            border: InputBorder.none,
          ),
          maxLines: numeric ? 1 : 2,
          minLines: 1,
        ),
      );
  void insert(String token) {
    final selection = template.selection;
    final i = selection.isValid ? selection.start : template.text.length;
    final j = selection.isValid ? selection.end : i;
    final tag = '{$token}';
    final input = template.text.replaceRange(i, j, tag);
    changed(
      () => template.value = TextEditingValue(
        text: input,
        selection: TextSelection.collapsed(offset: i + tag.length),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppTheme.of(context);
    String? error;
    Map<String, String> proposed = {};
    try {
      proposed = options.plan(widget.sources, Random(seed), date);
    } on FormatException catch (e) {
      error = e.message;
    }
    final preview = modified || widget.current.length != widget.sources.length
        ? {
            for (final s in widget.sources)
              if (proposed.containsKey(s.id))
                s.id: '${proposed[s.id]}.${extensionFor(s)}',
          }
        : widget.current;
    return PopScope(
      canPop: !busy,
      child: Scaffold(
        appBar: AppBar(
          title: Text(widget.setDefault ? 'Default filenames' : 'Filenames'),
          leading: IconButton(
            tooltip: 'Back',
            onPressed: busy ? null : () => Navigator.pop(context),
            icon: const Icon(CupertinoIcons.chevron_back),
          ),
        ),
        bottomNavigationBar: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 6, 18, 14),
            child: MainAction(
              label: widget.setDefault
                  ? 'Use for new edits'
                  : modified
                  ? 'Use these names'
                  : 'Done',
              key: const Key('saveNames'),
              busy: busy,
              onPressed: error != null
                  ? null
                  : modified || widget.setDefault
                  ? () => apply(proposed)
                  : () => Navigator.pop(context),
            ),
          ),
        ),
        body: SafeArea(
          top: false,
          child: AbsorbPointer(
            absorbing: busy,
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 28),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              children: [
                InsetGroup(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
                      child: DropdownButtonHideUnderline(
                        child: DropdownButton<NamingStyle>(
                          key: const Key('nameStyle'),
                          value: style,
                          isExpanded: true,
                          items: [
                            for (final choice in NamingStyle.values)
                              DropdownMenuItem(
                                value: choice,
                                child: Text(choice.label),
                              ),
                          ],
                          onChanged: (choice) {
                            if (choice != null) changed(() => style = choice);
                          },
                        ),
                      ),
                    ),
                    if (style == NamingStyle.custom)
                      field('Template', template),
                    field('Prefix', prefix),
                    field('Suffix', suffix),
                    if ([
                      NamingStyle.counter,
                      NamingStyle.date,
                      NamingStyle.custom,
                    ].contains(style))
                      field('Starting number', start, numeric: true),
                    if ([
                      NamingStyle.counter,
                      NamingStyle.date,
                      NamingStyle.digits,
                      NamingStyle.custom,
                    ].contains(style))
                      ListTile(
                        title: const Text('Minimum digits'),
                        trailing: DropdownButton<int>(
                          value: digits,
                          items: [
                            for (var i = 1; i <= 9; i++)
                              DropdownMenuItem(value: i, child: Text('$i')),
                          ],
                          onChanged: (n) => changed(() => digits = n ?? digits),
                        ),
                      ),
                  ],
                ),
                if (style == NamingStyle.custom) ...[
                  const Footnote(
                    'Tap to insert a field. Include {prefix} and {suffix} where you want those values. {number} is random.',
                  ),
                  Wrap(
                    spacing: 6,
                    children: [
                      for (final token in NameOptions.tokens)
                        ActionChip(
                          onPressed: () => insert(token),
                          label: Text('{$token}'),
                        ),
                    ],
                  ),
                ],
                if ([
                      NamingStyle.counter,
                      NamingStyle.original,
                      NamingStyle.date,
                    ].contains(style) ==
                    false)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: () => changed(() {
                        seed = Random.secure().nextInt(1 << 31);
                        date = DateTime.now();
                      }),
                      icon: const Icon(CupertinoIcons.refresh),
                      label: const Text('Generate again'),
                    ),
                  ),
                SectionLabel(widget.setDefault ? 'Example names' : 'Preview'),
                if (error != null || failure != null)
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      error ?? failure!,
                      style: TextStyle(color: colors.error),
                    ),
                  ),
                if (preview.isNotEmpty)
                  InsetGroup(
                    inset: 16,
                    children: [
                      for (final s in widget.sources)
                        if (preview.containsKey(s.id))
                          ListTile(
                            title: Text(preview[s.id]!),
                            subtitle: Text(s.displayName),
                          ),
                    ],
                  ),
                const Footnote(
                  'Dates use the local time when you generate the name. The extension follows the file format. A number is added for conflicts. Review confirms the final names.',
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
