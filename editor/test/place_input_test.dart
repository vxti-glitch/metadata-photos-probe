// Dart · place_input_test.dart · Flutter · isolated location sheet and platform state.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/components/controls.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/workspace/location_editor.dart';
import 'package:metadata_editor/workspace/places.dart';

import 'fake_media_bridge.dart';
import 'qa/matrix.dart' show frame;
import 'qa/visual_windows.dart' show prepareEditorAssets;

class _MapLab extends FakeMediaBridge {
  int mapOpens = 0;
  (double?, double?)? seed;
  Completer<Map<String, double>?>? pending;
  Object? failure;

  @override
  Future<Map<String, double>?> openLocationPicker({
    double? latitude,
    double? longitude,
    String appearance = 'system',
  }) async {
    mapOpens++;
    seed = (latitude, longitude);
    if (failure != null) throw failure!;
    if (pending != null) return pending!.future;
    return nextLocationPickerResult;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  late _MapLab b;
  late EditorController c;

  Future<void> start() async {
    b = _MapLab()..sessions = [fixture(), fixture(id: nextOutputId)];
    c = EditorController(b);
    await c.initialize();
    c.select(c.sessions.first);
  }

  tearDown(() {
    c.dispose();
  });
  test(
    'Double opening a map holds one native presentation and one project',
    () async {
      await start();
      final gate = b.pending = Completer();
      final first = c.pickLocation();
      final second = c.pickLocation();
      c.select(c.sessions.last);
      gate.complete({'latitude': 1, 'longitude': 2});
      final result = await Future.wait([first, second]);
      expect(b.mapOpens, 1);
      expect(result.last, isNull);
      expect(c.selected?.id, c.sessions.first.id);
      expect(result.first?['latitude'], 1);
      expect(c.busy, isFalse);
    },
  );
  test(
    'Cancel discards a late location result even if the native view finished',
    () async {
      await start();
      final gate = b.pending = Completer();
      final response = c.pickLocation();
      await c.cancel();
      gate.complete({'latitude': 1, 'longitude': 2});
      expect(await response, isNull);
      expect(c.busy, isFalse);
      expect(c.error, isNull);
      expect(c.places.recent, isEmpty);
      expect(c.notice, 'Location selection canceled.');
    },
  );
  test(
    'Canceling a new map does not replay the previous map failure',
    () async {
      await start();
      b.failure = PlatformException(code: 'busy');
      expect(await c.pickLocation(), isNull);
      expect(c.error, isNotNull);
      b.failure = null;
      expect(await c.pickLocation(), isNull);
      expect(c.error, isNull);
      expect(c.busy, isFalse);
    },
  );
  test(
    'A missing map callback after controller disposal cannot return a pin',
    () async {
      await start();
      final gate = b.pending = Completer();
      final response = c.pickLocation();
      c.dispose();
      c = EditorController(_MapLab());
      gate.complete({'latitude': 1, 'longitude': 2});
      expect(await response, isNull);
    },
  );

  late WidgetTester t;
  late GlobalKey image;
  PinChange? change;
  String? clipboard;
  bool noClipboard = false;
  Future<void> present(
    WidgetTester tester, {
    Place? pin,
    bool imperial = false,
    bool compass = false,
    bool dark = true,
    bool removable = true,
    double zoom = 1,
    Size size = const Size(390, 844),
    bool details = true,
  }) async {
    await start();
    t = tester;
    image = GlobalKey();
    change = null;
    clipboard = null;
    noClipboard = false;
    final binding = t.binding.defaultBinaryMessenger;
    binding.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method.startsWith('Clipboard.')) {
        if (noClipboard) throw PlatformException(code: 'clipboard_busy');
        if (call.method == 'Clipboard.setData') {
          clipboard = (call.arguments as Map)['text'] as String;
        }
        if (call.method == 'Clipboard.getData') {
          return clipboard == null ? null : {'text': clipboard};
        }
      }
      return null;
    });
    addTearDown(
      () => binding.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      RepaintBoundary(
        key: image,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: dark ? AppTheme.darkTheme() : AppTheme.lightTheme(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(zoom)),
            child: child!,
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: TextButton(
                  onPressed: () async {
                    change = await Navigator.push<PinChange>(
                      context,
                      MaterialPageRoute(
                        builder: (_) => LocationEditor(
                          controller: c,
                          allowRemoval: removable,
                          allowed: {
                            'latitude',
                            'longitude',
                            if (details) ...{'altitude', 'imageDirection'},
                          },
                          initial: pin,
                          imperial: imperial,
                          compass: compass,
                        ),
                      ),
                    );
                  },
                  child: const Text('Choose'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('Choose'));
    await t.pumpAndSettle();
  }

  Future<void> see(Finder f) async {
    if (f.evaluate().isEmpty) {
      final list = t.state<ScrollableState>(find.byType(Scrollable).first);
      list.position.jumpTo(list.position.minScrollExtent);
      await t.pumpAndSettle();
      await t.scrollUntilVisible(
        f,
        150,
        scrollable: find.byType(Scrollable).first,
        maxScrolls: 18,
      );
    }
    await t.ensureVisible(f);
    await t.pumpAndSettle();
  }

  Future<void> press(Finder f) async {
    await see(f);
    await t.tap(f);
    await t.pumpAndSettle();
  }

  Finder field(String key) => find.byKey(Key('pin-$key'));
  Future<void> enter(String key, String s) async {
    await see(field(key));
    await t.enterText(field(key), s);
    await t.pumpAndSettle();
  }

  String value(String key) => t.widget<TextField>(field(key)).controller!.text;
  Future<void> shot(String name) async {
    if (Platform.isWindows &&
        Platform.environment.containsKey('EDITOR_QA_OUTPUT')) {
      await frame(t, image, name, folder: 'pins');
    }
  }

  testWidgets(
    'A maximum area and a negative altitude survive switching to feet',
    (tester) async {
      const p = Place(
        1,
        2,
        altitude: -100000,
        radius: 100000,
        direction: 359.9,
        name: 'Original',
      );
      await present(tester, pin: p, imperial: true);
      await see(field('altitude'));
      await press(find.byKey(const Key('applyPin')));
      await shot('range');
      expect(change?.place?.toMap(), p.toMap());
    },
  );
  testWidgets(
    'An untouched favorite retains precision when a different unit is visible',
    (tester) async {
      const p = Place(
        -1.23681249,
        2.44181777,
        altitude: 22.222222,
        radius: 6.333333,
        direction: 0,
        name: 'Site',
      );
      await present(tester, pin: p, imperial: true);
      await press(find.byKey(const Key('applyPin')));
      expect(change?.place?.toMap(), p.toMap());
    },
  );
  for (final route in ['map', 'paste']) {
    testWidgets(
      'Moving the point by $route retains unsaved name and other entries',
      (tester) async {
        await present(
          tester,
          pin: const Place(
            -1,
            2,
            altitude: 0,
            radius: 10,
            direction: 0,
            name: 'Original',
          ),
          dark: route != 'paste',
        );
        await enter('name', 'Test place');
        if (route == 'map') {
          b.nextLocationPickerResult = {'latitude': 3.25, 'longitude': -5};
          await press(find.byKey(const Key('openPin')));
        } else {
          clipboard = '3.25N, 5W';
          await press(find.text('Paste'));
        }
        await see(field('name'));
        await shot('pin-$route');
        expect(value('name'), 'Test place');
        await press(find.byKey(const Key('applyPin')));
        expect(
          change?.place?.toMap(),
          const Place(
            3.25,
            -5,
            altitude: 0,
            radius: 10,
            direction: 0,
            name: 'Test place',
          ).toMap(),
        );
      },
    );
  }
  testWidgets(
    'Map opens on the decimal comma and Unicode minus position typed in the form',
    (tester) async {
      await present(tester);
      await enter('latitude', '−12,25');
      await enter('longitude', '0,50');
      await press(find.byKey(const Key('openPin')));
      expect(b.seed, (-12.25, 0.5));
      await press(find.byKey(const Key('applyPin')));
      expect(change?.place?.pair, '-12.250000, 0.500000');
    },
  );
  testWidgets(
    'Invalid clipboard input and clipboard unavailability recover without losing the draft',
    (tester) async {
      await present(
        tester,
        pin: const Place(-1, 4),
        size: const Size(320, 568),
        zoom: 1.7,
      );
      clipboard = 'nonsense';
      await press(find.text('Paste'));
      await shot('clipboard');
      expect(find.textContaining('Paste latitude'), findsOneWidget);
      noClipboard = true;
      await press(find.text('Copy'));
      expect(t.takeException(), isNull);
      expect(find.textContaining('unavailable'), findsOneWidget);
      noClipboard = false;
      await press(find.text('Copy'));
      expect(clipboard, '-1.000000, 4.000000');
      await press(find.byKey(const Key('applyPin')));
      expect(change?.place?.latitude, -1);
    },
  );
  testWidgets(
    'Invalid pasted point remains recoverable with large text in landscape',
    (tester) async {
      await present(tester, size: const Size(568, 320), zoom: 2);
      clipboard = 'invalid';
      await press(find.text('Paste'));
      await shot('landscape');
      expect(t.takeException(), isNull);
      expect(find.textContaining('Paste latitude'), findsOneWidget);
      expect(find.byKey(const Key('applyPin')).hitTestable(), findsOneWidget);
    },
  );
  testWidgets(
    'Favorites can be used, forgotten and recent entries cleared with a real screen',
    (tester) async {
      await present(tester, pin: const Place(1, 4), dark: false, compass: true);
      await c.savePlaces(c.places.visit(const Place(1, 5, name: 'Sample')));
      await enter('name', 'Test place');
      await press(find.text('Save as favorite'));
      expect(c.places.saved.single.name, 'Test place');
      await t.pump(const Duration(seconds: 5));
      await t.pumpAndSettle();
      await see(find.text('Sample'));
      await shot('favorites');
      await press(find.text('Sample'));
      await press(find.text('Copy'));
      expect(clipboard, const Place(1, 5).cardinal);
      await press(find.byTooltip('Remove from favorites'));
      expect(c.places.saved, isEmpty);
      await press(find.text('Clear recent places'));
      expect(c.places.recent, isEmpty);
      await press(find.byKey(const Key('applyPin')));
      expect(change?.place?.name, 'Sample');
    },
  );
  testWidgets(
    'Unavailable optional metadata is not set and a conflicting source cannot be scrubbed',
    (tester) async {
      await present(
        tester,
        pin: const Place(5, 6, altitude: 7, direction: 8),
        details: false,
        removable: false,
      );
      expect(
        t.widget<ActionRow>(find.byKey(const Key('removePin'))).onTap,
        isNull,
      );
      await shot('disabled');
      await see(field('radius'));
      expect(field('altitude'), findsNothing);
      expect(field('direction'), findsNothing);
      await shot('restricted');
      await press(find.byKey(const Key('applyPin')));
      expect(change?.place?.altitude, isNull);
      expect(change?.place?.direction, isNull);
    },
  );
}
