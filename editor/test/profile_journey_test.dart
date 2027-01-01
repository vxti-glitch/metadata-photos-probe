// Dart · profile_journey_test.dart · production camera creation, management and selection.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/camera/library.dart';
import 'package:metadata_editor/camera/profile_editor.dart';
import 'package:metadata_editor/camera/profile_browser.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/workspace/documents.dart';

import 'fake_media_bridge.dart';
import 'qa/visual_windows.dart' as art show loadAssets;

class _CameraLab extends FakeMediaBridge implements DocumentExchange {
  Map<String, Object?>? document;
  @override
  Future<List<InspectedTag>> inspectTags(String id) async => const [];
  @override
  Future<bool> exportDocument(
    DocumentKind kind,
    Map<String, Object?> data,
  ) async {
    expect(kind, DocumentKind.cameras);
    document = data;
    return true;
  }

  @override
  Future<Map<String, Object?>?> importDocument(DocumentKind kind) async {
    expect(kind, DocumentKind.cameras);
    return document;
  }
}

final _capture =
    Platform.isWindows &&
    Platform.environment.containsKey('EDITOR_QA_PROFILES');

class _Browser {
  _Browser(this.t);
  final WidgetTester t;
  final frame = GlobalKey();
  final bridge = _CameraLab();
  late final c = EditorController(bridge);
  late final String look;
  CameraProfile? selected;
  Future<void> open(
    List<CameraProfile> models, {
    bool compact = false,
    bool night = false,
  }) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = compact ? const Size(320, 568) : const Size(390, 844);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    look = '${compact ? "small" : "standard"}-${night ? "night" : "day"}';
    await c.initialize();
    addTearDown(c.dispose);
    await t.pumpWidget(
      RepaintBoundary(
        key: frame,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: night ? AppTheme.darkTheme() : AppTheme.lightTheme(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(compact ? 1.7 : 1)),
            child: child!,
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  selected = await Navigator.push<CameraProfile>(
                    context,
                    MaterialPageRoute(
                      builder: (_) =>
                          ProfileBrowser(controller: c, catalog: models),
                    ),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tap(find.text('Open'));
  }

  Future<void> capture(String name) async {
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    if (!_capture) return;
    final node =
        frame.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    expect(
      await t.runAsync(() async {
        final img = await node.toImage(pixelRatio: 2);
        final png = (await img.toByteData(format: ui.ImageByteFormat.png))!;
        final dir = Directory(Platform.environment['EDITOR_QA_PROFILES']!)
          ..createSync(recursive: true);
        await File('${dir.path}/$look-$name.png')
            .writeAsBytes(png.buffer.asUint8List());
        img.dispose();
        return true;
      }),
      true,
    );
  }

  Finder field(String name) => find.byElementPredicate(
    (e) =>
        e.widget is TextField &&
        ((e.widget as TextField).decoration?.labelText == name ||
            e.findAncestorWidgetOfExactType<Semantics>()?.properties.label ==
                name ||
            e.findAncestorWidgetOfExactType<TextFormField>() != null &&
                _visibleLabel(e, name)),
    description: name,
  );

  bool _visibleLabel(Element e, String name) {
    var found = false;
    e.visitAncestorElements((element) {
      final w = element.widget;
      found = w is Semantics && w.properties.label == name;
      return !found && w is! ListView;
    });
    return found;
  }

  Future<void> see(Finder f, {bool up = false}) async {
    if (f.evaluate().isEmpty) {
      final scroll = find
          .byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
          )
          .first;
      await t.scrollUntilVisible(
        f,
        up ? -180 : 180,
        scrollable: scroll,
        maxScrolls: 24,
      );
    }
    await t.ensureVisible(f);
    await t.pumpAndSettle();
  }

  Future<void> tap(Finder f, {bool up = false}) async {
    await see(f, up: up);
    expect(f.hitTestable(), findsOneWidget);
    await t.tap(f);
    await t.pumpAndSettle();
  }

  Future<void> write(String label, String text, {bool up = false}) async {
    final f = field(label);
    await see(f, up: up);
    await t.enterText(f, text);
    await t.pumpAndSettle();
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pumpAndSettle();
  }

  Future<void> manage(String action) async {
    await tap(find.byTooltip('Manage profiles'));
    await tap(find.text(action));
  }

  Future<void> option(String model, String action) async {
    await tap(find.byTooltip('Options for $model'));
    await tap(find.text(action));
  }

  Future<void> search(String value) async {
    final f = find.byType(TextField);
    await t.enterText(f, value);
    await t.pumpAndSettle();
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pumpAndSettle();
  }

  Future<void> position(String title) async {
    await tap(find.byType(DropdownButton<String>));
    await tap(find.text(title).last);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<CameraProfile> models;
  setUpAll(() async {
    if (_capture) await art.loadAssets();
    models = await loadCameraProfiles();
  });
  for (final compact in [true, false]) {
    for (final night in [true, false]) {
      final suffix = 'compact=$compact dark=$night';
      testWidgets(
        'Profile keeps entered fields after keyboard dismissal and scrolling $suffix',
        (t) async {
          final b = _Browser(t);
          await b.open(models, compact: compact, night: night);
          await b.manage('Create profile');
          await b.write('Manufacturer', 'Lab');
          await b.write('Model', 'Field Camera 7');
          await b.capture('create');
          await b.write('Lens description', 'Lab 28 mm');
          await b.write('Actual focal length (mm)', '7,2');
          await b.write('35 mm equivalent (mm)', '28');
          await b.see(find.text('Save profile'));
          await b.capture('end');
          await b.see(b.field('Manufacturer'), up: true);
          await b.capture('return');
          expect(
            t.widget<TextField>(b.field('Manufacturer')).controller!.text,
            'Lab',
          );
          expect(
            t.widget<TextField>(b.field('Model')).controller!.text,
            'Field Camera 7',
          );
        },
      );
      testWidgets(
        'Changing lens position updates only the suggested label $suffix',
        (t) async {
          final b = _Browser(t);
          await b.open(models, compact: compact, night: night);
          await b.manage('Create profile');
          await b.position('Front Camera');
          await b.see(b.field('Camera name'));
          await b.capture('front');
          expect(
            t.widget<TextField>(b.field('Camera name')).controller!.text,
            'Front Camera',
          );
          await b.write('Camera name', 'Side lens');
          await b.position('Ultra Wide');
          expect(
            t.widget<TextField>(b.field('Camera name')).controller!.text,
            'Side lens',
          );
          await b.tap(find.byTooltip('Cancel'));
          expect(b.c.cameras.custom, isEmpty);
        },
      );
    }
  }
  testWidgets(
    'Profile creation validates numeric input and save persists partial optics',
    (t) async {
      final b = _Browser(t);
      await b.open(models);
      await b.capture('models');
      await b.manage('Create profile');
      await b.write('Manufacturer', 'Lab');
      await b.write('Model', 'Field Camera 7');
      await b.write('Lens description', 'Lab 28 mm');
      await b.write('Aperture (ƒ-number)', 'NaN');
      await b.tap(find.text('Save profile'));
      await b.capture('invalid');
      expect(find.text('Check the lens measurements.'), findsOneWidget);
      expect(b.c.cameras.custom, isEmpty);
      await b.write('Aperture (ƒ-number)', '2,4');
      await b.tap(find.text('Add another lens'));
      await b.tap(find.byTooltip('Remove this lens').last);
      await b.tap(find.text('Save profile'));
      await b.capture('personal');
      expect(find.byType(ProfileEditor), findsNothing);
      final p = b.c.cameras.custom.single;
      expect(p.model, 'Field Camera 7');
      expect(p.make, 'Lab');
      expect(p.cameras.single.fields, {
        'lensModel': 'Lab 28 mm',
        'fNumber': 2.4,
      });
      await b.option(p.model, 'Add to favorites');
      await b.option(p.model, 'Export profile');
      expect(CameraLibrary.read(b.bridge.document!).single.model, p.model);
      await b.option(p.model, 'Remove profile');
      await b.capture('confirm');
      await b.tap(find.text('Cancel'));
      expect(b.c.cameras.custom.single.id, p.id);
      final next = EditorController(b.bridge);
      addTearDown(next.dispose);
      await next.initialize();
      expect(next.cameras.favorites, contains(p.id));
      expect(next.cameras.custom.single.portable(), p.portable());
      await b.option(p.model, 'Remove profile');
      await b.tap(find.text('Remove'));
      expect(b.c.cameras.custom, isEmpty);
      expect(b.c.cameras.favorites, isEmpty);
      await b.manage('Import profiles');
      await b.tap(find.text('Import'));
      expect(b.c.cameras.custom.single.model, p.model);
      expect(b.c.cameras.custom.single.id, isNot(p.id));
      await b.manage('Export personal profiles');
      expect(b.bridge.document!['profiles'], hasLength(1));
    },
  );
  testWidgets('Search, compare, duplicate and choose a personal model', (
    t,
  ) async {
    final b = _Browser(t);
    await b.open(models, night: true);
    await b.search('absent brand');
    expect(find.textContaining('No matching models'), findsOneWidget);
    await b.search('15 Pro Max');
    const name = 'iPhone 15 Pro Max';
    await b.capture('search');
    await b.option(name, 'View profile');
    await b.capture('preview');
    expect(find.text('Camera profile'), findsOneWidget);
    await t.pageBack();
    await t.pumpAndSettle();
    await b.option(name, 'Compare with…');
    await b.search('iPhone 14 Pro Max');
    await b.tap(find.widgetWithText(ListTile, 'iPhone 14 Pro Max'));
    await b.capture('compare');
    expect(find.text('Compare profiles'), findsOneWidget);
    await t.pageBack();
    await t.pumpAndSettle();
    await b.option(name, 'Duplicate profile');
    await b.write('Model', 'Test device');
    await b.tap(find.text('Save profile'));
    await b.capture('duplicate');
    expect(
      b.c.cameras.custom.single.cameras,
      hasLength(models.firstWhere((m) => m.model == name).cameras.length),
    );
    await b.tap(find.text('Test device'));
    expect(b.selected?.model, 'Test device');
  });
}
