// Dart · matrix.dart · Windows Flutter iOS variant, real navigation and editor state.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/editor_app.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_patch.dart';

import 'precision_recovery.dart' show JsonJournal;
import '../workspace_recovery_test.dart' show source;
import 'visual_windows.dart' show loadAssets, root;

const displays = [
  (320, 568, 2, 20, 0),
  (375, 667, 2, 20, 0),
  (375, 812, 3, 44, 34),
  (390, 844, 3, 47, 34),
  (393, 852, 3, 59, 34),
  (402, 874, 3, 59, 34),
  (414, 896, 2, 48, 34),
  (430, 932, 3, 59, 34),
  (440, 956, 3, 62, 34),
  (568, 320, 2, 0, 0),
  (667, 375, 2, 0, 0),
  (852, 393, 3, 0, 21),
  (956, 440, 3, 0, 21),
];

Future<void> frame(
  WidgetTester t,
  GlobalKey key,
  String name, {
  String folder = 'matrix',
}) async {
  final layer =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  final result = await t.runAsync(() async {
    final raster = await layer.toImage(pixelRatio: 1.5);
    final data = await raster.toByteData(format: ui.ImageByteFormat.png);
    final output = Directory('${root.path}/$folder')
      ..createSync(recursive: true);
    final file = File('${output.path}/$name.png');
    await file.writeAsBytes(data!.buffer.asUint8List());
    raster.dispose();
    return true;
  });
  expect(result, true);
}

void configure(
  WidgetTester t,
  (int, int, int, int, int) display, {
  required bool dark,
  required double scale,
  required bool reduce,
  required bool bold,
  required int index,
}) {
  final (w, h, d, top, bottom) = display;
  final side = (w > h && bottom > 0 ? 59 : 0) * d;
  final inset = FakeViewPadding(
    top: (top * d).toDouble(),
    bottom: (bottom * d).toDouble(),
    left: side.toDouble(),
    right: side.toDouble(),
  );
  t.view.devicePixelRatio = d.toDouble();
  t.view.physicalSize = Size((w * d).toDouble(), (h * d).toDouble());
  t.view.padding = inset;
  t.view.viewPadding = inset;
  t.platformDispatcher.textScaleFactorTestValue = scale;
  t.platformDispatcher.platformBrightnessTestValue = dark
      ? Brightness.dark
      : Brightness.light;
  t.platformDispatcher.accessibilityFeaturesTestValue =
      FakeAccessibilityFeatures(boldText: bold, disableAnimations: reduce);
  // Flutter reads this setting on the next view or metrics notification.
  t.platformDispatcher.alwaysUse24HourFormatTestValue = index.isOdd;
  t.binding.handleMetricsChanged();
  t.platformDispatcher.localeTestValue = const [
    Locale('en', 'US'),
    Locale('fr', 'FR'),
    Locale('ja', 'JP'),
    Locale('ar', 'SA'),
    Locale('de', 'DE'),
  ][index % 5];
  addTearDown(t.view.reset);
  addTearDown(t.platformDispatcher.clearAllTestValues);
}

Future<void> press(WidgetTester t, String key) async {
  final target = find.byKey(Key(key));
  if (key == 'appearanceRow' && target.evaluate().isEmpty) {
    await t.scrollUntilVisible(
      target,
      120,
      scrollable: find.byType(Scrollable).last,
      maxScrolls: 10,
    );
    await t.pumpAndSettle();
  }
  expect(target, findsOneWidget, reason: key);
  if (target.hitTestable().evaluate().isEmpty) {
    await Scrollable.ensureVisible(t.element(target), alignment: .5);
    await t.pumpAndSettle();
  }
  expect(target.hitTestable(), findsOneWidget, reason: 'control occluded $key');
  await t.tap(target);
  await t.pumpAndSettle();
}

// These captures run outside the iOS font cascade.
Widget captureTextTheme(BuildContext context, Widget? child) => Builder(
  builder: (context) {
    final theme = Theme.of(context);
    return Theme(
      data: theme.copyWith(
        textTheme: theme.textTheme.apply(
          fontFamilyFallback: const ['Microsoft YaHei', 'Segoe UI Emoji'],
        ),
      ),
      child: child!,
    );
  },
);

// Populate a synthetic receipt independently of the editor display. Only
// the native fixture suites count as evidence of real writes or readback.
MediaInspection exampleInspection(MediaSession original, MetadataPatch edit) {
  final scan = original.inspection;
  return MediaInspection(
    kind: scan.kind,
    byteCount: scan.byteCount,
    structure: scan.structure,
    metadata: {
      for (final e in scan.metadata.entries)
        if (!edit.removals.contains(e.key)) e.key: e.value,
      for (final e in edit.values.entries) e.key: e.value.toString(),
    },
    notes: const [],
    location: const {'state': 'notFound'},
  );
}

// Only a layout fixture. The native suites verify actual file contents.
class _LayoutJournal extends JsonJournal {
  _LayoutJournal(MediaKind kind) : super(0, kind);
  @override
  MediaSession receiptSource(int index, Processing? output) =>
      session(index, kind, output);
  @override
  MediaInspection receiptInspection(
    MediaSession original,
    MetadataPatch edit,
  ) => exampleInspection(original, edit);
}

MediaSession session(int index, MediaKind kind, [Processing? result]) {
  final s = source(index, null, kind);
  return MediaSession(
    id: s.id,
    displayName: 'Åstrøm 東京 图像 № $index ${'Lab ' * 16}.${kind.name}',
    origin: 'Files',
    createdAt: s.createdAt,
    processing: result,
    sourceDigest: s.sourceDigest,
    notes: s.notes,
    inspection: MediaInspection(
      kind: kind,
      byteCount: 4096,
      metadata: {
        'model': '${'Long camera description · ' * 7}X',
        'title': 'Batch ${'🕰東京' * 20}',
      },
      structure: {'width': '99', 'height': '161'},
      notes: const [],
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadAssets);
  for (final (index, display) in displays.indexed) {
    for (final dark in [false, true]) {
      final scale = dark ? (index.isEven ? 2.0 : 1.6) : 1.0;
      final wide = display.$1 > display.$2;
      final tag =
          '${display.$1}x${display.$2}-${dark ? "dark" : "light"}-$scale';
      testWidgets('through $tag at ${display.$3}x', (t) async {
        configure(
          t,
          display,
          dark: dark,
          scale: scale,
          reduce: dark,
          bold: dark,
          index: index,
        );
        final kind = MediaKind.values[index % 5];
        final b = _LayoutJournal(kind)..batchImportResult = [session(1, kind)];
        final c = EditorController(b);
        addTearDown(c.dispose);
        final boundary = GlobalKey();
        final timings = <String, int>{};
        final realtime = Stopwatch()..start();
        Future<void> shot(String view) async {
          await t.pumpAndSettle();
          timings[view] = realtime.elapsedMicroseconds;
          await frame(t, boundary, '$tag-$view');
          expect(t.takeException(), isNull, reason: view);
          realtime.reset();
        }

        Future<void> tap(String key) => press(t, key);
        await t.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MetadataEditorApp(
              controller: c,
              applicationBuilder: captureTextTheme,
            ),
          ),
        );
        await shot('home');
        expect(
          MediaQuery.alwaysUse24HourFormatOf(t.element(find.byKey(boundary))),
          index.isOdd,
        );
        expect(c.ready, true);
        await tap('selectMedia');
        await shot('source');
        await tap('importFiles');
        expect(c.sessions.single.inspection.kind, kind);
        await shot('edit');
        final filename = t.renderObject<RenderParagraph>(
          find.text(c.sessions.single.displayName).first,
        );
        expect(
          filename.text.style?.fontFamilyFallback,
          contains('Microsoft YaHei'),
        );
        await tap('openSettings');
        await shot('settings');
        await tap('appearanceRow');
        await tap(dark ? 'appearance_light' : 'appearance_dark');
        expect(c.appearance, dark ? 'light' : 'dark');
        await tap('settingsDestinationBack');
        await tap('settingsBackButton');
        expect(c.selected?.id, c.sessions.single.id);
        await shot('themed');
        await tap('primaryeditAction');
        await shot('review');
        await tap('primaryreviewAction');
        await shot('result');
        expect(c.error, isNull, reason: tag);
        expect(b.calls, [c.sessions.single.id]);
        expect(c.canExport, isTrue);
        expect(c.completedCopies, hasLength(1));
        expect(find.text('Copy created'), findsOneWidget);
        expect(
          c.selected?.processing?.metadataPatch?.values['make'],
          isNotNull,
        );
        expect(
          c.selected!.processing!.inspection.metadata['make'],
          c.selected!.processing!.metadataPatch!.values['make'],
        );
        expect(c.selected!.displayName, contains('東京 图像'));
        await tap('exportFiles');
        expect(b.exports, 1, reason: c.error);
        expect(c.error, isNull);
        expect(b.exportedProcessingId, c.selected!.processing!.id);
        expect(t.takeException(), isNull);
        stdout.writeln(
          'QA_GEOMETRY ${jsonEncode({'case': tag, 'wide': wide, 'microseconds': timings})}',
        );
        await t.pumpWidget(const SizedBox());
      }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
    }
  }
}
