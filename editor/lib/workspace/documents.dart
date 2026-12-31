// Dart · documents.dart · Flutter · typed offline metadata and configuration documents
import '../media_models.dart';

enum DocumentKind { reportJSON, reportText, cameras, presets, diagnostics }

abstract interface class DocumentExchange {
  Future<List<InspectedTag>> inspectTags(String id);
  Future<bool> exportDocument(DocumentKind kind, Map<String, Object?> document);
  Future<Map<String, Object?>?> importDocument(DocumentKind kind);
}

abstract interface class DocumentSharing {
  Future<bool> shareDocument(DocumentKind kind, Map<String, Object?> document);
}

class InspectedTag {
  const InspectedTag(this.group, this.name, this.value);
  final String group, name, value;

  factory InspectedTag.from(Object? raw) {
    final d = objectMap(raw);
    final tag = InspectedTag(
      requiredString(d, 'group'),
      requiredString(d, 'name'),
      requiredString(d, 'value'),
    );
    if (d.length != 3 ||
        tag.group.isEmpty ||
        tag.group.length > 132 ||
        tag.name.isEmpty ||
        tag.name.length > 256 ||
        tag.value.length > 4096) {
      throw const FormatException('This tag could not be read.');
    }
    return tag;
  }
  Map<String, String> toMap() => {'group': group, 'name': name, 'value': value};
}
