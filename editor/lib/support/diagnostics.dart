// Dart · diagnostics.dart · Flutter · only typed, allowlisted facts leave diagnostics
import 'dart:convert';

import '../app_brand.dart';
import '../media_models.dart';
import 'access_help.dart';

abstract interface class SupportService {
  Future<DiagnosticChecks> runDiagnostics();
  Future<PublishedBuild> checkUpdates();
  Future<bool> openUpdate();
}

const supportCodes = {
  'ERR_PHOTOS_ACCESS': 'IMP-01',
  'ERR_UNSUPPORTED_MEDIA': 'IMP-02',
  'ERR_DATE_FMT': 'MET-01',
  'ERR_GPS_BOUNDS': 'MET-02',
  'ERR_FIELD_CONFLICT': 'MET-03',
  'ERR_PROCESSING': 'MET-04',
  'ERR_MEDIA_INTEGRITY': 'VER-01',
  'ERR_EXPORT_UNREADY': 'EXP-01',
  'ERR_NAME_IN_USE': 'EXP-02',
  'ERR_STORAGE_FULL': 'STO-03',
  'ERR_WORKSPACE_OPEN': 'STO-06',
  'ERR_WORKSPACE_READ': 'STO-07',
  'batchFailed': 'BAT-01',
  'needsRecovery': 'REC-01',
  'startup': 'APP-04',
};

String shortCode(String? previous) => supportCodes[previous] ?? 'APP-00';

class PublishedBuild {
  const PublishedBuild._(this.status, [this.tag]);
  final String status;
  final String? tag;
  static const unavailable = PublishedBuild._('unavailable');

  factory PublishedBuild.read(Map<String, Object?> native) {
    switch (native['state']) {
      case 'missing':
        return const PublishedBuild._('missing');
      case 'limited':
        return const PublishedBuild._('limited');
      case 'published':
        final tag = native['tag'];
        if (tag is String && _version.hasMatch(tag)) {
          return PublishedBuild._('published', tag);
        }
    }
    return unavailable;
  }

  static final _version = RegExp(
    r'^[0-9]{1,4}\.[0-9]{1,4}\.[0-9]{1,4}\+[1-9][0-9]{0,8}$',
  );
  static const installed = '${AppBrand.version}+${AppBrand.buildNumber}';
  bool get newer {
    if (tag == null || !_version.hasMatch(installed)) return false;
    List<int> parts(String value) =>
        value.split(RegExp(r'[.+]')).map(int.parse).toList();
    final current = parts(installed), next = parts(tag!);
    for (var i = 0; i < 4; i++) {
      if (next[i] != current[i]) return next[i] > current[i];
    }
    return false;
  }

  String get summary => switch (status) {
    'missing' =>
      'No published version information. Check Zlarp for the latest download.',
    'limited' => 'The update service is busy. Wait before trying again.',
    'published' when newer => 'Version $tag is available on Zlarp.',
    'published' => 'Published version $tag. No newer build listed.',
    _ => 'Couldn’t check for a newer version. Retry or open Zlarp.',
  };
}

class DiagnosticChecks {
  DiagnosticChecks._(this.rows, this.localAvailable);
  final Map<String, String> rows;
  // Never included, even indirectly as a size range, in the export.
  final int? localAvailable;
  factory DiagnosticChecks.read(Map<String, Object?> native) {
    String safe(String field, RegExp pattern) {
      final value = native[field];
      return value is String && value.length <= 48 && pattern.hasMatch(value)
          ? value
          : 'Unknown';
    }

    final ios = RegExp(r'^[0-9]{1,3}(?:\.[0-9]{1,4}){1,2}$');
    final knownModel = RegExp(
      r'^iPhone(?: (?:[1-9][0-9]?(?:e| Pro(?: Max)?| Plus| mini)?|Air|SE(?: \([23](?:nd|rd) generation\))?))?$',
    );
    final available = native['available'];
    final formats = native['formats'];
    String health(String field) => switch (native[field]) {
      'ready' => 'Passed',
      'notOpen' => 'Not open · retry startup',
      'locked' => 'Needs activation',
      'skipped' => 'Not tested',
      'failed' => switch (field) {
        'ledger' => 'STO-04 · Keep your data and contact support',
        'storage' => 'STO-05 · Couldn’t write a temporary file',
        _ => 'MET-05 · JPEG check failed',
      },
      _ => 'Unknown',
    };
    String permission(String field) => switch (native[field]) {
      'allowed' => 'Allowed',
      'denied' => 'Denied',
      'limited' => 'Limited',
      'restricted' => 'Restricted',
      'notAsked' => 'Not requested',
      _ => 'Unknown',
    };
    return DiagnosticChecks._(
      Map.unmodifiable({
        'Version': safe('app', ios),
        'Build': safe('build', RegExp(r'^[1-9][0-9]{0,8}$')),
        'Device': safe('model', knownModel),
        'iOS': safe('ios', ios),
        'Zlarp connection': switch (native['connection']) {
          'reachable' => 'Public key matches',
          'limited' => 'NET-01 · Wait and retry',
          'offline' => 'NET-02 · Check internet connection',
          'unavailable' => 'NET-03 · Service unreachable',
          'timeout' => 'NET-04 · Connection timed out',
          'unexpected' => 'NET-05 · Unexpected response',
          'keyChanged' => 'NET-06 · Check for an app update',
          _ => 'Unknown',
        },
        'Temporary storage': health('storage'),
        'Workspace database': health('ledger'),
        'JPEG write and readback': health('engine'),
        'Editable formats':
            formats is List &&
                formats.any(
                  (e) => MediaKind.values.any((kind) => kind.name == e),
                )
            ? MediaKind.values
                  .where((kind) => formats.contains(kind.name))
                  .map((e) => e.label)
                  .join(', ')
            : 'None reported',
        'Photos library': permission('photos'),
        'Add to Photos': permission('additions'),
        'Location': permission('location'),
      }),
      available is int && available >= 0 ? available : null,
    );
  }
}

/// The report is built once and reviewed before any share, export, or copy.
/// This API does not accept free-form text, files, startup exceptions or HTTP bodies.
class DiagnosticReport {
  DiagnosticReport({
    required DiagnosticChecks checks,
    required bool? startup,
    required bool? activated,
    required String? reason,
    DateTime? lastVerified,
    Iterable<String> recent = const [],
    bool batch = false,
    bool recovery = false,
  }) : rows = Map.unmodifiable({
         ...checks.rows,
         'Startup': switch (startup) {
           null => 'Awaiting activation',
           true => 'Ready',
           false => 'APP-04 · Retry startup',
         },
         'License': activated == null
             ? 'Status unavailable'
             : activated
             ? (reason == 'offline' ? 'Cached verification' : 'Active')
             : (accessHelp(reason).code.isEmpty
                   ? 'Activation required'
                   : accessHelp(reason).code),
         'Last verification (UTC)':
             lastVerified?.toUtc().toIso8601String() ?? 'No record',
         'Recent failures': _failures(recent, batch, recovery),
       });
  final Map<String, String> rows;
  static String _failures(Iterable<String> recent, bool batch, bool recovery) {
    final mapped = [
      if (batch) 'BAT-01',
      if (recovery) 'REC-01',
      for (final code in recent.where(supportCodes.containsKey).take(5))
        shortCode(code),
    ];
    return mapped.isEmpty ? 'None recorded' : mapped.join(', ');
  }

  Map<String, Object?> get document => {
    'document': 'diagnostics',
    'version': 1,
    'checks': rows,
  };
  String get preview => const JsonEncoder.withIndent('  ').convert(document);
}
