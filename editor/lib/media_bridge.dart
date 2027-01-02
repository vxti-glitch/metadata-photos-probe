import 'package:flutter/services.dart';

import 'app_brand.dart';
import 'support/diagnostics.dart';
import 'media_models.dart';
import 'metadata_patch.dart';
import 'workspace/job_executor.dart';
import 'workspace/documents.dart';
import 'workspace/filenames.dart';
import 'workspace/workspace_wire.dart';
import 'workspace/acquisition.dart';
import 'workspace/observation.dart';
import 'workspace/recovery.dart' show newPlanId;
export 'workspace/acquisition.dart' show BatchImport;
import 'workspace/storage.dart';
import 'workspace/delivery.dart';

abstract interface class MediaBridge {
  Future<MediaCapabilities> capabilities();
  Future<List<MediaSession>> listSessions();
  Future<Map<String, String>> reserveOutputNames(List<String> sessionIds);
  Future<MediaSession?> importMedia({required bool photos});
  Future<MediaSession> process(String sessionId, CameraPatch patch);
  Future<bool> exportFiles(
    String sessionId,
    String processingId,
    bool acknowledgeIncomplete,
  );
  Future<void> cancel();
  Future<void> deleteSession(String sessionId);
  Future<void> clearSessions();
  Future<void> openICloud();
  Future<void> openUrl(String url);
  Future<void> openSupportEmail();
  Future<Map<String, Object?>> loadEditorState();
  Future<void> saveEditorState(Map<String, Object?> state);
  Future<BatchImport> importBatch({required bool photos});
  Future<MediaSession> processMetadata(String sessionId, MetadataPatch patch);
  Future<bool> exportBatch(List<Map<String, Object?>> items);
  Future<bool> shareFiles(
    String sessionId,
    String processingId,
    bool acknowledgeIncomplete,
  );
  Future<bool> shareBatch(List<Map<String, Object?>> items);
  Future<Map<String, Object?>?> importPreset();
  Future<bool> exportPreset(Map<String, Object?> preset);
  Future<Map<String, Object?>?> verifyOriginal(
    String sessionId,
    String processingId,
  );
  Future<Map<String, double>?> openLocationPicker({
    double? latitude,
    double? longitude,
    String appearance = 'system',
  });
  Future<Map<String, String>?> getHostDevice();
}

class NativeMediaBridge
    implements
        MediaBridge,
        JobExecutor,
        MediaAcquisition,
        FileObserver,
        PhotoObserver,
        DocumentExchange,
        DocumentSharing,
        DeliveryService,
        NamedCopies,
        VersionStore,
        SupportService,
        WorkspaceStorage {
  NativeMediaBridge({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(AppBrand.bridgeChannel);
  final MethodChannel _channel;

  // A read can be abandoned if a channel reply is lost on resume. Never
  // time out a write this way: the native commit could still be in flight.
  static Future<T> _read<T>(Future<T> reply, {int seconds = 30}) =>
      reply.timeout(
        Duration(seconds: seconds),
        onTimeout: () {
          throw PlatformException(
            code: 'read_timeout',
            message: 'The app is taking too long to read saved information. Wait a moment and try again.',
          );
        },
      );

  late final _workspace = WorkspaceWire(_channel);

  @override
  Future<DiagnosticChecks> runDiagnostics() async => DiagnosticChecks.read(
    await _read(_workspace.runDiagnostics(), seconds: 60),
  );
  @override
  Future<PublishedBuild> checkUpdates() async =>
      PublishedBuild.read(await _read(_workspace.checkUpdates()));
  @override
  Future<bool> openUpdate() async {
    final opened = (await _workspace.openUpdate())['opened'];
    if (opened is! bool) {
      throw const FormatException('The update link could not be confirmed.');
    }
    return opened;
  }

  @override
  Future<List<SaveReceipt>> deliveryHistory() async =>
      SaveReceipt.list(await _read(_workspace.deliveryHistory()));

  @override
  Future<List<SaveReceipt>> checkDestination(
    SaveReceipt receipt,
    bool found,
  ) async => SaveReceipt.list(
    await _workspace.resolveDelivery(
      processingId: receipt.output,
      kind: receipt.destination.name,
      decision: found ? 'seen' : 'missing',
      receipt: receipt.receipt,
    ),
  );

  @override
  Future<DeliveryReply> deliver(
    Destination destination,
    List<Map<String, Object?>> targets,
  ) async {
    final value = await _workspace.deliver(
      kind: destination.name,
      selection: {'items': targets},
    );
    final done = value['completed'];
    if (done is! bool) {
      throw const FormatException(
        'Check your destination before saving again.',
      );
    }
    return (completed: done, receipt: identifier(value, 'receipt'));
  }

  @override
  Future<MediaSession> restoreVersion(
    String sessionId,
    String processingId,
  ) async {
    final result = MediaSession.decode(
      await _workspace.restoreVersion(
        sessionId: sessionId,
        processingId: processingId,
      ),
    );
    if (result.id != sessionId ||
        result.processing?.needsRecheck != false ||
        !readyToSave(result) ||
        result.processing?.id != processingId ||
        result.processing?.outputDigest == null ||
        result.sourceDigest == null) {
      throw const FormatException('The previous copy could not be validated.');
    }
    return result;
  }

  @override
  Future<StorageSnapshot> storageSnapshot() async =>
      StorageSnapshot.decode(await _read(_workspace.storageSnapshot()));
  @override
  Future<StorageSnapshot> clearTemporary() async =>
      StorageSnapshot.decode(await _workspace.clearTemporary());
  @override
  Future<OutputReview> inspectOutput(
    String sessionId,
    String processingId,
  ) async => OutputReview.from(
    await _workspace.inspectOutput(
      sessionId: sessionId,
      processingId: processingId,
    ),
  );

  @override
  Future<List<InspectedTag>> inspectTags(String id) async {
    final response = await _workspace.inspectTags(sessionId: id);
    final fields = response['entries'];
    if (fields is! List || fields.length > 301) {
      throw const FormatException('Unexpected file information.');
    }
    return fields.map(InspectedTag.from).toList(growable: false);
  }

  @override
  Future<bool> shareDocument(
    DocumentKind kind,
    Map<String, Object?> document,
  ) async {
    final response = await _workspace.shareDocument(
      kind: kind.name,
      payload: {...document, 'document': kind.name},
    );
    if (response['completed'] is! bool) {
      throw const FormatException('Sharing could not be confirmed.');
    }
    return response['completed'] == true;
  }

  @override
  Future<bool> exportDocument(
    DocumentKind kind,
    Map<String, Object?> document,
  ) async {
    final reply = await _workspace.writeDocument(
      kind: kind.name,
      payload: {...document, 'document': kind.name},
    );
    final saved = reply['completed'];
    if (saved is! bool) {
      throw const FormatException('The save could not be confirmed.');
    }
    return saved;
  }

  @override
  Future<Map<String, Object?>?> importDocument(DocumentKind kind) async {
    if (kind != DocumentKind.cameras && kind != DocumentKind.presets) {
      throw const FormatException('Choose a configuration.');
    }
    final reply = await _workspace.readDocument(kind: kind.name);
    if (reply.length == 1 && reply['canceled'] == true) return null;
    if (reply.length != 1 || !reply.containsKey('document')) {
      throw const FormatException('This configuration could not be read.');
    }
    final result = objectMap(reply['document']);
    if (result['document'] != kind.name) {
      throw const FormatException('This is a different configuration type.');
    }
    return result;
  }

  @override
  Future<MediaSession> executePlan({
    required String sessionId,
    required String planId,
    required int attempt,
    required MetadataPatch patch,
    required String expectedName,
    required String sourceDigest,
    required bool automaticSave,
  }) async {
    final result = MediaSession.decode(
      await _workspace.executePlan(
        sessionId: sessionId,
        planId: planId,
        attempt: attempt,
        patch: patch,
        expectedName: expectedName,
        sourceDigest: sourceDigest,
        automaticSave: automaticSave,
      ),
    );
    if (result.processing?.needsRecheck != false ||
        result.id != sessionId ||
        result.sourceDigest != sourceDigest ||
        result.processing?.planId != planId ||
        result.processing?.outputDigest == null ||
        result.processing?.outputDisplayName != expectedName ||
        result.processing?.metadataPatch?.equivalent(patch) != true) {
      throw const FormatException(
        'The processed copy does not match this edit.',
      );
    }
    return result;
  }

  @override
  Future<MediaSession> verifyReceipt(
    String sessionId,
    String processingId,
  ) async {
    final result = MediaSession.decode(
      await _read(
        _workspace.verifyReceipt(
          sessionId: sessionId,
          processingId: processingId,
        ),
        seconds: 300,
      ),
    );
    if (result.processing?.needsRecheck != false ||
        result.id != sessionId ||
        result.processing?.id != processingId ||
        result.processing?.outputDigest == null ||
        result.sourceDigest == null) {
      throw const FormatException('The saved copy could not be verified.');
    }
    return result;
  }

  @override
  Future<MediaSession?> reconnectOriginal({
    required String sessionId,
    required String sourceDigest,
    required bool photos,
    required String expectedName,
  }) async {
    final reply = await _workspace.reconnectOriginal(
      sessionId: sessionId,
      sourceDigest: sourceDigest,
      photos: photos,
      expectedName: expectedName,
    );
    if (reply.length == 1 && reply['canceled'] == true) return null;
    final result = MediaSession.decode(reply);
    if (result.id.toLowerCase() == sessionId.toLowerCase() ||
        result.sourceDigest != sourceDigest ||
        result.processing != null ||
        result.previous.isNotEmpty) {
      throw const FormatException('Choose the exact original file.');
    }
    return result;
  }

  @override
  Future<Map<String, String>> reserveOutputNames(
    List<String> sessionIds,
  ) async {
    if (sessionIds.isEmpty ||
        sessionIds.length > 100 ||
        sessionIds.map((id) => id.toLowerCase()).toSet().length !=
            sessionIds.length) {
      throw const FormatException('Invalid output name selection.');
    }
    final raw = objectMap(
      await _channel.invokeMethod<Object?>('reserveOutputNames', {
        'sessionIds': sessionIds,
      }),
    );
    return _reservation(raw, sessionIds);
  }

  @override
  Future<Map<String, String>> reserveFilenames(
    Map<String, String> stems,
  ) async {
    if (stems.isEmpty ||
        stems.length > 100 ||
        stems.keys.map((id) => id.toLowerCase()).toSet().length !=
            stems.length ||
        stems.values.any(
          (v) => !validStem(v, maxBytes: reservationStemBytes),
        )) {
      throw const FormatException('Check your filename preview.');
    }
    final result = await _workspace.reserveFilenames(
      selection: {
        'files': [
          for (final e in stems.entries) {'id': e.key, 'stem': e.value},
        ],
      },
    );
    return _reservation(objectMap(result['names']), stems.keys.toList());
  }

  Map<String, String> _reservation(
    Map<String, Object?> raw,
    List<String> sessionIds,
  ) {
    if (raw.length != sessionIds.length || !sessionIds.every(raw.containsKey)) {
      throw const FormatException('Invalid output name reservation.');
    }
    final names = <String, String>{};
    for (final id in sessionIds) {
      final name = raw[id];
      if (name is! String || !validOutputName(name)) {
        throw const FormatException('Invalid output name reservation.');
      }
      names[id] = name;
    }
    if (names.values.map((e) => e.toUpperCase()).toSet().length !=
        names.length) {
      throw const FormatException('Invalid output name reservation.');
    }
    return names;
  }

  @override
  Future<MediaCapabilities> capabilities() async => MediaCapabilities.decode(
    await _read(_channel.invokeMethod<Object?>('capabilities')),
  );
  @override
  Future<List<MediaSession>> listSessions() async {
    final result = await _read(
      _channel.invokeMethod<Object?>('listSessions'),
      seconds: 60,
    );
    if (result is! List || result.length > 100) {
      throw const FormatException('Invalid session history.');
    }
    final sessions = result.map(MediaSession.decode).toList(growable: false);
    final ids = <String>{};
    final outputs = <String>{};
    for (final session in sessions) {
      if (!ids.add(session.id.toLowerCase())) {
        throw const FormatException('Duplicate session identifiers.');
      }
      for (final output in [
        ?session.processing?.id,
        ...session.previous.map((v) => v.id),
      ]) {
        if (!outputs.add(output.toLowerCase())) {
          throw const FormatException('Duplicate copy identifiers.');
        }
      }
    }
    return sessions;
  }

  @override
  Future<MediaSession?> importMedia({required bool photos}) async {
    final result = await _channel.invokeMethod<Object?>(
      photos ? 'importPhotos' : 'importFiles',
    );
    if (result == null) return null;
    final imported = MediaSession.decode(result);
    validateImportedSessions([imported]);
    return imported;
  }

  @override
  Future<MediaSession> process(String sessionId, CameraPatch patch) async =>
      MediaSession.decode(
        await _channel.invokeMethod<Object?>('process', {
          'sessionId': sessionId,
          'patch': patch.toMap(),
        }),
      );
  @override
  Future<bool> exportFiles(
    String sessionId,
    String processingId,
    bool acknowledgeIncomplete,
  ) async {
    final result = objectMap(
      await _channel.invokeMethod<Object?>('exportFiles', {
        'sessionId': sessionId,
        'processingId': processingId,
        'acknowledgeIncomplete': acknowledgeIncomplete,
      }),
    );
    if (result['completed'] is! bool) {
      throw const FormatException('Invalid export response.');
    }
    return result['completed'] as bool;
  }

  @override
  Future<void> cancel() => _channel.invokeMethod<void>('cancel');
  @override
  Future<void> deleteSession(String sessionId) =>
      _channel.invokeMethod<void>('deleteSession', {'sessionId': sessionId});
  @override
  Future<void> clearSessions() => _channel.invokeMethod<void>('clearSessions');
  @override
  Future<Map<String, Object?>?> verifyOriginal(
    String sessionId,
    String processingId,
  ) async {
    final result = await _channel.invokeMethod<Object?>('verifyOriginal', {
      'sessionId': sessionId,
      'processingId': processingId,
    });
    if (result == null) return null;
    final reply = objectMap(result);
    validateComparison(reply);
    return reply;
  }

  @override
  Future<Map<String, Object?>> loadEditorState() async => objectMap(
    await _read(_channel.invokeMethod<Object?>('loadEditorState'), seconds: 60),
  );
  @override
  Future<void> saveEditorState(Map<String, Object?> state) =>
      _channel.invokeMethod<void>('saveEditorState', {'state': state});
  bool _acquiring = false;

  @override
  Future<BatchImport> acquire(
    ImportSource source,
    void Function(ImportProgress) progress,
  ) => _withProgress(
    progress,
    (id) async => BatchImport.decode(
      await _workspace.acquire(requestId: id, source: source.name),
    ),
  );

  @override
  Future<List<FileObservation>> inspectFiles(
    void Function(ImportProgress) onProgress,
  ) => _withProgress(
    onProgress,
    (id) async =>
        FileObservation.decode(await _workspace.inspectFiles(requestId: id)),
  );

  @override
  Future<List<FileObservation>> inspectPhotos(
    void Function(ImportProgress) onProgress,
  ) => _withProgress(
    onProgress,
    (id) async => FileObservation.decode(
      await _workspace.inspectPhotos(requestId: id),
      photos: true,
    ),
  );

  Future<T> _withProgress<T>(
    void Function(ImportProgress) progress,
    Future<T> Function(String) action,
  ) async {
    if (_acquiring) throw PlatformException(code: 'busy');
    _acquiring = true;
    final id = newPlanId().toLowerCase();
    ImportProgress? previous;
    try {
      _channel.setMethodCallHandler((call) async {
        if (call.method != 'workspace.importProgress') {
          throw MissingPluginException();
        }
        final event = ImportProgress.read(call.arguments, id);
        if (_acquiring && event != null && event.follows(previous)) {
          previous = event;
          progress(event);
        }
        return null;
      });
      return await action(id);
    } finally {
      _acquiring = false;
      _channel.setMethodCallHandler(null);
    }
  }

  @override
  Future<BatchImport> importBatch({required bool photos}) =>
      acquire(photos ? ImportSource.original : ImportSource.files, (_) {});
  @override
  Future<MediaSession> processMetadata(
    String sessionId,
    MetadataPatch patch,
  ) async => MediaSession.decode(
    await _channel.invokeMethod<Object?>('processMetadata', {
      'sessionId': sessionId,
      'patch': patch.toMap(),
    }),
  );
  @override
  Future<bool> exportBatch(List<Map<String, Object?>> items) async {
    final result = objectMap(
      await _channel.invokeMethod<Object?>('exportFilesBatch', {
        'items': items,
      }),
    );
    if (result['completed'] is! bool) {
      throw const FormatException('Invalid export response.');
    }
    return result['completed'] as bool;
  }

  @override
  Future<bool> shareFiles(
    String sessionId,
    String processingId,
    bool acknowledgeIncomplete,
  ) async {
    final result = objectMap(
      await _channel.invokeMethod<Object?>('shareFiles', {
        'sessionId': sessionId,
        'processingId': processingId,
        'acknowledgeIncomplete': acknowledgeIncomplete,
      }),
    );
    if (result['completed'] is! bool) {
      throw const FormatException('Invalid share response.');
    }
    return result['completed'] as bool;
  }

  @override
  Future<bool> shareBatch(List<Map<String, Object?>> items) async {
    final result = objectMap(
      await _channel.invokeMethod<Object?>('shareFilesBatch', {'items': items}),
    );
    if (result['completed'] is! bool) {
      throw const FormatException('Invalid share response.');
    }
    return result['completed'] as bool;
  }

  @override
  Future<Map<String, Object?>?> importPreset() async {
    final value = await _channel.invokeMethod<Object?>('importPreset');
    return value == null ? null : objectMap(value);
  }

  @override
  Future<bool> exportPreset(Map<String, Object?> preset) async {
    final reply = objectMap(
      await _channel.invokeMethod<Object?>('exportPreset', {'preset': preset}),
    );
    final done = reply['completed'];
    if (done is! bool) {
      throw const FormatException('The preset export could not be confirmed.');
    }
    return done;
  }

  @override
  Future<void> openICloud() => _channel.invokeMethod<void>('openICloud');
  @override
  Future<void> openUrl(String url) =>
      _channel.invokeMethod<void>('openUrl', {'url': url});
  @override
  Future<void> openSupportEmail() =>
      _channel.invokeMethod<void>('openSupportEmail');
  @override
  Future<Map<String, double>?> openLocationPicker({
    double? latitude,
    double? longitude,
    String appearance = 'system',
  }) async {
    if (!const {'system', 'light', 'dark'}.contains(appearance)) {
      throw const FormatException('Invalid appearance preference.');
    }
    bool validPoint(num lat, num lon) => lat.abs() <= 90 && lon.abs() <= 180;
    if ((latitude != null || longitude != null) &&
        (latitude == null ||
            longitude == null ||
            !validPoint(latitude, longitude))) {
      throw const FormatException('Choose valid coordinates on the map.');
    }
    final result = await _channel.invokeMethod<Object?>(
      'openLocationPicker',
      <String, Object?>{
        'latitude': latitude,
        'longitude': longitude,
        'appearance': appearance,
      },
    );
    if (result == null) return null;
    final map = objectMap(result);
    final lat = map['latitude'], lng = map['longitude'];
    if (lat is! num || lng is! num || !validPoint(lat, lng)) {
      throw const FormatException('Choose valid coordinates on the map.');
    }
    return {'latitude': lat.toDouble(), 'longitude': lng.toDouble()};
  }

  @override
  Future<Map<String, String>?> getHostDevice() async {
    try {
      final result = await _read(
        _channel.invokeMethod<Object?>('getHostDevice'),
        seconds: 5,
      );
      if (result == null) return null;
      return stringMap(result);
    } catch (_) {
      return null;
    }
  }
}

// Render the validated name only in this local job. Shared diagnostics use codes.
String nameConflictMessage(String name) =>
    '$name is taken. Check Files → Processed Media. Move or rename the existing file before retrying.';

const changedSourceMessage =
    'The working file changed. Skip this edit and select the original again.';

String jobError(Object failure, String? reserved) {
  if (failure is PlatformException && failure.code == 'source_changed') {
    return changedSourceMessage;
  }
  if (failure is PlatformException &&
      failure.code == 'name_in_use' &&
      reserved != null &&
      validOutputName(reserved)) {
    return nameConflictMessage(reserved);
  }
  return readableError(failure);
}

String readableError(Object error) {
  if (error is PlatformException) {
    switch (error.code) {
      case 'source_changed':
        return 'The working file changed. Select the original again.';
      case 'canceled':
        return 'Operation canceled. Your original is unchanged.';
      case 'permission':
        return error.message ?? 'Allow access in Settings, then try again.';
      case 'busy':
        return 'Another operation is still finishing. Please wait.';
      case 'integrity':
        final message =
            error.message ??
            'The edited copy failed preservation checks. No output is available.';
        final checks = _integrityCheckSummary(error.details);
        return checks.isEmpty ? message : '$message Checks: $checks.';
      default:
        return error.message ??
            'The media engine could not complete this operation.';
    }
  }
  if (error is FormatException) {
    if (error.message.isNotEmpty &&
        !error.message.contains('Camera readback') &&
        !error.message.contains('Invalid processed session') &&
        !error.message.contains('Incompatible editor state') &&
        !error.message.startsWith('Unexpected character') &&
        !error.message.startsWith('Invalid JSON')) {
      return error.message;
    }
    return 'The media engine returned an invalid response. Restart the app before retrying.';
  }
  if (error is MissingPluginException) {
    return 'The native media engine is unavailable in this build.';
  }
  return 'This operation could not complete. Your original is unchanged. Please retry.';
}

String _integrityCheckSummary(Object? details) {
  if (details is! Map || details['failedChecks'] is! List) return '';
  final raw = details['failedChecks'] as List;
  if (raw.length > 32) return '';
  final known = _knownIntegrityCheckLabels();
  final selected = <String>{};
  for (final id in raw) {
    if (id is String && known.containsKey(id)) selected.add(known[id]!);
  }
  return selected.take(8).join(', ');
}

/// Restores only closed diagnostic labels, never an arbitrary error message.
/// Error history can contain old or externally supplied strings, so a malformed
/// summary is ignored rather than displayed in the reference guide.
List<String> safeIntegrityCheckLabels(String? message) {
  if (message == null || message.length > 4096 || !message.endsWith('.')) {
    return const [];
  }
  const marker = ' Checks: ';
  final start = message.lastIndexOf(marker);
  if (start < 0) return const [];
  final summary = message.substring(start + marker.length, message.length - 1);
  if (summary.isEmpty || summary.length > 1024) return const [];
  final labels = summary.split(', ');
  final known = _knownIntegrityCheckLabels().values.toSet();
  if (labels.length > 8 || labels.any((label) => !known.contains(label))) {
    return const [];
  }
  return List.unmodifiable(labels.toSet());
}

Map<String, String> _knownIntegrityCheckLabels() {
  const labels = {
    'container': 'File format',
    'requested_camera_metadata': 'Camera metadata',
    'requested_metadata': 'Requested metadata',
    'retained_metadata': 'Other file details',
    'retained_metadata_numeric_key': 'Unmapped numbered metadata',
    'retained_metadata_unnamed_key': 'Unnamed metadata',
    'retained_metadata_unrecognized_key': 'Unrecognized metadata field',
    'retained_metadata_location_tuple': 'Unchanged location metadata',
    'retained_location': 'Unchanged location',
    'complete_file_bytes': 'Complete file bytes',
    'image_presentation': 'Image appearance',
    'added_image_fields': 'Added image details',
    'image_properties': 'Unchanged image properties',
    'jpeg_compressed_data': 'JPEG image data',
    'jpeg_retained_blocks': 'Unchanged JPEG blocks',
    'png_compressed_data': 'PNG image data',
    'heic_compressed_items': 'HEIC image data',
    'heic_item_graph': 'HEIC structure',
    'video_track_count': 'Video track count',
    'video_track_inventory': 'Video track inventory',
    'video_duration': 'Video duration',
    'video_compressed_samples': 'Encoded video samples',
    'movie_media_bytes': 'Original recording data',
    'movie_playback_tables': 'Playback settings',
    'requested_movie_dates': 'Video dates',
    'requested_movie_location': 'Video location',
    'requested_movie_removal': 'Removed video details',
    'report_status': 'Processing report status',
    'report_consistency': 'Processing report consistency',
  };
  final known = <String, String>{...labels};
  for (var index = 1; index <= 64; index++) {
    known['video_samples_track_$index'] = 'Track $index encoded media';
  }
  for (final field in metadataFields) {
    known['video_target_${field.key}'] = 'Video ${field.label}';
    known['image_target_${field.key}'] = 'Image ${field.label}';
    known['retained_metadata_field_${field.key}'] = 'Unchanged ${field.label}';
  }
  return known;
}

const _pinVideo =
    "This video's location cannot be changed safely with only a map pin. In Manual editing, set Altitude along with the map location, or select Remove for latitude, longitude, and altitude together.";
const _eraseVideo =
    'This video has ISO location data. To remove its location, select Remove for latitude, longitude, and altitude together.';
const _altitudeVideo =
    'To set altitude on this video, set a map pin or enter both latitude and longitude.';
const _otherVideoLocation =
    'This video has extra metadata that prevents a location change. Leave Location unchanged or choose another video.';
const _timedVideo =
    'This video has a timed metadata track, so its location cannot be changed safely. Leave Location unchanged or choose another video.';

// Exact, public native messages only. Never reflect free-form text from
// the queue or the restored journal into the error guide.
({String summary, String step})? movieLocationHelp(String? message) =>
    switch (message) {
      _pinVideo => (
        summary: 'Check altitude.',
        step: 'Open Manual editing and set Altitude with the map pin. To remove the location, remove latitude, longitude and altitude together.',
      ),
      _eraseVideo => (
        summary: 'Check location.',
        step: 'Open Manual editing and remove latitude, longitude and altitude together. You can also keep the original location.',
      ),
      _altitudeVideo => (
        summary: 'Add a location.',
        step: 'Choose a map pin or set both coordinates in Manual editing. You can also leave Altitude unchanged.',
      ),
      _otherVideoLocation => (
        summary: 'Location is fixed.',
        step: 'This video has extra metadata. Leave Location unchanged or choose another video.',
      ),
      _timedVideo => (
        summary: 'Location is fixed.',
        step: 'This video includes timed data. Leave Location unchanged or choose another video.',
      ),
      _ => null,
    };

/// Simplifies raw engine or validation errors into plain-English, actionable
/// guidance that tells users what went wrong and how to fix it immediately.
String simplifyUserError(String message) {
  final trimmed = message.trim();
  if (trimmed.isEmpty) {
    return 'An unexpected issue occurred. Please check your inputs and try again.';
  }

  if (trimmed == changedSourceMessage) return 'Working file changed.';
  final guidance = movieLocationHelp(trimmed);
  if (guidance != null) return guidance.summary;
  if (trimmed == 'Latitude and Longitude must both be provided together.' ||
      trimmed == 'Latitude and Longitude must both be removed together.') {
    return trimmed;
  }

  // Location / coordinates
  if (trimmed.toLowerCase().contains('latitude') ||
      trimmed.toLowerCase().contains('longitude') ||
      trimmed.toLowerCase().contains('coordinate')) {
    return 'Location coordinates out of range. Latitude must be between -90 and 90, and Longitude between -180 and 180. Tip: tap the map pin to select a location visually.';
  }

  // Altitude
  if (trimmed.toLowerCase().contains('altitude')) {
    return 'Altitude value is out of range. Enter a value between -100,000m and 100,000m, or leave it blank.';
  }

  // Date format & explicit timezone
  if (trimmed.contains('Dates use') ||
      trimmed.contains('Invalid date') ||
      trimmed.contains('dateTimeOriginal') ||
      trimmed.contains('ISO 8601') ||
      trimmed.contains('explicit time zone')) {
    return 'Invalid date format. Use YYYY:MM:DD HH:mm:ss for photos or ISO 8601 with time zone (±HH:MM) for videos, or tap the calendar icon to set dates automatically.';
  }

  if (trimmed.toLowerCase().contains('read back')) {
    return 'The requested metadata could not be confirmed in the processed copy. No output is available. Keep the original and try a supported field or a different source file.';
  }

  // Time zone offset
  if (trimmed.contains('Time zones use') ||
      (trimmed.contains('offset') && trimmed.contains('14-hour'))) {
    return 'Invalid time zone offset. Enter ±HH:MM (e.g. -04:00 or +01:00).';
  }

  // ASCII / character set restrictions in EXIF
  if (trimmed.toLowerCase().contains('ascii') ||
      trimmed.toLowerCase().contains('non-ascii')) {
    return 'Camera tags (make, model, software) only support standard ASCII characters. Please remove emojis, symbols, or special characters.';
  }

  // Field conflict
  if (trimmed.contains('cannot be changed and removed together')) {
    return 'Conflicting field settings: a field cannot be set and removed at the same time. Switch the dropdown to either "Set" or "Remove".';
  }

  // Empty changes
  if (trimmed.contains('Choose at least one metadata change')) {
    return 'No changes selected. Pick a camera profile or edit at least one field before processing.';
  }

  // ISO / exposure numeric bounds
  if (trimmed.toLowerCase().contains('iso') &&
      (trimmed.contains('range') || trimmed.contains('number'))) {
    return 'Invalid ISO value. Enter a whole number between 1 and 65535, or leave it on Auto.';
  }

  // Direction / compass
  if (trimmed.toLowerCase().contains('direction')) {
    return 'Enter a compass direction of 0 or more and less than 360 degrees.';
  }

  // Shutter / exposure time
  if (trimmed.toLowerCase().contains('exposure time') ||
      trimmed.toLowerCase().contains('shutter')) {
    return 'Invalid shutter speed. Enter standard fractions like 1/60, 1/125, or decimal seconds.';
  }

  // Aperture / fNumber
  if (trimmed.toLowerCase().contains('fnumber') ||
      trimmed.toLowerCase().contains('aperture')) {
    return 'Invalid aperture value. Enter a valid f-stop number like 1.8, 2.8, or 4.0.';
  }

  // Numeric fields
  if (trimmed.contains('must be a finite number') ||
      trimmed.contains('needs a whole number')) {
    return '$trimmed Make sure the field contains only numbers without symbols or units.';
  }

  // Keep the distinction between an unready export and an already
  // delivered copy. Preserve the specific batch guidance.
  if (trimmed.contains('Select and process')) {
    return 'Select a file and process a copy before saving it.';
  }

  // Retained / competing metadata integrity conflict
  if (trimmed.toLowerCase().contains('incomplete') &&
      trimmed.toLowerCase().contains('integrity')) {
    return 'Some preservation checks are incomplete, but the processed copy remains available. Review the stated limitations and acknowledge them if you want to export it.';
  }

  if (trimmed.contains('integrity verification failed') ||
      trimmed.contains('retained embedded metadata') ||
      trimmed.contains('Integrity check failed') ||
      trimmed.contains('Integrity verification mismatch') ||
      trimmed.contains('integrity verification mismatch') ||
      trimmed.contains('unqualified media structure') ||
      trimmed.contains('integrity')) {
    return 'The editor could not confirm that the media and unrelated metadata were preserved. No output is available after a failed check. Keep the original, review Details, and retry only if the file and requested fields are supported.';
  }

  if (trimmed.toLowerCase().contains('processing failed') ||
      trimmed.toLowerCase().contains('could not finish creating')) {
    return 'Edit failed.';
  }

  // A failed handoff, existing output or unreadable project can all
  // mention storage without the device actually reporting a full disk.
  if (trimmed.startsWith('Photos could not add the selected copies.')) {
    return 'Photos couldn’t save. Try Files.';
  }
  if (trimmed.contains('already exists')) {
    return 'Copy already exists. Check your results.';
  }
  if (trimmed.contains('local media copy')) {
    return 'Couldn’t open local files.';
  }
  if (trimmed.contains('storage')) {
    return 'Check storage and file access.';
  }

  // Permissions
  if (trimmed.contains('Allow Photos access') ||
      trimmed.contains('Photos permission') ||
      trimmed.contains('permission')) {
    return 'Allow Metadata Editor to access the selected photos or videos in iOS Settings > Privacy & Security > Photos. Full Library Access is optional.';
  }

  // Busy
  if (trimmed.contains('finishing') || trimmed.contains('Wait for')) {
    return 'The media engine is finishing another operation. Please wait a moment.';
  }

  // Unsupported format
  if (trimmed.contains('unsupported') || trimmed.contains('malformed')) {
    return 'This file format or codec is not supported. Please use standard JPEG, PNG, HEIC, MP4, or QuickTime MOV files.';
  }

  return trimmed;
}
