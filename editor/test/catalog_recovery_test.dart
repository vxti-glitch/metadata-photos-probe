// Dart · catalog_recovery_test.dart · Flutter · stalled, missing and restored app resources
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/camera/library.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_form.dart';
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/workspace/filenames.dart';

import 'fake_media_bridge.dart';
import 'preferences_test.dart' show PreferredLab;
import 'qa/matrix.dart' show frame, press;
import 'qa/visual_windows.dart' show loadEditorFonts;
import 'workspace_recovery_test.dart' show open, hashFor;

class InterruptedLibrary extends CameraLibrary {
  var interrupted = false;

  @override
  List<CameraProfile> all(Iterable<CameraProfile> catalog) {
    if (!interrupted) {
      interrupted = true;
      throw StateError('Interrupted camera merge');
    }
    return super.all(catalog);
  }
}

final _capture =
    Platform.isWindows && Platform.environment.containsKey('EDITOR_QA_OUTPUT');

Future<(EditorController, GlobalKey)> openProject(
  WidgetTester t,
  PreferredLab b, {
  bool saved = false,
  bool preset = false,
  bool conflict = false,
  CameraLibrary? cameras,
}) async {
  t.view.physicalSize = const Size(390, 844);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final item = fixture(
    status: saved ? IntegrityStatus.verified : null,
    additionalMetadata: const {'latitude': '1', 'longitude': '2'},
    additionalStructure: conflict
        ? const {'competingMetadata': 'true'}
        : const {},
  );
  b.sessions = [
    MediaSession(
      id: item.id,
      displayName: item.displayName,
      origin: item.origin,
      createdAt: item.createdAt,
      notes: const [],
      inspection: item.inspection,
      sourceDigest: hashFor(1),
      processing: item.processing,
    ),
  ];
  final c = await open(b);
  await c.changePreference('removeLocation', true);
  if (preset) {
    await c.savePreset('Byline', MetadataPatch(values: {'artist': 'Creator'}));
    await c.changePreference('preset', c.presets.single.id);
  }
  if (cameras != null) {
    c.cameras = cameras;
    await c.changePreference(
      'names',
      const NameOptions(style: NamingStyle.counter, prefix: 'Day_').toMap(),
    );
  }
  c.select(c.sessions.single);
  final key = GlobalKey();
  await t.pumpWidget(
    RepaintBoundary(
      key: key,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.lightTheme(),
        home: Scaffold(
          body: MetadataForm(
            controller: c,
            session: c.sessions.single,
            fillAvailableSpace: true,
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  if (saved) {
    expect(find.byKey(const Key('primaryresultAction')), findsOneWidget);
    expect(b.calls, isEmpty);
    await press(t, 'primaryresultAction');
  }
  return (c, key);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadEditorFonts);
  const path = 'assets/camera_profiles.json';
  void block(WidgetTester t, {bool corrupt = false}) {
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMessageHandler('flutter/assets', (bytes) async {
      if (utf8.decode(bytes!.buffer.asUint8List()) != path) return null;
      return corrupt ? ByteData.sublistView(utf8.encode('{}')) : null;
    });
    addTearDown(() => messenger.setMockMessageHandler('flutter/assets', null));
  }

  testWidgets(
    'camera lookup failure still strips supported locations and requires review',
    (t) async {
      block(t);
      final b = PreferredLab(1);
      final (c, key) = await openProject(t, b);
      if (_capture) await frame(t, key, 'offline', folder: 'catalog');
      expect(find.textContaining('camera catalog'), findsWidgets);
      await press(t, 'processCopy');
      if (_capture) await frame(t, key, 'offline-review', folder: 'catalog');
      expect(b.calls, isEmpty);
      expect(find.textContaining('camera catalog'), findsWidgets);
      await press(t, 'primaryreviewAction');
      expect(
        c.queue.single.patch.removals,
        containsAll(['latitude', 'longitude']),
      );
      expect(c.queue.single.patch.values, isNot(contains('model')));
      expect(b.calls, hasLength(1));
    },
  );

  testWidgets(
    'interrupted camera merge keeps privacy edits and requires review once',
    (t) async {
      final b = PreferredLab(1);
      block(t);
      final cameras = InterruptedLibrary();
      final (c, key) = await openProject(t, b, cameras: cameras, preset: true);
      expect(cameras.interrupted, isTrue);
      const warning = 'The camera catalog is unavailable';
      if (_capture) await frame(t, key, 'merge', folder: 'catalog');
      expect(find.textContaining(warning), findsOneWidget);
      expect(find.textContaining('Some editing defaults'), findsNothing);
      expect(find.textContaining('Default preset · Byline'), findsOneWidget);
      expect(find.textContaining('Interrupted camera merge'), findsNothing);
      expect(t.takeException(), isNull);
      await press(t, 'processCopy');
      expect(t.takeException(), isNull);
      if (_capture) await frame(t, key, 'merge-review', folder: 'catalog');
      expect(b.calls, isEmpty);
      expect(find.textContaining(warning), findsOneWidget);
      await press(t, 'primaryreviewAction');
      final draft = c.queue.single;
      expect(draft.patch.removals, containsAll(['latitude', 'longitude']));
      expect(draft.patch.values, isNot(contains('model')));
      expect(draft.reservedName, 'Day_0001.HEIC');
      expect(draft.patch.values['artist'], 'Creator');
      expect(b.calls, hasLength(1));
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'a malformed catalog cannot bypass a fixed credit preset or conflict warning',
    (t) async {
      block(t, corrupt: true);
      final b = PreferredLab(1);
      final (c, key) = await openProject(t, b, preset: true, conflict: true);
      if (_capture) await frame(t, key, 'incompatible', folder: 'catalog');
      await press(t, 'processCopy');
      expect(b.calls, isEmpty);
      expect(
        find.textContaining('Location could not be removed'),
        findsOneWidget,
      );
      await press(t, 'primaryreviewAction');
      expect(c.queue.single.patch.values['artist'], 'Creator');
      expect(c.queue.single.patch.removals, isNot(contains('latitude')));
    },
  );
}
