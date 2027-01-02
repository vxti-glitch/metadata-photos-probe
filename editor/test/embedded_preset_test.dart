// Dart · embedded_preset_test.dart · Flutter · optional device discovery and standalone form actions
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/metadata_form.dart';
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/preferences.dart';
import 'package:metadata_editor/preferences_screen.dart';

import 'qa/matrix.dart' show configure, displays, frame;
import 'qa/visual_windows.dart' show prepareEditorAssets;
import 'workspace_recovery_test.dart' as lab;

class _Host extends lab.DurableLab {
  _Host() : super(2);
  bool fails = false, unknown = false;
  Completer<Map<String, String>?>? delayed;
  @override
  Future<Map<String, String>?> getHostDevice() async {
    if (fails) throw const FormatException('Host temporarily unavailable');
    if (unknown) return null;
    return delayed == null ? super.getHostDevice() : delayed!.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  late _Host b;
  late EditorController c;
  late GlobalKey root;
  Finder key(String name) => find.byKey(Key(name));
  Future<void> shot(WidgetTester t, String name) async {
    if (Platform.isWindows &&
        Platform.environment.containsKey('EDITOR_QA_OUTPUT')) {
      await frame(t, root, name, folder: 'profiles');
    }
  }

  Future<void> open(
    WidgetTester t, {
    bool preferences = false,
    bool fails = false,
    bool batch = false,
    bool saved = false,
    bool processed = false,
    bool dates = true,
    bool full = false,
    double scale = 1,
  }) async {
    configure(
      t,
      displays[scale > 1 ? 0 : 1],
      dark: true,
      scale: scale,
      reduce: false,
      bold: scale > 1,
      index: 1,
    );
    b = _Host()..fails = fails;
    c = await lab.open(b);
    c.select(c.sessions.first);
    c.preferences = EditorPreferences(randomDates: dates);
    if (saved) {
      c
        ..selectedBrand = 'Apple'
        ..selectedProfileId = 'apple-iphone-15-pro-max'
        ..selectedCameraId = 'ultra';
    }
    if (processed) {
      await c.processMetadata(
        MetadataPatch(values: {'iso': 640}, removals: {'artist'}),
      );
      expect(c.canExport, true);
    }
    if (batch) c.batchSelection.addAll(c.sessions.map((s) => s.id));
    root = GlobalKey();
    await t.pumpWidget(
      RepaintBoundary(
        key: root,
        child: MaterialApp(
          theme: AppTheme.darkTheme(),
          debugShowCheckedModeBanner: false,
          home: preferences
              ? EditorDefaults(controller: c)
              : Scaffold(
                  body: SafeArea(
                    child: full
                        ? MetadataForm(
                            controller: c,
                            session: c.selected!,
                            batch: batch,
                            fillAvailableSpace: true,
                          )
                        : SingleChildScrollView(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                              ),
                              child: MetadataForm(
                                controller: c,
                                session: c.selected!,
                                batch: batch,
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

  Future<void> press(WidgetTester t, Finder f) async {
    expect(f, findsOneWidget);
    if (f.hitTestable().evaluate().isEmpty) {
      await Scrollable.ensureVisible(t.element(f), alignment: .48);
      await t.pumpAndSettle();
    }
    expect(f.hitTestable(), findsOneWidget);
    await t.tap(f);
    await t.pumpAndSettle();
  }

  for (final full in [false, true]) {
    testWidgets(
      'a review cannot submit a different selection after the button is built (full $full)',
      (t) async {
        await open(t, saved: true, full: full);
        if (full) await press(t, key('primaryeditAction'));
        final callback = t
            .widget<FilledButton>(key(full ? 'primaryreviewAction' : 'process'))
            .onPressed!;
        c.select(c.sessions.last);
        callback();
        await t.pumpAndSettle();
        expect(b.calls, isEmpty);
        expect(c.selected?.id, lab.idFor(2));
        expect(c.sessions.every((s) => s.processing == null), true);
      },
    );
  }
  testWidgets(
    'late verification in Details must not act on a different project',
    (t) async {
      await open(t, processed: true);
      await press(t, find.text('Details'));
      final callback = t
          .widget<TextButton>(
            find.widgetWithText(
              TextButton,
              'Verify downloaded iCloud original',
            ),
          )
          .onPressed!;
      c.select(c.sessions.last);
      await c.processMetadata(lab.patch);
      expect(c.canExport, true);
      expect(c.notice, EditorController.copyReadyNotice);
      callback();
      await t.pumpAndSettle();
      expect(c.notice, EditorController.copyReadyNotice);
      expect(c.error, isNull);
    },
  );
  for (final action in ['exportFiles', 'shareFiles']) {
    testWidgets(
      'a saved embedded action never transfers to a replacement item ($action)',
      (t) async {
        await open(t, processed: true);
        final f = key(action);
        final callback = action == 'exportFiles'
            ? t.widget<FilledButton>(f).onPressed!
            : t.widget<OutlinedButton>(f).onPressed!;
        c.select(c.sessions.last);
        await c.processMetadata(lab.patch);
        expect(c.canExport, true);
        callback();
        await t.pumpAndSettle();
        expect(b.exports + b.shares, 0);
        expect(key('exportFiles'), findsNothing);
      },
    );
  }
  testWidgets(
    'successful standalone processing presents the new copy without a host rebuild',
    (t) async {
      await open(t, saved: true);
      await press(t, key('process'));
      expect(b.calls, [lab.idFor(1)]);
      expect(c.canExport, true);
      expect(key('exportFiles'), findsOneWidget);
      await press(t, find.text('Details'));
      expect(find.text('Requested · lensModel'), findsOneWidget);
      expect(find.text('Requested · focalLength35mm'), findsOneWidget);
      expect(
        c.selected!.processing!.metadataPatch!.values['focalLength35mm'],
        13,
      );
    },
  );
  testWidgets('a device lookup failure cannot hide manual camera preferences', (
    t,
  ) async {
    await open(t, preferences: true, fails: true);
    await press(t, key('defaultCamera'));
    await shot(t, 'default');
    expect(find.text('Select Camera Model'), findsOneWidget);
    await t.enterText(find.byType(EditableText).first, 'iPhone 15 Pro Max');
    await t.pumpAndSettle();
    await press(t, find.text('iPhone 15 Pro Max').last);
    expect(find.textContaining('Auto-matched'), findsNothing);
    await press(t, key('useCamera'));
    expect(c.cameras.primary, 'apple-iphone-15-pro-max');
    await press(t, key('defaultCamera'));
    expect(key('useCamera'), findsOneWidget);
  });
  testWidgets(
    'embedded brand and model search still works after a failed host lookup',
    (t) async {
      await open(t, fails: true);
      await shot(t, 'catalog');
      await press(t, key('profileBrand'));
      await shot(t, 'brands');
      expect(find.text('A'), findsOneWidget);
      expect(find.text('1 camera model'), findsWidgets);
      expect(find.text('1 camera models'), findsNothing);
      await press(t, find.text('Apple').last);
      await press(t, key('searchModels'));
      await t.enterText(find.byType(TextField).last, 'iPhone 15 Pro Max');
      await t.pumpAndSettle();
      await press(t, find.text('iPhone 15 Pro Max').last);
      expect(c.selectedProfileId, 'apple-iphone-15-pro-max');
      await press(t, key('applyProfile'));
      await press(t, find.text('Details'));
      expect(find.text('Camera profile evidence'), findsOneWidget);
    },
  );
  for (final failed in [true, false]) {
    testWidgets(
      'explicit match can recover when device name unavailable (fails $failed)',
      (t) async {
        await open(t);
        b
          ..fails = failed
          ..unknown = !failed;
        await press(t, key('matchDeviceButton'));
        await shot(t, failed ? 'failed' : 'unknown');
        expect(find.textContaining('Couldn’t match'), findsOneWidget);
        b
          ..fails = false
          ..unknown = false;
        await press(t, key('matchDeviceButton'));
        expect(c.selectedProfileId, 'apple-iphone-15-pro-max');
        expect(find.textContaining('Couldn’t match'), findsNothing);
        await press(t, key('quickPrivacyScrubButton'));
        await t.pageBack();
        await t.pumpAndSettle();
        expect(key('quickPrivacyScrubButton'), findsOneWidget);
      },
    );
  }
  testWidgets('pending device match cannot replace a later chosen brand', (
    t,
  ) async {
    await open(t);
    b.delayed = Completer();
    await press(t, key('matchDeviceButton'));
    await press(t, key('profileBrand'));
    await press(t, find.text('Samsung').last);
    expect(c.selectedBrand, 'Samsung');
    b.delayed!.complete({'profileId': 'apple-iphone-15-pro-max'});
    await t.pumpAndSettle();
    expect(c.selectedBrand, 'Samsung');
    expect(key('model-Samsung'), findsOneWidget);
  });
  for (final action in ['Export', 'Delete']) {
    testWidgets(
      'open $action menu must not follow a different preset into a deleted row',
      (t) async {
        await open(t);
        for (final name in ['Dawn', 'Night']) {
          await c.savePreset(name, MetadataPatch(values: {'iso': 125}));
        }
        await t.pumpAndSettle();
        final chosen = c.presets.first;
        final other = c.presets.last;
        Finder menu() => find.byType(PopupMenuButton<String>).first;
        await press(t, menu());
        await c.deletePreset(chosen);
        await t.pumpAndSettle();
        await press(t, find.text('$action preset'));
        expect(b.exportedPreset, isNull);
        expect(find.text('Delete Preset?'), findsNothing);
        expect(c.presets.single.id, other.id);
        await press(t, menu());
        await press(t, find.text('$action preset'));
        if (action == 'Export') {
          expect(b.exportedPreset, other.toMap());
        } else {
          await press(t, find.text('Cancel'));
          expect(c.presets.single.id, other.id);
          await press(t, menu());
          await press(t, find.text('Delete preset'));
          await press(t, find.text('Delete preset'));
          expect(c.presets, isEmpty);
        }
      },
    );
  }
  testWidgets(
    'manual picker opens the search for a saved lens when the host is offline',
    (t) async {
      await open(t, saved: true, fails: true);
      await press(t, find.text('Edit'));
      expect(find.text('iPhone 15 Pro Max · Ultra Wide'), findsOneWidget);
      await press(t, key('configureProfileFromEdit'));
      await t.enterText(find.byType(TextField).last, 'iPhone 15 Pro');
      await t.pumpAndSettle();
      await press(t, find.text('iPhone 15 Pro').last);
      expect(c.selectedProfileId, 'apple-iphone-15-pro');
    },
  );
  for (final scale in [1.0, 2.0]) {
    testWidgets(
      'standalone form explains failed ISO input and supports dismissal at $scale',
      (t) async {
        await open(t, saved: true, scale: scale);
        await press(t, find.text('Edit'));
        await press(t, find.text('Exposure').first);
        await t.enterText(key('iso'), '65536');
        await t.pumpAndSettle();
        await press(t, key('process'));
        expect(b.calls, isEmpty);
        final dismiss = find.byTooltip('Dismiss');
        expect(dismiss, findsOneWidget);
        await Scrollable.ensureVisible(t.element(dismiss), alignment: .28);
        await t.pumpAndSettle();
        await shot(t, 'error-$scale');
        expect(find.text('ISO must be between 1 and 65535.'), findsOneWidget);
        expect(t.getSize(dismiss).shortestSide, greaterThanOrEqualTo(44));
        await press(t, dismiss);
        expect(find.text('Attention Needed'), findsNothing);
        await t.enterText(key('iso'), '640');
        await t.pumpAndSettle();
        await press(t, key('process'));
        expect(b.calls, hasLength(1));
        expect(c.selected?.processing?.metadataPatch?.values['iso'], 640);
      },
    );
    testWidgets(
      'standalone report retains the actual selected edits and offers both delivery choices at $scale',
      (t) async {
        await open(t, saved: true, processed: true, scale: scale, dates: false);
        expect(t.takeException(), isNull);
        await press(t, find.text('Details'));
        expect(find.text('Requested · iso'), findsOneWidget);
        expect(find.text('Removed · artist'), findsOneWidget);
        expect(find.text('Requested · model'), findsNothing);
        await Scrollable.ensureVisible(
          t.element(key('exportFiles')),
          alignment: .44,
        );
        await t.pumpAndSettle();
        await shot(t, 'delivery-$scale');
        expect(
          t.getRect(key('shareFiles')).top,
          greaterThan(t.getRect(key('exportFiles')).bottom),
        );
        await press(t, key('exportFiles'));
        expect(b.exports, 1);
        await press(t, key('shareFiles'));
        expect(b.shares, 1);
        await press(t, find.text('Edit'));
        await press(t, find.text('Exposure').first);
        expect(t.widget<TextField>(key('iso')).controller!.text, '640');
      },
    );
  }
  for (final scale in [1.0, 2.0]) {
    testWidgets('embedded batch spacing and manual edit at scale $scale', (
      t,
    ) async {
      await open(t, batch: true, scale: scale);
      await shot(t, 'batch-$scale');
      expect(t.takeException(), isNull);
      await press(t, key('batchTimestampStagger'));
      await press(t, find.text('+30s stagger').last);
      await press(t, find.text('Edit'));
      await shot(t, 'manual-$scale');
      expect(t.takeException(), isNull);
      await press(t, find.text(scale > 1 ? 'Presets' : 'Profile & presets'));
      expect(find.text('+30s stagger').hitTestable(), findsOneWidget);
    });
  }
}
