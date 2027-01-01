// Dart · generation_screen.dart · Flutter · inspect, lock and reroll supported edits
import 'dart:math';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../app_theme.dart';
import '../camera_profiles.dart';
import '../camera/profile_browser.dart';
import '../components/controls.dart';
import '../metadata_patch.dart';
import 'generation.dart';
import 'generator.dart';

// Match the editable date fields and preserve both years on narrow screens.
class _RangeCalendar extends GregorianCalendarDelegate {
  const _RangeCalendar();

  @override
  String formatShortMonthDay(
    DateTime date,
    MaterialLocalizations localizations,
  ) => localizations.formatCompactDate(date);

  @override
  String formatShortDate(DateTime date, MaterialLocalizations localizations) =>
      localizations.formatCompactDate(date);
}

class GenerationScreen extends StatefulWidget {
  const GenerationScreen({
    super.key,
    required this.engine,
    required this.draft,
    required this.last,
    this.captureShift,
  });
  final DraftGenerator engine;
  final GeneratedEdit draft;
  final RandomizationSettings? last;
  final Duration? captureShift;
  @override
  State<GenerationScreen> createState() => _GenerationScreenState();
}

class _GenerationScreenState extends State<GenerationScreen> {
  late GeneratedEdit preview = widget.draft;
  final random = Random.secure();
  bool advanced = false, dirty = false;
  Set<String> locks = {}, pool = {};
  final fields = <String, TextEditingController>{};
  bool exposure = true, dates = true, software = true;
  CaptureWindow? window;
  String? problem;
  late RandomizationSettings applied;
  final _coordinates = GlobalKey();
  final _softwareChoices = GlobalKey();
  @override
  void initState() {
    super.initState();
    locks = {...preview.locked};
    load(preview.settings);
  }

  @override
  void dispose() {
    for (final c in fields.values) {
      c.dispose();
    }
    super.dispose();
  }

  void load(RandomizationSettings s) {
    applied = s;
    final values = <String, String>{
      'low': '${s.isoMin}',
      'high': '${s.isoMax}',
      'days': '${s.pastDays}',
      'shutter': s.shutters
          .map((n) => MetadataField.readable('exposureTime', n.toString()))
          .join(', '),
      'software': s.sampling.software.join(', '),
      'lat': s.latitude?.toString() ?? '',
      'lon': s.longitude?.toString() ?? '',
      'radius': s.locationRadiusMeters.toString(),
      'alt': s.altitude?.toString() ?? '',
      'bearing': s.sampling.direction?.toString() ?? '',
    };
    for (final e in values.entries) {
      (fields[e.key] ??= TextEditingController()).text = e.value;
    }
    pool = {...s.sampling.lenses};
    exposure = s.randomizeExposure;
    dates = s.randomizeDates;
    software = s.randomizeSoftware;
    window = s.sampling.window;
  }

  void change([VoidCallback? action]) => setState(() {
    action?.call();
    dirty = true;
    problem = null;
  });
  RandomizationSettings read() {
    String text(String s) => fields[s]!.text.trim();
    double? coordinate(String s) {
      if (text(s).isEmpty) return null;
      final value = double.tryParse(text(s).replaceAll(',', '.'));
      if (value == null || !value.isFinite) {
        _reveal(_coordinates);
        throw const FormatException(
          'Enter valid numbers for the location area.',
        );
      }
      return value;
    }

    final shutter = metadataFields.firstWhere((f) => f.key == 'exposureTime');
    // Do not parse a discarded partial edit after its controls disappear.
    // Keep the last valid ranges for a later session that turns them back on.
    final activeExposure = exposure && widget.engine.writable.contains('iso');
    final activeShutter =
        exposure && widget.engine.writable.contains('exposureTime');
    final activeDays =
        dates &&
        window == null &&
        widget.engine.writable.any(linkedDateFields.contains);
    final updateSoftware =
        software &&
        widget.engine.writable.contains('software') &&
        text('software') != applied.sampling.software.join(', ');
    List<double> shutterValues() {
      try {
        return text('shutter')
            .split(',')
            .map(
              (e) => (MetadataPatch.parseField(shutter, e) as num).toDouble(),
            )
            .toList();
      } on FormatException {
        throw const FormatException(
          'Use positive shutter speeds, such as 1/120.',
        );
      }
    }

    final next = RandomizationSettings(
      isoMin: activeExposure ? int.parse(text('low')) : applied.isoMin,
      isoMax: activeExposure ? int.parse(text('high')) : applied.isoMax,
      pastDays: activeDays ? int.parse(text('days')) : applied.pastDays,
      shutters: activeShutter ? shutterValues() : applied.shutters,
      randomizeExposure: exposure,
      randomizeDates: dates,
      randomizeSoftware: software,
      latitude: coordinate('lat'),
      longitude: coordinate('lon'),
      altitude: coordinate('alt'),
      locationRadiusMeters: coordinate('radius') ?? 0,
      sampling: SamplingOptions(
        window: dates && widget.engine.writable.any(linkedDateFields.contains)
            ? window
            : applied.sampling.window,
        direction: coordinate('bearing'),
        lenses: pool.toList(),
        software: !updateSoftware
            ? applied.sampling.software
            : text('software')
                  .split(',')
                  .map((s) => s.trim())
                  .where((s) => s.isNotEmpty)
                  .toList(),
      ),
    );
    final issue = next.validate();
    if (issue != null) {
      if (next.sampling.softwareProblem != null) {
        _reveal(_softwareChoices);
      } else if (next.locationProblem != null ||
          next.sampling.directionProblem != null) {
        _reveal(_coordinates);
      }
      throw FormatException(issue);
    }
    return next;
  }

  // Simple hides the editable area and software list. Keep the typed
  // values and bring the affected section back into view for correction.
  void _reveal(GlobalKey anchor) {
    advanced = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = anchor.currentContext;
      if (mounted && target != null) {
        Scrollable.ensureVisible(target, alignment: 0.15);
      }
    });
  }

  bool roll([String? only]) {
    try {
      final next = widget.engine.roll(
        prior: preview,
        settings: read(),
        locks: locks,
        random: random,
        now: DateTime.now(),
        only: only,
      );
      setState(() {
        preview = next;
        applied = next.settings;
        problem = null;
        dirty = false;
      });
      return true;
    } on FormatException catch (e) {
      FocusManager.instance.primaryFocus?.unfocus();
      setState(
        () => problem = e.source != null
            ? 'Enter valid numbers or shutter fractions.'
            : e.message,
      );
      return false;
    }
  }

  void finish() {
    if (dirty && !roll()) return;
    Navigator.pop(
      context,
      GeneratedEdit(
        preview.choice,
        preview.values,
        preview.settings,
        Set.unmodifiable(locks),
      ),
    );
  }

  String summary(String key) {
    if (key == 'dateTimeOriginal' && widget.captureShift != null) {
      final seconds = widget.captureShift!.inSeconds;
      return 'Shift ${seconds > 0 ? '+' : ''}$seconds s where present';
    }
    if (widget.engine.manual.contains(key)) {
      if (preview.values.removals.contains(key)) return 'Remove';
      if (!preview.values.values.containsKey(key)) return 'Keep original';
      if (key == 'model') return preview.values.values[key].toString();
    }
    if (key == 'model') {
      return preview.choice == null
          ? 'No camera selected'
          : '${preview.choice!.model.model} · ${preview.choice!.lens.name}';
    }
    if (key == 'latitude' &&
        preview.values.values['latitude'] is num &&
        preview.values.values['longitude'] is num) {
      return ['latitude', 'longitude']
          .map((k) => (preview.values.values[k] as num).toStringAsFixed(5))
          .join(', ');
    }
    final v = preview.values.values[key];
    if (v == null) {
      return preview.values.removals.contains(key) ? 'Remove' : 'Keep original';
    }
    if (key == 'iso' && v is num) return v.toInt().toString();
    if (linkedDateFields.contains(key) && v is String && v.length >= 19) {
      final date = v.substring(0, 10).replaceAll(':', '-');
      final clock = v.substring(11, 19);
      final zone = v.length > 19
          ? v.substring(19)
          : preview.values.values['offsetTimeOriginal'];
      return '$date · $clock${zone == null ? '' : ' $zone'}';
    }
    if (key == 'exposureTime' && v is num) {
      return '${MetadataField.readable(key, v.toString())} s';
    }
    return v.toString();
  }

  Widget row(String key, String title, {bool rollable = true}) {
    final linked = linkedLocationFields.contains(key)
        ? linkedLocationFields
        : relatedKeys(key);
    final fixed = linked.any(widget.engine.manual.contains);
    final locked = linked.any(locks.contains);
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 16,
                  ),
                ),
                Text(
                  '${summary(key)}${fixed ? ' · Manual' : ''}',
                  style: TextStyle(
                    color: AppTheme.of(context).muted,
                    fontSize: 14,
                  ),
                ),
              ],
            ),
          ),
          if (!fixed) ...[
            if (rollable)
              IconButton(
                key: Key('roll-$key'),
                tooltip: 'Regenerate $title',
                onPressed: locked || dirty ? null : () => roll(key),
                icon: const Icon(CupertinoIcons.refresh, size: 20),
              ),
            IconButton(
              key: Key('lock-$key'),
              isSelected: locked,
              tooltip: '${locked ? 'Unlock' : 'Lock'} $title',
              onPressed: () => setState(() {
                if (locked) {
                  locks.removeAll(linked);
                } else {
                  locks.addAll(linked);
                }
              }),
              icon: Icon(
                locked ? CupertinoIcons.lock_fill : CupertinoIcons.lock_open,
                size: 20,
                color: locked
                    ? AppTheme.of(context).accent
                    : AppTheme.of(context).muted,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget field(String name, String label, {bool text = false}) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
    child: TextField(
      key: Key('generation-$name'),
      controller: fields[name],
      autocorrect: false,
      keyboardType: text
          ? TextInputType.text
          : const TextInputType.numberWithOptions(decimal: true, signed: true),
      maxLines: text ? 3 : 1,
      minLines: 1,
      onChanged: (_) => change(),
      decoration: InputDecoration(labelText: label, border: InputBorder.none),
    ),
  );
  Widget toggle(String label, bool on, ValueChanged<bool> update) =>
      SwitchListTile.adaptive(
        title: Text(label),
        value: on,
        onChanged: (b) => change(() => update(b)),
        activeTrackColor: AppTheme.of(context).button,
        inactiveTrackColor: const Color(0xff686B74),
      );

  Future<void> datesRange() async {
    final range = await showDateRangePicker(
      calendarDelegate: const _RangeCalendar(),
      builder: (context, child) {
        final theme = Theme.of(context);
        // Each Material date input shares a fixed-width dialog with its peer.
        final small = MediaQuery.sizeOf(context).width < 360;
        return Theme(
          data: theme.copyWith(
            inputDecorationTheme: theme.inputDecorationTheme.copyWith(
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 4,
                vertical: 14,
              ),
            ),
            textTheme: theme.textTheme.copyWith(
              bodyLarge: theme.textTheme.bodyLarge?.copyWith(
                fontSize: small ? 13 : 14,
              ),
            ),
            datePickerTheme: theme.datePickerTheme.copyWith(
              headerHeadlineStyle: theme.textTheme.titleSmall?.copyWith(
                fontSize: small ? 12 : 14,
              ),
              rangePickerHeaderHeadlineStyle: theme.textTheme.titleMedium
                  ?.copyWith(fontSize: small ? 13 : 15),
            ),
          ),
          child: child!,
        );
      },
      context: context,
      firstDate: DateTime(1900),
      lastDate: DateTime(2100, 12, 31),
      initialDateRange: window == null
          ? null
          : DateTimeRange(start: window!.start, end: window!.end),
    );
    if (range != null && mounted) {
      change(
        () => window = CaptureWindow(
          range.start,
          range.end,
          firstMinute: window?.firstMinute ?? 0,
          lastMinute: window?.lastMinute ?? 1439,
        ),
      );
    }
  }

  String time(int m) =>
      TimeOfDay(hour: m ~/ 60, minute: m % 60).format(context);
  Future<void> changeTime(bool first) async {
    final v = window!, minute = first ? v.firstMinute : v.lastMinute;
    final time = await showTimePicker(
      builder: AppTheme.clockDialog,
      context: context,
      initialTime: TimeOfDay(hour: minute ~/ 60, minute: minute % 60),
    );
    if (time == null || !mounted) return;
    final m = time.hour * 60 + time.minute;
    change(
      () => window = CaptureWindow(
        v.start,
        v.end,
        firstMinute: first ? m : v.firstMinute,
        lastMinute: first ? v.lastMinute : m,
      ),
    );
  }

  Future<void> cameras() async {
    final result = await Navigator.push<Set<String>>(
      context,
      MaterialPageRoute(
        builder: (_) => _Pool(options: widget.engine.catalog, initial: pool),
      ),
    );
    if (result != null && mounted) change(() => pool = result);
  }

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context);
    final engine = widget.engine, fields = engine.writable;
    final dateSupported = fields.any(linkedDateFields.contains);
    final cameraSupported = fields.any(linkedCameraFields.contains);
    final locationSupported =
        fields.contains('latitude') &&
        fields.contains('longitude') &&
        !engine.hasTrack;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Randomization'),
        leading: IconButton(
          icon: const Icon(CupertinoIcons.chevron_back),
          tooltip: 'Back',
          onPressed: () => Navigator.pop(context),
        ),
        actions: [
          PopupMenuButton<String>(
            tooltip: 'Configurations',
            icon: const Icon(CupertinoIcons.ellipsis_circle),
            onSelected: (s) => change(() {
              load(
                s == 'reuse'
                    ? widget.last!.withoutLocation()
                    : const RandomizationSettings(),
              );
              locks.clear();
            }),
            itemBuilder: (_) => [
              if (widget.last != null)
                const PopupMenuItem(
                  value: 'reuse',
                  child: Text('Reuse settings without location'),
                ),
              const PopupMenuItem(
                value: 'reset',
                child: Text('Reset defaults'),
              ),
            ],
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 8, 18, 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (problem != null)
                Semantics(
                  liveRegion: true,
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(problem!, style: TextStyle(color: c.error)),
                  ),
                ),
              MainAction(
                key: const Key('useGenerator'),
                label: 'Use settings',
                onPressed: finish,
              ),
            ],
          ),
        ),
      ),
      body: SafeArea(
        top: false,
        child: SingleChildScrollView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SegmentedButton<bool>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(value: false, label: Text('Simple')),
                  ButtonSegment(value: true, label: Text('Advanced')),
                ],
                selected: {advanced},
                onSelectionChanged: (v) => setState(() => advanced = v.first),
              ),
              const SectionLabel('Generated values'),
              InsetGroup(
                inset: 14,
                children: [
                  if (cameraSupported &&
                      (preview.choice != null || pool.isNotEmpty))
                    row('model', 'Camera', rollable: pool.length > 1),
                  if (fields.contains('iso'))
                    row('iso', 'ISO', rollable: exposure),
                  if (fields.contains('exposureTime'))
                    row('exposureTime', 'Shutter', rollable: exposure),
                  if (dateSupported)
                    row(
                      fields.contains('dateTimeOriginal')
                          ? 'dateTimeOriginal'
                          : 'movieCreateDate',
                      'Capture time',
                      rollable: dates,
                    ),
                  if (fields.contains('software'))
                    row(
                      'software',
                      'Software',
                      rollable:
                          software &&
                          (preview.settings.sampling.software.isNotEmpty ||
                              preview.choice?.model.randomization['software']
                                      is List &&
                                  (preview
                                              .choice!
                                              .model
                                              .randomization['software']
                                          as List)
                                      .isNotEmpty),
                    ),
                  if (locationSupported && preview.settings.latitude != null)
                    row('latitude', 'Location'),
                ],
              ),
              TextButton.icon(
                key: const Key('rollAll'),
                onPressed: () => roll(),
                icon: const Icon(CupertinoIcons.shuffle),
                label: Text(
                  dirty ? 'Update preview' : 'Regenerate unlocked values',
                ),
              ),
              const Footnote(
                'Manual edits stay fixed. Locking camera or date also protects related fields. Each file receives the same compatible values.',
              ),
              if (dateSupported) ...[
                const SectionLabel('Date and time'),
                InsetGroup(
                  children: [
                    toggle('Randomize dates', dates, (v) => dates = v),
                    if (dates && window == null)
                      field('days', 'Within the past days'),
                    if (dates && (advanced || window != null)) ...[
                      ActionRow(
                        icon: CupertinoIcons.calendar,
                        title: 'Date range',
                        detail: window == null
                            ? 'Choose dates'
                            : '${MaterialLocalizations.of(context).formatCompactDate(window!.start)} – ${MaterialLocalizations.of(context).formatCompactDate(window!.end)}',
                        onTap: datesRange,
                      ),
                      if (window != null) ...[
                        ActionRow(
                          icon: CupertinoIcons.clock,
                          title: 'From',
                          value: time(window!.firstMinute),
                          onTap: () => changeTime(true),
                        ),
                        ActionRow(
                          icon: CupertinoIcons.clock,
                          title: 'Until',
                          value: time(window!.lastMinute),
                          onTap: () => changeTime(false),
                        ),
                        TextButton(
                          onPressed: () => change(() => window = null),
                          child: const Text('Use past days'),
                        ),
                      ],
                    ],
                  ],
                ),
              ],
              if (fields.contains('iso') ||
                  fields.contains('exposureTime')) ...[
                const SectionLabel('Exposure'),
                InsetGroup(
                  children: [
                    toggle(
                      'Randomize ISO and shutter',
                      exposure,
                      (v) => exposure = v,
                    ),
                    if (exposure) ...[
                      if (fields.contains('iso')) ...[
                        field('low', 'Minimum ISO'),
                        field('high', 'Maximum ISO'),
                      ],
                      if (fields.contains('exposureTime'))
                        field(
                          'shutter',
                          'Shutters, e.g. 1/60, 1/120',
                          text: true,
                        ),
                    ],
                  ],
                ),
                const Footnote(
                  'These are editable scenarios. Actual exposure limits depend on the camera.',
                ),
              ],
              if (advanced) ...[
                if (cameraSupported) ...[
                  const SectionLabel('Camera selection'),
                  InsetGroup(
                    children: [
                      ActionRow(
                        icon: CupertinoIcons.camera,
                        title: 'Choose lenses',
                        detail: switch (pool.length) {
                          0 => 'Current lens only',
                          1 => '1 choice',
                          final n => '$n choices',
                        },
                        onTap: cameras,
                      ),
                    ],
                  ),
                  const Footnote(
                    'The aperture and focal lengths follow the selected lens. A new choice is drawn once for the batch.',
                  ),
                ],
                if (fields.contains('software')) ...[
                  KeyedSubtree(
                    key: _softwareChoices,
                    child: const SectionLabel('Software'),
                  ),
                  InsetGroup(
                    children: [
                      toggle(
                        'Use software choices',
                        software,
                        (v) => software = v,
                      ),
                      if (software)
                        field(
                          'software',
                          'Versions, comma-separated',
                          text: true,
                        ),
                    ],
                  ),
                  const Footnote(
                    'Leave blank to use catalog values where available. Personal entries are not verified.',
                  ),
                ],
                if (locationSupported) ...[
                  KeyedSubtree(
                    key: _coordinates,
                    child: const SectionLabel('Optional location area'),
                  ),
                  InsetGroup(
                    children: [
                      field('lat', 'Latitude'),
                      field('lon', 'Longitude'),
                      field('radius', 'Radius in metres'),
                      if (fields.contains('altitude'))
                        field('alt', 'Altitude in metres'),
                      if (fields.contains('imageDirection'))
                        field('bearing', 'Direction in degrees'),
                    ],
                  ),
                  const Footnote(
                    'Radius 0 keeps the center exact. A manual map selection takes priority. Reuse never copies these coordinates.',
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _Pool extends StatefulWidget {
  const _Pool({required this.options, required this.initial});
  final Map<String, CameraPair> options;
  final Set<String> initial;
  @override
  State<_Pool> createState() => _PoolState();
}

class _PoolState extends State<_Pool> {
  late final selected = {...widget.initial};
  String query = '';
  final results = ScrollController();
  @override
  void dispose() {
    results.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.options.entries
        .where(
          (e) =>
              '${e.value.model.brand} ${e.value.model.model} ${e.value.lens.name}'
                  .toLowerCase()
                  .contains(query.toLowerCase()),
        )
        .toList();
    return Scaffold(
      appBar: AppBar(
        title: const Text('Choose lenses'),
        actions: [
          TextButton(
            onPressed: () => setState(() => selected.clear()),
            child: const Text('Clear'),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: MainAction(
            label: selected.isEmpty
                ? 'Use current lens'
                : 'Use ${selected.length} selected',
            onPressed: () => Navigator.pop(context, selected),
          ),
        ),
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
              child: TextField(
                onChanged: (s) {
                  if (results.hasClients) results.jumpTo(0);
                  setState(() => query = s.trim());
                },
                decoration: const InputDecoration(
                  hintText: 'Search cameras',
                  prefixIcon: Icon(CupertinoIcons.search),
                ),
              ),
            ),
            Expanded(
              child: items.isEmpty
                  ? SingleChildScrollView(
                      padding: const EdgeInsets.all(20),
                      child: Semantics(
                        liveRegion: true,
                        child: const Text(
                          'No matching lenses. Try a different camera name.',
                        ),
                      ),
                    )
                  : ListView.builder(
                      controller: results,
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      itemCount: items.length,
                      itemBuilder: (_, i) {
                        final e = items[i], pair = e.value;
                        return CheckboxListTile(
                          value: selected.contains(e.key),
                          onChanged:
                              selected.length >= 100 &&
                                  !selected.contains(e.key)
                              ? null
                              : (b) => setState(() {
                                  if (b == true) {
                                    selected.add(e.key);
                                  } else {
                                    selected.remove(e.key);
                                  }
                                }),
                          title: Text(
                            '${pair.model.model} · ${pair.lens.name}',
                          ),
                          subtitle: Text(lensSpecification(pair.lens)),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
