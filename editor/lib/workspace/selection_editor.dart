// Dart · selection_editor.dart · Flutter · stage the selection before touching a draft
import 'package:flutter/material.dart';

import '../components/controls.dart';
import '../media_models.dart';
import '../media_preview.dart';

class SelectionEditor extends StatefulWidget {
  const SelectionEditor({
    super.key,
    required this.files,
    this.labels,
    required this.included,
  });
  final Map<String, String>? labels;
  final List<MediaSession> files;
  final Set<String> included;
  @override
  State<SelectionEditor> createState() => _SelectionEditorState();
}

class _SelectionEditorState extends State<SelectionEditor> {
  late final chosen = {...widget.included};
  String query = '';
  @override
  Widget build(BuildContext context) {
    final labels = widget.labels ?? projectLabels(widget.files);
    final results = widget.files
        .where(
          (s) =>
              s.displayName.toLowerCase().contains(query.trim().toLowerCase()),
        )
        .toList();
    final all =
        results.isNotEmpty && results.every((e) => chosen.contains(e.id));
    return Scaffold(
      appBar: AppBar(title: const Text('Selected files')),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: MainAction(
            key: const Key('applySelection'),
            label:
                'Use ${chosen.length} ${chosen.length == 1 ? 'file' : 'files'}',
            onPressed: chosen.isEmpty
                ? null
                : () => Navigator.pop(context, chosen),
          ),
        ),
      ),
      body: SafeArea(
        top: false,
        child: CustomScrollView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          slivers: [
            SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                    child: TextField(
                      decoration: const InputDecoration(
                        prefixIcon: Icon(Icons.search),
                        hintText: 'Search files',
                      ),
                      textInputAction: TextInputAction.search,
                      onSubmitted: (_) => FocusScope.of(context).unfocus(),
                      onChanged: (value) => setState(() => query = value),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        key: const Key('selectAllFiles'),
                        onPressed: results.isEmpty
                            ? null
                            : () => setState(() {
                                for (final s in results) {
                                  if (all) {
                                    chosen.remove(s.id);
                                  } else {
                                    chosen.add(s.id);
                                  }
                                }
                              }),
                        child: Text(
                          query.trim().isEmpty
                              ? (all ? 'Deselect all' : 'Select all')
                              : (all ? 'Deselect matches' : 'Select matches'),
                        ),
                      ),
                    ),
                  ),
                  if (MediaQuery.viewInsetsOf(context).bottom == 0 &&
                      results.isNotEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 16),
                      child: Footnote(
                        'Unchecked files stay in local history. You can add them back before processing.',
                      ),
                    ),
                ],
              ),
            ),
            if (results.isEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Semantics(
                    liveRegion: true,
                    child: const Text('No matching files'),
                  ),
                ),
              )
            else
              SliverList.builder(
                itemCount: results.length,
                itemBuilder: (context, i) {
                  final s = results[i];
                  return CheckboxListTile(
                    key: Key('include-${s.id}'),
                    value: chosen.contains(s.id),
                    secondary: MediaPreview(
                      session: s,
                      height: 48,
                      width: 48,
                      borderRadius: BorderRadius.circular(9),
                    ),
                    title: FileLabel(labels[s.id] ?? s.displayName),
                    subtitle: Text(
                      '${s.inspection.kind.label} · ${s.inspection.sizeLabel}',
                    ),
                    onChanged: (v) => setState(() {
                      if (v == true) {
                        chosen.add(s.id);
                      } else {
                        chosen.remove(s.id);
                      }
                    }),
                  );
                },
              ),
          ],
        ),
      ),
    );
  }
}
