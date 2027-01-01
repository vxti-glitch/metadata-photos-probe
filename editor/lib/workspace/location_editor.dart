// Dart · location_editor.dart · Flutter · numerical location workspace independent of the map
import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_theme.dart';
import '../components/controls.dart';
import '../editor_controller.dart';
import 'places.dart';

class LocationEditor extends StatefulWidget {
  const LocationEditor({
    super.key,
    required this.controller,
    required this.allowRemoval,
    required this.allowed,
    this.initial,
    this.imperial = false,
    this.compass = false,
  });
  final EditorController controller;
  final Set<String> allowed;
  final Place? initial;
  final bool allowRemoval, imperial, compass;
  @override
  State<LocationEditor> createState() => _LocationEditorState();
}

class _LocationEditorState extends State<LocationEditor> {
  final controls = {
    for (final key in [
      'latitude',
      'longitude',
      'radius',
      'altitude',
      'direction',
      'name',
    ])
      key: TextEditingController(),
  };
  String? error;
  bool busy = false;
  EditorController get controller => widget.controller;
  String get unit => widget.imperial ? 'ft' : 'm';
  double get scale => widget.imperial ? 0.3048 : 1;
  @override
  void initState() {
    super.initState();
    if (widget.initial != null) fill(widget.initial!);
    controls['name']!.addListener(refresh);
  }

  void refresh() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    for (final c in controls.values) {
      c.dispose();
    }
    super.dispose();
  }

  String format(Place point) => widget.compass ? point.cardinal : point.pair;
  String lengthText(double metres) =>
      (metres / scale).toStringAsFixed(3).replaceFirst(RegExp(r'\.?0+$'), '');
  // Keep original precision behind rounded coordinate and distance labels.
  final _original = <String, ({String label, double? value})>{};
  void fill(Place place, {bool coordinatesOnly = false}) {
    void put(String key, double? value, String label) {
      _original[key] = (label: label, value: value);
      controls[key]!.text = label;
    }

    put('latitude', place.latitude, place.latitude.toStringAsFixed(6));
    put('longitude', place.longitude, place.longitude.toStringAsFixed(6));
    if (!coordinatesOnly) {
      controls['name']!.text = place.name;
      put(
        'radius',
        place.radius,
        place.radius == 0 ? '' : lengthText(place.radius),
      );
      put(
        'altitude',
        place.altitude,
        place.altitude == null ? '' : lengthText(place.altitude!),
      );
      controls['direction']!.text = place.direction?.toString() ?? '';
    }
    error = null;
  }

  String normalized(String key) =>
      controls[key]!.text.trim().replaceAll('−', '-').replaceAll(',', '.');

  double? coordinate(String key) {
    final raw = normalized(key);
    final original = _original[key];
    return original != null && original.label == raw
        ? original.value
        : double.tryParse(raw);
  }

  Place point() {
    double? number(String key, {bool optional = false, bool distance = false}) {
      final raw = normalized(key);
      final original = _original[key];
      if (original != null && original.label == raw) return original.value;
      if (optional && raw.isEmpty) return null;
      final n = double.tryParse(raw);
      if (n == null || !n.isFinite) {
        throw FormatException('Enter a valid $key.');
      }
      return distance ? n * scale : n;
    }

    return Place(
      number('latitude')!,
      number('longitude')!,
      radius: number('radius', optional: true, distance: true) ?? 0,
      altitude: widget.allowed.contains('altitude')
          ? number('altitude', optional: true, distance: true)
          : null,
      direction: widget.allowed.contains('imageDirection')
          ? number('direction', optional: true)
          : null,
      name: controls['name']!.text.trim(),
    )..validate();
  }

  Future<void> run(Future<void> Function() action) async {
    if (busy) return;
    FocusScope.of(context).unfocus();
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await action();
    } on FormatException catch (e) {
      if (mounted) setState(() => error = e.message);
    } on PlatformException {
      if (mounted) {
        setState(
          () => error =
              'This action is unavailable. You can still type coordinates.',
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> map() async {
    final lat = coordinate('latitude'), lon = coordinate('longitude');
    final valid =
        lat != null && lon != null && lat.abs() <= 90 && lon.abs() <= 180;
    final pin = await controller.pickLocation(
      latitude: valid ? lat : null,
      longitude: valid ? lon : null,
    );
    if (!mounted) return;
    if (pin == null) {
      if (controller.error != null) setState(() => error = controller.error);
      return;
    }
    final p = Place(pin['latitude']!, pin['longitude']!)..validate();
    setState(() => fill(p, coordinatesOnly: true));
  }

  Future<void> persist(PlaceBook next) async {
    if (!await controller.savePlaces(next)) {
      throw const FormatException(
        'The list could not be saved. Check local storage.',
      );
    }
  }

  Future<void> paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted) return;
    final p = Place.parse(data?.text ?? '');
    setState(() => fill(p, coordinatesOnly: true));
  }

  Future<void> copy() async {
    final p = point();
    await Clipboard.setData(ClipboardData(text: format(p)));
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Coordinates copied')));
    }
  }

  Widget field(String key, String title, {String? hint}) => Padding(
    padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
    child: TextField(
      key: Key('pin-$key'),
      controller: controls[key],
      enabled: !busy,
      autocorrect: false,
      enableSuggestions: false,
      keyboardType: TextInputType.text,
      textInputAction: TextInputAction.next,
      decoration: InputDecoration(
        labelText: title,
        helperText: hint,
        helperMaxLines: 2,
      ),
    ),
  );
  Widget placeRow(Place p, {bool favorite = false}) => ActionRow(
    icon: favorite ? CupertinoIcons.star_fill : CupertinoIcons.clock,
    title: p.name.isEmpty ? format(p) : p.name,
    detail: p.name.isEmpty ? null : format(p),
    onTap: busy ? null : () => setState(() => fill(p)),
    trailing: favorite
        ? IconButton(
            icon: const Icon(CupertinoIcons.star_slash, size: 20),
            tooltip: 'Remove from favorites',
            onPressed: busy
                ? null
                : () => run(() => persist(controller.places.forget(p))),
          )
        : null,
  );
  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context);
    final book = controller.places;
    return Scaffold(
      appBar: AppBar(title: const Text('Location')),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 28),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          children: [
            InsetGroup(
              children: [
                ActionRow(
                  key: const Key('openPin'),
                  icon: CupertinoIcons.map,
                  title: 'Choose on map',
                  detail: 'Search, drop a pin or use your location',
                  onTap: busy ? null : () => run(map),
                ),
                ActionRow(
                  key: const Key('keepPin'),
                  icon: CupertinoIcons.arrow_counterclockwise,
                  title: 'Keep original location',
                  onTap: busy
                      ? null
                      : () => Navigator.pop(context, (
                          action: LocationAction.keep,
                          place: null as Place?,
                        )),
                ),
                ActionRow(
                  key: const Key('removePin'),
                  icon: CupertinoIcons.location_slash,
                  title: 'Remove location',
                  detail: widget.allowRemoval
                      ? null
                      : 'Other metadata stores prevent verified removal.',
                  destructive: widget.allowRemoval,
                  onTap: busy || !widget.allowRemoval
                      ? null
                      : () => Navigator.pop(context, (
                          action: LocationAction.remove,
                          place: null as Place?,
                        )),
                ),
              ],
            ),
            const SectionLabel('Coordinates'),
            InsetGroup(
              inset: 12,
              children: [
                field(
                  'latitude',
                  'Latitude',
                  hint: '−90 to 90 · south is negative',
                ),
                field(
                  'longitude',
                  'Longitude',
                  hint: '−180 to 180 · west is negative',
                ),
                Wrap(
                  alignment: WrapAlignment.spaceEvenly,
                  children: [
                    TextButton.icon(
                      onPressed: busy ? null : () => run(paste),
                      icon: const Icon(
                        CupertinoIcons.doc_on_clipboard,
                        size: 18,
                      ),
                      label: const Text('Paste'),
                    ),
                    TextButton.icon(
                      onPressed: busy ? null : () => run(copy),
                      icon: const Icon(CupertinoIcons.doc_on_doc, size: 18),
                      label: const Text('Copy'),
                    ),
                  ],
                ),
              ],
            ),
            const Footnote(
              'Coordinates work offline. Map searches need a connection.',
            ),
            const SectionLabel('Optional details'),
            InsetGroup(
              inset: 12,
              children: [
                field(
                  'radius',
                  'Radius ($unit)',
                  hint: 'Blank places an exact pin',
                ),
                if (widget.allowed.contains('altitude'))
                  field('altitude', 'Altitude ($unit)'),
                if (widget.allowed.contains('imageDirection'))
                  field('direction', 'Direction (degrees)'),
              ],
            ),
            const Footnote(
              'A radius selects one point inside the area for all compatible files. Blank altitude and direction keep the originals.',
            ),
            const SectionLabel('Saved on this iPhone'),
            InsetGroup(
              children: [
                field('name', 'Place name'),
                ActionRow(
                  icon: CupertinoIcons.star,
                  title: 'Save as favorite',
                  onTap: busy
                      ? null
                      : () => run(() async {
                          final pin = point();
                          await persist(controller.places.star(pin));
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('Favorite saved')),
                            );
                          }
                        }),
                ),
                for (final pin in book.saved) placeRow(pin, favorite: true),
              ],
            ),
            if (book.recent.isNotEmpty) ...[
              const SectionLabel('Recent places'),
              InsetGroup(
                children: [for (final pin in book.recent) placeRow(pin)],
              ),
              TextButton(
                onPressed: busy
                    ? null
                    : () => run(() => persist(book.clearRecent())),
                child: const Text('Clear recent places'),
              ),
            ],
            const Footnote(
              'Up to 10 recently applied places are stored locally. Favorites stay until you remove them.',
            ),
          ],
        ),
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (error != null)
                Semantics(
                  liveRegion: true,
                  child: Text(error!, style: TextStyle(color: c.error)),
                ),
              MainAction(
                key: const Key('applyPin'),
                label: 'Use location',
                onPressed: busy
                    ? null
                    : () => run(() async {
                        final pin = point();
                        Navigator.pop(context, (
                          action: LocationAction.set,
                          place: pin as Place?,
                        ));
                      }),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
