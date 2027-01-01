// Dart · generation.dart · Flutter · bounded wall-clock sampling and lens choices
import 'dart:math';

import '../media_models.dart';
import '../metadata_dates.dart';
import '../metadata_patch.dart';

/// A syntactically valid saved interval may contain no unambiguous local time.
class UnavailableCaptureTime extends FormatException {
  const UnavailableCaptureTime()
    : super('Choose a time outside the local clock change.');
}

class CaptureWindow {
  const CaptureWindow(
    this.start,
    this.end, {
    this.firstMinute = 0,
    this.lastMinute = 1439,
  });
  final DateTime start, end;
  final int firstMinute, lastMinute;
  static DateTime _day(DateTime d) => DateTime.utc(d.year, d.month, d.day);
  String? validate() {
    if (start.year < 1900 ||
        end.year > 2100 ||
        _day(start).isAfter(_day(end))) {
      return 'Choose dates in order between 1900 and 2100.';
    }
    if (firstMinute < 0 || lastMinute > 1439 || lastMinute < firstMinute) {
      return 'Choose an end time at or after the start time.';
    }
    return null;
  }

  Map<String, Object> toMap() => {
    'first': _day(start).toIso8601String(),
    'last': _day(end).toIso8601String(),
    'from': firstMinute,
    'until': lastMinute,
  };
  factory CaptureWindow.decode(Object? input) {
    final data = objectMap(input);
    DateTime date(String name) {
      final s = requiredString(data, name);
      final d = DateTime.tryParse(s);
      if (d == null || _day(d).toIso8601String() != s) {
        throw const FormatException('Check the date interval.');
      }
      return d;
    }

    if (data['from'] is! int || data['until'] is! int) {
      throw const FormatException('Check the time interval.');
    }
    final result = CaptureWindow(
      date('first'),
      date('last'),
      firstMinute: data['from'] as int,
      lastMinute: data['until'] as int,
    );
    final error = result.validate();
    if (error != null) throw FormatException(error);
    return result;
  }
  DateTime sample(Random random) {
    final error = validate();
    if (error != null) throw FormatException(error);
    final count = _day(end).difference(_day(start)).inDays + 1;
    for (var attempt = 0; attempt < 30; attempt++) {
      final day = _day(start).add(Duration(days: random.nextInt(count)));
      final minute = firstMinute + random.nextInt(lastMinute - firstMinute + 1);
      final result = checkedLocalTime(
        day,
        minute ~/ 60,
        minute % 60,
        random.nextInt(60),
      );
      if (result != null) return result;
    }
    throw const UnavailableCaptureTime();
  }
}

DateTime? checkedLocalTime(
  DateTime day,
  int hour,
  int minute, [
  int second = 0,
]) {
  final wall = DateTime.utc(day.year, day.month, day.day, hour, minute, second);
  final offsets = <Duration>{
    for (final h in [-36, 0, 36])
      wall.add(Duration(hours: h)).toLocal().timeZoneOffset,
  };
  final candidates = <DateTime>[];
  for (final zone in offsets) {
    final d = wall.subtract(zone).toLocal();
    if (d.year == day.year &&
        d.month == day.month &&
        d.day == day.day &&
        d.hour == hour &&
        d.minute == minute &&
        d.second == second) {
      candidates.add(d);
    }
  }
  return candidates.length == 1 ? candidates.single : null;
}

class SamplingOptions {
  const SamplingOptions({
    this.window,
    this.lenses = const [],
    this.software = const [],
    this.direction,
  });
  final CaptureWindow? window;
  final List<String> lenses;
  final List<String> software;
  final double? direction;
  Map<String, Object?> toMap() => {
    if (window != null) 'window': window!.toMap(),
    'lenses': lenses,
    'software': software,
    if (direction != null) 'direction': direction,
  };
  factory SamplingOptions.decode(Object? input) {
    final data = objectMap(input);
    final angle = data['direction'];
    if (angle != null && angle is! num) {
      throw const FormatException('Check the direction.');
    }
    final options = SamplingOptions(
      window: data['window'] == null
          ? null
          : CaptureWindow.decode(data['window']),
      lenses: strings(data['lenses'] ?? []),
      software: strings(data['software'] ?? []),
      direction: (angle as num?)?.toDouble(),
    );
    final error = options.validate();
    if (error != null) throw FormatException(error);
    return options;
  }
  String? validate() {
    if (lenses.length > 100 ||
        lenses.toSet().length != lenses.length ||
        lenses.any(
          (s) => !RegExp(r'^[a-z0-9-]{1,100}/[a-z0-9-]{1,40}$').hasMatch(s),
        )) {
      return 'Choose up to 100 different cameras.';
    }
    return softwareProblem ?? directionProblem ?? window?.validate();
  }

  String? get softwareProblem {
    if (software.length > 40 ||
        software.any(
          (s) =>
              s.isEmpty ||
              s.length > 70 ||
              s.contains(RegExp(r'[\x00-\x1f\x7f]')),
        )) {
      return 'Enter up to 40 software choices with up to 70 characters each.';
    }
    return null;
  }

  String? get directionProblem {
    if (direction != null &&
        (!direction!.isFinite || direction! < 0 || direction! > 359.999999)) {
      return 'Direction must be 0 to 359.999999 degrees.';
    }
    return null;
  }
}

const linkedCameraFields = {
  'make',
  'model',
  'lensMake',
  'lensModel',
  'hostComputer',
  'fNumber',
  'focalLength35mm',
  'focalLength',
};
const linkedDateFields = {
  ...movieDateKeys,
  'createDate',
  'modifyDate',
  'dateTimeOriginal',
  'offsetTime',
  'offsetTimeOriginal',
  'offsetTimeDigitized',
};
const linkedLocationFields = {
  'latitude',
  'longitude',
  'imageDirection',
  'altitude',
};

/// A relative clock correction is computed from each source separately.
/// A missing original stays absent and offsets retain their original meaning.
MetadataPatch shiftOriginals(
  MediaSession session,
  Duration amount,
  Set<String> supported,
) {
  final values = <String, Object>{};
  for (final key in {...sharedDateOffsets.keys, ...movieDateKeys}) {
    final stamp = session.inspection.metadata[key];
    if (stamp == null || !supported.contains(key)) continue;
    final before = MetadataPatch(values: {key: stamp}).validate();
    if (before != null) throw FormatException(before);
    values[key] = offsetDateStamp(stamp, amount);
  }
  final patch = MetadataPatch(values: values);
  if (values.isNotEmpty) {
    final problem = patch.validate();
    if (problem != null) throw FormatException(problem);
  }
  return patch;
}

MetadataPatch overridePatch(
  MetadataPatch base,
  MetadataPatch other, {
  Set<String> keep = const {},
}) {
  return MetadataPatch(
    values: {
      for (final v in base.values.entries)
        if (!other.removals.contains(v.key) && !keep.contains(v.key))
          v.key: v.value,
      ...other.values,
    },
    removals: {
      for (final k in base.removals)
        if (!keep.contains(k) && !other.values.containsKey(k)) k,
      ...other.removals,
    },
  );
}
