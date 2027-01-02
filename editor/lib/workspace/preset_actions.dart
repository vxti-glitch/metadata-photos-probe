// Dart · preset_actions.dart · Flutter · all-or-nothing library transitions
part of '../editor_controller.dart';

extension PresetActions on EditorController {
  Future<void> _commitPresets(
    List<SavedPreset> next,
    String message, {
    int? resolve,
  }) async {
    final before = presets,
        rejected = _isolatedPresets,
        priorPreferences = preferences;
    if (resolve != null && (resolve < 0 || resolve >= rejected.length)) {
      throw const FormatException('Reopen the damaged preset.');
    }
    if (next.length > PresetBundle.limit ||
        next.map((e) => e.id.toLowerCase()).toSet().length != next.length) {
      throw const FormatException('Unable to save this preset collection.');
    }
    try {
      presets = List.unmodifiable(next);
      if (defaultPreset == null) {
        preferences = preferences.changing('preset', null);
      }
      if (resolve != null) {
        _isolatedPresets = List.of(rejected)..removeAt(resolve);
      }
      await _persist();
      notice = message;
    } catch (_) {
      presets = before;
      preferences = priorPreferences;
      _isolatedPresets = rejected;
      rethrow;
    }
  }

  String? renameIssue(String id, String value) {
    final name = value.trim().toLowerCase();
    // Older libraries may already contain duplicates. Allow favorites and folder changes.
    final prior = presets.where((p) => p.id == id).firstOrNull;
    if (prior?.name.trim().toLowerCase() == name) return null;
    if (presets.any((p) => p.id != id && p.name.trim().toLowerCase() == name)) {
      return 'That name is already in use.';
    }
    return null;
  }

  Future<void> changePreset(SavedPreset item) =>
      _run(EditorOperation.presets, (_) async {
        final next = List.of(presets);
        final i = next.indexWhere((p) => p.id == item.id);
        if (i < 0) throw const FormatException('Reopen your saved presets.');
        final issue = renameIssue(item.id, item.name);
        if (issue != null) throw FormatException(issue);
        next[i] = SavedPreset.decode(item.toMap());
        await _commitPresets(next, 'Preset updated.');
      });

  Future<void> addPresets(List<SavedPreset> incoming) => _run(
    EditorOperation.presets,
    (_) async {
      if (incoming.isEmpty) return;
      final items = incoming.map((p) => PresetBundle.entry(p.toMap())).toList();
      final next = PresetBundle.append(presets, items);
      await _commitPresets(
        next,
        items.length == 1 ? 'Preset saved.' : '${items.length} presets saved.',
      );
    },
  );

  Future<void> movePreset(String id, int by) =>
      _run(EditorOperation.presets, (_) async {
        final next = List.of(presets);
        final index = next.indexWhere((p) => p.id == id);
        final target = index + by;
        if (index < 0 || target < 0 || target >= next.length) return;
        final item = next.removeAt(index);
        next.insert(target, item);
        await _commitPresets(next, 'Order saved.');
      });

  Future<void> workflows(Set<String> hidden) =>
      _run(EditorOperation.presets, (_) async {
        final previous = disabledWorkflows;
        try {
          disabledWorkflows = Set.of(hidden);
          await _persist();
          notice = hidden.isEmpty
              ? 'All built-ins restored.'
              : 'Built-ins updated.';
        } catch (_) {
          disabledWorkflows = previous;
          rethrow;
        }
      });

  SavedPreset? repairPreview(int index) {
    if (index < 0 || index >= _isolatedPresets.length) return null;
    try {
      final raw = objectMap(_isolatedPresets[index]);
      if (raw['schemaVersion'] != 1) return null;
      final patch = MetadataPatch.decode(raw['patch']);
      final name = raw['name'];
      final label = name is String && validatePresetName(name) == null
          ? name.trim()
          : 'Recovered preset';
      // Only the independently valid literal patch survives. Never guess a
      // camera, regenerate a location or execute a broken recipe.
      return SavedPreset(newPlanId(), label, patch);
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  Future<void> resolvePreset(int index, SavedPreset? replacement) =>
      _run(EditorOperation.presets, (_) async {
        final next = replacement == null
            ? presets
            : PresetBundle.append(presets, [
                PresetBundle.entry(replacement.toMap()),
              ]);
        await _commitPresets(
          next,
          replacement == null ? 'Damaged record removed.' : 'Preset recovered.',
          resolve: index,
        );
      });

  void showPresetIssue(String message) {
    if (_disposed) return;
    notice = null;
    error = message;
    recordError(message);
  }

  Future<List<SavedPreset>> readPresetFile() async {
    List<SavedPreset> incoming = [];
    int? request;
    await _run(EditorOperation.importing, (generation) async {
      request = generation;
      final api = bridge;
      final raw = api is DocumentExchange
          ? await (api as DocumentExchange).importDocument(DocumentKind.presets)
          : await api.importPreset();
      if (raw != null && _current(generation)) {
        incoming = PresetBundle.read(raw);
      }
    }, transfer: _Transfer.openPreset);
    return request != null && _current(request!) ? incoming : const [];
  }

  Future<void> sendPresets(List<SavedPreset> items, {required bool share}) =>
      _run(EditorOperation.exporting, (_) async {
        final api = bridge, document = PresetBundle.write(items);
        if (share && api is DocumentSharing) {
          final sent = await (api as DocumentSharing).shareDocument(
            DocumentKind.presets,
            document,
          );
          notice = sent ? 'Preset file handed off.' : 'Sharing canceled.';
        } else if (!share && api is DocumentExchange) {
          final sent = await (api as DocumentExchange).exportDocument(
            DocumentKind.presets,
            document,
          );
          notice = sent ? 'Preset file exported.' : 'Export canceled.';
        } else if (!share && items.length == 1) {
          if (await api.exportPreset(items.single.toMap())) {
            notice = 'Preset exported.';
          }
        } else {
          throw const FormatException('This version cannot send a collection.');
        }
      }, transfer: share ? _Transfer.sharePreset : _Transfer.savePreset);
}
