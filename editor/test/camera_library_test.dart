// Dart · camera_library_test.dart · Flutter · provenance, persistence and picker behavior
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/camera/lens_picker.dart';
import 'package:metadata_editor/camera/library.dart';
import 'package:metadata_editor/editor_controller.dart';

import 'fake_media_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<CameraProfile> catalog;
  late CameraProfile p;
  setUpAll(() async {
    catalog = await loadCameraProfiles();
    p = catalog.firstWhere((p) => p.model == 'iPhone 15 Pro Max');
  });

  test(
    'every lens is portable without granting an imported model official status',
    () {
      final result = CameraLibrary.read(
        jsonDecode(jsonEncode(CameraLibrary.document(catalog))),
      );
      expect(result.length, catalog.length);
      for (final (i, model) in result.indexed) {
        expect(model.sources, isEmpty);
        expect(model.isCustom, isTrue);
        expect(model.id, isNot(catalog[i].id));
        expect(
          model.cameras.map((c) => c.fields),
          catalog[i].cameras.map((c) => c.fields),
        );
        expect(
          model.cameras.expand((c) => c.evidence.values),
          everyElement('custom'),
        );
      }
      expect(catalog.last.cameras.single.fields['focalLength'], 35);
      expect(
        catalog
            .firstWhere((p) => p.brand == 'Xiaomi')
            .cameras[1]
            .fields
            .containsKey('focalLength'),
        isFalse,
      );
    },
  );
  test('corrupt records are retained without sacrificing valid entries', () {
    final copy = customCamera(p.portable());
    final preferences = const CameraLibrary()
        .add([copy])
        .visit(p.id)
        .star(copy.id)
        .setDefault(copy, copy.cameras.last);
    final data = preferences.toMap();
    data['custom'] = [
      copy.portable(),
      {'id': 3},
      copy.portable(),
    ];
    final result = CameraLibrary.restore(jsonDecode(jsonEncode(data)));
    expect(result.primary, copy.id);
    expect(result.lens, 'front');
    expect(result.recent, [p.id]);
    expect(result.custom.single.id, copy.id);
    expect(result.isolated.length, 2);
    expect(result.remove(copy.id).primary, isNull);
    expect(result.remove(copy.id).favorites, isEmpty);
  });
  test('documents cannot import non-lens edits or alter source assurance', () {
    for (final field in [
      {'latitude': 1},
      {'iso': 99},
      {'fNumber': -1},
      {'focalLength35mm': 2.5},
      {'lensModel': 'x\u0000'},
    ]) {
      final data = p.portable();
      final first = (data['cameras'] as List).first as Map;
      first['fields'] = {...first['fields'] as Map, ...field};
      expect(() => customCamera(data), throwsFormatException);
    }
    expect(
      () => customCamera({
        ...p.portable(),
        'sources': ['unknown'],
      }),
      throwsFormatException,
    );
    expect(
      () => CameraLibrary.read({
        'version': 0,
        'document': 'cameras',
        'profiles': [],
      }),
      throwsFormatException,
    );
  });
  test(
    'custom selection survives cold restoration and failed write rolls back',
    () async {
      final bridge = FakeMediaBridge();
      final first = EditorController(bridge), next = EditorController(bridge);
      addTearDown(first.dispose);
      addTearDown(next.dispose);
      await first.initialize();
      expect(
        await first.saveCameras(first.cameras.setDefault(p, p.cameras[1])),
        isTrue,
      );
      await next.initialize();
      expect(next.cameras.lens, 'ultra');
      bridge.stateSaveError = const FormatException('Busy');
      expect(await next.saveCameras(next.cameras.star(p.id)), isFalse);
      expect(next.cameras.favorites, isEmpty);
    },
  );
  for (final size in [1.0, 2.0]) {
    testWidgets(
      'camera at scale $size uses explicit commit and cancellable preview',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(320, 568);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final c = EditorController(FakeMediaBridge());
        addTearDown(c.dispose);
        await c.initialize();
        LensChoice? chosen;
        await tester.pumpWidget(
          MaterialApp(
            builder: (ctx, child) => MediaQuery(
              data: MediaQuery.of(ctx)
                  .copyWith(textScaler: TextScaler.linear(size)),
              child: child!,
            ),
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () async {
                    chosen = await Navigator.of(context).push<LensChoice>(
                      MaterialPageRoute(
                        builder: (_) => LensPicker(
                          controller: c,
                          matched: true,
                          catalog: catalog,
                          initial: (profile: p, camera: p.cameras.first),
                        ),
                      ),
                    );
                  },
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        );
        for (final commit in [false, true]) {
          await tester.tap(find.text('Open'));
          await tester.pumpAndSettle();
          await tester.tap(find.byTooltip('Add to favorites'));
          await tester.pumpAndSettle();
          expect(c.cameras.favorites, contains(p.id));
          await tester.tap(find.byTooltip('Remove from favorites'));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('lensGuide')));
          await tester.pumpAndSettle();
          expect(find.text('Lens guide'), findsOneWidget);
          await tester.pageBack();
          await tester.pumpAndSettle();
          final other = find.byKey(const Key('lens-front'));
          await tester.scrollUntilVisible(
            other,
            180,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pumpAndSettle();
          await tester.tap(other);
          await tester.pumpAndSettle();
          expect(chosen, isNull);
          if (commit) {
            await tester.tap(find.byKey(const Key('useCamera')));
          } else {
            await tester.pageBack();
          }
          await tester.pumpAndSettle();
          expect(chosen?.camera.id, commit ? 'front' : null);
          expect(tester.takeException(), isNull);
        }
      },
    );
  }
}
