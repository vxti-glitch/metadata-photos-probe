// Dart · observation.dart · Flutter · inspection-only selections never enter edit history
import 'dart:typed_data';

import '../media_models.dart';
import 'acquisition.dart';
import 'documents.dart';

abstract interface class PhotoObserver {
  Future<List<FileObservation>> inspectPhotos(
    void Function(ImportProgress) onProgress,
  );
}

abstract interface class FileObserver {
  Future<List<FileObservation>> inspectFiles(
    void Function(ImportProgress) onProgress,
  );
}

/// There is deliberately no session ID usable for edits, full media path,
/// save receipt, or optional editable kind on an inspection-only record.
class FileObservation {
  const FileObservation._(
    this.id,
    this.name,
    this.format,
    this.image,
    this.bytes,
    this.tags,
    this.preview,
    this.component,
  );
  final String? component;
  bool get fromPhotos => component != null;
  final String id, name, format;
  final bool image;
  final int bytes;
  final List<InspectedTag> tags;
  final Uint8List? preview;

  static List<FileObservation> decode(
    Map<String, Object?> reply, {
    bool photos = false,
  }) {
    const issue = FormatException(
      'Could not verify the file report. Select the file again.',
    );
    final raw = reply['reports'];
    if (reply.length != 1 || raw is! List || raw.length > 2) throw issue;
    final ids = <String>{};
    final list = <FileObservation>[];
    for (final item in raw) {
      final value = objectMap(item);
      final id = requiredString(value, 'id'),
          name = requiredString(value, 'name'),
          format = requiredString(value, 'format');
      final image = value['image'],
          size = value['byteCount'],
          fields = value['entries'],
          preview = value['preview'];
      if (value.length != (preview == null ? 6 : 7) ||
          !ids.add(id) ||
          !RegExp(r'^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$')
              .hasMatch(id) ||
          name.isEmpty ||
          name.length > 512 ||
          name == '.' ||
          name == '..' ||
          RegExp(r'[/\\\x00-\x1F\x7F]').hasMatch(name) ||
          format.isEmpty ||
          format.length > 128 ||
          RegExp(r'[/\\\x00-\x1F\x7F]').hasMatch(format) ||
          image is! bool ||
          size is! int ||
          size < 1 ||
          size > 4294967296 ||
          fields is! List ||
          fields.length > 301 ||
          (preview != null && (preview is! Uint8List || !_png(preview)))) {
        throw issue;
      }
      final tags = fields.map(InspectedTag.from).toList(growable: false);
      final units = tags.fold<int>(
        0,
        (total, tag) =>
            total + tag.name.length + tag.value.length + tag.group.length,
      );
      if (units > 139264) throw issue;
      String? component;
      if (photos) {
        final parts = tags.where(
          (t) => t.group == 'Photos library' && t.name == 'Component',
        );
        if (parts.length != 1) throw issue;
        component = parts.single.value;
        if (raw.length == 2) {
          final still = list.isEmpty;
          if (image != still ||
              component !=
                  (still ? 'Live Photo · Still' : 'Live Photo · Motion')) {
            throw issue;
          }
        } else if (component != (image ? 'Original photo' : 'Original video')) {
          throw issue;
        }
      }
      list.add(
        FileObservation._(
          id,
          name,
          format,
          image,
          size,
          List.unmodifiable(tags),
          preview as Uint8List?,
          component,
        ),
      );
    }
    return List.unmodifiable(list);
  }

  static bool _png(Uint8List data) {
    if (data.length < 33 || data.length > 2097152) return false;
    const prefix = [
      137,
      80,
      78,
      71,
      13,
      10,
      26,
      10,
      0,
      0,
      0,
      13,
      73,
      72,
      68,
      82,
    ];
    for (int i = 0; i < prefix.length; i++) {
      if (data[i] != prefix[i]) return false;
    }
    final bytes = ByteData.sublistView(data);
    return [
      bytes.getUint32(16),
      bytes.getUint32(20),
    ].every((n) => n > 0 && n <= 512);
  }
}

class InspectionSubject {
  InspectionSubject.project(MediaSession value)
    : session = value,
      observation = null;
  InspectionSubject.file(FileObservation value)
    : session = null,
      observation = value;
  final MediaSession? session;
  final FileObservation? observation;
  bool get readOnly => observation != null;
  String get id => session?.id ?? observation!.id;
  String get displayName => session?.displayName ?? observation!.name;
  String get origin =>
      session?.origin ??
      (observation!.fromPhotos ? 'Photos original' : 'Files');
  String get format => session?.inspection.kind.label ?? observation!.format;
  int get byteCount => session?.inspection.byteCount ?? observation!.bytes;
  String get sizeLabel => sizeForBytes(byteCount);
  bool get image => session?.inspection.kind.isImage ?? observation!.image;
  Map<String, String> get details => session?.details ?? const {};
  Map<String, String> get metadata => session?.inspection.metadata ?? const {};
  Map<String, Object?>? get location => session?.inspection.location;
  Iterable<String> get notes => session == null
      ? const []
      : {...session!.notes, ...session!.inspection.notes};
  late final Map<String, String> structure =
      session?.inspection.structure ??
      {
        for (final tag in observation!.tags)
          if (tag.group == 'Image' &&
              {'PixelWidth', 'PixelHeight'}.contains(tag.name))
            (tag.name == 'PixelWidth' ? 'width' : 'height'): tag.value,
      };
}
