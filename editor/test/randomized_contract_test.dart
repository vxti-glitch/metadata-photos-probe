// Dart · randomized_contract_test.dart · Flutter · generated values across both persistence codecs
import 'dart:convert';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/workspace/generation.dart';
import 'package:metadata_editor/workspace/generator.dart';
import 'package:metadata_editor/workspace/recovery.dart';

import 'simulator_fields.dart';

const source = '00000000-0000-4000-8000-000000000001';
const plan = '00000000-0000-4000-8000-000000000002';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const codec = StandardMethodCodec();
  final now = DateTime.utc(2026, 10, 4);
  late Map<String, CameraPair> catalog;
  setUpAll(() async {
    catalog = cameraChoices(await loadCameraProfiles());
  });

  for (final kind in MediaKind.values) {
    test(
      'every catalog lens and shutter round-trips as a frozen ${kind.name} edit',
      () {
        final fields = kind.isImage ? imageFields : videoFields;
        final random = Random(1845 + kind.index);
        var checked = 0;
        for (final pair in catalog.values) {
          for (final shutter in const RandomizationSettings().shutters) {
            final pole = checked.isEven;
            final settings = RandomizationSettings(
              shutters: [shutter],
              latitude: pole ? 89.999999 : -1,
              longitude: pole ? 0 : 179.999999,
              altitude: -12.5,
              locationRadiusMeters: 500,
              sampling: const SamplingOptions(direction: 359.875),
            );
            final edit = settings.generate(
              pair.model,
              pair.lens,
              kind,
              random,
              now,
              supportedFields: fields,
            );
            final label = '${cameraKey(pair)} $shutter';
            expect(edit.validate(image: kind.isImage), isNull, reason: label);
            expect(fields.containsAll(edit.values.keys), isTrue, reason: label);
            expect(edit.values['make'], pair.model.make);
            expect(edit.values['model'], pair.model.model);
            expect(edit.values['iso'], inInclusiveRange(40, 1000));
            expect(edit.values['exposureTime'], shutter);
            expect(edit.values['latitude'], inInclusiveRange(-90, 90));
            expect(edit.values['longitude'], inInclusiveRange(-180, 180));
            expect(
              edit.values['imageDirection'],
              kind.isImage ? 359.875 : null,
            );
            final job = QueueItem(
              source,
              edit,
              planId: plan,
              sourceDigest: 'a' * 64,
              reservedName:
                  'IMG_${checked.toString().padLeft(4, '0')}.${kind.label}',
              attempt: 1,
              status: 'running',
              catalogRevision: cameraCatalogRevision,
            );
            final journal = jsonDecode(jsonEncode(job.toMap()));
            final result = QueueItem.decode(
              codec.decodeEnvelope(codec.encodeSuccessEnvelope(journal)),
            );
            expect(result.patch.equivalent(edit), isTrue, reason: label);
            expect(result.toMap(), equals(job.toMap()), reason: label);
            checked++;
          }
        }
        expect(checked, greaterThan(500));
      },
    );
  }

  test('numeric receipt tolerates serialization noise but distinguishes edits near zero', () {
    MetadataPatch value(String key, num n) => MetadataPatch(values: {key: n});
    expect(
      value(
        'exposureTime',
        1 / 120,
      ).equivalent(value('exposureTime', 0.008333333333333335)),
      isTrue,
    );
    for (final (name, a, b) in [
      ('exposureTime', 1e-9, 9e-8),
      ('latitude', 0, 1e-8),
      ('longitude', 13.12, 13.120000001),
      ('altitude', -123.456, -123.45600001),
      ('iso', 500, 500.00000001),
    ]) {
      expect(value(name, a).equivalent(value(name, b)), isFalse, reason: name);
      expect(value(name, b).equivalent(value(name, a)), isFalse, reason: name);
    }
  });

  test('a video-led mixed selection keeps direction for the photos only', () {
    const config = RandomizationSettings(
      latitude: 1,
      longitude: 2,
      sampling: SamplingOptions(direction: 310),
    );
    for (final camera in [null, catalog.values.first]) {
      for (final includesImage in [true, false]) {
        final engine = DraftGenerator(
          catalog: catalog,
          source: MediaKind.mp4,
          writable: {...videoFields, if (includesImage) ...imageFields},
          present: {},
          canRemove: true,
          hasTrack: false,
          manual: {},
        );
        final edit = engine.roll(
          prior: GeneratedEdit(camera, MetadataPatch(), config, {}),
          settings: config,
          locks: {},
          random: Random(91),
          now: now,
        );
        expect(
          edit.values.values['imageDirection'],
          includesImage ? 310 : null,
        );
        expect(edit.values.values['movieCreateDate'], isNotEmpty);
      }
    }
  });
}
