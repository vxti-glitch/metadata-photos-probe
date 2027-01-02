// Flutter · visual_windows.dart · offline screenshot harness, never packaged
import 'dart:io';
import 'dart:ui' as ui;
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/editor_app.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/license_gate.dart';

import '../fake_media_bridge.dart';
import '../support_test.dart' show SupportLab;

import 'package:metadata_editor/workspace/history_screen.dart';
import 'package:metadata_editor/workspace/history.dart';
import 'package:metadata_editor/workspace/save_screen.dart';
import 'package:metadata_editor/workspace/delivery.dart';

import '../license_gate_test.dart' show FakeLicenseBridge;
import '../workspace_recovery_test.dart' show idFor, hashFor;

import 'package:metadata_editor/workspace/acquisition.dart';
import 'package:metadata_editor/workspace/observation.dart';

class FixtureSource extends SupportLab
    implements MediaAcquisition, FileObserver, PhotoObserver {
  Uint8List? thumbnail;
  @override
  Future<List<FileObservation>> inspectPhotos(
    void Function(ImportProgress) progress,
  ) async {
    return FileObservation.decode({
      'reports': [
        for (final still in [true, false])
          {
            'id': idFor(still ? 1 : 2).toLowerCase(),
            'name': still ? 'IMG_1634.HEIC' : 'IMG_1634.MOV',
            'byteCount': still ? 3182128 : 2723177,
            'format': still ? 'HEIC' : 'MOV',
            'image': still,
            'preview': thumbnail,
            'entries': [
              {
                'group': 'Photos library',
                'name': 'Component',
                'value': still ? 'Live Photo · Still' : 'Live Photo · Motion',
              },
              {
                'group': 'Photos library',
                'name': 'Asset resources',
                'value': '2',
              },
              {'group': 'Image', 'name': 'PixelWidth', 'value': '4032'},
              {'group': 'Image', 'name': 'PixelHeight', 'value': '3024'},
              {'group': 'TIFF', 'name': 'Model', 'value': 'iPhone 15 Pro Max'},
            ],
          },
      ],
    }, photos: true);
  }

  @override
  Future<List<FileObservation>> inspectFiles(
    void Function(ImportProgress) progress,
  ) async {
    return FileObservation.decode({
      'reports': [
        for (final index in [0, 1])
          {
            'id': idFor(index + 1).toLowerCase(),
            'name': 'Frame 0${index + 1}.tiff',
            'byteCount': 4384368,
            'image': true,
            'format': 'TIFF',
            'entries': [
              {'group': 'Image', 'name': 'PixelWidth', 'value': '1440'},
              {'group': 'Image', 'name': 'PixelHeight', 'value': '1014'},
              {
                'group': 'Exif',
                'name': 'ISOSpeedRatings',
                'value': index == 0 ? '100' : '250',
              },
              {
                'group': 'Exif',
                'name': 'FocalLength',
                'value': index == 0 ? '35' : '50',
              },
              {'group': 'TIFF', 'name': 'Model', 'value': 'Studio Camera'},
            ],
          },
      ],
    });
  }

  bool partial = false;
  @override
  Future<BatchImport> acquire(
    ImportSource source,
    void Function(ImportProgress) progress,
  ) async {
    if (partial) {
      return BatchImport(
        [illustrated(0), illustrated(1)],
        [
          'Item 3 · The download stopped responding. Download it in Photos or Files, then select it again.',
        ],
        false,
      );
    }
    return importBatch(photos: source != ImportSource.files);
  }
}

final patch = MetadataPatch(
  values: {'iso': 320, 'make': 'Apple', 'model': 'iPhone 15 Pro Max'},
);
MediaSession illustrated(int index, [Processing? processing]) {
  final samples = ['a/IMG_0001.jpg', 'b/IMG_0001.jpg', '天文 照片 01.jpeg'];
  final file = File(
    '${root.path}/fixtures/inputs/${samples[index % samples.length]}',
  );
  final base = fixture(id: idFor(index + 1), kind: MediaKind.jpeg);
  return MediaSession(
    id: base.id,
    sourceDigest: hashFor(index + 1),
    displayName: 'IMG_${4182 + index}.JPG',
    origin: 'Files',
    createdAt: DateTime.utc(2026, 10, 3, 11, 20),
    inspection: MediaInspection(
      kind: MediaKind.jpeg,
      byteCount: file.lengthSync(),
      metadata: {
        'make': 'Apple',
        'model': 'iPhone 15 Pro Max',
        'iso': '100',
        'dateTimeOriginal': '2026:06:29 13:15:00',
      },
      structure: base.inspection.structure,
      notes: [],
    ),
    previewPath: file.absolute.path,
    notes: [],
    processing: processing,
  );
}

Future<void> loadLensFrames(BuildContext context) async {
  for (final side in ['front', 'rear']) {
    for (final size in [594, 1650]) {
      if (!context.mounted) throw StateError('Lost guide context');
      final asset = ResizeImage(
        AssetImage('assets/guide-$side-hd.png'),
        width: size,
      );
      Object? error;
      await precacheImage(
        asset,
        context,
        onError: (e, _) {
          error = e;
        },
      );
      if (error != null) throw StateError('Lens decode failed: $error');
    }
  }
}

void checkLens(WidgetTester tester, int width) {
  final visible = tester
      .widgetList<RawImage>(find.byType(RawImage))
      .where((i) => i.image?.width == width);
  expect(
    visible,
    isNotEmpty,
    reason: 'Do not capture guide before $width px illustration loads',
  );
}

// Real bundles are asynchronous even when a widget test uses fake time.
// Warm the catalog in setUpAll in both ordinary and visual test modes.
Future<void> prepareEditorAssets() async {
  await loadEditorFonts();
  await loadCameraProfiles();
}

Future<void> loadEditorFonts() async {
  if (Platform.isWindows &&
      Platform.environment.containsKey('EDITOR_QA_OUTPUT')) {
    await loadWindowsFonts();
  } else {
    // Ahem's fixed square glyphs split even short words at large type.
    // Load the same redistributable Flutter SDK weights on every test host.
    final base =
        "${Platform.environment['FLUTTER_ROOT']!}/bin/cache/artifacts/material_fonts";
    for (final name in const [
      'Roboto',
      'CupertinoSystemText',
      'CupertinoSystemDisplay',
      'AppleSystemUIFont',
      '.SF UI Text',
      '.SF UI Display',
      '.SF Pro Text',
      '.SF Pro Display',
      'sans-serif',
    ]) {
      final loader = FontLoader(name);
      for (final weight in ['regular', 'medium', 'bold']) {
        loader.addFont(
          File('$base/roboto-$weight.ttf')
              .readAsBytes()
              .then(ByteData.sublistView),
        );
      }
      await loader.load();
    }
    if (Platform.environment.containsKey('EDITOR_QA_OUTPUT')) {
      await loadCaptureFonts();
    }
  }
}

Future<void> loadAssets() async {
  await loadWindowsFonts();
  await loadCameraProfiles();
}

Future<void> loadWindowsFonts() => loadCaptureFonts(windows: true);

Future<void> loadCaptureFonts({bool windows = false}) async {
  final base =
      "${Platform.environment['FLUTTER_ROOT']!}/bin/cache/artifacts/material_fonts";
  final raw = jsonDecode(
    File('.dart_tool/package_config.json').readAsStringSync(),
  );
  final cupertino = Directory.fromUri(
    Uri.parse(
      (raw['packages'] as List).firstWhere(
        (m) => m['name'] == 'cupertino_icons',
      )['rootUri'],
    ),
  ).path;
  for (final e in {
    if (windows) ...{
      // The Windows Flutter test runner has no system fallback for U+2192.
      // Resolve its default text alias locally. Never bundle system fonts.
      for (final family in [
        'Roboto',
        'CupertinoSystemText',
        'CupertinoSystemDisplay',
        'AppleSystemUIFont',
        '.SF UI Text',
        '.SF UI Display',
        '.SF Pro Text',
        '.SF Pro Display',
        'sans-serif',
      ])
        family: [
          "${Platform.environment['WINDIR']!}/Fonts/segoeui.ttf",
          "${Platform.environment['WINDIR']!}/Fonts/seguisb.ttf",
          "${Platform.environment['WINDIR']!}/Fonts/segoeuib.ttf",
        ],
      if (File("${Platform.environment['WINDIR']!}/Fonts/msyh.ttc")
          .existsSync())
        'Microsoft YaHei': [
          "${Platform.environment['WINDIR']!}/Fonts/msyh.ttc",
        ],
      if (File("${Platform.environment['WINDIR']!}/Fonts/seguiemj.ttf")
          .existsSync())
        'Segoe UI Emoji': [
          "${Platform.environment['WINDIR']!}/Fonts/seguiemj.ttf",
        ],
      'monospace': ["${Platform.environment['WINDIR']!}/Fonts/consola.ttf"],
    },
    'MaterialIcons': ['$base/materialicons-regular.otf'],
    'packages/cupertino_icons/CupertinoIcons': [
      '$cupertino/assets/CupertinoIcons.ttf',
    ],
  }.entries) {
    final loader = FontLoader(e.key);
    for (final file in e.value) {
      loader.addFont(
        File(file).readAsBytes().then((v) => ByteData.sublistView(v)),
      );
    }
    await loader.load();
  }
}

final root = Directory(Platform.environment['EDITOR_QA_OUTPUT']!);
void main() {
  if (!Platform.isWindows ||
      !Platform.environment.containsKey("EDITOR_QA_OUTPUT")) {
    throw StateError('Set EDITOR_QA_OUTPUT on Windows before rendering.');
  }
  TestWidgetsFlutterBinding.ensureInitialized();
  // Font registration is process-wide in a Flutter test suite. Repeating it
  // for every view retains another set of typefaces until the engine exits.
  setUpAll(loadAssets);
  late GlobalKey boundary;
  Future<void> snap(WidgetTester tester, String name) async {
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    if (name.startsWith('exposure-') ||
        name.startsWith('randomization-') ||
        name.startsWith('date-controls-') ||
        name.startsWith('dates-') ||
        name.startsWith('review-batch-')) {
      final boxes = <String, List<double>>{};
      for (final label in [
        'EXIF code 5',
        'EXIF code 16',
        'Randomize dates',
        'Dates',
        if (name.startsWith('review-batch-'))
          for (final tag in tester.widgetList<Text>(find.byType(Text)))
            if (RegExp(r'^ISO · [0-9]+$').hasMatch(tag.data ?? '')) tag.data!,
      ]) {
        for (final item in find.text(label).evaluate()) {
          final render = item.findRenderObject()! as RenderBox;
          final rect = render.localToGlobal(Offset.zero) & render.size;
          if (rect.top < 852 && rect.bottom > 0) {
            boxes[label] = [rect.left, rect.top, rect.right, rect.bottom];
          }
        }
      }
      for (final item in find.byKey(const Key('rollAll')).evaluate()) {
        final render = item.findRenderObject()! as RenderBox;
        final rect = render.localToGlobal(Offset.zero) & render.size;
        boxes['rollAll.target'] = [
          rect.left,
          rect.top,
          rect.right,
          rect.bottom,
        ];
      }
      final source = Platform.environment['CHECK_A11Y'] == '1'
          ? 'audit'
          : 'render';
      final actual = Directory('${root.path}/glyphs')
        ..createSync(recursive: true);
      File('${actual.path}/$name-$source.json')
          .writeAsStringSync(jsonEncode(boxes));
    }
    if (Platform.environment['CHECK_A11Y'] == '1') {
      final audit = <String, Object?>{};
      for (final rule in {
        'labels': labeledTapTargetGuideline,
        'targets': iOSTapTargetGuideline,
        'contrast': textContrastGuideline,
      }.entries) {
        final result = await rule.value.evaluate(tester);
        audit[rule.key] = result.passed
            ? null
            : result.reason ?? 'Failed without reason';
      }
      final dir = Directory('${root.path}/access')..createSync(recursive: true);
      File('${dir.path}/$name.json').writeAsStringSync(jsonEncode(audit));
      expect(tester.takeException(), isNull);
    }
    final node =
        boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final ok = await tester.runAsync(() async {
      final im = await node.toImage(pixelRatio: 2.0);
      try {
        final data = (await im.toByteData(format: ui.ImageByteFormat.png))!;
        final output = Directory('${root.path}/render')
          ..createSync(recursive: true);
        await File('${output.path}/$name.png')
            .writeAsBytes(data.buffer.asUint8List());
        return true;
      } finally {
        im.dispose();
      }
    });
    expect(ok, true);
  }

  Future<void> tap(WidgetTester tester, String key) async {
    final target = find.byKey(Key(key));
    if (target.evaluate().isEmpty) {
      await tester.scrollUntilVisible(
        target,
        150,
        scrollable: find.byType(Scrollable).last,
        maxScrolls: 30,
      );
    }
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  for (final theme in ['dark', 'light']) {
    for (final flow in const [
      "home",
      "activation",
      "edit",
      "settings",
      "batch",
      "recovery",
      "partial",
      "live",
      "readOnly",
      "support",
      "checked",
      "updates",
      "license",
      "appearance",
      "defaults",
      "lens",
      "review-edit",
      "review-batch",
      "places",
      "privacy",
      "saving",
      "presets",
      "history",
      "manual",
      "randomization",
      "errors",
    ]) {
      final scene =
          const <String, String>{
            "lens": "edit",
            "review-edit": "edit",
            "review-batch": "batch",
            "places": "edit",
            "privacy": "edit",
            "saving": "recovery",
            "presets": "settings",
            "history": "recovery",
            "manual": "edit",
            "randomization": "edit",
            "errors": "settings",
          }[flow] ??
          flow;
      testWidgets('$flow · $theme offline Flutter', (tester) async {
        tester.view.physicalSize = const Size(393, 852);
        tester.view.devicePixelRatio = 1;
        tester.view.padding = const FakeViewPadding(top: 54, bottom: 28);
        tester.view.viewPadding = const FakeViewPadding(top: 54, bottom: 28);
        addTearDown(tester.view.resetPadding);
        addTearDown(tester.view.resetViewPadding);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        tester.platformDispatcher.platformBrightnessTestValue = theme == 'dark'
            ? Brightness.dark
            : Brightness.light;
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
        boundary = GlobalKey();
        await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: Text('Loading'))),
        );
        final cxt = tester.element(find.byType(Scaffold));
        if (scene == 'recovery' || scene == 'edit' || scene == 'batch') {
          await tester.runAsync(() async {
            if (flow == 'lens') await loadLensFrames(cxt);
            for (
              int i = 0;
              i <
                  (scene == 'recovery'
                      ? 8
                      : scene == 'edit'
                      ? 1
                      : 3);
              i++
            ) {
              final img = FileImage(File(illustrated(i).previewPath!));
              if (!cxt.mounted) {
                throw StateError('Lost context');
              }
              await precacheImage(
                ResizeImage(
                  img,
                  width: 512,
                  height: 512,
                  policy: ResizeImagePolicy.fit,
                ),
                cxt,
              );
              if (!cxt.mounted) {
                throw StateError('Lost context');
              }
              await precacheImage(
                ResizeImage(
                  img,
                  width: 168,
                  height: 168,
                  policy: ResizeImagePolicy.fit,
                ),
                cxt,
              );
            }
          });
        }
        final b = FixtureSource()
          ..partial = scene == "partial"
          ..editorState = {'schemaVersion': 1, 'appearance': theme};
        if (scene == 'recovery') {
          b.sessions = List.generate(
            8,
            (i) => illustrated(
              i,
              i < 5
                  ? Processing(
                      id: idFor(400 + i),
                      createdAt: DateTime.utc(2026),
                      patch: const CameraPatch(
                        make: 'Apple',
                        model: 'iPhone 15 Pro Max',
                      ),
                      metadataPatch: patch,
                      inspection: fixture(kind: MediaKind.jpeg).inspection,
                      outputDisplayName: 'IMG_${7350 + i}.JPG',
                      planId: idFor(100 + i),
                      outputDigest: hashFor(12 + i),
                      integrity: const IntegrityReport(
                        IntegrityStatus.verified,
                        [IntegrityCheck('Media', 'passed', 'Checked')],
                        [],
                      ),
                    )
                  : null,
            ),
          );
          b.editorState['queue'] = List.generate(
            8,
            (i) => QueueItem(
              idFor(1 + i),
              patch,
              status: i < 5
                  ? 'completed'
                  : i == 5
                  ? 'failed'
                  : 'pending',
              sourceDigest: hashFor(1 + i),
              reservedName: 'IMG_${7350 + i}.JPG',
              planId: idFor(100 + i),
              message: i == 5 ? 'Processing stopped' : null,
            ).toMap(),
          );
        } else {
          b.batchImportResult = List.generate(
            scene == 'batch' ? 3 : 1,
            (i) => illustrated(i),
          );
        }
        if (scene == 'live') {
          b.thumbnail = await tester.runAsync(() async {
            final bytes = File(illustrated(0).previewPath!).readAsBytesSync();
            final codec = await ui.instantiateImageCodec(
              bytes,
              targetWidth: 408,
            );
            try {
              final image = (await codec.getNextFrame()).image;
              try {
                final data = await image.toByteData(
                  format: ui.ImageByteFormat.png,
                );
                return data!.buffer.asUint8List();
              } finally {
                image.dispose();
              }
            } finally {
              codec.dispose();
            }
          });
        }
        final c = EditorController(b);
        addTearDown(c.dispose);
        final lic = FakeLicenseBridge()
          ..access = scene == 'activation'
              ? const LicenseAccess(
                  allowed: false,
                  reason: 'rate_limited',
                  retryAfterSeconds: 55,
                  hasStoredKey: true,
                )
              : LicenseAccess(
                  allowed: true,
                  reason: 'active',
                  expiresAt: DateTime.now().add(const Duration(hours: 6)),
                  verifiedAt: DateTime.now(),
                  hasStoredKey: true,
                );
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MetadataEditorApp(
              controller: c,
              applicationBuilder:
                  const [
                    'activation',
                    'support',
                    'updates',
                    'license',
                    'settings',
                    'checked',
                  ].contains(scene)
                  ? (ctx, child) => ZlarpLicenseGate(bridge: lic, child: child!)
                  : null,
            ),
          ),
        );
        await tester.pumpAndSettle();
        if (scene == 'recovery') {
          if (flow == scene) await snap(tester, 'resume-$theme');
          await tap(tester, 'resumeHome');
        }
        if (scene == 'settings') await tap(tester, 'openSettings');
        if (scene == 'edit' || scene == 'batch') {
          await tap(tester, 'selectMedia');
          if (flow == 'edit') await snap(tester, 'import-$theme');
          await tap(tester, 'importFiles');
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 160)),
        );
        await tester.pumpAndSettle();
        if (flow == scene &&
            [
              'home',
              'activation',
              'edit',
              'settings',
              'batch',
              'recovery',
            ].contains(scene)) {
          await snap(tester, '$scene-$theme');
        }
        if (scene == 'defaults' || scene == 'appearance') {
          await tap(tester, 'openSettings');
          await tap(
            tester,
            scene == 'defaults' ? 'editingDefaults' : 'appearanceRow',
          );
          await snap(tester, '$scene-$theme');
        }
        if (const [
          'support',
          'checked',
          'updates',
          'license',
        ].contains(scene)) {
          await tap(tester, 'openSettings');
          await tap(
            tester,
            scene == 'updates'
                ? 'appInformationRow'
                : scene == 'license'
                ? 'licenseRow'
                : 'engineDetails',
          );
          if (scene == 'checked') await tap(tester, 'runDiagnostics');
          await snap(tester, '$scene-$theme');
        }
        if (scene == 'partial') {
          await tap(tester, 'selectMedia');
          await snap(tester, 'source-$theme');
          await tap(tester, 'importPhotos');
          await snap(tester, 'partial-$theme');
          await tap(tester, 'incompleteImport');
          await snap(tester, 'import-retry-$theme');
        }
        if (scene == 'readOnly') {
          await tap(tester, 'selectMedia');
          await snap(tester, 'inspect-picker-$theme');
          await tap(tester, 'inspectFiles');
          await tap(tester, 'inspect-compare');
          await snap(tester, 'inspect-compare-$theme');
        }
        if (scene == 'live') {
          await tap(tester, 'selectMedia');
          await snap(tester, 'live-source-$theme');
          await tap(tester, 'inspectPhotos');
          expect(
            find.textContaining('Both parts of this Live Photo'),
            findsOneWidget,
          );
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 150)),
          );
          await snap(tester, 'live-report-$theme');
        }
        if (const ["lens"].contains(flow)) {
          if (scene == 'edit') {
            await tap(tester, 'chooseMainCamera');
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 450)),
            );
            await tester.pumpAndSettle();
            checkLens(tester, 594);
            await snap(tester, 'lens-$theme');
            await tester.tap(find.byKey(const Key('lens-front')));
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 400)),
            );
            await tester.pumpAndSettle();
            checkLens(tester, 594);
            await snap(tester, 'lens-front-$theme');
            await tap(tester, 'lensGuide');
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 500)),
            );
            await tester.pumpAndSettle();
            checkLens(tester, 1650);
            await snap(tester, 'guide-$theme');
          }
        }
        if (const ["review-edit", "review-batch"].contains(flow)) {
          if (scene == 'batch' || scene == 'edit') {
            await tap(tester, 'primaryeditAction');
            await snap(tester, 'review-$scene-$theme');
          }
        }
        if (const ["places"].contains(flow)) {
          if (scene == 'edit') {
            await tap(tester, 'locationOptions');
            await snap(tester, 'location-$theme');
          }
        }
        if (const ["privacy"].contains(flow)) {
          if (scene == 'edit') {
            await tap(tester, 'manualEditing');
            await tap(tester, 'privacyScrubFromManual');
            await tap(tester, 'category-Location');
            await snap(tester, 'privacy-$theme');
          }
        }
        if (const ["saving", "presets"].contains(flow)) {
          if (scene == 'recovery') {
            final items = b.sessions
                .where((e) => e.processing != null)
                .take(3)
                .toList();
            final ctx = tester.element(find.byType(Scaffold).last);
            SaveScreen.open(ctx, c, items);
            await snap(tester, 'save-select-$theme');
            await tap(tester, 'chooseDestination');
            await snap(tester, 'save-options-$theme');
            await tap(tester, 'pick_photos');
            await tap(tester, 'deliverSelection');
            await snap(tester, 'save-photos-$theme');
            await tester.tap(find.text('Cancel').last);
            await tester.pumpAndSettle();
            b.results.add(
              SaveReceipt(
                items.first.processing!.id,
                Destination.photos,
                SaveOutcome.pending,
                DateTime.utc(2026),
              ),
            );
            await c.refreshDeliveries();
            await snap(tester, 'save-uncertain-$theme');
            await tap(tester, 'resolve_${items.first.processing!.id}_photos');
            await snap(tester, 'save-check-$theme');
          }
          if (scene == 'settings') {
            await c.addPresets([
              SavedPreset(
                idFor(878),
                'Studio credits',
                MetadataPatch(values: {'copyright': 'Studio'}),
                folder: 'Portraits',
                favorite: true,
              ),
            ]);
            await tap(tester, 'savedPresetsRow');
            await snap(tester, 'preset-library-$theme');
          }
        }
        if (const ["history"].contains(flow)) {
          if (scene == 'recovery') {
            final ctx = tester.element(find.byType(Scaffold).last);
            c.activity = ActivityLog()
                .starting(c.queue, null)
                .sync(c.queue, []);
            Navigator.push(
              ctx,
              MaterialPageRoute(builder: (_) => HistoryScreen(controller: c)),
            );
            await snap(tester, 'activity-$theme');
            await tap(tester, 'run_${c.activity.active}');
            await snap(tester, 'activity-details-$theme');
            await tap(tester, 'settingsDestinationBack');
            await tap(tester, 'retentionDetails');
            await snap(tester, 'retention-$theme');
            await tap(tester, 'settingsDestinationBack');
            await tap(tester, 'storageDetails');
            await snap(tester, 'storage-$theme');
          }
        }
        if (const ["manual"].contains(flow)) {
          if (scene == 'edit') {
            Future<void> reveal(Finder target, {double align = 0.15}) async {
              await tester.ensureVisible(target);
              await tester.pumpAndSettle();
              await Scrollable.ensureVisible(
                tester.element(target),
                alignment: align,
              );
              await tester.pumpAndSettle();
            }

            Future<void> press(Finder target) async {
              await reveal(target);
              await tester.tap(target);
              await tester.pumpAndSettle();
            }

            await press(find.text('Manual editing').first);
            await press(find.text('Advanced metadata').first);
            await press(find.text('Exposure').last);
            await press(find.byKey(const Key('whiteBalanceMode')));
            await tester.tap(find.text('Set').last);
            await tester.pumpAndSettle();
            await press(find.byKey(const Key('whiteBalance')));
            await tester.tap(find.text('Automatic').last);
            await tester.pumpAndSettle();
            await reveal(
              find.byKey(const Key('meteringModeMode')),
              align: 0.03,
            );
            for (final f in [
              find.byKey(const Key('meteringModeMode')),
              find.byKey(const Key('restore-meteringMode')),
            ]) {
              expect(
                tester.getSize(f).height,
                greaterThanOrEqualTo(44),
                reason: f.toString(),
              );
              expect(tester.getTopLeft(f).dy, greaterThan(90));
              expect(tester.getBottomLeft(f).dy, lessThan(720));
            }
            await snap(tester, 'exposure-$theme');
            await reveal(find.text('Dates').last, align: 0.34);
            await snap(tester, 'dates-$theme');
            await press(find.text('Description').first);
            await press(find.byKey(const Key('ratingMode')));
            await tester.tap(find.text('Set').last);
            await tester.pumpAndSettle();
            await press(find.byKey(const Key('rating')));
            await tester.tap(find.text('4 stars').last);
            await tester.pumpAndSettle();
            await reveal(find.byKey(const Key('rating')), align: 0.66);
            await snap(tester, 'description-$theme');
          }
        }
        if (flow == 'randomization') {
          await tap(tester, 'randomizationSummary');
          await snap(tester, 'randomization-$theme');
          await Scrollable.ensureVisible(
            tester.element(find.text('Randomize dates')),
            alignment: 0.25,
          );
          await tester.pumpAndSettle();
          await snap(tester, 'date-controls-$theme');
        }
        if (flow == 'errors') {
          await tap(tester, 'errorGuideRow');
          await snap(tester, 'errors-$theme');
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
    }
  }
}
