// Dart · preferences.dart · Flutter · defaults apply to new drafts, never stored jobs
import 'workspace/delivery.dart';
import 'workspace/filenames.dart';

class EditorPreferences {
  const EditorPreferences({
    this.haptics = true,
    this.reduceMotion = false,
    this.removeLocation = false,
    this.randomDates = true,
    this.imperial = false,
    this.compass = false,
    this.useLastRanges = false,
    this.preset,
    this.destination = Destination.files,
    this.names = const NameOptions(),
    this.reviewFirst = false,
    this.expandChecks = false,
    this.pauseOnError = false,
    this.confirmSave = false,
    this.showUnchanged = false,
  });
  final bool haptics,
      reduceMotion,
      removeLocation,
      randomDates,
      imperial,
      compass,
      useLastRanges,
      reviewFirst,
      expandChecks,
      pauseOnError,
      confirmSave,
      showUnchanged;
  final String? preset;
  final Destination destination;
  final NameOptions names;

  Map<String, Object?> toMap() => {
    'v': 1,
    'haptics': haptics,
    'reduceMotion': reduceMotion,
    'removeLocation': removeLocation,
    'randomDates': randomDates,
    'imperial': imperial,
    'compass': compass,
    'useLastRanges': useLastRanges,
    'preset': preset,
    'destination': destination.name,
    'names': names.toMap(),
    'reviewFirst': reviewFirst,
    'expandChecks': expandChecks,
    'pauseOnError': pauseOnError,
    'confirmSave': confirmSave,
    'showUnchanged': showUnchanged,
  };

  factory EditorPreferences.from(Object? raw) {
    if (raw is! Map || raw['v'] != 1) return const EditorPreferences();
    final dest = Destination.values
        .where(
          (e) => e != Destination.automatic && e.name == raw['destination'],
        )
        .firstOrNull;
    final id = raw['preset'];
    var names = const NameOptions();
    if (raw['names'] != null) {
      try {
        names = NameOptions.decode(raw['names']);
      } on FormatException {
        // Invalid values cannot supply a path or silently enable another template.
      }
    }
    return EditorPreferences(
      haptics: raw['haptics'] != false,
      reduceMotion: raw['reduceMotion'] == true,
      randomDates: raw['randomDates'] != false,
      removeLocation: raw['removeLocation'] == true,
      compass: raw['compass'] == true,
      imperial: raw['imperial'] == true,
      useLastRanges: raw['useLastRanges'] == true,
      preset: id is String && id.isNotEmpty && id.length <= 128 ? id : null,
      destination: dest ?? Destination.files,
      names: names,
      reviewFirst: raw['reviewFirst'] == true,
      expandChecks: raw['expandChecks'] == true,
      pauseOnError: raw['pauseOnError'] == true,
      confirmSave: raw['confirmSave'] == true,
      showUnchanged: raw['showUnchanged'] == true,
    );
  }

  EditorPreferences changing(String field, Object? value) {
    final map = toMap();
    if (field == 'v' || !map.containsKey(field)) {
      throw ArgumentError.value(field);
    }
    map[field] = value;
    return EditorPreferences.from(map);
  }
}
