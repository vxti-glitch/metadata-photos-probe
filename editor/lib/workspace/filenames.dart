// Dart · filenames.dart · Flutter · bounded copy names, independent of original paths
import 'dart:convert';
import 'dart:math';

import 'package:flutter/widgets.dart' show StringCharacters;

import '../media_models.dart';

abstract interface class NamedCopies {
  Future<Map<String, String>> reserveFilenames(Map<String, String> stems);
}

enum NamingStyle {
  camera('IMG_####'),
  original('Keep original'),
  counter('Sequential'),
  digits('Random numbers'),
  date('Date'),
  timestamp('Timestamp'),
  custom('Custom template');

  const NamingStyle(this.label);
  final String label;
}

final _allowed = RegExp(
  r'^[\p{L}\p{N}_()\-][\p{L}\p{M}\p{N} _().\-]*$',
  unicode: true,
);
final _reserved = RegExp(
  r'^(?:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|$)',
  caseSensitive: false,
);

// The native ledger permits 144 bytes after a final collision with an
// existing export. Keep room for that suffix when previewing this batch.
const reservationStemBytes = 136;

String _numberedStem(String stem, int number) {
  final suffix = '-$number';
  final budget = reservationStemBytes - suffix.length; // ASCII suffix
  if (utf8.encode(stem).length <= budget) return '$stem$suffix';
  final prefix = StringBuffer();
  var used = 0;
  for (final character in stem.characters) {
    used += utf8.encode(character).length;
    if (used > budget) break;
    prefix.write(character);
  }
  if (prefix.isEmpty) {
    throw const NameProblem(
      'Shorten the name.',
      'Use a shorter name to leave room for numbered copies.',
    );
  }
  return '$prefix$suffix';
}

bool validStem(String stem, {int maxBytes = 144}) =>
    stem.length <= maxBytes &&
    utf8.encode(stem).length <= maxBytes &&
    _allowed.hasMatch(stem) &&
    !_reserved.hasMatch(stem) &&
    !stem.endsWith('.') &&
    !stem.endsWith(' ') &&
    !stem.contains('..');

bool validOutputName(String name) {
  final i = name.lastIndexOf('.');
  return i > 0 &&
      const {
        'JPG',
        'JPEG',
        'HEIC',
        'HEIF',
        'PNG',
        'MP4',
        'MOV',
      }.contains(name.substring(i + 1)) &&
      validStem(name.substring(0, i));
}

bool validReservation(String name, MediaKind kind) {
  if (!validOutputName(name)) return false;
  final ext = name.substring(name.lastIndexOf('.') + 1);
  return switch (kind) {
    MediaKind.jpeg => ext == 'JPG' || ext == 'JPEG',
    MediaKind.heic => ext == 'HEIC' || ext == 'HEIF',
    _ => ext == kind.name.toUpperCase(),
  };
}

String extensionFor(MediaSession source) {
  final ext = source.displayName.split('.').last.toUpperCase();
  return switch (source.inspection.kind) {
    MediaKind.jpeg => ext == 'JPEG' ? 'JPEG' : 'JPG',
    MediaKind.heic => ext == 'HEIF' ? 'HEIF' : 'HEIC',
    final kind => kind.name.toUpperCase(),
  };
}

// Keep a specific correction visible when the keyboard leaves a single line.
class NameProblem extends FormatException {
  const NameProblem(this.hint, String detail) : super(detail);
  final String hint;
}

String _stemHint(String name) {
  if (name.isEmpty) return 'Enter a name.';
  if (name.length > reservationStemBytes ||
      utf8.encode(name).length > reservationStemBytes) {
    return 'Shorten the name.';
  }
  if (name.startsWith(' ') || name.endsWith(' ')) {
    return 'Trim outside spaces.';
  }
  if (name.contains('..')) return 'Remove double dots.';
  if (name.endsWith('.')) return 'Remove the last dot.';
  if (_reserved.hasMatch(name)) return 'That name is reserved.';
  if (name.startsWith('.')) return 'Remove the first dot.';
  return 'Remove invalid symbols.';
}

class NameOptions {
  const NameOptions({
    this.style = NamingStyle.camera,
    this.prefix = '',
    this.suffix = '',
    this.template = '{prefix}{date}_{counter}{suffix}',
    this.start = 1,
    this.padding = 4,
  });
  final NamingStyle style;
  final String prefix, suffix, template;
  final int start, padding;

  bool get usesAutomaticStem =>
      style == NamingStyle.camera && prefix.isEmpty && suffix.isEmpty;

  Map<String, Object> toMap() => {
    'style': style.name,
    'prefix': prefix,
    'suffix': suffix,
    'template': template,
    'start': start,
    'padding': padding,
  };
  factory NameOptions.decode(Object? raw) {
    final m = objectMap(raw);
    final type = NamingStyle.values
        .where((value) => value.name == m['style'])
        .firstOrNull;
    if (type == null || m['start'] is! int || m['padding'] is! int) {
      throw const FormatException('Check the name pattern.');
    }
    final o = NameOptions(
      style: type,
      prefix: requiredString(m, 'prefix'),
      suffix: requiredString(m, 'suffix'),
      template: requiredString(m, 'template'),
      start: m['start'] as int,
      padding: m['padding'] as int,
    );
    o.validate();
    return o;
  }

  static final slot = RegExp(r'\{([a-z]+)\}');
  static const tokens = [
    'prefix',
    'suffix',
    'original',
    'year',
    'month',
    'day',
    'date',
    'time',
    'timestamp',
    'number',
    'counter',
  ];
  void validate() {
    if (start < 0 || start > 999999999 || padding < 1 || padding > 9) {
      throw const FormatException(
        'Use a start from 0 to 999999999 and 1–9 digits.',
      );
    }
    if (prefix.length > 48) {
      throw const FormatException('Prefix limit is 48 characters.');
    }
    if (suffix.length > 48) {
      throw const FormatException('Suffix limit is 48 characters.');
    }
    if (template.isEmpty) {
      throw const FormatException('Enter a template.');
    }
    if (template.length > 160) {
      throw const FormatException('Template limit is 160 characters.');
    }
    if (style == NamingStyle.custom &&
        slot.allMatches(template).any((m) => !tokens.contains(m[1]))) {
      throw const FormatException('Choose a listed field.');
    }
    if (style == NamingStyle.custom &&
        template.replaceAll(slot, 'x').contains(RegExp('[{}]'))) {
      throw const NameProblem(
        'Match the braces.',
        'Close each field with a matching brace.',
      );
    }
    for (final token in [
      prefix,
      suffix,
      if (style == NamingStyle.custom) template.replaceAll(slot, 'x'),
    ]) {
      if (validStem('A${token}A', maxBytes: 162)) continue;
      if (token.contains('/') || token.contains('\\')) {
        throw const FormatException('Remove slashes.');
      }
      if (token.contains('..')) {
        throw const FormatException('Remove double dots.');
      }
      if (utf8.encode(token).length > 160) {
        throw const FormatException('Shorten the name.');
      }
      throw const NameProblem(
        'Remove invalid symbols.',
        'Use letters, numbers, spaces, periods, dashes, parentheses or underscores.',
      );
    }
  }

  /// Reserve against other members of this preview first. The native store
  /// also checks private reservations, receipts and public copies atomically.
  Map<String, String> plan(
    List<MediaSession> sources,
    Random random,
    DateTime date,
  ) {
    validate();
    if (sources.isEmpty ||
        sources.length > 100 ||
        sources.map((e) => e.id).toSet().length != sources.length) {
      throw const FormatException('Select 1 to 100 different files.');
    }
    String pad(int value) => value.toString().padLeft(2, '0');
    final y = date.year.toString().padLeft(4, '0'),
        m = pad(date.month),
        d = pad(date.day);
    final day = '$y$m$d',
        time = '${pad(date.hour)}${pad(date.minute)}${pad(date.second)}';
    final used = <String>{};
    final nextNumber = <String, int>{};
    final result = <String, String>{};
    for (final (index, source) in sources.indexed) {
      final split = source.displayName.lastIndexOf('.');
      final original = split < 0
          ? source.displayName
          : source.displayName.substring(0, split);
      final ext = extensionFor(source);
      final counter = (start + index).toString().padLeft(padding, '0');
      final number = style == NamingStyle.camera
          ? (1000 + random.nextInt(9000)).toString()
          : random
                .nextInt(pow(10, padding).toInt())
                .toString()
                .padLeft(padding, '0');
      final tokens = {
        'prefix': prefix,
        'suffix': suffix,
        'original': original,
        'year': y,
        'month': m,
        'day': d,
        'date': day,
        'time': time,
        'timestamp': '${day}_$time',
        'number': number,
        'counter': counter,
      };
      final core = switch (style) {
        NamingStyle.original => original,
        NamingStyle.camera => 'IMG_$number',
        NamingStyle.counter => counter,
        NamingStyle.digits => number,
        NamingStyle.date => '${day}_$counter',
        NamingStyle.timestamp => '${day}_$time',
        NamingStyle.custom => template.replaceAllMapped(
          slot,
          (match) => tokens[match[1]]!,
        ),
      };
      final proposed = style == NamingStyle.custom
          ? core
          : '$prefix$core$suffix';
      if (!validStem(proposed, maxBytes: reservationStemBytes)) {
        final hint = _stemHint(proposed);
        final fromOriginal =
            style == NamingStyle.original ||
            (style == NamingStyle.custom && template.contains('{original}'));
        if (fromOriginal) {
          throw NameProblem(hint, '$hint Try IMG_####.');
        }
        throw FormatException(hint);
      }
      var candidate = proposed;
      // Constant templates otherwise rescan every previous suffix for each file.
      final group = '$proposed.$ext';
      var collision = nextNumber[group] ?? 2;
      while (!used.add('${candidate.toUpperCase()}.$ext')) {
        if (style == NamingStyle.camera) {
          final value =
              1000 + ((int.parse(number) - 1000 + collision - 1) % 9000);
          candidate = '${prefix}IMG_$value$suffix';
        } else {
          candidate = _numberedStem(proposed, collision);
        }
        collision++;
      }
      nextNumber[group] = collision;
      result[source.id] = candidate;
    }
    return result;
  }
}
