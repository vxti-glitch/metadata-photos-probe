// Dart · input_and_recovery_test.dart · Flutter · profiles, media and document contracts
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/camera/library.dart';
import 'package:metadata_editor/camera/profile_browser.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/media_bridge.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/preferences.dart';
import 'package:metadata_editor/workspace/acquisition.dart';

import 'fake_media_bridge.dart';
import 'workspace_recovery_test.dart'
    show open, hashFor, idFor, source, patch, DurableLab;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'Unsupported camera library versions are preserved and never auto-applied',
    () {
      final raw = {
        'version': 33,
        'custom': [
          {'brand': 'future'},
        ],
        'primary': 'future',
      };
      final old = CameraLibrary.restore(raw);
      expect(old.isolated, [raw]);
      expect(old.primary, isNull);
      expect(old.custom, isEmpty);
      expect(CameraLibrary.restore(old.toMap()).isolated, [raw]);
    },
  );
  test('Unknown and internal preference keys cannot be changed', () {
    expect(
      () => const EditorPreferences().changing('v', 0),
      throwsArgumentError,
    );
    expect(
      () => const EditorPreferences().changing('incorrect', 'x'),
      throwsArgumentError,
    );
  });
  test('Override precedence and keep intent across differing output kinds', () {
    final gen = MetadataPatch(
      values: {'make': 'A', 'model': 'B', 'iso': 850, 'flash': 24},
      removals: {'title', 'artist', 'rating'},
    );
    final r = ProfileRecipe(
      'p',
      'main',
      const RandomizationSettings(),
      overrides: MetadataPatch(
        values: {'title': 'Keep', 'iso': 100},
        removals: {'make', 'flash'},
      ),
      keepFields: {'model', 'artist'},
    );
    for (final recipe in [r, ProfileRecipe.decode(r.toMap())]) {
      final out = applyRecipeOverrides(gen, recipe);
      expect(out.values, {'title': 'Keep', 'iso': 100});
      expect(out.removals, {'make', 'flash', 'rating'});
      final limited = applyRecipeOverrides(
        gen,
        recipe,
        supportedFields: {'title', 'make', 'rating'},
      );
      expect(limited.values, {'title': 'Keep', 'iso': 850, 'flash': 24});
      expect(limited.removals, {'make', 'rating'});
      expect(gen.values, {'make': 'A', 'model': 'B', 'iso': 850, 'flash': 24});
      expect(gen.removals, {'title', 'artist', 'rating'});
    }
  });
  test(
    'Direct generator rejects impossible ranges before sampling for every kind',
    () async {
      final profile = (await loadCameraProfiles()).first;
      final lens = profile.cameras.first;
      final now = DateTime.utc(2024, 2, 29);
      for (final kind in MediaKind.values) {
        for (final settings in [
          const RandomizationSettings(isoMin: 0),
          const RandomizationSettings(isoMax: 65536),
          const RandomizationSettings(shutters: []),
          const RandomizationSettings(pastDays: 36501),
          const RandomizationSettings(isoMin: 500, isoMax: 499),
        ]) {
          expect(
            () => settings.generate(profile, lens, kind, Random(83), now),
            throwsFormatException,
          );
          expect(
            () => settings.independent(kind, Random(83), now),
            throwsFormatException,
          );
        }
      }
    },
  );
  test('Malformed patch scalars cannot be replayed as 1 or 0 or a string', () {
    for (final field in metadataFields) {
      for (final value in [
        true,
        false,
        [0],
        {'key': 1},
        null,
      ]) {
        expect(
          () => MetadataPatch.decode({
            'values': {field.key: value},
            'removals': [],
          }),
          throwsFormatException,
          reason: field.key,
        );
      }
    }
  });
  test('Import progress forbids a backward event and reports partial import accurately', () {
    const id = 'test';
    final item = ImportProgress.read({
      'requestId': id,
      'version': 2,
      'index': 2,
      'total': 5,
      'phase': 'inspecting',
    }, id)!;
    const copy = ImportProgress(2, 5, ImportPhase.copying, 100);
    expect(item.follows(copy), isTrue);
    expect(copy.follows(item), isFalse);
    expect(item.label, 'Checking media · 2 of 5');
    expect(
      PendingImport(ImportSource.files, [], [], canceled: true).summary,
      'Import canceled.',
    );
    expect(
      PendingImport(
        ImportSource.original,
        [idFor(1), idFor(2)],
        [],
        canceled: true,
      ).summary,
      'Import stopped · 2 ready',
    );
  });
  test('Actual focal length is never labeled as a full-frame equivalent', () {
    final camera = customCamera({
      'brand': 'Lab',
      'model': 'Field',
      'make': 'Lab',
      'lensMake': 'Test',
      'cameras': [
        {
          'name': 'Far lens',
          'position': 'tele',
          'fields': {'focalLength': 7.2, 'lensModel': 'Example'},
        },
      ],
    });
    expect(lensSpecification(camera.cameras.single), '7.2 mm actual');
    expect(
      confidence(camera.cameras.single.evidence['focalLength']),
      'Personal entry',
    );
  });
  test('Missing legacy batch refuses reconnection without an exact original or an available copy name', () async {
    for (final bit in [0, 1, 2]) {
      final b = DurableLab(0)..importResult = source(3);
      final old = QueueItem(
        idFor(5),
        patch,
        sourceDigest: bit == 0 ? null : hashFor(3),
        reservedName: bit == 1 ? null : 'IMG_9988.HEIC',
        processingId: bit == 2 ? idFor(88) : null,
      );
      b.editorState = {
        'schemaVersion': 1,
        'queue': [old.toMap()],
      };
      final c = await open(b);
      expect(c.queue.single.canReconnect, isFalse);
      await c.reconnectFile(old.sessionId, photos: bit.isEven);
      expect(c.error, contains('Check existing copies'));
      expect(c.queue.single.stage, WorkStage.missing);
      expect(c.sessions, isEmpty);
      expect(b.calls, isEmpty);
      expect(b.reconnected, isEmpty);
    }
  });
  test('The legacy document bridge exports one explicit preset and rejects a collection', () async {
    final b = FakeMediaBridge();
    final c = await open(b);
    final a = SavedPreset(idFor(1), 'Test', patch);
    await c.sendPresets([a], share: false);
    expect(b.presetExports, 1);
    expect(b.exportedPreset, a.toMap());
    expect(c.notice, 'Preset exported.');
    await c.sendPresets([
      a,
      a.revised(id: idFor(2), name: 'Other'),
    ], share: false);
    expect(b.presetExports, 1);
    expect(c.error, contains('collection'));
    expect(c.notice, isNull);
  });
  test('Legacy image lens request checks the returned lens before reporting a successful copy', () async {
    const camera = CameraPatch(make: 'Lab', model: 'C1', lens: 'Standard 50');
    final b = FakeMediaBridge()
      ..sessions = [fixture()]
      ..nextStatus = IntegrityStatus.verified;
    final c = await open(b);
    c.select(c.sessions.single);
    await c.process(camera);
    expect(c.error, isNull);
    expect(c.selected!.processing!.inspection.metadata['lens'], 'Standard 50');
  });
  test('Canceling a file comparison keeps the rechecked project and names the action', () async {
    final b = FakeMediaBridge()
      ..sessions = [fixture(status: IntegrityStatus.verified)];
    final c = await open(b);
    c.select(c.sessions.single);
    final done = c.verifyOriginal();
    await c.cancel();
    await done;
    expect(c.notice, 'Comparison canceled.');
    expect(c.error, isNull);
    expect(c.selected?.id, b.sessions.single.id);
    expect(c.progressLabel, isEmpty);
  });
  test(
    'Method channel comparison cancellation cannot be reported as a match',
    () async {
      const channel = MethodChannel('local.cancel');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final item = fixture(status: IntegrityStatus.verified);
      final b = NativeMediaBridge(channel: channel);
      final c = EditorController(b);
      addTearDown(c.dispose);
      c.capabilities = await FakeMediaBridge().capabilities();
      c.select(item);
      final comparison = c.verifyOriginal();
      final label = c.progressLabel;
      await comparison;
      expect(label, 'Choose a file to compare…');
      expect(c.progressLabel, isEmpty);
      expect(calls, ['verifyOriginal']);
      expect(c.error, isNull);
      expect(c.notice, 'Comparison canceled.');
      expect(c.selected!.processing?.id, item.processing!.id);
    },
  );
}
