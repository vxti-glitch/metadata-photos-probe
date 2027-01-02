// Dart · inspection.dart · Flutter · keep source evidence separate from draft values
import 'dart:convert';

import '../media_models.dart';
import '../metadata_patch.dart';
import 'documents.dart';
import 'observation.dart';

class TagEvidence {
  const TagEvidence(
    this.key,
    this.tag,
    this.description,
    this.editable, {
    this.category,
  });
  final String key;
  final InspectedTag tag;
  final String description;
  final bool editable;
  final String? category;
  String get label =>
      metadataFields.where((f) => f.key == key).firstOrNull?.label ?? tag.name;
  bool contains(String word) => [
    key,
    label,
    tag.group,
    tag.name,
    tag.value,
    description,
  ].any((s) => s.toLowerCase().contains(word.trim().toLowerCase()));
}

class Inspection {
  Inspection(MediaSession session, this.allowed, [this.extra = const []])
    : source = InspectionSubject.project(session),
      scanFailed = false;
  Inspection.incomplete(MediaSession session, this.allowed)
    : source = InspectionSubject.project(session),
      extra = const [],
      scanFailed = true;
  Inspection.observe(FileObservation file)
    : source = InspectionSubject.file(file),
      scanFailed = false,
      allowed = const {},
      extra = file.tags;
  final InspectionSubject source;
  final Set<String> allowed;
  final List<InspectedTag> extra;
  final bool scanFailed;
  late final bool limited = extra.any(
    (e) => e.group == 'Inspection' && e.name == 'Limit',
  );
  bool get partial => scanFailed || limited;
  String? get warning => scanFailed
      ? 'Incomplete report. Some tags could not be inspected.'
      : limited
      ? 'Incomplete report. Additional tags were omitted.'
      : null;

  static const explanations = {
    'make': 'Manufacturer recorded in the file.',
    'model': 'The device name stored in the camera tags.',
    'lensModel':
        'The lens description. Editing it leaves perspective unchanged.',
    'fNumber': 'A lower f-number indicates a wider aperture.',
    'focalLength': 'The physical focal length in millimeters.',
    'focalLength35mm':
        'The focal length on a 35 mm camera with a similar field of view.',
    'iso': 'The recorded sensitivity setting.',
    'exposureTime': 'The time the shutter was open, in seconds.',
    'exposureCompensation': 'Brightness offset in exposure values.',
    'dateTimeOriginal': 'Capture time, which can differ from import time.',
    'offsetTimeOriginal': 'The difference between capture time and UTC.',
    'movieCreateDate': 'The creation timestamp recorded in the movie header.',
    'trackCreateDate': 'Creation time recorded for a track in the movie.',
    'imageDirection': 'The camera heading in degrees. Only headings confirmed relative to true north can be copied.',
    'orientation': 'Display orientation recorded with the pixels.',
    'depth': 'Reported precision of each color component.',
    'profileName': 'The profile the viewer uses to interpret color.',
    'Nominal frame rate':
        'Reported by the video track. Variable frame rates can differ.',
    'Codec': 'The format of the recorded stream. Changing tags does not re-encode it.',
    'latitude': 'Signed degrees north or south of the equator.',
    'longitude': 'Signed degrees east or west of the prime meridian.',
    'software': 'The software recorded in the file.',
    'artist': 'The artist or performer named in the file.',
    'comments': 'XPComment in photos or the QuickTime comment in movies. Separate EXIF UserComment and XMP entries remain unchanged.',
    'author': 'XPAuthor in photos or the QuickTime author in movies. Independent of artist.',
    'userComment': 'A separate EXIF annotation. Read-only in this version.',
    'whiteBalance':
        'Auto or manual at capture. Changing the tag never recolors an image.',
    'rating': 'Photo rating from one to five stars. Separate percentage and XMP ratings remain unchanged.',
    'Location': 'File coordinates can differ from the place shown by Photos.',
    'Embedded preview':
        'A smaller embedded image may contain details outside editable fields.',
  };

  static String canonical(String raw) {
    final normal = raw
        .toLowerCase()
        .split(RegExp('[:/]'))
        .last
        .replaceAll(RegExp('[^a-z0-9]'), '');
    const aliases = {
      'lens': 'lensModel',
      'isospeedratings': 'iso',
      'photographicsensitivity': 'iso',
      'datetime': 'modifyDate',
      'datetimedigitized': 'createDate',
      'creationdate': 'dateTimeOriginal',
      'focallengthin35mmfilm': 'focalLength35mm',
      'exposurebiasvalue': 'exposureCompensation',
      'exposurebias': 'exposureCompensation',
      'focallenin35mmfilm': 'focalLength35mm',
      'gpslatitude': 'latitude',
      'gpslongitude': 'longitude',
      'gpsaltitude': 'altitude',
      'gpsimgdirection': 'imageDirection',
      'imgdirection': 'imageDirection',
      'imagedirection': 'imageDirection',
      'comapplequicktimemake': 'make',
      'comapplequicktimemodel': 'model',
      'comapplequicktimesoftware': 'software',
      'comapplequicktimelensmodel': 'lensModel',
      'tiffmake': 'make',
      'tiffmodel': 'model',
      'usercomment': 'userComment',
      'xpcomment': 'comments',
      'xpauthor': 'author',
      'xptitle': 'title',
      'xpkeywords': 'keywords',
      'comapplequicktimeauthor': 'author',
      'comapplequicktimecomment': 'comments',
      'comapplequicktimeartist': 'artist',
      'comapplequicktimedescription': 'description',
      'imagedescription': 'description',
    };
    return aliases[normal] ??
        metadataFields
            .where((field) => field.key.toLowerCase() == normal)
            .firstOrNull
            ?.key ??
        raw;
  }

  static String? privacyCategory(String category, String key) {
    final name = '$category $key'.toLowerCase();
    if (RegExp(
      'latitude|longitude|place|gps|location|altitude|direction|iso6709|city|country|longitude',
    ).hasMatch(name)) {
      return 'Location';
    }
    if (RegExp(
      'serial|hardware|identifier|lens|makernote|hostcomputer|software|camera|proprietary|model|uniqueid|manufacturer| make',
    ).hasMatch(name)) {
      return 'Device and software';
    }
    if (RegExp('date|creationtime|timestamp|captured|offsettime')
            .hasMatch(key.toLowerCase()) ||
        category == 'Dates' ||
        category == 'Video dates') {
      return 'Dates';
    }
    if (RegExp(
      'rating|caption|artist|owner|author|copyright|comment|title|description|user|creator|keyword|person|faces',
    ).hasMatch(name)) {
      return 'Personal text';
    }
    if (RegExp('preview|embedded|auxiliary|depth|portrait|disparity')
        .hasMatch(name)) {
      return 'Previews and extra images';
    }
    return null;
  }

  static final fieldIndex = {
    for (final field in metadataFields) field.key: field,
  };
  late final Map<String, String> canonicalValues = reportedValues(
    source.metadata,
    source.location,
    details: source.details,
  );

  static Map<String, String> reportedValues(
    Map<String, String> metadata,
    Map<String, Object?>? gps, {
    Map<String, String> details = const {},
  }) {
    final result = <String, String>{};
    for (final raw in {...details, ...metadata}.entries) {
      final key = canonical(raw.key);
      if (fieldIndex.containsKey(key)) result.putIfAbsent(key, () => raw.value);
    }
    for (final pair in metadata.entries) {
      if (fieldIndex.containsKey(pair.key)) result[pair.key] = pair.value;
    }
    if (gps?['state'] == 'present') {
      for (final k in ['latitude', 'longitude']) {
        final value = gps?[k];
        if (value is num && value.isFinite) result[k] = value.toString();
      }
    }
    return result;
  }

  // AVFoundation reports presentation size after applying the track's
  // transform. Do not pick an arbitrary view for multi-angle movies.
  late final InspectedTag? presentation = _movieSize();
  InspectedTag? _movieSize() {
    if (source.image) return null;
    final group = RegExp(r'^Track [1-9][0-9]* · vide$');
    final video = extra.where((e) => group.hasMatch(e.group));
    if (video.map((e) => e.group).toSet().length != 1) return null;
    final dimensions = video.where((e) => e.name == 'Dimensions');
    if (dimensions.length != 1) return null;
    final size = dimensions.single;
    return RegExp(r'^[1-9][0-9]{0,8} × [1-9][0-9]{0,8}$').hasMatch(size.value)
        ? size
        : null;
  }

  bool isPresentationDetail(TagEvidence e) =>
      presentation != null &&
      e.tag.group == presentation!.group &&
      e.tag.name == presentation!.name;

  late final List<TagEvidence> fields = _fields();
  List<TagEvidence> _fields() {
    final i = source;
    final fields = <TagEvidence>[];
    void append(
      String category,
      String key,
      String value, {
      bool target = false,
      String? label,
    }) {
      final id = canonical(key);
      final canEdit = target && allowed.contains(id);
      fields.add(
        TagEvidence(
          id,
          InspectedTag(category, label ?? key, value),
          explanations[id] ??
              (canEdit
                  ? 'This tag can be changed on a new copy.'
                  : 'This field is shown for reference.'),
          canEdit,
          category: privacyCategory(category, key),
        ),
      );
    }

    append('File', 'Filename', source.displayName);
    append('File', 'Imported from', source.origin);
    append('File', 'Format', i.format);
    append('File', 'Size', '${i.sizeLabel} · ${i.byteCount} bytes');
    final w = int.tryParse(i.structure['width'] ?? '');
    final h = int.tryParse(i.structure['height'] ?? '');
    if (presentation case final InspectedTag video) {
      append('File', 'Dimensions', video.value);
    } else if (w != null && h != null && w > 0 && h > 0) {
      append('File', 'Dimensions', '$w × $h');
      if (i.image) {
        append(
          'File',
          'Resolution',
          '${(w * h / 1000000).toStringAsFixed(2)} MP',
        );
      }
    }
    for (final e in canonicalValues.entries) {
      append(fieldIndex[e.key]?.group ?? 'Tags', e.key, e.value, target: true);
    }
    final location = i.location;
    if (location?['summary'] is String && location?['state'] != 'notFound') {
      append('Location', 'Location', location!['summary'] as String);
    }
    for (final map in [i.metadata, source.details]) {
      for (final e in map.entries) {
        if (map != i.metadata && i.metadata[e.key] == e.value) continue;
        if ((e.key == canonical(e.key) || e.key == 'lens') &&
            canonicalValues[canonical(e.key)] == e.value) {
          continue;
        }
        append(i.image ? 'Container' : 'QuickTime', e.key, e.value);
      }
    }
    for (final e in i.structure.entries) {
      append('Structure', e.key, e.value);
    }
    for (final e in extra) {
      append(e.group, e.name, e.value);
    }
    for (final line in source.notes) {
      append('Inspection', 'Note', line);
    }
    return List.unmodifiable(fields);
  }

  late final Map<String, List<TagEvidence>> repeated = _repeated();
  Map<String, List<TagEvidence>> _repeated() {
    final grouped = <String, List<TagEvidence>>{};
    for (final evidence in fields) {
      if (!fieldIndex.containsKey(evidence.key)) continue;
      (grouped[evidence.key] ??= []).add(evidence);
    }
    grouped.removeWhere((key, list) => list.length < 2);
    return grouped;
  }

  // Apple presents GPS magnitudes alongside separate hemisphere/altitude
  // references. ImageIO can also expose XMP as degrees,minutes[,...]N/S/E/W.
  // Keep the actual displayed values and normalize only for conflict checks.
  static const _axes = {'latitude', 'longitude'};
  static final _degrees = RegExp(
    r'^(\d{1,3}(?:\.\d+)?)(?:\s*,\s*(\d{1,2}(?:\.\d+)?)(?:\s*,\s*(\d{1,2}(?:\.\d+)?))?)?\s*([NSEW])$',
    caseSensitive: false,
  );
  static String _tagName(String value) => value
      .toLowerCase()
      .split(RegExp('[:/]'))
      .last
      .replaceFirst(RegExp('^gps'), '');
  late final Map<(String, String), Set<String>> _refs = _references();
  Map<(String, String), Set<String>> _references() {
    final refs = <(String, String), Set<String>>{};
    for (final tag in extra) {
      final key = _tagName(tag.name);
      if (key.endsWith('ref')) {
        (refs[(tag.group, key)] ??= {}).add(tag.value.trim().toUpperCase());
      }
    }
    return refs;
  }

  Object _reading(TagEvidence item, MetadataField field) {
    final text = item.tag.value.trim();
    if (!field.numeric) return text;
    final key = item.key;
    final refs =
        _refs[(item.tag.group, '${_tagName(item.tag.name)}ref')] ??
        const <String>{};
    if (refs.length > 1 && (key == 'altitude' || _axes.contains(key))) {
      return (text, 'ambiguous reference');
    }
    final ref = refs.firstOrNull;
    num value;
    final axis = _axes.contains(key);
    final parts = axis ? _degrees.firstMatch(text) : null;
    String? hemisphere = ref;
    if (parts != null) {
      final degrees = double.parse(parts[1]!);
      final minutes = double.parse(parts[2] ?? '0');
      final seconds = double.parse(parts[3] ?? '0');
      hemisphere = parts[4]!.toUpperCase();
      if (minutes >= 60 ||
          seconds >= 60 ||
          (parts[2] != null && parts[1]!.contains('.')) ||
          (parts[3] != null && parts[2]!.contains('.')) ||
          (ref != null && ref != hemisphere)) {
        return (text, ref);
      }
      value = degrees + minutes / 60 + seconds / 3600;
    } else {
      try {
        value = MetadataPatch.parseField(field, text) as num;
      } on FormatException {
        return text;
      }
    }
    if (axis && hemisphere != null) {
      final pair = key == 'latitude' ? 'NS' : 'EW';
      if (value < 0 || (hemisphere != pair[0] && hemisphere != pair[1])) {
        return (text, ref);
      }
      if (hemisphere == pair[1]) value = -value;
    } else if (key == 'altitude' && ref != null) {
      if (value < 0 || (ref != '0' && ref != '1')) return (text, ref);
      if (ref == '1') value = -value;
    } else if ((axis || key == 'altitude') && item.tag.group == 'GPS') {
      return (text, 'missing reference');
    }
    // Match MetadataValue.text (%.12g). Never round the value copied or
    // change the media integrity verifier's tolerances.
    return value == 0 ? 0 : double.parse(value.toStringAsPrecision(12));
  }

  late final Map<String, bool> _conflicts = {
    for (final entry in repeated.entries)
      entry.key:
          entry.value
              .map((item) => _reading(item, fieldIndex[entry.key]!))
              .toSet()
              .length >
          1,
  };
  bool differs(String key) => _conflicts[key] ?? false;

  // The writer emits GPSImgDirectionRef=T. Copying a magnetic bearing
  // unchanged would change its meaning. Keep the original available to read.
  late final bool _trueHeading = _hasTrueHeading();
  bool _hasTrueHeading() {
    final refs = _refs.entries.where(
      (e) => e.key.$2 == 'imgdirectionref' || e.key.$2 == 'imagedirectionref',
    );
    return refs.isNotEmpty &&
        refs.every((e) => e.value.length == 1 && e.value.single == 'T');
  }

  bool canTransfer(String key, Set<String> target) {
    bool available(String k) =>
        allowed.contains(k) &&
        target.contains(k) &&
        canonicalValues.containsKey(k) &&
        !differs(k);
    if (scanFailed || !available(key)) return false;
    if (key == 'imageDirection') return _trueHeading;
    if (_axes.contains(key)) {
      return (source.location == null ||
              source.location!['state'] == 'present') &&
          _axes.every(available);
    }
    return true;
  }

  bool get competing =>
      source.structure['competingMetadata'] == 'true' ||
      source.notes.any(
        (n) => RegExp(
          'competing|additional xmp|additional png',
          caseSensitive: false,
        ).hasMatch(n),
      );
  bool get timedLocation =>
      extra.any(
        (e) =>
            e.group.startsWith('Track ') &&
            e.name == 'Media type' &&
            const {'meta', 'mdta'}.contains(e.value.trim()),
      ) ||
      (source.structure['trackTypes'] ?? '')
          .split(',')
          .any((x) => ['meta', 'mdta'].contains(x.trim())) ||
      source.notes.any((n) => n.toLowerCase().contains('timed metadata'));
  bool get hasSensitive => fields.any((e) => e.category != null);
  static const _scope =
      'Readable original tags only. Opaque and unsupported stores may contain more information.';
  Map<String, Object> get report => {
    'document': DocumentKind.reportJSON.name,
    'version': 1,
    if (source.readOnly) 'readOnly': true,
    if (partial) 'partial': true,
    'fields': [
      for (final e in fields)
        {
          ...e.tag.toMap(),
          'editable': e.editable,
          if (e.category != null) 'privacy': e.category,
        },
    ],
    'possibleConflicts': [
      for (final k in repeated.keys)
        if (differs(k)) k,
    ],
    'additionalStores': competing,
    'timedMetadata': timedLocation,
    'scope': [if (warning case final String message) message, _scope].join(' '),
  };
  List<String> get lines => [
    'Metadata Editor · Original file report',
    if (warning case final String message) message,
    ...fields.map((e) => '${e.tag.group} · ${e.tag.name} — ${e.tag.value}'),
    if (competing) 'Additional metadata stores detected.',
    if (timedLocation) 'Timed track detected.',
    for (final k in repeated.keys)
      if (differs(k)) 'Check multiple values for $k.',
    _scope,
  ];
  String jsonText() => const JsonEncoder.withIndent('  ').convert(report);

  Map<String, Object> copyValues(Set<String> keys, Set<String> target) {
    final values = <String, Object>{};
    for (final key in keys) {
      if (!canTransfer(key, target)) {
        throw const FormatException(
          'Only compatible, unambiguous values can be copied.',
        );
      }
      values[key] = MetadataPatch.parseField(
        fieldIndex[key]!,
        canonicalValues[key]!,
      );
    }
    final problem = MetadataPatch(values: values).validate();
    if (problem != null) throw FormatException(problem);
    return values;
  }
}
