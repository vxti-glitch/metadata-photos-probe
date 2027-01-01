// Dart · import_actions.dart · Flutter · retain partial imports without altering drafts
part of '../editor_controller.dart';

extension ImportActions on EditorController {
  bool get canImportEdits => bridge is MediaAcquisition;
  bool get canInspectFiles => bridge is FileObserver;
  bool get canInspectPhotos => bridge is PhotoObserver;

  Future<List<FileObservation>> inspectFiles({bool photos = false}) async {
    final observer = bridge;
    if (photos ? !canInspectPhotos : !canInspectFiles) return const [];
    List<FileObservation> results = const [];
    await _run(EditorOperation.importing, (generation) async {
      _importProgress = null;
      _acquiringFrom = photos ? ImportSource.original : ImportSource.files;
      _emit();
      try {
        void report(ImportProgress event) {
          if (!_current(generation) ||
              _acquiringFrom == null ||
              !event.follows(_importProgress)) {
            return;
          }
          _importProgress = event;
          _emit();
        }

        final value = photos
            ? await (observer as PhotoObserver).inspectPhotos(report)
            : await (observer as FileObserver).inspectFiles(report);
        if (_current(generation) && !cancellationRequested) results = value;
      } finally {
        _acquiringFrom = null;
        _importProgress = null;
      }
    });
    return results;
  }

  Future<void> importSelection(
    ImportSource source, {
    PendingImport? retry,
    ImportIntent? intent,
  }) => _run(EditorOperation.importing, (generation) async {
    if (retry != null && retry != pendingImport) return;
    final sourceIds = _sessions.map((s) => s.id).toSet();
    final earlier =
        retry?.ids.where(sourceIds.contains).toList() ?? const <String>[];
    final acquisition = bridge;
    if (source == ImportSource.edited && acquisition is! MediaAcquisition) {
      throw const FormatException('Select the edited version in Files.');
    }
    _importProgress = null;
    _acquiringFrom = source;
    _emit();
    try {
      final result = acquisition is MediaAcquisition
          ? await (acquisition as MediaAcquisition).acquire(source, (event) {
              if (!_current(generation) ||
                  _acquiringFrom == null ||
                  !event.follows(_importProgress)) {
                return;
              }
              _importProgress = event;
              _emit();
            })
          : await bridge.importBatch(photos: source != ImportSource.files);
      if (_disposed) return;
      if (!_current(generation)) {
        // No stale reply selects a file. Only offer actual committed rows
        // after the journal reconciliation in _run completes.
        if (cancellationRequested && result.sessions.isNotEmpty) {
          pendingImport = PendingImport(
            source,
            {...earlier, ...result.sessions.map((s) => s.id)},
            result.errors,
            canceled: true,
            intent: retry?.intent ?? intent,
          );
        }
        return;
      }
      if (result.canceled && result.sessions.isEmpty) return;
      final incoming = result.sessions.map((s) => s.id).toSet();
      if (incoming.length != result.sessions.length ||
          result.sessions.any((s) => s.processing != null)) {
        throw const FormatException('Check the imported files and try again.');
      }
      _sessions = [
        ...result.sessions,
        ..._sessions.where((s) => !incoming.contains(s.id)),
      ];
      final ids = {...earlier, ...incoming};
      if (result.canceled || result.errors.isNotEmpty) {
        pendingImport = PendingImport(
          source,
          ids,
          result.errors,
          canceled: result.canceled,
          intent: retry?.intent ?? intent,
        );
        return;
      }
      if (ids.isNotEmpty) await _openImports(ids);
    } finally {
      _acquiringFrom = null;
      _importProgress = null;
    }
  }, reconcileOnFailure: true);

  Future<void> _openImports(Iterable<String> ids) async {
    final available = {
      for (final s in _sessions)
        if (s.processing == null) s.id: s,
    };
    final prepared = [
      for (final id in ids)
        if (available[id] != null) available[id]!,
    ];
    if (prepared.isEmpty || prepared.length != ids.length) {
      throw const FormatException(
        'A project is no longer available. Select the missing file again.',
      );
    }
    pendingImport = null;
    final chosen = prepared.map((s) => s.id).toSet();
    _sessions = [
      ...prepared,
      ..._sessions.where((s) => !chosen.contains(s.id)),
    ];
    batchSelection
      ..clear()
      ..addAll(chosen);
    isBatchMode = prepared.length > 1;
    selected = prepared.first;
    acknowledgedProcessingId = null;
    batchEditorRevision++;
    _normalizeBatchState();
    await _persist();
  }

  Future<void> openPrepared(PendingImport items) =>
      _run(EditorOperation.preferences, (_) async {
        if (items != pendingImport || items.ids.isEmpty) return;
        await _openImports(items.ids);
      }, reconcileOnFailure: true);

  void dismissImport() {
    if (busy) return;
    pendingImport = null;
    _emit();
  }

  void _refreshPending() {
    final pending = pendingImport;
    if (pending == null) return;
    final valid = _sessions
        .where((s) => s.processing == null)
        .map((s) => s.id)
        .toSet();
    if (pending.ids.every(valid.contains)) return;
    pendingImport = PendingImport(
      pending.source,
      pending.ids.where(valid.contains),
      [
        ...pending.errors,
        'A prepared item is no longer available. Select it again.',
      ],
      canceled: pending.canceled,
      intent: pending.intent,
    );
  }
}
