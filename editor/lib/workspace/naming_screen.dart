// Dart · naming_screen.dart · Flutter · live batch filename previews
import 'dart:math';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../app_theme.dart';
import '../components/controls.dart';
import '../editor_controller.dart';
import '../media_models.dart';
import 'filenames.dart';

typedef ReservedNames = ({
  NameOptions options,
  Map<String, String> names,
  bool adjusted,
});

// Extensions are chosen by the media engine. Compare only the requested stem.
bool reservedNamesAdjusted(
  Map<String, String> stems,
  Map<String, String> names,
) => names.entries.any(
  (e) => e.value.substring(0, e.value.lastIndexOf('.')) != stems[e.key],
);

class NamingScreen extends StatefulWidget {
  const NamingScreen({
    super.key,
    required this.sources,
    required this.initial,
    required this.controller,
    required this.current,
    this.setDefault = false,
    this.labels,
  });
  final Map<String, String>? labels;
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

  bool get usesCounter => const [
    NamingStyle.counter,
    NamingStyle.date,
    NamingStyle.custom,
  ].contains(style);

  NameOptions get options {
    final raw = start.text.trim();
    return NameOptions(
      style: style,
      start: !usesCounter
          ? widget.initial.start
          : RegExp(r'^[0-9]+$').hasMatch(raw)
          ? int.tryParse(raw, radix: 10) ?? -1
          : -1,
      padding: digits,
      prefix: prefix.text,
      suffix: suffix.text,
      template: style == NamingStyle.custom
          ? template.text
          : widget.initial.template,
    );
  }

  Future<void> apply(Map<String, String> proposed) async {
    if (busy) return;
    FocusScope.of(context).unfocus();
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
    Navigator.of(context).pop<ReservedNames>((
      options: value,
      names: names,
      adjusted: reservedNamesAdjusted(proposed, names),
    ));
  }

  Widget field(String label, TextEditingController c, {bool numeric = false}) =>
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        child: TextField(
          controller: c,
          readOnly: busy,
          textInputAction: TextInputAction.done,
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

  Widget _fields(NameOptions selected, Map<String, String> preview) => ListView(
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
                itemHeight: null,
                items: [
                  for (final choice in NamingStyle.values)
                    DropdownMenuItem(value: choice, child: Text(choice.label)),
                ],
                onChanged: (choice) {
                  if (choice != null) {
                    changed(() => style = choice);
                  }
                },
              ),
            ),
          ),
          if (style == NamingStyle.custom) field('Template', template),
          field('Prefix', prefix),
          field('Suffix', suffix),
          if (usesCounter) field('Starting number', start, numeric: true),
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
                itemHeight: null,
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
      if (style == NamingStyle.camera ||
          style == NamingStyle.digits ||
          style == NamingStyle.timestamp ||
          (style == NamingStyle.custom &&
              const [
                '{number}',
                '{time}',
                '{timestamp}',
              ].any(selected.template.contains)))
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
      if (preview.isNotEmpty) ...[
        SectionLabel(widget.setDefault ? 'Example names' : 'Preview'),
        InsetGroup(
          inset: 16,
          children: [
            for (final s in widget.sources)
              if (preview.containsKey(s.id))
                ListTile(
                  title: FileLabel(preview[s.id]!),
                  subtitle: FileLabel(widget.labels?[s.id] ?? s.displayName),
                ),
          ],
        ),
      ],
      const Footnote(
        'Dates use the local time when you generate the name. The extension follows the file format. A number is added for conflicts. Review confirms the final names.',
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final colors = AppTheme.of(context);
    final selected = options;
    FormatException? error;
    Map<String, String> proposed = {};
    try {
      proposed = selected.plan(widget.sources, Random(seed), date);
    } on FormatException catch (e) {
      error = e;
    }
    final needsNames =
        modified ||
        widget.current.length != widget.sources.length ||
        widget.sources.any((s) => !widget.current.containsKey(s.id));
    final message =
        usesCounter && (selected.start < 0 || selected.start > 999999999)
        ? 'Enter 0–999999999.'
        : error?.message ?? failure;
    final inset = MediaQuery.viewInsetsOf(context).bottom;
    final keyboard = inset > 0;
    final shortWindow =
        keyboard && MediaQuery.sizeOf(context).height - inset < 200;
    final preview = needsNames
        ? {
            for (final s in widget.sources)
              if (proposed.containsKey(s.id))
                s.id: '${proposed[s.id]}.${extensionFor(s)}',
          }
        : widget.current;
    return PopScope(
      canPop: !busy,
      child: Scaffold(
        appBar: shortWindow
            ? null
            : AppBar(
                title: Text(
                  widget.setDefault ? 'Default filenames' : 'Filenames',
                ),
                leading: IconButton(
                  tooltip: 'Back',
                  onPressed: busy ? null : () => Navigator.pop(context),
                  icon: const Icon(CupertinoIcons.chevron_back),
                ),
              ),
        body: SafeArea(
          top: shortWindow,
          child: LayoutBuilder(
            builder: (context, space) {
              final tight = space.maxHeight < 240;
              return Column(
                children: [
                  Expanded(
                    child: AbsorbPointer(
                      absorbing: busy,
                      child: _fields(selected, preview),
                    ),
                  ),
                  if (message != null || keyboard)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Row(
                        children: [
                          Expanded(
                            child: message == null
                                ? const SizedBox.shrink()
                                : Semantics(
                                    liveRegion: true,
                                    child: ConstrainedBox(
                                      constraints: BoxConstraints(
                                        maxHeight: space.maxHeight * .46,
                                      ),
                                      child: SingleChildScrollView(
                                        primary: false,
                                        child: Text(
                                          tight && error is NameProblem
                                              ? error.hint
                                              : message,
                                          semanticsLabel: message,
                                          style: TextStyle(color: colors.error),
                                        ),
                                      ),
                                    ),
                                  ),
                          ),
                          if (keyboard)
                            IconButton(
                              tooltip: 'Dismiss keyboard',
                              onPressed: () => FocusScope.of(context).unfocus(),
                              icon: const Icon(
                                CupertinoIcons.keyboard_chevron_compact_down,
                              ),
                            ),
                        ],
                      ),
                    ),
                  if (!keyboard || !tight)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(18, 6, 18, 14),
                      child: MainAction(
                        label: widget.setDefault
                            ? 'Use for new edits'
                            : needsNames
                            ? 'Use these names'
                            : 'Done',
                        key: const Key('saveNames'),
                        busy: busy,
                        onPressed: error != null
                            ? null
                            : needsNames || widget.setDefault
                            ? () => apply(proposed)
                            : () => Navigator.pop(context),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
