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
  storage,
  cleaning,
  restoring,
}

class EditorController extends ChangeNotifier {
  EditorController(this.bridge);
  final MediaBridge bridge;
  ActivityLog activity = const ActivityLog();
  StorageSnapshot? disk;
  List<SaveReceipt> receipts = const [];
  bool receiptIssue = false;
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
    final previous = lastGeneration;
    lastGeneration = settings.withoutLocation();
    try {
      await _persist();
    } catch (failure) {
      lastGeneration = previous;
      if (!_disposed) recordError(readableError(failure));
    }
  }

  final Set<String> batchSelection = {};
  List<QueueItem> queue = [];
  List<Object?> _isolatedPresets = [];
  List<Object?> _isolatedJobs = [];
  int get damagedPresets => _isolatedPresets.length;
  int get damagedJobs => _isolatedJobs.length;
  bool _stateWriteBlocked = false;
  final _reviewedNames = <String, String>{};
  bool _batchRunning = false;
  bool _multipleJobs = false;
  String? _pauseMessage;
  bool _pauseRequested = false;
  bool get canPause =>
      _batchRunning && !_pauseRequested && !cancellationRequested;
  bool get pauseRequested => _pauseRequested;
  String? selectedBrand;
  String? selectedProfileId;
  String? selectedCameraId;
  EditorPreferences preferences = const EditorPreferences();
  bool checkForUpdates = false;
  DateTime? _lastUpdateCheck;
  bool _checkingUpdate = false;
  PublishedBuild? release;
  String? _dismissedUpdate;
  final List<String> recentFailures = [];
  String? lastErrorCode;
  String? lastErrorMessage;
  DateTime? lastErrorTime;
  String? statePersistenceError;
  String appearance = 'system';
  int _appearanceRevision = 0;
  bool _deferredAppearancePersistence = false;
  bool _stateRestored = false;
  Map<String, Object?> _editorState = {};
  int queueCompleted = 0;
  Future<void> _persistenceTail = Future<void>.value();
  int _persistenceRevision = 0;
  int _pendingPersistenceWrites = 0;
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

  Future<void> _persist() async {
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
      if (_stateRestored) 'cameras': cameras.toMap(),
      if (_stateRestored) 'places': places.toMap(),
      if (_stateRestored)
        'disabledWorkflows': disabledWorkflows.toList()..sort(),
      if (_stateRestored && lastGeneration != null)
        'generation': lastGeneration!.withoutLocation().toMap(),
      if (_unreadableGeneration != null)
        'unreadableGeneration': _unreadableGeneration,
      'schemaVersion': 1,
      if (_stateRestored) 'rejectedPresets': List.of(_isolatedPresets),
      if (_stateRestored) 'rejectedJobs': List.of(_isolatedJobs),
      'presets': _stateRestored
          ? presets.map((p) => p.toMap()).toList()
          : _editorState['presets'] ?? [],
      'queue': _stateRestored
          ? queue.map((q) => q.toMap()).toList()
          : _editorState['queue'] ?? [],
      'selection': _stateRestored
          ? batchSelection.toList()
          : _editorState['selection'] ?? [],
      'appearance': appearance,
    };
    if (_stateRestored) {
      if (lastGeneration == null) state.remove('generation');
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
    final write = _persistenceTail.then((_) async {
      try {
        await bridge.saveEditorState(state);
        _editorState = state;
        if (revision == _persistenceRevision && statePersistenceError != null) {
          statePersistenceError = null;
          if (!_disposed) _emit();
        }
      } finally {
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
  String? notice;
  String? acknowledgedProcessingId;
  ImportProgress? _importProgress;
  ImportSource? _acquiringFrom;
  PendingImport? pendingImport;
  double? get progressFraction {
    final event = _importProgress;
    if (cancellationRequested || event == null || event.percent == null) {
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
  bool get acknowledged =>
      selected?.processing != null &&
      acknowledgedProcessingId == selected!.processing!.id;
  bool get canExport {
    final processing = selected?.processing;
    return ready &&
        !busy &&
        processing != null &&
        !processing.integrity.hasMismatch &&
        !processing.needsRecheck &&
        (!processing.integrity.needsAcknowledgment || acknowledged);
  }

  String get progressLabel {
    if (cancellationRequested) {
      return 'Cancel requested · waiting for the current operation to finish';
    }
    return switch (operation) {
      EditorOperation.preferences => 'Saving preferences…',
      EditorOperation.storage => 'Checking storage…',
      EditorOperation.cleaning => 'Clearing temporary files…',
      EditorOperation.restoring => 'Checking the earlier copy…',
      EditorOperation.loading => 'Recovering your local projects…',
      EditorOperation.importing =>
        _importProgress?.label ??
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
      EditorOperation.processing =>
        'Writing metadata and checking media integrity…',
      EditorOperation.exporting => 'Choose where to save the processed copy…',
      EditorOperation.deleting => 'Removing app-owned copies…',
      EditorOperation.openingBrowser => 'Opening iCloud Photos…',
      EditorOperation.openingWebsite => 'Opening the Zlarp website…',
      EditorOperation.openingEmail => 'Opening your email app…',
      null => '',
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
    if (text.contains('date') ||
        text.contains('datetimeoriginal') ||
        text.contains('iso 8601') ||
        text.contains('timestamp') ||
        text.contains('time zone') ||
        text.contains('offsettime') ||
        text.contains('err_date_fmt')) {
      return 'ERR_DATE_FMT';
    }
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
        text.contains('ready') ||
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
        text.contains('space') ||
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
        'storage' => 'ERR_STORAGE_FULL',
        'unsupported' || 'inspection' || 'malformed' => 'ERR_UNSUPPORTED_MEDIA',
        'readback' || 'integrity' => 'ERR_MEDIA_INTEGRITY',
        'not_found' ||
        'processing' ||
        'invalid_argument' ||
        'busy' ||
        'canceled' => 'ERR_PROCESSING',
        _ => classifyErrorCode(message),
      };
    }
    return classifyErrorCode(message);
  }

  void recordError(String message, {String? code}) {
    lastErrorCode = code ?? classifyErrorCode(message);
    _noteFailure(lastErrorCode!);
    lastErrorMessage = message;
    lastErrorTime = DateTime.now();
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
    final validIds = sessions.map((session) => session.id).toSet();
    _refreshPending();
    batchSelection.removeWhere((id) => !validIds.contains(id));
    if (operation == EditorOperation.deleting) {
      queue.removeWhere(
        (item) =>
            !validIds.contains(item.sessionId) &&
            item.stage != WorkStage.missing,
      );
    } else {
      for (final item in queue.where((e) => !validIds.contains(e.sessionId))) {
        item.restore(null);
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
  }) async {
    if (busy || _disposed || (needsReady && !ready)) return;
    final generation = ++_generation;
    final selectedId = selected?.id;
    operation = next;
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
        recordError(error!, code: classifyFailureCode(failure, error!));
        if (reconcileOnFailure) {
          acknowledgedProcessingId = null;
          try {
            final recovered = await bridge.listSessions();
            if (_current(generation)) {
              _sessions = recovered;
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
        if (generation != _generation && ready) {
          try {
            final recovered = await bridge.listSessions();
            if (!_disposed) {
              _sessions = recovered;
              final selectedId = selected?.id;
              final matches = recovered.where((item) => item.id == selectedId);
              selected = matches.isEmpty ? null : matches.first;
              _normalizeBatchState();
              acknowledgedProcessingId = null;
              notice = next == EditorOperation.importing
                  ? (pendingImport == null
                        ? 'Import canceled. Your originals are unchanged.'
                        : null)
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
        if (ready &&
            {
              EditorOperation.exporting,
              EditorOperation.processing,
              EditorOperation.deleting,
            }.contains(next)) {
          await _readDeliveries();
          if (!_disposed &&
              ready &&
              next == EditorOperation.exporting &&
              activity.entries.isNotEmpty) {
            try {
              await _persist();
            } catch (_) {
              notice = 'Check the destination. Activity could not be saved.';
            }
          } else if (!_disposed) {
            activity = activity.sync(queue, receipts);
          }
        }
        if (!_disposed) {
          operation = null;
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

  Future<Map<String, String>> reserveOutputNames(
    List<String> sessionIds, {
    bool background = false,
    Map<String, String>? stems,
  }) async {
    final previousNotice = notice;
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
      if (reserved.length != sessionIds.length ||
          reserved.values.map((v) => v.toUpperCase()).toSet().length !=
              reserved.length) {
        throw const FormatException('Invalid output name reservation.');
      }
      for (final id in sessionIds) {
        final kind = _sessions.firstWhere((s) => s.id == id).inspection.kind;
        final extensions = switch (kind) {
          MediaKind.jpeg => ['JPG', 'JPEG'],
          MediaKind.heic => ['HEIC', 'HEIF'],
          _ => [kind.name.toUpperCase()],
        };
        final name = reserved[id];
        if (name == null ||
            !validOutputName(name) ||
            !extensions.any((ext) => name.endsWith('.$ext'))) {
          throw const FormatException('Invalid output name reservation.');
        }
      }
      if (_current(generation)) {
        names = reserved;
        _reviewedNames.addAll(names);
        if (background && notice == null) notice = previousNotice;
      }
    });
    return names;
  }

  Future<void> initialize() => _run(EditorOperation.loading, (
    generation,
  ) async {
    _stateWriteBlocked = true;
    final appearanceRevision = _appearanceRevision;
    var state = await bridge.loadEditorState();
    if (!_current(generation)) return;
    if (state.isNotEmpty && state['schemaVersion'] != 1) {
      throw const FormatException('Incompatible editor state.');
    }
    _editorState = state;
    _stateWriteBlocked = false;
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
    final storedBrand = state['selectedBrand'];
    if (storedBrand is String) selectedBrand = storedBrand;
    final storedProfileId = state['selectedProfileId'];
    if (storedProfileId is String) selectedProfileId = storedProfileId;
    final storedCameraId = state['selectedCameraId'];
    if (storedCameraId is String) selectedCameraId = storedCameraId;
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
    final storedErrorCode = state['lastErrorCode'];
    if (storedErrorCode is String) {
      lastErrorCode = storedErrorCode;
      if (recentFailures.isEmpty) _noteFailure(storedErrorCode);
    }
    final storedErrorMessage = state['lastErrorMessage'];
    if (storedErrorMessage is String) lastErrorMessage = storedErrorMessage;
    final storedErrorTime = state['lastErrorTime'];
    if (storedErrorTime is String) {
      lastErrorTime = DateTime.tryParse(storedErrorTime);
    }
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
    capabilities = engine;
    _sessions = sessions;
    selected = null;
    isBatchMode = false;
    _normalizeBatchState();
    await _verifyRecoveredRows(generation);
    await _readDeliveries();
    if (!_current(generation)) return;
    _stateRestored = true;
    activity = activity.sync(queue, receipts);
  }, needsReady: false);

  Future<void> importMedia({required bool photos}) =>
      _run(EditorOperation.importing, (generation) async {
        final session = await bridge.importMedia(photos: photos);
        if (!_current(generation)) return;
        if (session != null) {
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
  }) => _run(EditorOperation.deleting, (_) async {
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
      _run(EditorOperation.deleting, (_) async {
        await _commitPresets(
          presets.where((p) => p.id != preset.id).toList(),
          'Preset deleted.',
        );
      });

  Future<void> importPreset() => _run(EditorOperation.importing, (_) async {
    final raw = await bridge.importPreset();
    if (raw == null) return;
    await _commitPresets(
      PresetBundle.append(presets, [PresetBundle.entry(raw)]),
      'Preset imported.',
    );
  });

  Future<void> exportPreset(SavedPreset preset) =>
      _run(EditorOperation.exporting, (_) async {
        final exported = await bridge.exportPreset(preset.toMap());
        if (exported) notice = 'Preset exported.';
      });

  Future<void> verifyOriginal() => _run(EditorOperation.importing, (_) async {
    final source = selected;
    final output = source?.processing;
    if (source == null || output == null) return;
    final result = await bridge.verifyOriginal(source.id, output.id);
    if (result == null) {
      notice = 'Comparison canceled.';
      return;
    }
    notice = result['exactMatch'] == true
        ? 'The selected original exactly matches the processed file, byte for byte.'
        : 'The selected file differs from the processed file. Download the unmodified original for comparison.';
  });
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
      _emit();
      return;
    }
    final supported = capabilities!.fieldsFor(source.inspection.kind);
    if (patch.values.keys.any((k) => !supported.contains(k)) ||
        patch.removals.any((k) => !supported.contains(k))) {
      error = 'Some selected fields are unsupported for this format. Remove those changes first.';
      _emit();
      return;
    }
    acknowledgedProcessingId = null;
    if (bridge is JobExecutor) {
      await processBatch({source.id: patch}, presetId: presetId);
      if (_disposed) return;
      final row = queue.where((e) => e.sessionId == source.id).firstOrNull;
      if (row?.stage == WorkStage.completed) {
        notice = 'Processed copy ready.';
      } else if (row != null && row.message != null) {
        notice = null;
        error ??= row.message;
      }
      _emit();
      return;
    }
    _upsert(source.withoutOutput());
    await _run(EditorOperation.processing, (generation) async {
      final result = await bridge.processMetadata(source.id, patch);
      if (!_current(generation)) return;
      _validateProcessed(source, patch, result);
      _upsert(result);
      notice = result.processing!.integrity.hasMismatch
          ? 'A preservation check failed. Export is blocked.'
          : 'Processed copy ready.';
    }, reconcileOnFailure: true);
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
    if (digest == null ||
        missing.reservedName == null ||
        missing.processingId != null) {
      error = 'Check existing copies first. Start a new edit with your original file.';
      _emit();
      return;
    }
    await _run(EditorOperation.importing, (generation) async {
      final imported = await bridge.importMedia(photos: photos);
      if (!_current(generation) || imported == null) return;
      _rememberInPlace(imported);
      if (imported.sourceDigest != digest ||
          queue.any((q) => q.sessionId == imported.id)) {
        throw const FormatException(
          'That file does not match the missing original. Choose the unedited file.',
        );
      }
      final matched = await (executor as JobExecutor).reconnectOriginal(
        sessionId: id,
        sourceDigest: digest,
        replacementId: imported.id,
        expectedName: missing.reservedName!,
      );
      if (!_current(generation)) return;
      if (matched.sourceDigest != digest ||
          matched.id != imported.id ||
          matched.processing != null) {
        throw const FormatException(
          'That file does not match the missing original.',
        );
      }
      _rememberInPlace(matched);
      queue[index] = QueueItem(
        matched.id,
        missing.patch,
        planId: newPlanId(),
        reservedName: missing.reservedName,
        sourceDigest: digest,
        automaticSave: missing.automaticSave,
      );
      _reviewedNames.remove(id);
      _reviewedNames[matched.id] = missing.reservedName!;
      batchSelection
        ..remove(id)
        ..add(matched.id);
      try {
        await _persist();
      } catch (_) {
        queue[index] = missing;
        batchSelection.remove(matched.id);
        _reviewedNames.remove(matched.id);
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
    if (!canPause || !_multipleJobs) return;
    _pauseMessage = memoryPressure
        ? 'Batch paused to free memory. Resume when ready.'
        : 'Batch paused in the background. Resume when ready.';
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
        row.complete(result.processing!);
      } catch (_) {
        if (!_current(generation)) return;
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
      _rememberInPlace(result);
      row.complete(result.processing!);
      await _persist();
    });
  }

  Future<void> skipJob(String id) async {
    final row = queue
        .where((q) => q.sessionId == id && !q.finished)
        .firstOrNull;
    if (row == null) return;
    await _run(EditorOperation.deleting, (_) async {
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

  Future<void> skipRemaining() => _run(EditorOperation.deleting, (_) async {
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
  Future<void> resumeWaiting() => _runSubset((q) => q.canResume);
  Future<void> retryFailures() => _runSubset((q) => q.canRetry);
  Future<void> retryBatch() => _runSubset((q) => q.canResume || q.canRetry);
  Future<void> _runSubset(bool Function(QueueItem) accepts) => processBatch({
    for (final row in queue.where(accepts)) row.sessionId: row.patch,
  }, retry: true);

  Future<void> processBatch(
    Map<String, MetadataPatch> patches, {
    bool retry = false,
    String? presetId,
  }) async {
    if (busy || !ready || patches.isEmpty) return;
    final sources = {for (final s in _sessions) s.id: s};
    final ids = patches.keys.toSet();
    if (receiptIssue ||
        unconfirmedSaves.any(
          (r) => ids.any((id) => sources[id]?.processing?.id == r.output),
        )) {
      error = 'Check the previous save in Save options before editing this file again.';
      recordError(error!, code: 'ERR_EXPORT_UNREADY');
      return;
    }
    if (ids.length > 100) {
      error = 'Choose up to 100 files at a time.';
      _emit();
      return;
    }
    final wasBatchMode = isBatchMode;
    final priorSelectionId = selected?.id;
    for (final entry in patches.entries) {
      final s = sources[entry.key];
      final invalid = entry.value.validate(
        image: s?.inspection.kind.isImage == true,
      );
      final supported = s == null
          ? const <String>{}
          : capabilities!.fieldsFor(s.inspection.kind);
      if (s == null ||
          invalid != null ||
          !supported.containsAll(entry.value.values.keys) ||
          !supported.containsAll(entry.value.removals)) {
        error = invalid ?? 'A batch field is unsupported.';
        _emit();
        return;
      }
    }
    final service = bridge;
    final executor = service is JobExecutor ? service as JobExecutor : null;
    if (retry &&
        (!ids.every(
          (id) => queue.any(
            (q) =>
                q.sessionId == id &&
                (q.canRetry || q.canResume) &&
                q.patch.equivalent(patches[id]!),
          ),
        ))) {
      error = 'Choose a waiting or failed file.';
      _emit();
      return;
    }
    if (!retry &&
        hasWorkToResume &&
        !queue.every((row) => row.finished || ids.contains(row.sessionId))) {
      error = 'Resume or skip the previous unfinished files before starting another batch.';
      _emit();
      return;
    }
    await _run(EditorOperation.processing, (generation) async {
      _batchRunning = true;
      _pauseRequested = false;
      _multipleJobs = ids.length > 1;
      _pauseMessage = null;
      try {
        if (executor != null) {
          final nameless = ids
              .where((id) => !_reviewedNames.containsKey(id))
              .toList();
          if (nameless.isNotEmpty) {
            final assigned = await bridge.reserveOutputNames(nameless);
            if (!_current(generation)) return;
            _reviewedNames.addAll(assigned);
          }
          if (ids.any(
            (id) =>
                sources[id]?.sourceDigest == null || _reviewedNames[id] == null,
          )) {
            throw const FormatException(
              'The original or its filename could not be confirmed.',
            );
          }
        }
        final prior = queue;
        final priorLog = activity;
        if (!retry) {
          queue = [
            for (final entry in patches.entries)
              QueueItem(
                entry.key,
                entry.value,
                reservedName: _reviewedNames[entry.key],
                sourceDigest: sources[entry.key]!.sourceDigest,
                planId: executor == null ? null : newPlanId(),
                automaticSave: automaticSave,
              ),
          ];
        }
        if (!retry || activity.active == null) {
          activity = activity.starting(
            queue,
            presets.any((p) => p.id == presetId) ? presetId : null,
          );
        }
        queueCompleted = queueCompletedCount;
        try {
          await _persist();
        } catch (_) {
          activity = priorLog;
          queue = prior;
          rethrow;
        }
        _emit();
        for (final item in List<QueueItem>.of(queue)) {
          if (!_current(generation) || _pauseRequested) break;
          if (!ids.contains(item.sessionId) ||
              !(item.canRetry || item.canResume)) {
            continue;
          }
          final source = _sessions
              .where((s) => s.id == item.sessionId)
              .firstOrNull;
          if (source == null ||
              item.sourceDigest != null &&
                  item.sourceDigest != source.sourceDigest) {
            item.restore(null);
            await _persist();
            _emit();
            continue;
          }
          if (executor != null) {
            item.planId ??= newPlanId();
            item.sourceDigest ??= source.sourceDigest;
            item.reservedName ??= _reviewedNames[source.id];
          }
          item.stage = WorkStage.running;
          item.attempt++;
          item.message = null;
          try {
            await _persist();
          } catch (_) {
            item.stage = WorkStage.interrupted;
            rethrow;
          }
          _emit();
          if (!_current(generation)) {
            item.stage = WorkStage.interrupted;
            break;
          }
          try {
            _rememberInPlace(source.withoutOutput());
            final result = executor == null
                ? await bridge.processMetadata(source.id, item.patch)
                : await executor.executePlan(
                    sessionId: source.id,
                    planId: item.planId!,
                    attempt: item.attempt,
                    expectedName: item.reservedName!,
                    sourceDigest: item.sourceDigest!,
                    patch: item.patch,
                    automaticSave: item.automaticSave,
                  );
            if (!_current(generation)) {
              item.stage = WorkStage.interrupted;
              break;
            }
            _validateProcessed(source, item.patch, result);
            if (!item.matches(result)) {
              throw const FormatException(
                'Processed copy does not match the reviewed plan.',
              );
            }
            _rememberInPlace(result);
            item.complete(result.processing!);
          } catch (failure) {
            if (!_current(generation)) {
              item.stage = WorkStage.interrupted;
              break;
            }
            item.stage = WorkStage.failed;
            item.message = readableError(failure);
            try {
              final recovered = await bridge.listSessions();
              if (!_current(generation)) {
                item.stage = WorkStage.interrupted;
                break;
              }
              _sessions = recovered;
              _normalizeBatchState();
              acknowledgedProcessingId = null;
              final current = recovered
                  .where((s) => s.id == item.sessionId)
                  .firstOrNull;
              if (current != null &&
                  item.planId != null &&
                  item.matches(current) &&
                  executor != null) {
                // A transport failure may arrive after the native job committed.
                item.stage = WorkStage.review;
                item.message = 'Check the saved copy before retrying.';
                final checked = await executor.verifyReceipt(
                  current.id,
                  current.processing!.id,
                );
                if (_current(generation) &&
                    item.matches(checked) &&
                    sameVerifiedCopy(current, checked)) {
                  _rememberInPlace(checked);
                  item.complete(checked.processing!);
                }
              }
            } catch (_) {
              if (_current(generation) && item.stage != WorkStage.review) {
                capabilities = null;
                error = 'Local history could not be refreshed. Restart before exporting.';
              }
            }
          }
          if (item.stage == WorkStage.failed) {
            _noteFailure(classifyErrorCode(item.message ?? ''));
            if (preferences.pauseOnError &&
                ids.length > 1 &&
                queueWaitingCount > 0) {
              _pauseRequested = true;
            }
          }
          queueCompleted++;
          await _persist();
          _emit();
          if (!ready) break;
        }
        if (!_current(generation)) {
          for (final item in queue.where((e) => ids.contains(e.sessionId))) {
            if (item.stage == WorkStage.running ||
                item.stage == WorkStage.pending) {
              item.stage = WorkStage.interrupted;
            }
          }
        }
        if (!_disposed) await _persist();
        if (_current(generation)) {
          selected = _sessions
              .where((s) => s.id == priorSelectionId)
              .firstOrNull;
          isBatchMode = wasBatchMode;
          _normalizeBatchState();
          if (queue.isNotEmpty && queue.every((q) => q.finished)) _feedback();
          notice = _pauseRequested && queueWaitingCount > 0
              ? _pauseMessage ?? 'Batch paused. Completed copies are ready.'
              : 'Batch finished: $queueCompletedCount/$queueTotal ready.';
        }
      } finally {
        _multipleJobs = false;
        _pauseMessage = null;
        _pauseRequested = false;
        _batchRunning = false;
      }
    }, reconcileOnFailure: true);
  }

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
      _emit();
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
        cancellationRequested ||
        operation == EditorOperation.loading ||
        operation == EditorOperation.preparingCopies ||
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

  Future<void> delete(MediaSession session) =>
      _run(EditorOperation.deleting, (generation) async {
        await bridge.deleteSession(session.id);
        if (!_current(generation)) return;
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
        notice = 'App-owned copies removed. Photos and provider originals are unchanged.';
      }, reconcileOnFailure: true);
  Future<void> clear() => _run(EditorOperation.deleting, (generation) async {
    await bridge.clearSessions();
    if (!_current(generation)) return;
    _sessions = const [];
    selected = null;
    activity = activity.configure(clear: true);
    queue = [];
    batchSelection.clear();
    isBatchMode = false;
    _normalizeBatchState();
    await _persist();
    acknowledgedProcessingId = null;
    notice =
        'Local projects cleared. Photos and provider originals are unchanged.';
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
    if (busy || _disposed) return null;
    try {
      return await bridge.openLocationPicker(
        latitude: latitude,
        longitude: longitude,
        appearance: appearance,
      );
    } catch (failure) {
      if (!_disposed) {
        error = readableError(failure);
        _emit();
      }
      return null;
    }
  }

  Future<bool> savePlaces(PlaceBook changed) async {
    if (busy || !_stateRestored) return false;
    final prior = places;
    places = changed;
    try {
      await _persist();
      if (!_disposed) _emit();
      return true;
    } catch (failure) {
      if (identical(changed, places)) places = prior;
      if (!_disposed) recordError(readableError(failure));
      return false;
    }
  }

  Future<bool> saveCameras(CameraLibrary changed) async {
    if (busy || !_stateRestored) return false;
    final prior = cameras;
    cameras = changed;
    try {
      await _persist();
      if (!_disposed) _emit();
      return true;
    } catch (failure) {
      if (identical(changed, cameras)) cameras = prior;
      if (!_disposed) recordError(readableError(failure));
      return false;
    }
  }

  Future<void> rememberSelectedProfile({
    String? brand,
    String? profileId,
    String? cameraId,
  }) async {
    selectedBrand = brand;
    selectedProfileId = profileId;
    selectedCameraId = cameraId;
    if (profileId != null) cameras = cameras.visit(profileId);
    notifyListeners();
    try {
      await _persist();
    } catch (failure) {
      // Profile selection is also invoked from UI callbacks that intentionally
      // do not await persistence. Surface storage failures here so they cannot
      // become unhandled async errors or silently look like a saved preference.
      recordError(readableError(failure));
    }
  }

  Future<Map<String, String>?> getHostDevice() => bridge.getHostDevice();

  Future<void> matchHostDevice() async {
    try {
      final host = await getHostDevice();
      if (host != null && host['profileId'] != null) {
        await rememberSelectedProfile(
          brand: host['brand'] ?? 'Apple',
          profileId: host['profileId'],
          cameraId: 'main',
        );
        notice = 'Matched device: ${host['model'] ?? 'iPhone'}';
      }
    } catch (_) {}
  }

  Future<void> resetPresets() => _run(EditorOperation.deleting, (_) async {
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
