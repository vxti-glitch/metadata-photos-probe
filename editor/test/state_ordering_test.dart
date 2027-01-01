// Dart · state_ordering_test.dart · Flutter · controlled ordering and recovery of unrelated writes.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/workspace/places.dart';

import 'fake_media_bridge.dart';

class _Writes extends FakeMediaBridge {
  final start = Completer<void>(), release = Completer<void>();
  final writes = <Map<String, Object?>>[];
  final host = Completer<Map<String, String>?>();
  bool ok = true, held = false;
  bool handoff = false, interfered = false;
  @override
  Future<void> saveEditorState(Map<String, Object?> state) async {
    if (handoff) interfered = true;
    if (held && !start.isCompleted) {
      start.complete();
      await release.future;
      if (!ok) {
        throw PlatformException(code: 'storage', message: 'Staging failed.');
      }
    }
    writes.add(state);
    return super.saveEditorState(state);
  }

  @override
  Future<Map<String, String>?> getHostDevice() => host.future;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Writes b;
  late EditorController c;
  const phone = 'apple-iphone-15-pro-max';
  const pin = Place(5, 6, name: 'Fixture');
  const range = RandomizationSettings(isoMax: 401);
  Future<EditorController> read() async {
    final r = EditorController(b);
    addTearDown(r.dispose);
    await r.initialize();
    return r;
  }

  setUp(() async {
    b = _Writes();
    c = await read();
  });
  Future<void> drain() async {
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
  }

  Future<bool> edit(String which) async {
    switch (which) {
      case 'camera':
        return c.saveCameras(c.cameras.star(phone));
      case 'place':
        return c.savePlaces(c.places.star(pin));
      case 'generation':
        await c.rememberGeneration(range);
        return c.lastGeneration?.isoMax == 401;
      default:
        throw ArgumentError();
    }
  }

  for (final field in ['camera', 'place', 'generation']) {
    for (final success in [true, false]) {
      test(
        'A simultaneous theme write respects $field transaction success=$success even transiently',
        () async {
          b
            ..held = true
            ..ok = success;
          final writing = edit(field);
          await b.start.future;
          final color = c.setAppearance('dark');
          b.release.complete();
          expect(await writing, success);
          await color;
          await drain();
          final again = await read();
          expect(again.appearance, 'dark');
          expect(
            again.cameras.favorites.contains(phone),
            field == 'camera' && success,
          );
          expect(again.places.saved.isNotEmpty, field == 'place' && success);
          expect(
            again.lastGeneration?.isoMax,
            field == 'generation' && success ? 401 : null,
          );
          if (!success) {
            for (final e in b.writes) {
              expect(
                (e['places'] as Map?)?['saved'] ?? [],
                isEmpty,
                reason: 'Unexpected saved coordinates',
              );
              expect(
                (e['cameras'] as Map?)?['favorites'] ?? [],
                isEmpty,
                reason: 'Unexpected saved camera',
              );
              expect(
                e['generation'],
                isNull,
                reason: 'Unexpected saved ranges',
              );
            }
          }
        },
      );
    }
  }
  test(
    'Two failed saves cannot bring back a previously rejected favorite',
    () async {
      b.stateSaveError = const FormatException('Staging failed.');
      final initial = c.savePlaces(c.places.star(pin));
      final additional = c.savePlaces(
        c.places.star(const Place(1, 2, name: 'Other')),
      );
      expect(await initial, isFalse);
      expect(await additional, isFalse);
      await drain();
      expect(c.places.saved, isEmpty);
      b.stateSaveError = null;
      await c.setAppearance('light');
      expect((await read()).places.saved, isEmpty);
    },
  );
  test(
    'A camera change cannot persist a failed location on another write',
    () async {
      b
        ..held = true
        ..ok = false;
      final p = c.savePlaces(c.places.star(pin));
      await b.start.future;
      final favorite = c.saveCameras(c.cameras.star(phone));
      b.release.complete();
      expect(await p, isFalse);
      final stored = await favorite;
      await drain();
      final after = await read();
      expect(after.places.saved, isEmpty);
      expect(after.cameras.favorites.contains(phone), stored);
      expect(
        b.writes.where(
          (e) => ((e['places'] as Map)['saved'] as List).isNotEmpty,
        ),
        isEmpty,
      );
    },
  );
  test(
    'The journal must not contact native storage during a media handoff',
    () async {
      b.supportEmailCompletion = Completer<void>();
      final active = c.openSupportEmail();
      await drain();
      b.handoff = true;
      final pending = c.rememberSelectedProfile(
        brand: 'Apple',
        profileId: phone,
        cameraId: 'main',
      );
      final ranges = c.rememberGeneration(range);
      await drain();
      b.handoff = false;
      b.supportEmailCompletion!.complete();
      await Future.wait([active, pending, ranges]);
      await drain();
      expect(b.interfered, isFalse);
    },
  );
  test('Late device lookup is ignored after controller disposal', () async {
    final transient = EditorController(b);
    await transient.initialize();
    final lookup = transient.matchHostDevice();
    transient.dispose();
    b.host.complete({'brand': 'Apple', 'model': 'Fixture', 'profileId': phone});
    await lookup;
    expect(transient.selectedProfileId, isNull);
    expect(b.writes, isEmpty);
  });
  test(
    'No late library writes are accepted after controller disposal',
    () async {
      final transient = EditorController(b);
      await transient.initialize();
      transient.dispose();
      expect(await transient.savePlaces(transient.places.star(pin)), isFalse);
      expect(
        await transient.saveCameras(transient.cameras.star(phone)),
        isFalse,
      );
      await transient.rememberGeneration(range);
      await transient.rememberSelectedProfile(
        brand: 'Apple',
        profileId: phone,
        cameraId: 'main',
      );
      expect(b.writes, isEmpty);
    },
  );
  test(
    'Reloading cleared state cannot resurrect previous hardware or failures',
    () async {
      await c.rememberSelectedProfile(
        brand: 'Apple',
        profileId: phone,
        cameraId: 'main',
      );
      c.recordError(
        'Issue cleared in a new journal',
        code: 'ERR_MEDIA_INTEGRITY',
      );
      await drain();
      b.editorState = {'schemaVersion': 1};
      await c.initialize();
      expect(c.selectedProfileId, isNull);
      expect(c.selectedCameraId, isNull);
      expect(c.selectedBrand, isNull);
      expect(c.recentFailures, isEmpty);
      expect(c.lastErrorCode, isNull);
      expect(c.lastErrorMessage, isNull);
      expect(c.lastErrorTime, isNull);
      await c.setAppearance('dark');
      expect(b.editorState.containsKey('selectedBrand'), isFalse);
      expect(b.editorState.containsKey('lastErrorMessage'), isFalse);
    },
  );
  test(
    'A second startup that fails holds writes over recovered data',
    () async {
      await c.savePlaces(c.places.star(pin));
      b.editorState = {
        'schemaVersion': 1,
        'places': const PlaceBook().toMap(),
        'automaticSave': false,
        'presets': [
          {'newer': 'keep'},
        ],
      };
      b.startupError = const FormatException('Engine unavailable.');
      await c.initialize();
      await drain();
      await c.setAppearance('dark');
      expect((b.editorState['places'] as Map)['saved'], isEmpty);
      expect(b.editorState['automaticSave'], isFalse);
      expect(b.editorState['presets'], [
        {'newer': 'keep'},
      ]);
      expect(c.ready, isFalse);
      expect(await c.savePlaces(c.places.star(pin)), isFalse);
      b.startupError = null;
      await c.initialize();
      expect(c.ready, isTrue);
      expect(c.places.saved, isEmpty);
      expect(c.automaticSave, isFalse);
      expect(c.damagedPresets, 1);
    },
  );
  test(
    'An incompatible second startup must never reuse a ready engine',
    () async {
      b.editorState = {'schemaVersion': 99, 'future': true};
      await c.initialize();
      expect(c.ready, isFalse);
      await c.importMedia(photos: false);
      expect(b.imports, 0);
      expect(b.editorState, {'schemaVersion': 99, 'future': true});
    },
  );
  test(
    'Malformed old ranges cannot be restored after a clean reload',
    () async {
      b.editorState = {'schemaVersion': 1, 'generation': 'old'};
      await c.initialize();
      await c.setAppearance('light');
      expect(b.editorState['unreadableGeneration'], 'old');
      b.editorState = {'schemaVersion': 1};
      await c.initialize();
      await c.setAppearance('dark');
      expect(b.editorState.containsKey('unreadableGeneration'), isFalse);
    },
  );
  test('Overlapping favorites in one library must not report two successes while dropping one', () async {
    b.held = true;
    final first = c.saveCameras(c.cameras.star(phone));
    await b.start.future;
    final next = c.saveCameras(c.cameras.star('another'));
    b.release.complete();
    expect(await first, isTrue);
    final accepted = await next;
    await drain();
    final store = await read();
    expect(store.cameras.favorites, contains(phone));
    expect(store.cameras.favorites.contains('another'), accepted);
    expect(c.cameras.favorites, store.cameras.favorites);
  });
  test(
    'Overlapping places cannot silently lose a committed favorite',
    () async {
      b.held = true;
      final first = c.savePlaces(c.places.star(pin));
      await b.start.future;
      final next = c.savePlaces(
        c.places.star(const Place(1, 2, name: 'Other')),
      );
      b.release.complete();
      expect(await first, isTrue);
      final accepted = await next;
      await drain();
      final store = await read();
      expect(store.places.saved.map((e) => e.name), contains('Fixture'));
      expect(store.places.saved.length, accepted ? 2 : 1);
    },
  );
  test(
    'A simultaneous remembered lens cannot displace saved camera favorites',
    () async {
      b.held = true;
      final first = c.saveCameras(c.cameras.star(phone));
      await b.start.future;
      final visit = c.rememberSelectedProfile(
        brand: 'Apple',
        profileId: phone,
        cameraId: 'main',
      );
      b.release.complete();
      expect(await first, isTrue);
      await visit;
      await drain();
      final store = await read();
      expect(store.cameras.favorites, contains(phone));
      expect(store.cameras.recent, contains(phone));
      expect(store.selectedProfileId, phone);
    },
  );
  test(
    'Remembering a camera before saving a favorite keeps both records',
    () async {
      b.held = true;
      final visit = c.rememberSelectedProfile(
        brand: 'Apple',
        profileId: phone,
        cameraId: 'main',
      );
      await b.start.future;
      final next = c.saveCameras(c.cameras.star(phone));
      b.release.complete();
      await visit;
      final accepted = await next;
      final store = await read();
      expect(store.cameras.favorites.contains(phone), accepted);
      expect(store.cameras.recent, contains(phone));
      expect(store.selectedProfileId, phone);
    },
  );
  test('A failed state read after using a journal cannot clear the new one on theme change', () async {
    await c.savePlaces(c.places.star(pin));
    b.editorState = {'schemaVersion': 99, 'future': true};
    await c.initialize();
    await c.setAppearance('light');
    expect(b.editorState, {'schemaVersion': 99, 'future': true});
    b.editorState = {'schemaVersion': 1, 'appearance': 'dark'};
    await c.initialize();
    expect(c.ready, isTrue);
    expect(c.statePersistenceError, isNull);
  });
}
