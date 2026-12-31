// Dart · storage.dart · Flutter · local-only preflight and output readback
import 'dart:math';
import 'dart:typed_data';

import '../media_models.dart';
import 'documents.dart';

abstract interface class VersionStore {
  Future<MediaSession> restoreVersion(String sessionId, String processingId);
}

abstract interface class WorkspaceStorage {
  Future<StorageSnapshot> storageSnapshot();
  Future<StorageSnapshot> clearTemporary();
  Future<OutputReview> inspectOutput(String sessionId, String processingId);
}

class StorageSnapshot {
  const StorageSnapshot({
    this.available,
    this.previous = 0,
    this.summaries = 0,
    required this.sources,
    required this.history,
    required this.temporary,
    required this.previews,
    required this.count,
  });
  final int? available;
  final int previous, summaries;
  final int sources, history, temporary, previews, count;
  factory StorageSnapshot.decode(Map<String, Object?> values) {
    int bytes(String key) {
      final v = values[key];
      if (v is! int || v < 0 || v > 0x7FFFFFFFFFFFFFFF) {
        throw const FormatException('Storage information unavailable.');
      }
      return v;
    }

    final n = bytes('count');
    if (n > 100 ||
        (values['previous'] != null && bytes('previous') > bytes('history'))) {
      throw const FormatException('Check the local workspace.');
    }
    return StorageSnapshot(
      available: values['available'] == null ? null : bytes('available'),
      sources: bytes('sources'),
      history: bytes('history'),
      previous: values['previous'] == null ? 0 : bytes('previous'),
      summaries: values['summaries'] == null ? 0 : bytes('summaries'),
      temporary: bytes('temporary'),
      previews: bytes('previews'),
      count: n,
    );
  }
}

class OutputReview {
  const OutputReview(this.tags, this.preview);
  final List<InspectedTag> tags;
  final Uint8List? preview;
  factory OutputReview.from(Map<String, Object?> map) {
    final rows = map['entries'], preview = map['preview'];
    if (rows is! List ||
        rows.length > 301 ||
        (preview != null &&
            (preview is! Uint8List ||
                preview.isEmpty ||
                preview.length > 2 * 1024 * 1024))) {
      throw const FormatException('The output details could not be read.');
    }
    return OutputReview(
      rows.map(InspectedTag.from).toList(growable: false),
      preview as Uint8List?,
    );
  }
}

class SpaceEstimate {
  SpaceEstimate(Iterable<MediaSession> files, {required this.autoSave})
    : output = files.fold(0, (n, item) => n + item.inspection.byteCount),
      largest = files.fold(0, (n, item) => max(n, item.inspection.byteCount));
  final int output, largest;
  final bool autoSave;
  // Allow for the permanent copy, optional Files copy and one active staging file.
  int get working => output * (autoSave ? 2 : 1) + largest;
  bool low(int? available) => available != null && available < working;
}

String readableSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}
