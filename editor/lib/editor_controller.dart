import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'app_brand.dart';
import 'preferences.dart';
import 'support/diagnostics.dart';
import 'camera_profiles.dart';
import 'camera/library.dart';
import 'metadata_patch.dart';
import 'workspace/recovery.dart';
import 'workspace/delivery.dart';
import 'workspace/history.dart';
import 'workspace/storage.dart';
import 'workspace/places.dart';
import 'workspace/presets.dart';
import 'workspace/documents.dart';
import 'workspace/filenames.dart';
import 'workspace/acquisition.dart';
import 'workspace/observation.dart';
import 'workspace/job_executor.dart';
export 'workspace/recovery.dart' show QueueItem, WorkStage;

import 'media_bridge.dart';
import 'media_models.dart';

part 'workspace/preset_actions.dart';
part 'workspace/delivery_actions.dart';
part 'workspace/activity_actions.dart';
part 'support/support_actions.dart';
part 'workspace/preferences_actions.dart';
part 'workspace/import_actions.dart';
part 'workspace/batch_execution.dart';

enum StartupIssue { open, read, diskFull, timedOut, busy, unavailable }

enum EditorOperation {
  loading,
  importing,
  preparingCopies,
  checkingCopies,
  processing,
  exporting,
  deleting,
  openingBrowser,
  openingWebsite,
  openingEmail,
  preferences,
  presets,
  updatingQueue,
  storage,
  cleaning,
  restoring,
  choosingLocation,
}

// A document picker, a media destination and a receipt check can share a
// platform sheet, but only media writes need to reconcile the save journal.
enum _Transfer {
  openPreset('Choose a preset file…', preset: true),
  savePreset('Choose where to save the preset file…', preset: true),
  sharePreset('Choose how to share the preset file…', preset: true),
  compare('Choose a file to compare…'),
  inspectPhotos('Choose one item in Photos…'),
  inspectFiles('Choose one or two files…'),
  receipt('Updating save history…'),
  files('Choose where to save in Files…'),
  share('Choose how to share…'),
  archive('Choose where to save the ZIP file…'),
  photos('Saving to Photos…');

  const _Transfer(this.label, {this.preset = false});
  final String label;
  final bool preset;
  bool get inspection => this == inspectPhotos || this == inspectFiles;

  static _Transfer? forDestination(Destination where) => switch (where) {
    Destination.files => files,
    Destination.share => share,
    Destination.archive => archive,
    Destination.photos => photos,
    // An automatic save has no picker. Manual requests reject it in _handoff.
    Destination.automatic => null,
  };
}

class EditorController extends ChangeNotifier {
  static const copyReadyNotice = 'Processed copy ready.';
  EditorController(this.bridge);
  final MediaBridge bridge;
  ActivityLog activity = const ActivityLog();
  StorageSnapshot? disk;
  List<SaveReceipt> receipts = const [];
  bool receiptIssue = false;
  int? _deliveryReadGeneration;
  final _uncertainSaves = <(String, Destination)>{};
  List<SavedPreset> presets = [];
  Set<String> disabledWorkflows = {};
  SavedPreset? pendingPreset;
  Workflow? pendingWorkflow;
  int presetRevision = 0;
  void stagePreset({SavedPreset? preset, Workflow? workflow}) {
    if (busy || !ready || (preset == null) == (workflow == null)) return;
    pendingPreset = preset;
    pendingWorkflow = workflow;
    presetRevision++;
    _emit();
  }

  CameraLibrary cameras = const CameraLibrary();
  PlaceBook places = const PlaceBook();
  RandomizationSettings? lastGeneration;
  Object? _unreadableGeneration;
  Future<void> rememberGeneration(RandomizationSettings settings) async {
    if (!_canStoreChoices) return;
    try {
      await _persist(ranges: settings.withoutLocation());
    } catch (failure) {
      if (!_disposed) recordError(readableError(failure));
    }
  }

  final Set<String> batchSelection = {};

  Map<String, String> get selectionLabels {
    final media = {for (final s in _sessions) s.id: s};
    return projectLabels(batchSelection.map((id) => media[id]));
  }

  List<QueueItem> queue = [];

  // A rejected receipt must stay blocked when a job is skipped, another
  // queue starts, or a saved version is reopened. Keep only IDs still
  // present in the local workspace. Never mark the original as rejected.
  final _heldReceipts = <String>{};
  Map<String, List<String>> _receiptHolds() {
    final held = <String, List<String>>{};
    for (final s in _sessions) {
      final ids = [
        if (s.processing != null) s.processing!.id,
        for (final older in s.previous) older.id,
      ].where(_heldReceipts.contains).toList();
      if (ids.isNotEmpty) held[s.id] = ids;
    }
    return held;
  }

  void _restoreHolds(Object? value) {
    final holds = value is Map ? value : const {};
    _heldReceipts.clear();
    for (final s in _sessions) {
      final ids = holds[s.id];
      if (ids is! List) continue;
      if (s.processing != null && ids.contains(s.processing!.id)) {
        _heldReceipts.add(s.processing!.id);
      }
      for (final older in s.previous) {
        if (ids.contains(older.id)) _heldReceipts.add(older.id);
      }
    }
  }

  void _holdUnconfirmedOutputs() {
    final byId = {for (final s in _sessions) s.id: s.processing};
    for (final job in queue) {
      final output = byId[job.sessionId];
      if (output == null ||
          job.stage == WorkStage.completed ||
          job.attempt == 0 && job.stage != WorkStage.review ||
          output.id == job.priorOutputId && output.planId != job.planId) {
        continue;
      }
      _heldReceipts.add(output.id);
    }
  }

  List<Object?> _isolatedPresets = [];
  List<Object?> _isolatedJobs = [];
  int get damagedPresets => _isolatedPresets.length;
  int get damagedJobs => _isolatedJobs.length;
  bool _stateWriteBlocked = false;
  final _reviewedNames = <String, String>{};
  bool _batchRunning = false;
  // Retry and resume can each affect a different subset of the original batch.
  int _attemptTotal = 0, _attempted = 0;
  bool get _multipleJobs => _attemptTotal > 1;
  String? _pauseMessage;
  bool _pauseRequested = false;
  // The run can be a subset of the saved queue. A refresh can invalidate
  // one of these sources, so consult the live rows at each pause boundary.
  Iterable<QueueItem>? _remainingAttempt;
  bool get _hasUnstartedWork =>
      _remainingAttempt?.any((q) => q.canResume || q.canRetry) ?? _multipleJobs;
  bool get canPause =>
      _batchRunning &&
      _multipleJobs &&
      _hasUnstartedWork &&
      !_pauseRequested &&
      !cancellationRequested &&
      !finalizing;
  // The native writer or destination has already replied. The journal may
  // still need a round trip, but a late cancel cannot undo this commit.
  String? _finishing;
  _Transfer? _transfer;
  bool get finalizing => _finishing != null;
  void _finishTransfer(String label) {
    if (_disposed || cancellationRequested || finalizing) return;
    _finishing = label;
    _emit();
  }

  bool get pauseRequested => _pauseRequested;
  String? selectedBrand;
  String? selectedProfileId;
  String? selectedCameraId;
  EditorPreferences preferences = const EditorPreferences();
  bool checkForUpdates = false;
  DateTime? _lastUpdateCheck;
  ({Object id, bool automatic})? _updateRequest;
  PublishedBuild? release;
  String? _dismissedUpdate;
  final List<String> recentFailures = [];
  String? lastErrorCode;
  String? lastErrorMessage;
  DateTime? lastErrorTime;
  String? statePersistenceError;
  String appearance = 'system';
  int _appearanceRevision = 0;
  bool _readAppearance = false;
  bool get awaitingAppearance =>
      starting && !_readAppearance && _appearanceRevision == 0;
  bool _deferredAppearancePersistence = false;
  bool _stateRestored = false;
  Map<String, Object?> _editorState = {};
  int get queueCompleted => queueCompletedCount;
  Future<void> _persistenceTail = Future<void>.value();
  int _persistenceRevision = 0;
  int _pendingPersistenceWrites = 0;
  int _pendingCameraWrites = 0;
  bool _pendingPlaceWrite = false;
  bool _deferredErrorHistoryPersistence = false;

  static const _errorHistoryKeys = [
    'lastErrorCode',
    'lastErrorMessage',
    'lastErrorTime',
    'recentFailures',
  ];

  void _restorePersistedErrorHistory(Map<String, Object?> state) {
    for (final key in _errorHistoryKeys) {
      if (_editorState.containsKey(key)) {
        state[key] = _editorState[key];
      } else {
        state.remove(key);
      }
    }
  }

  // A camera, location or range write can overlap an appearance or history
  // change. Publish these choices only after storage accepts them.
  bool get _canStoreChoices => !_disposed && !busy && ready && _stateRestored;

  Future<void> _persist({
    CameraLibrary? library,
    PlaceBook? book,
    RandomizationSettings? ranges,
    String? visit,
    Iterable<String>? selection,
  }) async {
    if (_stateWriteBlocked) {
      statePersistenceError =
          'Earlier work is protected until recovery finishes.';
      throw const FormatException('Earlier work could not be read.');
    }
    if (_stateRestored) activity = activity.sync(queue, receipts);
    final state = <String, Object?>{
      ..._editorState,
      if (_stateRestored) ...activity.toMap(),
      if (_stateRestored) 'automaticSave': automaticSave,
      if (_stateRestored) 'preferences': preferences.toMap(),
      if (_stateRestored) 'checkForUpdates': checkForUpdates,
      if (_stateRestored && _lastUpdateCheck != null)
        'updateChecked': _lastUpdateCheck!.toUtc().toIso8601String(),
      if (_stateRestored && _dismissedUpdate != null)
        'dismissedUpdate': _dismissedUpdate,

      if (_stateRestored)
        'disabledWorkflows': disabledWorkflows.toList()..sort(),
      if (_stateRestored && _unreadableGeneration != null)
        'unreadableGeneration': _unreadableGeneration,
      'schemaVersion': 1,
      if (_stateRestored) 'rejectedPresets': List.of(_isolatedPresets),
      if (_stateRestored) 'rejectedJobs': List.of(_isolatedJobs),
      if (_stateRestored) 'heldReceipts': _receiptHolds(),
      if (_stateRestored) 'uncertainSaves': _saveHolds(),
      'presets': _stateRestored
          ? presets.map((p) => p.toMap()).toList()
          : _editorState['presets'] ?? [],
      'queue': _stateRestored
          ? queue.map((q) => q.toMap()).toList()
          : _editorState['queue'] ?? [],
      'selection': _stateRestored
          ? (selection ?? batchSelection).toList()
          : _editorState['selection'] ?? [],
      'appearance': appearance,
    };
    if (_stateRestored) {
      if (_lastUpdateCheck == null) state.remove('updateChecked');
      if (_dismissedUpdate == null) state.remove('dismissedUpdate');
    }
    if (_stateRestored && selectedBrand != null) {
      state['selectedBrand'] = selectedBrand;
    } else if (_stateRestored) {
      state.remove('selectedBrand');
    }
    if (_stateRestored && selectedProfileId != null) {
      state['selectedProfileId'] = selectedProfileId;
    } else if (_stateRestored) {
      state.remove('selectedProfileId');
    }
    if (_stateRestored && selectedCameraId != null) {
      state['selectedCameraId'] = selectedCameraId;
    } else if (_stateRestored) {
      state.remove('selectedCameraId');
    }
    if (recentFailures.isEmpty) {
      state.remove('recentFailures');
    } else {
      state['recentFailures'] = List.of(recentFailures);
    }
    if (lastErrorCode != null) {
      state['lastErrorCode'] = lastErrorCode;
    } else {
      state.remove('lastErrorCode');
    }
    if (lastErrorMessage != null) {
      state['lastErrorMessage'] = lastErrorMessage;
    } else {
      state.remove('lastErrorMessage');
    }
    if (lastErrorTime != null) {
      state['lastErrorTime'] = lastErrorTime!.toIso8601String();
    } else {
      state.remove('lastErrorTime');
    }
    // NativeMediaBridge serializes state saves with media operations. History
    // changes made while busy are deferred until the operation releases that
    // gate. Internal queue checkpoints can still persist, but must not sneak
    // the deferred history update into the native channel.
    if (busy && _deferredErrorHistoryPersistence) {
      _restorePersistedErrorHistory(state);
    }
    if (busy && _deferredAppearancePersistence) {
      state['appearance'] = _editorState['appearance'] ?? 'system';
    }
    final revision = ++_persistenceRevision;
    _pendingPersistenceWrites++;
    final changesCameras = library != null || visit != null;
    if (changesCameras) _pendingCameraWrites++;
    if (book != null) _pendingPlaceWrite = true;
    final write = _persistenceTail.then((_) async {
      try {
        // Resolve the three libraries at the head of the queue. An earlier
        // write may have succeeded or rolled back since this was scheduled.
        final nextCameras =
            library ?? (visit == null ? cameras : cameras.visit(visit));
        final nextRanges = ranges ?? lastGeneration;
        if (_stateRestored) {
          state['cameras'] = nextCameras.toMap();
          state['places'] = (book ?? places).toMap();
          if (nextRanges == null) {
            state.remove('generation');
          } else {
            state['generation'] = nextRanges.withoutLocation().toMap();
          }
        }
        await bridge.saveEditorState(state);
        if (book != null) places = book;
        if (changesCameras) cameras = nextCameras;
        if (ranges != null) lastGeneration = ranges;
        _editorState = state;
        if (revision == _persistenceRevision && statePersistenceError != null) {
          statePersistenceError = null;
          if (!_disposed) _emit();
        }
      } finally {
        if (book != null) _pendingPlaceWrite = false;
        if (changesCameras) _pendingCameraWrites--;
        _pendingPersistenceWrites--;
      }
    });
    // Keep later writes runnable after a failed save, while returning the
    // original failure to callers that await this persistence operation.
    _persistenceTail = write.then<void>((_) {}, onError: (Object _) {});
    try {
      await write;
    } catch (failure) {
      if (revision == _persistenceRevision) {
        statePersistenceError = readableError(failure);
      }
      rethrow;
    }
  }

  List<MediaSession> _sessions = const [];
  List<MediaSession> get sessions => List.unmodifiable(_sessions);
  MediaSession? selected;
  MediaCapabilities? capabilities;
  EditorOperation? operation;
  String? error;
  EditorOperation? _lastFailure;
  bool get supportHandoffFailed =>
      error != null && _lastFailure == EditorOperation.openingEmail;
  String? _notice;
  bool _showingBatchTotals = false;
  String? get notice => _notice;
  set notice(String? value) {
    _notice = value;
    _showingBatchTotals = false;
  }

  bool get showingBatchTotals => _showingBatchTotals;
  void _showBatchTotals(String text) {
    _notice = text;
    _showingBatchTotals = true;
  }

  String? acknowledgedProcessingId;
  ImportProgress? _importProgress;
  ImportSource? _acquiringFrom;
  PendingImport? pendingImport;
  double? get progressFraction {
    if (cancellationRequested || finalizing) return null;
    if (_batchRunning && _multipleJobs) return _attempted / _attemptTotal;
    final event = _importProgress;
    if (event == null || event.percent == null) {
      return null;
    }
    return event.percent! / 100;
  }

  bool cancellationRequested = false;
  int _checkingIndex = 0;
  int _checkingTotal = 0;
  bool _disposed = false;
  int _generation = 0;
  bool get busy => operation != null;
  bool get ready => capabilities != null;

  // EditorHome schedules the first load after its first layout. No recovery
  // action is appropriate before the engine has returned a failure. Keep the
  // existing blocked state when a selected project loses its engine.
  bool _startupAttempted = false;
  // The guide groups disk and file-access failures together. Only the native
  // disk_full error establishes a space problem at startup.
  StartupIssue? _startupIssue;
  StartupIssue? get startupIssue => _startupIssue;
  bool get starting =>
      !ready &&
      selected == null &&
      !isBatchMode &&
      (!_startupAttempted || operation == EditorOperation.loading);
  bool get acknowledged =>
      selected?.processing != null &&
      acknowledgedProcessingId == selected!.processing!.id;
  bool needsPlanReview(Processing? processing) =>
      processing != null &&
      (_heldReceipts.contains(processing.id) ||
          processing.planId != null &&
              queue.any(
                (row) => row.planId == processing.planId && !row.finished,
              ));
  bool get canExport {
    final processing = selected?.processing;
    return ready &&
        !busy &&
        processing != null &&
        readyToSave(selected!) &&
        !processing.needsRecheck &&
        !needsPlanReview(processing) &&
        (!processing.integrity.needsAcknowledgment || acknowledged);
  }

  String get progressLabel {
    if (cancellationRequested) {
      return 'Cancel requested · waiting for the current operation to finish';
    }
    if (_finishing != null) return _finishing!;
    return switch (operation) {
      EditorOperation.presets => 'Saving presets…',
      EditorOperation.updatingQueue => 'Updating batch…',
      EditorOperation.preferences => 'Saving preferences…',
      EditorOperation.storage => 'Checking storage…',
      EditorOperation.cleaning => 'Clearing temporary files…',
      EditorOperation.choosingLocation => 'Choose a location…',
      EditorOperation.restoring => 'Checking the earlier copy…',
      EditorOperation.loading => 'Opening your projects…',
      EditorOperation.importing =>
        _importProgress?.label ??
            _transfer?.label ??
            switch (_acquiringFrom) {
              ImportSource.original => 'Choose originals in Photos…',
              ImportSource.edited => 'Choose full-size edits in Photos…',
              ImportSource.files => 'Choose files…',
              null => 'Importing and inspecting the original…',
            },
      EditorOperation.preparingCopies => 'Preparing names for your copies…',
      EditorOperation.checkingCopies =>
        _checkingIndex == 0
            ? 'Checking your selection…'
            : 'Checking copy $_checkingIndex of $_checkingTotal…',
      EditorOperation.processing when _pauseRequested =>
        'Pausing after this file…',
      EditorOperation.processing when _multipleJobs =>
        _attempted == _attemptTotal
            ? 'Finishing batch…'
            : 'Processing file ${_attempted + 1} of $_attemptTotal…',
      EditorOperation.processing =>
        'Writing metadata and checking media integrity…',
      EditorOperation.exporting => _transfer?.label ?? 'Preparing export…',
      EditorOperation.deleting => 'Removing app-owned copies…',
      EditorOperation.openingBrowser => 'Opening iCloud Photos…',
      EditorOperation.openingWebsite => 'Opening the Zlarp website…',
      EditorOperation.openingEmail => 'Opening your email app…',
      null => starting ? 'Opening your projects…' : '',
    };
  }

  void _emit() {
    if (!_disposed) notifyListeners();
  }

  void dismissMessage() {
    error = null;
    notice = null;
    _emit();
  }

  static String classifyErrorCode(String message) {
    final text = message.toLowerCase();
    if (text.contains('err_name_in_use') ||
        text.contains('filename is taken')) {
      return 'ERR_NAME_IN_USE';
    }
    if (RegExp(r'\bdates?\b').hasMatch(text) ||
        text.contains('datetimeoriginal') ||
        text.contains('iso 8601') ||
        text.contains('timestamp') ||
        text.contains('time zone') ||
        text.contains('offsettime') ||
        text.contains('err_date_fmt')) {
      return 'ERR_DATE_FMT';
    }
    if (movieLocationHelp(message) != null) return 'ERR_UNSUPPORTED_MEDIA';
    if (text.contains('latitude') ||
        text.contains('longitude') ||
        text.contains('altitude') ||
        text.contains('direction') ||
        text.contains('coordinate') ||
        text.contains('err_gps_bounds')) {
      return 'ERR_GPS_BOUNDS';
    }
    if (text.contains('integrity') ||
        text.contains('retained embedded metadata') ||
        text.contains('verification failed') ||
        text.contains('preservation checks') ||
        text.contains('err_media_integrity')) {
      return 'ERR_MEDIA_INTEGRITY';
    }
    if (text.contains('cannot be changed and removed together') ||
        text.contains('conflict') ||
        text.contains('ascii') ||
        text.contains('non-ascii') ||
        text.contains('err_field_conflict')) {
      return 'ERR_FIELD_CONFLICT';
    }
    if (text.contains('unprocessed') ||
        text.contains('no processed copies') ||
        RegExp(r'\bready\b').hasMatch(text) ||
        text.contains('select and process') ||
        text.contains('err_export_unready')) {
      return 'ERR_EXPORT_UNREADY';
    }
    if (text.contains('photos access') ||
        text.contains('photos permission') ||
        text.contains('permission') ||
        text.contains('err_photos_access')) {
      return 'ERR_PHOTOS_ACCESS';
    }
    if (text.contains('storage') ||
        RegExp(r'\bspace\b').hasMatch(text) ||
        text.contains('quota') ||
        text.contains('disk') ||
        text.contains('err_storage_full')) {
      return 'ERR_STORAGE_FULL';
    }
    if (text.contains('unsupported') ||
        text.contains('malformed') ||
        text.contains('codec') ||
        text.contains('format') ||
        text.contains('err_unsupported_media')) {
      return 'ERR_UNSUPPORTED_MEDIA';
    }
    return 'ERR_PROCESSING';
  }

  static String classifyFailureCode(Object failure, String message) {
    if (failure is PlatformException) {
      return switch (failure.code) {
        'permission' || 'photo_add_access' => 'ERR_PHOTOS_ACCESS',
        'handoff' ||
        'save_uncertain' ||
        'photo_save' ||
        'zip_limit' => 'ERR_EXPORT_UNREADY',
        'name_in_use' => 'ERR_NAME_IN_USE',
        'storage' || 'cleanup_pending' || 'disk_full' => 'ERR_STORAGE_FULL',
        'workspace_open' => 'ERR_WORKSPACE_OPEN',
        'workspace_read' => 'ERR_WORKSPACE_READ',
        'unsupported' || 'inspection' || 'malformed' => 'ERR_UNSUPPORTED_MEDIA',
        'readback' || 'integrity' => 'ERR_MEDIA_INTEGRITY',
        'not_found' ||
        'source_changed' ||
        'processing' ||
        'invalid_argument' ||
        'busy' ||
        'canceled' => 'ERR_PROCESSING',
        _ => classifyErrorCode(message),
      };
    }
    return classifyErrorCode(message);
  }

  void _rememberIssue(String code, String? message) {
    lastErrorCode = code;
    _noteFailure(code);
    lastErrorMessage = message;
    lastErrorTime = DateTime.now();
  }

  void recordError(String message, {String? code}) {
    _rememberIssue(code ?? classifyErrorCode(message), message);
    _scheduleErrorHistoryPersistence();
    _emit();
  }

  void clearLastError() {
    recentFailures.clear();
    lastErrorCode = null;
    lastErrorMessage = null;
    lastErrorTime = null;
    _scheduleErrorHistoryPersistence();
    _emit();
  }

  void _scheduleErrorHistoryPersistence() {
    if (busy) {
      _deferredErrorHistoryPersistence = true;
      return;
    }
    unawaited(
      _persist().catchError((_) {
        if (!_disposed) _emit();
      }),
    );
  }

  void _flushDeferredErrorHistoryPersistence() {
    if (!_deferredErrorHistoryPersistence || busy || _disposed) return;
    _deferredErrorHistoryPersistence = false;
    // An unreadable workspace deliberately blocks writes. Reporting this as
    // a second failed save obscures the original startup failure.
    if (_stateWriteBlocked) return;
    unawaited(
      _persist().catchError((_) {
        if (!_disposed) _emit();
      }),
    );
  }

  Future<void> setAppearance(String value) async {
    if (_disposed || !const ['system', 'light', 'dark'].contains(value)) return;
    appearance = value;
    _appearanceRevision++;
    _emit();
    if (busy) {
      _deferredAppearancePersistence = true;
      return;
    }
    try {
      await _persist();
    } catch (_) {
      // Keep the chosen appearance usable and expose the existing storage
      // warning when the preference cannot be remembered.
      if (!_disposed) _emit();
    }
  }

  void _flushDeferredAppearancePersistence() {
    if (!_deferredAppearancePersistence || busy || _disposed) return;
    _deferredAppearancePersistence = false;
    unawaited(
      _persist().catchError((_) {
        if (!_disposed) _emit();
      }),
    );
  }

  bool isBatchMode = false;
  int batchEditorRevision = 0;

  /// Explicit recovery opens the queue's results instead of reusing a draft.
  void resumeStoredBatch() {
    if (busy || !ready) return;
    final validIds = sessions.map((session) => session.id).toSet();
    final queuedIds = queue
        .map((item) => item.sessionId)
        .where(validIds.contains)
        .toSet();
    if (queuedIds.isEmpty) return;
    batchSelection
      ..clear()
      ..addAll(queuedIds);
    batchEditorRevision++;
    startBatchEditing();
  }

  void select(MediaSession? session) {
    if (busy || !ready) return;
    isBatchMode = false;
    pendingPreset = null;
    pendingWorkflow = null;
    selected = session;
    acknowledgedProcessingId = null;
    error = null;
    notice = null;
    _emit();
  }

  void _normalizeBatchState() {
    final byId = {for (final s in _sessions) s.id: s};
    final validIds = byId.keys.toSet();
    _refreshPending();
    batchSelection.removeWhere((id) => !validIds.contains(id));
    if (operation == EditorOperation.deleting) {
      queue.removeWhere(
        (item) =>
            !validIds.contains(item.sessionId) &&
            item.stage != WorkStage.missing,
      );
    } else {
      for (final item in queue) {
        final source = byId[item.sessionId];
        if (source == null ||
            item.sourceDigest != null &&
                item.sourceDigest != source.sourceDigest) {
          // A refresh can replace a session before its turn or just as
          // a write fails. Use the same identity rule as cold recovery.
          item.restore(null);
        }
      }
    }

    if (selected != null && !validIds.contains(selected!.id)) {
      selected = null;
    }
    if (batchSelection.isEmpty) {
      isBatchMode = false;
      _reconcileCompletedQueueRows();
      return;
    }
    if (isBatchMode &&
        (selected == null || !batchSelection.contains(selected!.id))) {
      selected = sessions
          .where((session) => batchSelection.contains(session.id))
          .firstOrNull;
      if (selected == null) isBatchMode = false;
    }
    _reconcileCompletedQueueRows();
  }

  void startBatchEditing() {
    if (busy || !ready) return;
    _normalizeBatchState();
    if (batchSelection.isEmpty) return;
    isBatchMode = true;
    selected = sessions
        .where((session) => batchSelection.contains(session.id))
        .firstOrNull;
    if (selected == null) {
      isBatchMode = false;
      return;
    }
    acknowledgedProcessingId = null;
    error = null;
    notice = null;
    _emit();
  }

  void exitBatchEditing() {
    if (busy || !ready) return;
    isBatchMode = false;
    pendingPreset = null;
    pendingWorkflow = null;
    selected = null;
    acknowledgedProcessingId = null;
    _emit();
  }

  void acknowledge(bool value) {
    if (busy) return;
    acknowledgedProcessingId = value ? selected?.processing?.id : null;
    _emit();
  }

  void _upsert(MediaSession session) {
    _sessions = [session, ..._sessions.where((item) => item.id != session.id)];
    if (session.processing != null) _reviewedNames.remove(session.id);
    selected = session;
    _normalizeBatchState();
  }

  bool _reconcileCompletedQueueRows() {
    var changed = false;
    final byId = {for (final s in _sessions) s.id: s};
    for (final item in queue.where((row) => row.status == 'completed')) {
      final session = byId[item.sessionId];
      final output = session?.processing;
      if (session == null || output == null || !item.matches(session)) {
        if (output != null) _heldReceipts.add(output.id);
        item.stage = item.planId == null
            ? WorkStage.interrupted
            : WorkStage.review;
        item.message = 'Check the previous copy before starting a new edit.';
        changed = true;
      }
    }
    return changed;
  }

  Future<void> _run(
    EditorOperation next,
    Future<void> Function(int generation) action, {
    bool needsReady = true,
    bool reconcileOnFailure = false,
    _Transfer? transfer,
    MediaSession? legacyEdit,
    ({String session, String output})? switchRequest,
  }) async {
    if (busy || _disposed || (needsReady && !ready)) return;
    final generation = ++_generation;
    final selectedId = selected?.id;
    if (next == EditorOperation.loading) _startupAttempted = true;
    final preset = transfer?.preset ?? false;
    final mediaExport = next == EditorOperation.exporting && !preset;
    operation = next;
    _transfer = transfer;
    _finishing = null;
    _lastFailure = null;
    error = null;
    notice = null;
    cancellationRequested = false;
    _emit();
    try {
      // Complete idle state writes before entering the native bridge. Its
      // state-save and media-operation methods share a serialized channel.
      if (_pendingPersistenceWrites > 0) await _persistenceTail;
      if (!_current(generation)) return;
      await action(generation);
    } catch (failure) {
      if (!_disposed && generation == _generation) {
        error = readableError(failure);
        _lastFailure = next;
        if (next == EditorOperation.loading && !ready) {
          _startupIssue = switch (failure) {
            PlatformException(code: 'workspace_open') => StartupIssue.open,
            PlatformException(code: 'workspace_read') => StartupIssue.read,
            PlatformException(code: 'disk_full') => StartupIssue.diskFull,
            PlatformException(code: 'read_timeout') => StartupIssue.timedOut,
            PlatformException(code: 'busy') => StartupIssue.busy,
            _ => StartupIssue.unavailable,
          };
        }
        recordError(error!, code: classifyFailureCode(failure, error!));
        if (reconcileOnFailure) {
          acknowledgedProcessingId = null;
          try {
            final recovered = await _refreshSessions(switchRequest);
            if (_current(generation)) {
              _sessions = recovered;
              if (legacyEdit != null) {
                for (final entry in recovered) {
                  final output = entry.processing;
                  if (output != null &&
                      entry.id == legacyEdit.id &&
                      output.id != legacyEdit.processing?.id) {
                    _heldReceipts.add(output.id);
                  }
                }
              }
              final matches = recovered.where((item) => item.id == selectedId);
              selected = matches.isEmpty ? null : matches.first;
              _normalizeBatchState();
            }
          } catch (_) {
            if (_current(generation)) {
              // Keep the original operation error visible; stale rows must not remain exportable.
              capabilities = null;
              notice = 'Local history could not be refreshed. Retry startup before editing or exporting again.';
            }
          }
        }
      }
    } finally {
      if (!_disposed) {
        if (generation != _generation &&
            next == EditorOperation.choosingLocation) {
          notice = 'Location selection canceled.';
        } else if (generation != _generation && transfer?.inspection == true) {
          // Read-only inspection creates no project to reconcile.
          notice = 'Inspection canceled.';
        } else if (generation != _generation && preset) {
          // A canceled preset cannot commit media, replace a project or
          // invalidate an acknowledgment. Don't reload the project store.
          notice = next == EditorOperation.importing ? 'Import canceled.' : 'You asked to cancel. Check the destination before trying again.';
        } else if (generation != _generation && ready) {
          try {
            final recovered = await _refreshSessions(switchRequest);
            if (!_disposed) {
              _sessions = recovered;
              final selectedId = selected?.id;
              final matches = recovered.where((item) => item.id == selectedId);
              selected = matches.isEmpty ? null : matches.first;
              _normalizeBatchState();
              acknowledgedProcessingId = null;
              if (next == EditorOperation.processing && bridge is JobExecutor) {
                // Cancellation can race a native commit. Require an explicit
                // recheck instead of sending a second write or certifying it.
                final byId = {for (final s in recovered) s.id: s};
                var changed = false;
                for (final row in queue.where(
                  (q) => q.stage == WorkStage.interrupted,
                )) {
                  final result = byId[row.sessionId];
                  if (row.planId != null &&
                      result?.processing?.planId == row.planId) {
                    row.stage = WorkStage.review;
                    row.message = 'Check the saved copy before starting over.';
                    changed = true;
                  }
                }
                _holdUnconfirmedOutputs();
                if (changed || _heldReceipts.isNotEmpty) {
                  try {
                    await _persist();
                  } catch (_) {
                    // The existing interrupted record still requires a recheck.
                    // _persist surfaces the storage error.
                  }
                }
              }
              notice = transfer == _Transfer.compare
                  ? 'Comparison canceled.'
                  : next == EditorOperation.importing
                  ? (pendingImport == null
                        ? 'Import canceled. Your originals are unchanged.'
                        : null)
                  : next == EditorOperation.exporting
                  ? 'You asked to cancel. Check the destination before trying again.'
                  : 'Operation finished after cancellation was requested. Review any recovered copy before exporting.';
            }
          } catch (failure) {
            if (!_disposed) {
              // Native work may have committed after cancellation. Without a
              // fresh history snapshot, the cached session can point at an
              // output token that no longer matches native state. Disable all
              // editing/export actions until startup reconciles the journal.
              capabilities = null;
              error = readableError(failure);
              recordError(error!, code: classifyFailureCode(failure, error!));
              notice = 'Local history could not be refreshed after cancellation. Retry startup before editing or exporting.';
            }
          }
        }
        if (ready && _current(generation)) {
          if (mediaExport) {
            _finishTransfer('Checking save history…');
          } else if (next == EditorOperation.processing) {
            _finishTransfer('Finishing your copy…');
          }
        }
        if (ready &&
            (mediaExport ||
                next == EditorOperation.processing ||
                next == EditorOperation.deleting)) {
          if (_deliveryReadGeneration != generation) {
            await _readDeliveries();
          }
          if (!_disposed &&
              ready &&
              mediaExport &&
              (activity.entries.isNotEmpty ||
                  _uncertainSaves.isNotEmpty ||
                  _hasStoredSaveHolds)) {
            try {
              await _persist();
            } catch (_) {
              // The destination and local activity are separate commits.
              final outcome = notice ?? 'Check the destination.';
              notice = '$outcome Activity could not be saved.';
            }
          } else if (!_disposed) {
            activity = activity.sync(queue, receipts);
          }
        }
        if (!_disposed) {
          operation = null;
          _transfer = null;
          _finishing = null;
          cancellationRequested = false;
          _emit();
          _flushDeferredErrorHistoryPersistence();
          _flushDeferredAppearancePersistence();
          if (next == EditorOperation.loading && ready && checkForUpdates) {
            unawaited(findUpdates(automatic: true));
          }
        }
      }
    }
  }

  bool _current(int generation) => !_disposed && generation == _generation;

  void _validateReservations(Iterable<String> ids, Map<String, String> names) {
    final kinds = {for (final s in _sessions) s.id: s.inspection.kind};
    final unique = <String>{};
    if (names.length != ids.length ||
        ids.any((id) {
          final kind = kinds[id], name = names[id];
          return kind == null ||
              name == null ||
              !validReservation(name, kind) ||
              !unique.add(name.toUpperCase());
        })) {
      throw const FormatException('Invalid output name reservation.');
    }
  }

  Future<Map<String, String>> reserveOutputNames(
    List<String> sessionIds, {
    bool background = false,
    Map<String, String>? stems,
  }) async {
    final previousNotice = notice;
    final showingTotals = showingBatchTotals;
    var names = <String, String>{};
    await _run(EditorOperation.preparingCopies, (generation) async {
      if (sessionIds.isEmpty ||
          sessionIds.length > 100 ||
          sessionIds.toSet().length != sessionIds.length ||
          sessionIds.any((id) => !_sessions.any((s) => s.id == id))) {
        throw const FormatException(
          'Select existing files to prepare their copies.',
        );
      }
      if (stems != null &&
          (bridge is! NamedCopies ||
              stems.length != sessionIds.length ||
              !sessionIds.every(stems.containsKey) ||
              queue.any(
                (q) => !q.finished && stems.containsKey(q.sessionId),
              ))) {
        throw const FormatException(
          'Finish the current batch before renaming copies.',
        );
      }
      final reserved = stems == null
          ? await bridge.reserveOutputNames(List.of(sessionIds))
          : await (bridge as NamedCopies).reserveFilenames(stems);
      _validateReservations(sessionIds, reserved);
      if (_current(generation)) {
        names = reserved;
        _reviewedNames.addAll(names);
        if (background && notice == null) {
          notice = previousNotice;
          _showingBatchTotals = showingTotals;
        }
      }
    });
    return names;
  }

  Future<void> initialize() => _run(EditorOperation.loading, (
    generation,
  ) async {
    // A retry may be reloading an entirely different journal. Do not let a
    // failed recovery write the previous session's values into this one.
    capabilities = null;
    _startupIssue = null;
    _updateRequest = null;
    release = null;
    _stateRestored = false;
    _stateWriteBlocked = true;
    final appearanceRevision = _appearanceRevision;
    var state = await bridge.loadEditorState();
    if (!_current(generation)) return;
    if (state.isNotEmpty && state['schemaVersion'] != 1) {
      throw const FormatException('Incompatible editor state.');
    }
    _editorState = state;
    _stateWriteBlocked = false;
    _readAppearance = true;
    if (appearanceRevision == _appearanceRevision) {
      final storedAppearance = state['appearance'];
      appearance = const ['system', 'light', 'dark'].contains(storedAppearance)
          ? storedAppearance as String
          : 'system';
      _emit();
    }
    final engine = await bridge.capabilities();
    final sessions = await bridge.listSessions();
    if (!_current(generation)) return;
    // Read the complete journal after startup as before. An idle history write
    // may have finished while the engine was recovering; the early read is
    // only needed to make the stored appearance available during that wait.
    _stateWriteBlocked = true;
    state = await bridge.loadEditorState();
    if (!_current(generation)) return;
    if (state.isNotEmpty && state['schemaVersion'] != 1) {
      throw const FormatException('Incompatible editor state.');
    }
    _editorState = state;
    _stateWriteBlocked = false;
    String? savedString(String key) {
      final value = state[key];
      return value is String ? value : null;
    }

    selectedBrand = savedString('selectedBrand');
    selectedProfileId = savedString('selectedProfileId');
    selectedCameraId = savedString('selectedCameraId');
    final recent = state['recentFailures'];
    recentFailures.clear();
    if (recent is List) {
      recentFailures.addAll(
        recent.whereType<String>().where(supportCodes.containsKey).take(5),
      );
    }
    checkForUpdates = state['checkForUpdates'] == true;
    _lastUpdateCheck = DateTime.tryParse(
      state['updateChecked']?.toString() ?? '',
    );
    _dismissedUpdate = state['dismissedUpdate'] is String
        ? state['dismissedUpdate'] as String
        : null;
    lastErrorCode = savedString('lastErrorCode');
    if (lastErrorCode != null && recentFailures.isEmpty) {
      _noteFailure(lastErrorCode!);
    }
    lastErrorMessage = savedString('lastErrorMessage');
    lastErrorTime = DateTime.tryParse(savedString('lastErrorTime') ?? '');
    final restored = RestoredWorkspace.read(state, sessions);
    presets = restored.presets;
    final disabled = state['disabledWorkflows'];
    disabledWorkflows = disabled is List
        ? disabled
              .whereType<String>()
              .where((k) => Workflow.values.any((e) => e.name == k))
              .toSet()
        : {};
    places = PlaceBook.read(state['places']);
    queue = restored.jobs;
    activity = ActivityLog.restore(state);
    _isolatedPresets = restored.rejectedPresets;
    _isolatedJobs = restored.rejectedJobs;
    automaticSave = state['automaticSave'] != false;
    preferences = EditorPreferences.from(state['preferences']);
    if (defaultPreset == null) {
      preferences = preferences.changing('preset', null);
    }
    cameras = CameraLibrary.restore(state['cameras']);
    _unreadableGeneration = state['unreadableGeneration'];
    lastGeneration = null;
    if (state['generation'] != null) {
      try {
        lastGeneration = RandomizationSettings.decode(state['generation'])
            .withoutLocation();
      } on FormatException {
        _unreadableGeneration = state['generation'];
      }
    }
    final isolated = state['isolatedNativeRecords'];
    isolatedSessions = isolated is int && isolated > 0 ? isolated : 0;
    if (restored.isolated > 0 ||
        isolatedSessions > 0 ||
        cameras.isolated.isNotEmpty) {
      notice = 'Some saved items need attention. Other edits are available.';
    }
    _reviewedNames.clear();
    for (final row in queue) {
      if (row.reservedName != null && !row.finished) {
        _reviewedNames[row.sessionId] = row.reservedName!;
      }
    }
    batchSelection.clear();
    final storedSelection = state['selection'];
    if (storedSelection is List) {
      batchSelection.addAll(
        storedSelection.whereType<String>().where(
          (id) => sessions.any((s) => s.id == id),
        ),
      );
    }
    _sessions = sessions;
    _restoreHolds(state['heldReceipts']);
    _restoreSaveHolds(state['uncertainSaves']);
    _holdUnconfirmedOutputs();
    selected = null;
    isBatchMode = false;
    _normalizeBatchState();
    await _verifyRecoveredRows(generation);
    await _readDeliveries(explicit: true);
    if (!_current(generation)) return;
    _stateRestored = true;
    statePersistenceError = null;
    capabilities = engine;
    activity = activity.sync(queue, receipts);
  }, needsReady: false);

  Future<void> importMedia({required bool photos}) =>
      _run(EditorOperation.importing, (generation) async {
        final session = await bridge.importMedia(photos: photos);
        if (!_current(generation)) return;
        if (session != null) {
          validateImportedSessions([
            session,
          ], existing: _sessions.map((s) => s.id));
          _upsert(session);
          acknowledgedProcessingId = null;
        }
      });

  void toggleBatch(MediaSession session, bool selected) {
    if (busy) return;
    if (selected) {
      batchSelection.add(session.id);
    } else {
      batchSelection.remove(session.id);
    }
    _emit();
  }

  Future<void> importBatch({required bool photos}) =>
      importSelection(photos ? ImportSource.original : ImportSource.files);
  Future<void> savePreset(
    String name,
    MetadataPatch patch, {
    ProfileRecipe? recipe,
    String folder = '',
  }) => _run(EditorOperation.presets, (_) async {
    final item = SavedPreset.decode(
      SavedPreset(
        newPlanId(),
        name.trim(),
        patch,
        recipe: recipe,
        folder: folder.trim(),
      ).toMap(),
    );
    await _commitPresets(PresetBundle.append(presets, [item]), 'Preset saved.');
  });

  Future<void> deletePreset(SavedPreset preset) =>
      _run(EditorOperation.presets, (_) async {
        await _commitPresets(
          presets.where((p) => p.id != preset.id).toList(),
          'Preset deleted.',
        );
      });

  Future<void> importPreset() =>
      _run(EditorOperation.importing, (generation) async {
        final raw = await bridge.importPreset();
        if (raw == null || !_current(generation)) return;
        // Once accepted, finish the same atomic save as other library writes.
        operation = EditorOperation.presets;
        _emit();
        await _commitPresets(
          PresetBundle.append(presets, [PresetBundle.entry(raw)]),
          'Preset imported.',
        );
      }, transfer: _Transfer.openPreset);

  Future<void> exportPreset(SavedPreset preset) =>
      _run(EditorOperation.exporting, (_) async {
        final exported = await bridge.exportPreset(preset.toMap());
        if (exported) notice = 'Preset exported.';
      }, transfer: _Transfer.savePreset);

  Future<void> verifyOriginal() =>
      _run(EditorOperation.importing, (generation) async {
        final source = selected;
        final output = source?.processing;
        if (source == null || output == null) return;
        final result = await bridge.verifyOriginal(source.id, output.id);
        if (!_current(generation)) return;
        if (result == null) {
          notice = 'Comparison canceled.';
          return;
        }
        notice = validateComparison(result, output: output)
            ? 'The selected original exactly matches the processed file, byte for byte.'
            : 'The selected file differs from the processed file. Download the unmodified original for comparison.';
      }, transfer: _Transfer.compare);
  void _validateProcessed(
    MediaSession source,
    MetadataPatch patch,
    MediaSession result,
  ) {
    if (result.id != source.id ||
        result.sourceDigest != source.sourceDigest ||
        result.inspection.kind != source.inspection.kind ||
        result.processing == null ||
        result.processing!.inspection.kind != source.inspection.kind ||
        result.processing!.needsRecheck ||
        result.processing!.metadataPatch == null ||
        !result.processing!.metadataPatch!.equivalent(patch)) {
      throw const FormatException(
        'Processed edit plan differs from the request.',
      );
    }
    // Exact typed readback and payload verification occur independently in Swift.
    // Dart must not approximate rational/date values from formatted inspection strings.
  }

  Future<void> processMetadata(MetadataPatch patch, {String? presetId}) async {
    final source = selected;
    if (source == null || busy || !ready) return;
    final invalid = patch.validate(image: source.inspection.kind.isImage);
    if (invalid != null) {
      error = invalid;
      recordError(error!);
      return;
    }
    final supported = capabilities!.fieldsFor(source.inspection.kind);
    if (patch.values.keys.any((k) => !supported.contains(k)) ||
        patch.removals.any((k) => !supported.contains(k))) {
      error = 'Some selected fields are unsupported for this format. Remove those changes first.';
      recordError(error!);
      return;
    }
    acknowledgedProcessingId = null;
    if (bridge is JobExecutor) {
      final previous = queue;
      final operationId = _generation + 1;
      notice = null;
      await processBatch({source.id: patch}, presetId: presetId);
      // Admission and persistence errors leave the last completed queue in
      // place. A canceled call may also recover a different receipt.
      if (!_current(operationId) ||
          identical(queue, previous) ||
          error != null ||
          !ready) {
        return;
      }
      final row = queue.where((e) => e.sessionId == source.id).firstOrNull;
      final current = selected;
      if (row != null &&
          row.stage == WorkStage.completed &&
          current != null &&
          row.matches(current) &&
          row.processingId != source.processing?.id &&
          row.patch.equivalent(patch)) {
        notice = copyReadyNotice;
      } else if (row != null && row.message != null) {
        notice = null;
        error ??= row.message;
      }
      _emit();
      return;
    }
    _upsert(source.withoutOutput());
    await _run(
      EditorOperation.processing,
      (generation) async {
        final result = await bridge.processMetadata(source.id, patch);
        if (!_current(generation)) return;
        _validateProcessed(source, patch, result);
        _upsert(result);
        notice = result.processing!.integrity.hasMismatch
            ? 'A preservation check failed. Export is blocked.'
            : copyReadyNotice;
      },
      reconcileOnFailure: true,
      legacyEdit: source,
    );
  }

  bool automaticSave = true;
  int isolatedSessions = 0;

  Future<void> setAutomaticSave(bool enabled) =>
      _run(EditorOperation.preparingCopies, (_) async {
        final prior = automaticSave;
        automaticSave = enabled;
        try {
          await _persist();
        } catch (_) {
          automaticSave = prior;
          rethrow;
        }
      });

  Future<void> reconnectFile(String id, {required bool photos}) async {
    final executor = bridge;
    final index = queue.indexWhere(
      (row) => row.sessionId == id && row.stage == WorkStage.missing,
    );
    if (index < 0 || executor is! JobExecutor) return;
    final missing = queue[index];
    final digest = missing.sourceDigest;
    if (!missing.canReconnect || digest == null) {
      error = 'Check existing copies first. Start a new edit with your original file.';
      recordError(error!);
      return;
    }
    await _run(EditorOperation.importing, (generation) async {
      final matched = await (executor as JobExecutor).reconnectOriginal(
        sessionId: id,
        sourceDigest: digest,
        photos: photos,
        expectedName: missing.reservedName!,
      );
      if (!_current(generation) || matched == null) return;
      if (matched.sourceDigest != digest ||
          !validReservation(missing.reservedName!, matched.inspection.kind) ||
          queue.any(
            (q) => q.sessionId.toLowerCase() == matched.id.toLowerCase(),
          ) ||
          matched.processing != null ||
          matched.previous.isNotEmpty) {
        throw const FormatException(
          'That file does not match the missing original.',
        );
      }
      _rememberInPlace(matched);
      final priorActivity = activity;
      final priorSelection = Set.of(batchSelection);
      final priorNames = Map.of(_reviewedNames);
      queue[index] = QueueItem(
        matched.id,
        missing.patch,
        planId: newPlanId(),
        reservedName: missing.reservedName,
        sourceDigest: digest,
        automaticSave: missing.automaticSave,
        catalogRevision: missing.catalogRevision,
      );
      _reviewedNames.remove(id);
      _reviewedNames[matched.id] = missing.reservedName!;
      // Recovery can run on top of an unrelated draft via History. A new
      // member would change its Widget key, unmounting the entire form.
      if (batchSelection.remove(id) || selected == null) {
        batchSelection.add(matched.id);
      }
      try {
        activity = activity.sync(queue, receipts, replacedSession: id);
        await _persist();
      } catch (_) {
        queue[index] = missing;
        activity = priorActivity;
        batchSelection
          ..clear()
          ..addAll(priorSelection);
        _reviewedNames
          ..clear()
          ..addAll(priorNames);
        rethrow;
      }
      notice = 'Original matched. Resume when ready.';
    });
  }

  bool get hasWorkToResume => queue.any((q) => !q.finished);
  int get queueTotal => queue.length;
  int get queueCompletedCount =>
      queue.where((q) => q.stage == WorkStage.completed).length;
  int get queueFailedCount => queue.where((q) => q.canRetry).length;
  int get queueRunningCount =>
      queue.where((q) => q.stage == WorkStage.running).length;
  int get queueWaitingCount => queue.where((q) => q.canResume).length;
  int get queueAttentionCount => queue.where((q) => q.needsHelp).length;

  /// Finish the current write and leave the remaining reviewed plans on disk.
  /// A temporary interruption (such as Control Center) does not trigger this.
  void pauseForResources({bool memoryPressure = false}) {
    if (!_multipleJobs || !_batchRunning || cancellationRequested) return;
    // iOS can send a memory warning just before the background transition.
    // Preserve explicit pauses and describe the transition the person saw.
    if (_pauseRequested && (_pauseMessage == null || memoryPressure)) return;
    _pauseMessage = memoryPressure
        ? 'Batch paused to free memory.'
        : 'Batch paused in the background.';
    pauseAfterCurrent();
  }

  void pauseAfterCurrent() {
    if (!canPause) return;
    _pauseRequested = true;
    _emit();
  }

  void _rememberInPlace(MediaSession result) {
    // Recents follow processing order. The workspace keeps its frozen order.
    _sessions = [result, ..._sessions.where((s) => s.id != result.id)];
    if (selected?.id == result.id) selected = result;
    if (result.processing != null) _reviewedNames.remove(result.id);
  }

  Future<void> _verifyRecoveredRows(int generation) async {
    final executor = bridge;
    if (executor is! JobExecutor) return;
    final byId = {for (final s in _sessions) s.id: s};
    for (final row in queue) {
      if (!_current(generation)) return;
      if (row.stage != WorkStage.completed) continue;
      final source = byId[row.sessionId];
      if (source?.processing == null || !row.matches(source!)) continue;
      // Never open an entire library at startup. A recovered mid-write
      // commit still gets immediate readback before being marked complete.
      if (source.processing!.needsRecheck && !row.recoveredCommit) {
        row.message = 'Check before saving.';
        continue;
      }
      try {
        final result = await (executor as JobExecutor).verifyReceipt(
          source.id,
          source.processing!.id,
        );
        if (!_current(generation)) return;
        if (!row.matches(result) || !sameVerifiedCopy(source, result)) {
          throw const FormatException('The previous copy did not match.');
        }
        _rememberInPlace(result);
        _heldReceipts.remove(result.processing!.id);
        row.complete(result.processing!);
      } catch (_) {
        if (!_current(generation)) return;
        _heldReceipts.add(source.processing!.id);
        row.stage = WorkStage.review;
        row.message = 'This copy needs another check before saving.';
      }
    }
  }

  Future<void> useExistingCopy(String id) async {
    final row = queue
        .where((q) => q.sessionId == id && q.stage == WorkStage.review)
        .firstOrNull;
    final source = _sessions.where((s) => s.id == id).firstOrNull;
    if (row == null || source == null || !row.matches(source)) return;
    await _run(EditorOperation.preparingCopies, (generation) async {
      final service = bridge;
      final result = service is JobExecutor
          ? await (service as JobExecutor).verifyReceipt(
              id,
              source.processing!.id,
            )
          : source;
      if (!_current(generation)) return;
      if (!row.matches(result) || !sameVerifiedCopy(source, result)) {
        throw const FormatException('The saved copy did not match.');
      }
      final output = result.processing!;
      final previous = (row.processingId, row.reservedName, row.message);
      final previousActivity = activity;
      row.complete(output);
      _heldReceipts.remove(output.id);
      try {
        await _persist();
      } catch (_) {
        row.stage = WorkStage.review;
        row.processingId = previous.$1;
        row.reservedName = previous.$2;
        row.message = previous.$3;
        _heldReceipts.add(output.id);
        activity = previousActivity;
        rethrow;
      }
      _rememberInPlace(result);
    });
  }

  Future<void> skipJob(String id) async {
    final row = queue
        .where((q) => q.sessionId == id && !q.finished)
        .firstOrNull;
    if (row == null) return;
    await _run(EditorOperation.updatingQueue, (_) async {
      final before = row.stage, message = row.message;
      row.stage = WorkStage.skipped;
      row.message = 'Skipped. Original unchanged.';
      try {
        await _persist();
      } catch (_) {
        row.stage = before;
        row.message = message;
        rethrow;
      }
    });
  }

  Future<void> skipRemaining() =>
      _run(EditorOperation.updatingQueue, (_) async {
        final prior = {
          for (final item in queue.where((q) => !q.finished))
            item: (item.stage, item.message),
        };
        for (final item in prior.keys) {
          item.stage = WorkStage.skipped;
          item.message = 'Skipped. Original unchanged.';
        }
        try {
          await _persist();
        } catch (_) {
          for (final item in prior.keys) {
            item.stage = prior[item]!.$1;
            item.message = prior[item]!.$2;
          }
          rethrow;
        }
      });

  Future<void> retryFile(String id) =>
      _runSubset((q) => q.sessionId == id && (q.canRetry || q.canResume));
  Future<void> resumeWaiting({Set<String>? only}) => _runSubset(
    (q) =>
        q.canResume &&
        (only == null ||
            only.contains(q.sessionId) && batchSelection.contains(q.sessionId)),
  );
  Future<void> retryFailures({Set<String>? only}) => _runSubset(
    (q) =>
        q.canRetry &&
        (only == null ||
            only.contains(q.sessionId) && batchSelection.contains(q.sessionId)),
  );
  Future<void> retryBatch() => _runSubset((q) => q.canResume || q.canRetry);
  Future<void> _runSubset(bool Function(QueueItem) accepts) => processBatch({
    for (final row in queue.where(accepts)) row.sessionId: row.patch,
  }, retry: true);

  Future<void> processBatch(
    Map<String, MetadataPatch> patches, {
    bool retry = false,
    String? presetId,
  }) => _processReviewedBatch(patches, retry: retry, presetId: presetId);

  Future<void> exportSelectedBatch({
    bool acknowledgeIncomplete = false,
    bool onlyReady = false,
  }) => _deliverReady(Destination.files, acknowledgeIncomplete, onlyReady);
  Future<void> shareSelectedBatch({
    bool acknowledgeIncomplete = false,
    bool onlyReady = false,
  }) => _deliverReady(Destination.share, acknowledgeIncomplete, onlyReady);

  Future<void> process(CameraPatch patch) async {
    final source = selected;
    if (busy || !ready || source == null) return;
    final invalid = patch.validate(source.inspection.kind);
    if (invalid != null) {
      error = invalid;
      recordError(error!);
      return;
    }
    acknowledgedProcessingId = null;
    _upsert(source.withoutOutput());
    await _run(EditorOperation.processing, (generation) async {
      final result = await bridge.process(source.id, patch);
      if (!_current(generation)) return;
      if (result.id != source.id || result.processing == null) {
        throw const FormatException('Invalid processed session.');
      }
      final frozen = result.processing!;
      if (frozen.patch.make != patch.make ||
          frozen.patch.model != patch.model ||
          frozen.patch.lens != patch.lens ||
          frozen.inspection.metadata['make'] != patch.make ||
          frozen.inspection.metadata['model'] != patch.model ||
          (patch.lens != null &&
              frozen.inspection.metadata['lens'] != patch.lens)) {
        throw const FormatException(
          'Camera readback does not match the requested edit.',
        );
      }
      _upsert(result);
      notice = result.processing!.integrity.hasMismatch
          ? 'A preservation check failed. Export is blocked.'
          : 'Camera fields were read back. Review the preservation checks before exporting.';
    });
  }

  Future<void> exportFiles() async {
    if (!canExport) return;
    await deliverCopies(Destination.files, [
      selected!,
    ], acknowledgedIds: acknowledged ? {selected!.processing!.id} : {});
  }

  Future<void> shareFiles() async {
    if (!canExport) return;
    await deliverCopies(Destination.share, [
      selected!,
    ], acknowledgedIds: acknowledged ? {selected!.processing!.id} : {});
  }

  Future<void> cancel() async {
    if (!busy ||
        finalizing ||
        cancellationRequested ||
        operation == EditorOperation.loading ||
        operation == EditorOperation.preparingCopies ||
        operation == EditorOperation.presets ||
        operation == EditorOperation.updatingQueue ||
        operation == EditorOperation.deleting ||
        operation == EditorOperation.openingBrowser ||
        operation == EditorOperation.openingWebsite ||
        operation == EditorOperation.openingEmail) {
      return;
    }
    cancellationRequested = true;
    ++_generation; // Native work can finish later; its result must not select or certify a copy.
    _emit();
    try {
      await bridge.cancel();
      if (!_disposed && cancellationRequested) {
        notice = 'Cancellation requested. Your original is unchanged.';
      }
    } catch (failure) {
      if (!_disposed && cancellationRequested) error = readableError(failure);
    }
    _emit();
  }

  // A committed removal can leave private files for the next cleanup pass.
  // Reflect the committed rows before persisting the remaining workspace.
  Future<void> _removeProjects(Future<void> Function() remove) async {
    try {
      await remove();
    } on PlatformException catch (failure) {
      if (failure.code != 'cleanup_pending') rethrow;
      if (_disposed) return;
      error = readableError(failure);
      recordError(error!, code: classifyFailureCode(failure, error!));
    }
  }

  Future<void> delete(MediaSession session) =>
      _run(EditorOperation.deleting, (generation) async {
        await _removeProjects(() => bridge.deleteSession(session.id));
        if (!_current(generation)) return;
        _reviewedNames.remove(session.id);
        _sessions = _sessions.where((item) => item.id != session.id).toList();
        if (queue.any((q) => q.sessionId == session.id && !q.finished)) {
          activity = activity.detach();
        }
        if (selected?.id == session.id) selected = null;
        batchSelection.remove(session.id);
        queue.removeWhere((q) => q.sessionId == session.id);
        _normalizeBatchState();
        await _persist();
        acknowledgedProcessingId = null;
        if (error == null) {
          notice = 'App-owned copies removed. Photos and provider originals are unchanged.';
        }
      }, reconcileOnFailure: true);
  Future<void> clear() => _run(EditorOperation.deleting, (generation) async {
    await _removeProjects(bridge.clearSessions);
    if (!_current(generation)) return;
    _sessions = const [];
    selected = null;
    _isolatedJobs = [];
    _heldReceipts.clear();
    _uncertainSaves.clear();
    _reviewedNames.clear();
    activity = activity.configure(clear: true);
    queue = [];
    batchSelection.clear();
    isBatchMode = false;
    _normalizeBatchState();
    await _persist();
    acknowledgedProcessingId = null;
    if (error == null) {
      notice = 'Local projects cleared. Photos and provider originals are unchanged.';
    }
  }, reconcileOnFailure: true);
  Future<void> openICloud() => _run(
    EditorOperation.openingBrowser,
    (_) => bridge.openICloud(),
    needsReady: false,
  );
  Future<void> openUrl(String url) =>
      _run(EditorOperation.openingBrowser, (_) => bridge.openUrl(url));
  Future<void> openWebsite() => _run(
    EditorOperation.openingWebsite,
    (_) => bridge.openUrl(AppBrand.websiteUrl),
    needsReady: false,
  );
  Future<void> openSupportEmail() =>
      _run(EditorOperation.openingEmail, (generation) async {
        await bridge.openSupportEmail();
        if (_current(generation)) {
          notice = 'Continue in your email app to send your message.';
        }
      }, needsReady: false);
  Future<Map<String, double>?> pickLocation({
    double? latitude,
    double? longitude,
  }) async {
    Map<String, double>? result;
    await _run(EditorOperation.choosingLocation, (generation) async {
      final point = await bridge.openLocationPicker(
        latitude: latitude,
        longitude: longitude,
        appearance: appearance,
      );
      if (_current(generation)) result = point;
    });
    return result;
  }

  Future<bool> savePlaces(PlaceBook changed) async {
    // A second whole-book replacement was built from an out-of-date copy.
    if (!_canStoreChoices || _pendingPlaceWrite) return false;
    try {
      await _persist(book: changed);
      if (!_disposed) _emit();
      return true;
    } catch (failure) {
      if (!_disposed) recordError(readableError(failure));
      return false;
    }
  }

  Future<bool> saveCameras(CameraLibrary changed) async {
    // Visits are incremental, but a full replacement must include them.
    if (!_canStoreChoices || _pendingCameraWrites > 0) return false;
    try {
      await _persist(library: changed);
      if (!_disposed) _emit();
      return true;
    } catch (failure) {
      if (!_disposed) recordError(readableError(failure));
      return false;
    }
  }

  int _profileRevision = 0;
  String? _matchedNotice;

  Future<void> rememberSelectedProfile({
    String? brand,
    String? profileId,
    String? cameraId,
  }) => _rememberProfile(brand, profileId, cameraId);

  Future<void> _rememberProfile(
    String? brand,
    String? profileId,
    String? cameraId, {
    String? matchedModel,
  }) async {
    if (!_canStoreChoices) return;
    final revision = ++_profileRevision;
    final generation = _generation;
    if (notice == _matchedNotice) notice = null;
    _matchedNotice = null;
    selectedBrand = brand;
    selectedProfileId = profileId;
    selectedCameraId = cameraId;
    try {
      final saving = _persist(visit: profileId);
      _emit();
      await saving;
      if (matchedModel != null &&
          _current(generation) &&
          revision == _profileRevision) {
        notice = _matchedNotice = 'Matched device: $matchedModel';
      }
      _emit();
    } catch (failure) {
      // Profile selection is also invoked from UI callbacks that intentionally
      // do not await persistence. Surface storage failures here so they cannot
      // become unhandled async errors or silently look like a saved preference.
      if (!_disposed) recordError(readableError(failure));
    }
  }

  // Device recognition is optional, including for bridge implementations
  // that throw instead of returning an unknown model.
  Future<Map<String, String>?> getHostDevice() async {
    try {
      return await bridge.getHostDevice();
    } catch (_) {
      return null;
    }
  }

  Future<void> matchHostDevice() async {
    if (!_canStoreChoices) return;
    final generation = _generation;
    final revision = ++_profileRevision;
    final host = await getHostDevice();
    if (!_current(generation) ||
        revision != _profileRevision ||
        host == null ||
        host['profileId']?.trim().isNotEmpty != true) {
      return;
    }
    await _rememberProfile(
      host['brand'] ?? 'Apple',
      host['profileId'],
      'main',
      matchedModel: host['model'] ?? 'iPhone',
    );
  }

  Future<void> resetPresets() => _run(EditorOperation.presets, (_) async {
    final before = List<SavedPreset>.of(presets);
    final beforeBrand = selectedBrand;
    final beforeProfileId = selectedProfileId;
    final beforeCameraId = selectedCameraId;
    final priorPreferences = preferences;
    preferences = preferences.changing('preset', null);
    presets = const [];
    selectedBrand = null;
    selectedProfileId = null;
    selectedCameraId = null;
    try {
      await _persist();
      notice = 'Saved camera presets reset.';
    } catch (error) {
      presets = before;
      selectedBrand = beforeBrand;
      selectedProfileId = beforeProfileId;
      selectedCameraId = beforeCameraId;
      preferences = priorPreferences;
      rethrow;
    }
  });

  @override
  void dispose() {
    _disposed = true;
    ++_generation;
    super.dispose();
  }
}
