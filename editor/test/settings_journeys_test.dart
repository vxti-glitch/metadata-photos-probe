// Dart · settings_journeys_test.dart · Flutter · user selections, safe cleanup and support flows.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/license_gate.dart';
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/metadata_form.dart';

import 'fake_media_bridge.dart' show fixture;

import 'package:metadata_editor/preferences_screen.dart';
import 'package:metadata_editor/settings_destinations.dart';
import 'package:metadata_editor/settings_screen.dart';
import 'package:metadata_editor/support/diagnostics_screen.dart';
import 'package:metadata_editor/workspace/delivery.dart';

import 'license_gate_test.dart' show active, FakeLicenseBridge;
import 'qa/matrix.dart' show configure, displays, frame;
import 'qa/visual_windows.dart'
    show checkLens, loadLensFrames, prepareEditorAssets;
import 'support_test.dart' show SupportLab;

class _SettingsLab extends SupportLab {
  bool denyOpen = false, unknown = false;
  @override
  Future<bool> openUpdate() async {
    updateOpens++;
    return !denyOpen;
  }

  @override
  Future<Map<String, String>?> getHostDevice() async {
    if (unknown) return null;
    return super.getHostDevice();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  late GlobalKey root;
  late EditorController c;
  late _SettingsLab b;
  final dump =
      Platform.isWindows &&
      Platform.environment.containsKey('EDITOR_QA_OUTPUT');
  Finder k(String id) => find.byKey(Key(id));
  void journey(String name, WidgetTesterCallback run) {
    testWidgets(name, (t) async {
      b = _SettingsLab();
      c = EditorController(b);
      addTearDown(c.dispose);
      await c.initialize();
      await run(t);
    });
  }

  Future<void> open(
    WidgetTester t,
    Widget view, {
    int display = 3,
    double scale = 1,
    FakeLicenseBridge? license,
  }) async {
    root = GlobalKey();
    configure(
      t,
      displays[display],
      dark: display.isOdd,
      scale: scale,
      reduce: false,
      bold: scale > 1,
      index: display,
    );
    await t.pumpWidget(
      RepaintBoundary(
        key: root,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: display.isOdd ? AppTheme.darkTheme() : AppTheme.lightTheme(),
          builder: license == null
              ? null
              : (ctx, child) =>
                    ZlarpLicenseGate(bridge: license, child: child!),
          home: view,
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> shot(WidgetTester t, String name) async {
    if (dump) {
      if (find.byKey(const Key('lensGuide')).evaluate().isNotEmpty) {
        await t.runAsync(
          () => loadLensFrames(t.element(find.byKey(const Key('lensGuide')))),
        );
        await t.pumpAndSettle();
        checkLens(t, 594);
      }
      await frame(t, root, name, folder: 'choices');
    }
    expect(t.takeException(), isNull);
  }

  Future<void> press(WidgetTester t, Finder f, {bool up = false}) async {
    if (f.evaluate().isEmpty) {
      await t.scrollUntilVisible(
        f,
        up ? -210 : 210,
        scrollable: find.byType(Scrollable).first,
        maxScrolls: 42,
      );
    }
    expect(f, findsOneWidget);
    if (f.hitTestable().evaluate().isEmpty) {
      await Scrollable.ensureVisible(t.element(f), alignment: .45);
      await t.pumpAndSettle();
    }
    expect(f.hitTestable(), findsOneWidget);
    await t.tap(f);
    await t.pumpAndSettle();
  }

  Future<void> back(WidgetTester t) async {
    await press(t, k('settingsDestinationBack'));
  }

  journey(
    'A phone without an identified camera cannot label a manual selection as auto-matched',
    (t) async {
      b.unknown = true;
      await open(t, EditorDefaults(controller: c));
      await press(t, k('defaultCamera'));
      expect(find.text('Select Camera Model'), findsOneWidget);
      await t.enterText(find.byType(EditableText).first, 'iPhone 15 Pro Max');
      await t.pumpAndSettle();
      await shot(t, 'search');
      await press(t, find.text('iPhone 15 Pro Max').last);
      await shot(t, 'manual');
      expect(find.textContaining('Auto-matched'), findsNothing);
      await press(t, k('useCamera'));
      expect(c.cameras.primary, 'apple-iphone-15-pro-max');
    },
  );
  journey(
    'Recognized model switches lenses, saves, survives restart and restores automatic matching',
    (t) async {
      await open(t, EditorDefaults(controller: c));
      await press(t, k('defaultCamera'));
      await shot(t, 'matched');
      expect(find.textContaining('Auto-matched'), findsOneWidget);
      final camera = (await loadCameraProfiles()).singleWhere(
        (p) => p.id == 'apple-iphone-15-pro-max',
      );
      final lens = camera.cameras.last;
      await press(t, k('lens-${lens.id}'));
      await press(t, k('useCamera'));
      await shot(t, 'pinned');
      expect(c.cameras.lens, lens.id);
      final reread = EditorController(b);
      addTearDown(reread.dispose);
      await reread.initialize();
      expect(reread.cameras.primary, camera.id);
      expect(reread.cameras.lens, lens.id);
      await press(t, k('defaultCamera'));
      await shot(t, 'manual-default');
      expect(find.textContaining('Auto-matched'), findsNothing);
      await press(t, k('useCamera'));
      await press(t, k('useMatchedPhone'));
      expect(c.cameras.primary, isNull);
      expect(c.cameras.lens, isNull);
      expect(find.text('Match this phone'), findsOneWidget);
    },
  );
  journey(
    'An explicit default remains identifiable in a new editor on the same model',
    (t) async {
      final phone = (await loadCameraProfiles()).singleWhere(
        (e) => e.id == 'apple-iphone-15-pro-max',
      );
      b.sessions = [fixture()];
      await c.initialize();
      expect(
        await c.saveCameras(c.cameras.setDefault(phone, phone.cameras.last)),
        isTrue,
      );
      c.select(c.sessions.single);
      await open(
        t,
        Scaffold(
          body: MetadataForm(
            controller: c,
            session: c.sessions.single,
            fillAvailableSpace: true,
          ),
        ),
      );
      await shot(t, 'explicit-draft');
      expect(find.text('Front Camera'), findsOneWidget);
      expect(find.textContaining('Auto-matched'), findsNothing);
      await press(t, k('chooseMainCamera'));
      expect(find.textContaining('Default'), findsWidgets);
      expect(find.textContaining('Auto-matched'), findsNothing);
      await shot(t, 'explicit-lens');
    },
  );
  journey(
    'A failed default camera write is visible and does not persist the change',
    (t) async {
      await open(t, EditorDefaults(controller: c));
      await press(t, k('defaultCamera'));
      b.stateSaveError = const FormatException('Storage failed');
      await press(t, k('useCamera'));
      await shot(t, 'failed');
      expect(find.byType(SettingsMessage), findsOneWidget);
      expect(c.cameras.primary, isNull);
      expect(find.textContaining('Couldn’t save this camera'), findsOneWidget);
      b.stateSaveError = null;
      await press(t, k('defaultCamera'));
      await press(t, k('useCamera'));
      expect(c.cameras.primary, isNotNull);
      expect(c.statePersistenceError, isNull);
      expect(find.textContaining('Couldn’t save this camera'), findsNothing);
    },
  );
  journey(
    'Default recipe filters stored coordinates, remembers and resets by explicit choice',
    (t) async {
      await c.savePreset(
        'With pin',
        MetadataPatch(values: {'latitude': 23, 'longitude': 12}),
      );
      await c.savePreset('Portrait', MetadataPatch(values: {'iso': 100}));
      final selected = c.presets.singleWhere((e) => e.name == 'Portrait');
      await c.addPresets([
        selected.revised(
          id: '00000000-0000-4000-8000-000000000015',
          name: 'Night',
          folder: 'Studio',
        ),
      ]);
      c.dismissMessage();
      await open(t, EditorDefaults(controller: c), display: 0, scale: 1.6);
      await press(t, k('defaultPreset'));
      await shot(t, 'presets');
      expect(find.text('With pin'), findsNothing);
      await press(t, find.text('Night'));
      expect(c.defaultPreset?.name, 'Night');
      final again = EditorController(b);
      addTearDown(again.dispose);
      await again.initialize();
      expect(again.defaultPreset?.name, 'Night');
      await press(t, k('defaultPreset'));
      await press(t, k('choice_0'));
      expect(c.defaultPreset, isNull);
      expect(c.presets, hasLength(3));
    },
  );
  journey(
    'Every saving and editing option can be chosen, observed and restored',
    (t) async {
      await open(t, EditorDefaults(controller: c));
      for (final e in {
        'randomDates': false,
        'useLastRanges': true,
        'removeLocation': true,
        'compass': true,
        'imperial': true,
        'showUnchanged': true,
        'expandChecks': true,
        'reviewFirst': true,
        'confirmSave': true,
        'pauseOnError': true,
      }.entries) {
        final id = e.key;
        await press(t, k('setting_$id'));
        if ([
          'randomDates',
          'removeLocation',
          'compass',
          'imperial',
        ].contains(id)) {
          await press(t, k('choice_${e.value ? 1 : 0}'));
        }
        expect(c.preferences.toMap()[id], e.value, reason: id);
      }
      await shot(t, 'saving');
      await press(t, k('autoFiles'), up: true);
      expect(c.automaticSave, isFalse);
      for (final dest in [
        Destination.photos,
        Destination.share,
        Destination.archive,
        Destination.files,
      ]) {
        await press(t, k('defaultDestination'), up: true);
        await shot(t, 'dest-${dest.name}');
        await press(t, k('choice_${dest.index}'));
        expect(c.preferences.destination, dest);
        expect(b.reports, isEmpty);
      }
      final again = EditorController(b);
      addTearDown(again.dispose);
      await again.initialize();
      expect(again.preferences.toMap(), c.preferences.toMap());
      expect(again.automaticSave, isFalse);
    },
  );
  for (final i in [0, 9, 11]) {
    journey(
      'Destination options keep a tappable viewport at large text on screen $i',
      (t) async {
        await open(t, EditorDefaults(controller: c), display: i, scale: 2.1);
        await press(t, k('defaultDestination'));
        await shot(t, 'destination-$i');
        expect(
          t.getSize(find.byType(ListView).last).height,
          greaterThanOrEqualTo(100),
        );
        await press(t, k('choice_1'));
        expect(c.preferences.destination, Destination.photos);
      },
    );
  }
  for (final index in [0, 3]) {
    for (final recovering in [false, true]) {
      journey(
        'Restore shows the new verification result on screen $index, online $recovering',
        (t) async {
          final cached = LicenseAccess(
            allowed: true,
            expiresAt: DateTime.now().add(const Duration(hours: 3)),
            reason: 'offline',
            condition: 'temporarily_unavailable',
            retryAfterSeconds: 120,
            hasStoredKey: true,
          );
          const offline = 'No new verification. Using saved access.';
          const online = 'License verified.';
          final license = FakeLicenseBridge()
            ..access = recovering ? cached : active();
          await open(
            t,
            LicenseDetails(controller: c),
            display: index,
            license: license,
          );
          expect(
            find.text('Using saved verification'),
            recovering ? findsOneWidget : findsNothing,
          );
          license.access = recovering ? active() : cached;
          await press(t, k('restoreHere'));
          await shot(t, 'fresh-result-$recovering-$index');
          expect(license.refreshes, 2);
          expect(license.submittedKey, isNull);
          expect(find.text(recovering ? online : offline), findsOneWidget);
          expect(find.text(recovering ? offline : online), findsNothing);
          expect(
            find.textContaining(
              'The license service is temporarily unavailable.',
            ),
            recovering ? findsNothing : findsOneWidget,
          );
          await t.pumpWidget(const SizedBox.shrink());
        },
      );
    }
  }
  journey(
    'A second restore replaces earlier feedback and a refusal leaves no success message',
    (t) async {
      final license = FakeLicenseBridge()..access = active();
      await open(t, LicenseDetails(controller: c), license: license);
      await press(t, k('restoreHere'));
      expect(find.text('License verified.'), findsOneWidget);
      license.access = LicenseAccess(
        allowed: true,
        reason: 'offline',
        hasStoredKey: true,
        expiresAt: DateTime.now().add(const Duration(hours: 1)),
      );
      await press(t, k('restoreHere'));
      expect(find.text('License verified.'), findsNothing);
      expect(
        find.text('No new verification. Using saved access.'),
        findsOneWidget,
      );
      license.access = const LicenseAccess(
        allowed: false,
        reason: 'not_entitled',
        hasStoredKey: true,
      );
      await press(t, k('restoreHere'));
      expect(find.text('Subscription inactive'), findsOneWidget);
      expect(find.byType(SnackBar, skipOffstage: false), findsNothing);
      expect(license.refreshes, 4);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final pair in [
    ('License', 'Troubleshooting', 'License & restore'),
    ('Diagnostics', 'License & restore', 'Troubleshooting'),
    ('App information', 'Installation help & FAQ', 'Installation help'),
  ]) {
    journey(
      'Returning to ${pair.$1} via its related page preserves a single way back to Settings',
      (t) async {
        await open(
          t,
          SettingsScreen(controller: c, isTab: true),
          license: FakeLicenseBridge()..access = active(),
        );
        await press(t, find.text(pair.$1));
        for (var repeat = 0; repeat < 2; repeat++) {
          await press(t, find.text(pair.$2));
          expect(find.byTooltip('Back to ${pair.$1}'), findsOneWidget);
          await press(t, find.text(pair.$3));
          expect(find.byTooltip('Back to Settings'), findsOneWidget);
          expect(find.text(pair.$1), findsOneWidget);
        }
        await back(t);
        await shot(t, 'return-${pair.$1.replaceAll(' ', '-')}');
        expect(find.text('Settings'), findsOneWidget);
        expect(b.supportEmailOpens, 0);
        expect(b.updateOpens, 0);
        await t.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  journey(
    'Failed purchase handoff keeps a selectable URL and canceling license removal preserves access',
    (t) async {
      final license = FakeLicenseBridge()..access = active();
      await open(t, LicenseDetails(controller: c), license: license);
      await press(t, find.text('Open my purchase'));
      expect(b.updateOpens, 1);
      b.denyOpen = true;
      await press(t, find.text('Open my purchase'));
      expect(find.byType(SelectableText), findsOneWidget);
      await shot(t, 'website');
      await press(t, find.text('Done'));
      await press(t, find.text('Troubleshooting'));
      expect(find.text('Diagnostics'), findsOneWidget);
      await back(t);
      await press(t, find.text('Remove saved key'));
      await shot(t, 'remove');
      await press(t, find.text('Cancel'));
      expect(license.clears, 0);
      await press(t, find.text('Remove saved key'));
      await press(t, find.text('Remove key'));
      expect(license.clears, 1);
      expect(find.text('License key'), findsWidgets);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );
  journey(
    'Help questions and both related guides return to diagnostics without platform side effects',
    (t) async {
      await open(
        t,
        DiagnosticsSettingsPage(controller: c),
        license: FakeLicenseBridge()..access = active(),
      );
      await press(t, find.text('Help & common questions'));
      for (final label in [
        'How do I start?',
        'Why is a file unavailable?',
        'Did my save finish?',
        'What if a batch stops?',
        'Why do my details look different?',
        'Can I edit offline?',
        'Where do I find my license?',
        'What if the app closes?',
      ]) {
        await press(t, find.text(label));
        if (label == 'What if a batch stops?') await shot(t, 'help');
        await press(t, find.text(label));
      }
      for (final e in {
        'Saving to Photos': 'Photos guide',
        'Installation help': 'App information',
      }.entries) {
        await press(t, find.text(e.key));
        expect(find.text(e.value), findsOneWidget);
        expect(find.byTooltip('Back to Help & questions'), findsOneWidget);
        await shot(t, e.value.replaceAll(' ', '-'));
        await back(t);
      }
      await press(t, find.text('Contact support'));
      expect(b.supportEmailOpens, 1);
      await back(t);
      await press(t, find.text('License & restore'));
      expect(find.text('License'), findsOneWidget);
      await back(t);
      expect(b.requests, 0);
      expect(b.updateOpens, 0);
      expect(b.probes, 0);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );
  journey(
    'Cleaning temporary storage requires approval and preserves stored settings',
    (t) async {
      await c.changePreference('imperial', true);
      await open(t, DiagnosticsSettingsPage(controller: c));
      await press(t, k('resetTemporary'));
      await shot(t, 'clean');
      await press(t, find.text('Cancel'));
      expect(b.cleanCount, 0);
      await press(t, k('resetTemporary'));
      await press(t, find.text('Clear temporary data'));
      expect(b.cleanCount, 1);
      expect(c.preferences.imperial, isTrue);
    },
  );
  for (final fail in [true, false]) {
    journey('Copy issue $fail, uses a sanitized code without the detail text', (
      t,
    ) async {
      c.recordError(
        'Synthetic filename example-file.png',
        code: 'ERR_PHOTOS_ACCESS',
      );
      final sink = <String>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          if (fail) throw PlatformException(code: 'unavailable');
          sink.add(call.arguments['text'] as String);
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await open(
        t,
        DiagnosticsSettingsPage(controller: c),
        display: 0,
        scale: 1.6,
      );
      await press(t, find.text('Copy error'));
      await shot(t, 'clipboard-$fail');
      if (fail) {
        expect(sink, isEmpty);
        expect(find.textContaining('Use IMP-01'), findsOneWidget);
        expect(find.textContaining('Couldn’t copy'), findsOneWidget);
      } else {
        expect(sink.single, contains('IMP-01'));
        expect(sink.single, contains('ERR_PHOTOS_ACCESS'));
        expect(sink.single, isNot(contains('example-file')));
        expect(find.textContaining('Error copied'), findsOneWidget);
      }
      await t.pump(const Duration(seconds: 6));
      await t.pumpAndSettle();
    });
  }
}
