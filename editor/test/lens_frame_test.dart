// Dart · lens_frame_test.dart · Flutter · camera guide loading and fallback
import 'dart:async';
import 'dart:io';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/camera/lens_picker.dart';
import 'package:metadata_editor/camera_profiles.dart';

import 'qa/matrix.dart' show configure, displays, frame;
import 'qa/visual_windows.dart'
    show checkLens, loadLensFrames, prepareEditorAssets;

class _DelayGuide extends CachingAssetBundle {
  final block = Completer<ByteData>();
  @override
  Future<ByteData> load(String key) {
    if (key.startsWith('assets/guide-')) return block.future;
    return rootBundle.load(key);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  final dump =
      Platform.isWindows &&
      Platform.environment.containsKey('EDITOR_QA_OUTPUT');
  final marker = find.descendant(
    of: find.byType(LensArt),
    matching: find.byWidgetPredicate((w) {
      if (w is! DecoratedBox) return false;
      final decoration = w.decoration;
      return decoration is BoxDecoration && decoration.shape == BoxShape.circle;
    }),
  );
  for (final large in [false, true]) {
    testWidgets(
      'Lens guide marker follows decoded art including failure large=$large',
      (t) async {
        final index = large ? 3 : 0;
        configure(
          t,
          displays[index],
          dark: large,
          scale: 1,
          reduce: false,
          bold: false,
          index: index,
        );
        final root = GlobalKey();
        final slow = _DelayGuide();
        final art = find.byType(LensArt);
        Future<void> mount(String side, AssetBundle bundle) async {
          await t.pumpWidget(
            RepaintBoundary(
              key: root,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: large ? AppTheme.darkTheme() : AppTheme.lightTheme(),
                home: Scaffold(
                  appBar: AppBar(title: const Text('Lens guide')),
                  body: DefaultAssetBundle(
                    bundle: bundle,
                    child: Center(
                      child: SizedBox(
                        width: large ? 350 : 160,
                        child: LensArt(
                          ProfileCamera(side, side, {}, {}),
                          large: large,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await t.pumpAndSettle();
        }

        Future<void> capture(String label) async {
          if (dump) {
            await frame(t, root, '$index-$label', folder: 'lens-states');
          }
        }

        await mount('main', slow);
        final area = t.getRect(art);
        await capture('waiting');
        final before = marker.evaluate().length;
        expect(find.byIcon(CupertinoIcons.camera), findsOneWidget);
        slow.block.completeError(StateError('Guide unavailable'));
        await t.pumpAndSettle();
        await capture('fallback');
        expect(find.byIcon(CupertinoIcons.camera), findsOneWidget);
        expect(t.getRect(art), area);
        expect([before, marker.evaluate().length], [0, 0]);
        await t.runAsync(
          () => loadLensFrames(t.element(find.byType(Scaffold))),
        );
        for (final (side, x, y) in [
          ('main', .30134, .75026),
          ('ultra', .3358, .39026),
          ('tele', .58013, .59823),
          ('front', .55365, .45799),
        ]) {
          await mount(side, rootBundle);
          checkLens(t, large ? 1650 : 594);
          expect(t.getRect(art), area);
          expect(marker, findsOneWidget);
          expect(
            t.getCenter(marker).dx,
            closeTo(area.left + area.width * x, .5),
          );
          expect(
            t.getCenter(marker).dy,
            closeTo(area.top + area.height * y, .5),
          );
          await capture(side);
        }
        expect(t.takeException(), isNull);
      },
    );
  }
}
