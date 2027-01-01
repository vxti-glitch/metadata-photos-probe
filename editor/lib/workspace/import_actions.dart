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
      final incoming = result.sessions.map((s) => s.id).toSet();
      final ids = {...earlier, ...incoming};
      // Each picker reply can be valid individually but exceed the limit
      // when combined. Never truncate the new pick or auto-start a subset.
      final exceedsLimit = ids.length > maxImportCount;
      PendingImport review({bool canceled = false}) => PendingImport(
        source,
        exceedsLimit ? earlier : ids,
        result.errors,
        canceled: canceled || result.canceled,
        additional: exceedsLimit ? ids.length - earlier.length : 0,
        intent: retry?.intent ?? intent,
      );
      if (!_current(generation)) {
        // Reconcile committed rows before allowing any canceled pick to open.
        if (cancellationRequested && result.sessions.isNotEmpty) {
          pendingImport = review(canceled: true);
        }
        return;
      }
      if (result.canceled && result.sessions.isEmpty) return;
      if (incoming.length != result.sessions.length ||
          result.sessions.any((s) => s.processing != null)) {
        throw const FormatException('Check the imported files and try again.');
      }
      _sessions = [
        ...result.sessions,
        ..._sessions.where((s) => !incoming.contains(s.id)),
      ];
      if (exceedsLimit || result.canceled || result.errors.isNotEmpty) {
        pendingImport = review();
        return;
      }
      if (ids.isNotEmpty) await _openImports(review());
    } finally {
      _acquiringFrom = null;
      _importProgress = null;
    }
  }, reconcileOnFailure: true);

  Future<void> _openImports(PendingImport items) async {
    final ids = items.ids;
    if (ids.length > maxImportCount) {
      throw const FormatException(
        'Choose up to $maxImportCount files at a time.',
      );
    }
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
    final chosen = prepared.map((s) => s.id).toSet();
    // A progress rebuild can construct the editor during the journal write.
    // Commit first so initial preset and name setup never run on a busy import.
    _finishTransfer('Opening your selection…');
    try {
      await _persist(selection: chosen);
    } catch (_) {
      if (!_disposed) pendingImport = items;
      rethrow;
    }
    if (_disposed) return;
    pendingImport = null;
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
  }

  Future<void> openPrepared(PendingImport items) =>
      _run(EditorOperation.preferences, (_) async {
        if (items != pendingImport || items.ids.isEmpty) return;
        await _openImports(items);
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
    // Include the case where the store committed a deletion but its
    // reply was lost. Reconciliation has already loaded the durable rows.
    final deleting = operation == EditorOperation.deleting;
    if (deleting && _sessions.isEmpty) {
      pendingImport = null;
      return;
    }
    if (pending.ids.every(valid.contains)) return;
    final remaining = pending.ids.where(valid.contains);
    if (deleting && remaining.isEmpty) {
      pendingImport = null;
      return;
    }
    pendingImport = PendingImport(
      pending.source,
      remaining,
      [
        ...pending.errors,
        if (!deleting)
          'A prepared item is no longer available. Select it again.',
      ],
      canceled: pending.canceled,
      additional: pending.additional,
      intent: pending.intent,
    );
  }
}
