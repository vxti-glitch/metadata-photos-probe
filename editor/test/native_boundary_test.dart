// Dart · native_boundary_test.dart · Flutter · malformed and late native replies.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_brand.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_bridge.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/workspace/delivery.dart';
import 'package:metadata_editor/workspace/documents.dart';

import 'fake_media_bridge.dart';
import 'history_test.dart' show HistoryLab;
import 'workspace_recovery_test.dart' show open;

class _Comparison extends FakeMediaBridge {
  _Comparison(this.response);
  final Future<Map<String, Object?>> response;
  @override
  Future<Map<String, Object?>> verifyOriginal(
    String sessionId,
    String processingId,
  ) => response;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel(AppBrand.bridgeChannel);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final bridge = NativeMediaBridge(channel: channel);
  const id = '00000000-0000-4000-8000-000000008888';
  final fingerprint = 'a' * 64;
  final patch = MetadataPatch(values: {'iso': 160}, removals: {'title'});
  const inspection = {
    'kind': 'jpeg',
    'byteCount': 500,
    'metadata': {},
    'structure': {},
    'notes': [],
  };
  final result = <String, Object?>{
    'id': sourceId,
    'origin': 'Files',
    'displayName': 'fixture.jpg',
    'sourceDigest': fingerprint,
    'createdAt': '2026-12-01T12:00:00Z',
    'notes': [],
    'inspection': inspection,
    'processing': {
      'id': outputId,
      'createdAt': '2026-12-01T12:01:00Z',
      'patch': patch.toMap(),
      'planId': id,
      'outputDigest': 'b' * 64,
      'outputInspection': inspection,
      'outputDisplayName': 'IMG_8242.JPG',
      'integrity': {
        'status': 'verified',
        'checks': [
          {'name': 'payload', 'status': 'passed', 'detail': 'matched'},
        ],
        'limitations': [],
      },
    },
  };
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  final copy = objectMap(result['processing']);
  final proof = objectMap(copy['integrity']);
  final comparison = <String, Object?>{
    'expectedSHA256': 'b' * 64,
    'actualSHA256': 'b' * 64,
    'exactMatch': true,
    'expectedBytes': 500,
    'actualBytes': 500,
  };
  final full = <String, Object?>{
    'protocolVersion': 1,
    'editableFields': ['make', 'model', 'iso'],
    'formats': ['jpeg', 'mp4'],
    'editableFieldsByFormat': {
      'jpeg': ['make', 'model', 'iso'],
      'mp4': ['make', 'model'],
    },
    'videoStatus': 'device-validation-required',
  };
  MethodCall? received;
  void answer(Object? reply, {bool envelope = true}) {
    messenger.setMockMethodCallHandler(channel, (m) async {
      received = m;
      return envelope ? {'version': 2, 'result': reply} : reply;
    });
  }

  test('Restore refuses a pending recheck and mismatched identities', () async {
    answer(result);
    final r = await bridge.restoreVersion(sourceId, outputId);
    expect(r.processing!.outputDigest, 'b' * 64);
    expect(received!.method, 'workspace.restoreVersion');
    expect(received!.arguments, {
      'version': 2,
      'sessionId': sourceId,
      'processingId': outputId,
    });
    await expectLater(
      bridge.restoreVersion(sourceId, nextOutputId),
      throwsFormatException,
    );
    for (final invalid in [
      {...result, 'sourceDigest': null},
      {...result, 'id': nextOutputId},
      for (final mod in [
        {'needsRecheck': true},
        {'outputDigest': null},
      ])
        {
          ...result,
          'processing': {...copy, ...mod},
        },
    ]) {
      answer(invalid);
      await expectLater(
        bridge.restoreVersion(sourceId, outputId),
        throwsFormatException,
      );
    }
  });
  for (final mod in [
    {'needsRecheck': true},
    {'outputDigest': null},
  ]) {
    test('History does not announce a checked copy from $mod', () async {
      final b = HistoryLab(0);
      final current = MediaSession.decode({
        ...result,
        'processing': {...copy, 'id': nextOutputId},
      });
      b.sessions = [current];
      b.old[outputId] = MediaSession.decode({
        ...result,
        'processing': {...copy, ...mod},
      });
      final c = await open(b);
      await c.restoreVersion(sourceId, outputId);
      expect(c.notice ?? '', isNot(contains('Earlier copy checked')));
      expect(c.error, isNotNull);
      expect(c.sessions.where((s) => c.completedCopies.contains(s)), isEmpty);
      if (c.sessions.any((s) => s.processing?.id == outputId)) {
        await c.deliverCopies(Destination.files, c.sessions);
        expect(b.requested, isEmpty);
      }
    });
  }
  test(
    'Comparison requires a coherent report and the native output token',
    () async {
      Future<Map<String, Object?>?> send() =>
          bridge.verifyOriginal(sourceId, outputId);
      answer(null, envelope: false);
      expect(await send(), isNull);
      expect(received!.method, 'verifyOriginal');
      expect(received!.arguments, {
        'sessionId': sourceId,
        'processingId': outputId,
      });
      answer(comparison, envelope: false);
      expect(await send(), comparison);
      answer({
        ...comparison,
        'exactMatch': false,
        'actualSHA256': 'a' * 64,
      }, envelope: false);
      expect((await send())!['exactMatch'], isFalse);
      for (final mod in <Map<String, Object?>>[
        {'actualSHA256': null},
        {'actualSHA256': 'ab'},
        {'actualSHA256': fingerprint},
        {'expectedSHA256': 'a' * 65},
        {'actualBytes': 500.0},
        {'expectedBytes': -1},
        {'actualBytes': 0},
        {'expectedBytes': 450},
        {'exactMatch': 1},
        {'exactMatch': false},
      ]) {
        answer({...comparison, ...mod}, envelope: false);
        await expectLater(
          send(),
          throwsFormatException,
          reason: 'Invalid ${mod.keys.single}',
        );
      }
    },
  );
  for (final variant in [
    'match',
    'different',
    'stale',
    'length',
    'incomplete',
    'late',
  ]) {
    test(
      'The displayed comparison belongs to the selected output ($variant)',
      () async {
        final response = Completer<Map<String, Object?>>();
        final item = MediaSession.decode(result);
        final b = _Comparison(response.future)..sessions = [item];
        final c = EditorController(b);
        addTearDown(c.dispose);
        await c.initialize();
        c.select(c.sessions.single);
        final action = c.verifyOriginal();
        if (variant == 'late') await c.cancel();
        response.complete(switch (variant) {
          'match' || 'late' => comparison,
          'different' => {
            ...comparison,
            'exactMatch': false,
            'actualSHA256': fingerprint,
          },
          'stale' => {
            ...comparison,
            'expectedSHA256': fingerprint,
            'actualSHA256': fingerprint,
          },
          'length' => {...comparison, 'actualBytes': 400, 'expectedBytes': 400},
          _ => {'exactMatch': true},
        });
        await action;
        final message = c.notice ?? '';
        switch (variant) {
          case 'match':
            expect(message, contains('byte for byte'));
          case 'different':
            expect(message, contains('differs'));
          case 'late':
            expect(message, isNot(contains('byte for byte')));
          default:
            expect(message, isNot(contains('byte for byte')));
            expect(c.error, isNotNull);
        }
      },
    );
  }
  test('An active version cannot also be offered as an earlier one', () {
    expect(
      () => MediaSession.decode({
        ...result,
        'previous': [
          {'id': outputId, 'date': copy['createdAt']},
        ],
      }),
      throwsFormatException,
    );
  });
  test('Listing projects enforces identity and the workspace limit', () async {
    final one = {...result, 'id': 'abcdef12-8877-4955-8800-555555555555'};
    for (final reply in [
      [
        one,
        {...one, 'processing': null, 'id': (one['id'] as String).toUpperCase()},
      ],
      [one, result],
      [
        for (var i = 0; i < 101; i++)
          {
            ...result,
            'processing': null,
            'id': '00000000-0000-4000-8000-${i.toString().padLeft(12, '0')}',
          },
      ],
    ]) {
      answer(reply, envelope: false);
      await expectLater(bridge.listSessions(), throwsFormatException);
    }
  });
  test(
    'A verified claim cannot include failed, unchecked or limited evidence',
    () {
      for (final status in ['notChecked', 'failed', 'passed']) {
        expect(
          () => IntegrityReport.decode({
            ...proof,
            'checks': [
              {'name': 'payload', 'status': status, 'detail': 'test'},
            ],
            if (status == 'passed') 'limitations': ['test'],
          }),
          throwsFormatException,
        );
      }
    },
  );
  test(
    'Capabilities require an integer version and a consistent field map',
    () async {
      answer(full, envelope: false);
      expect((await bridge.capabilities()).fieldsFor(MediaKind.mp4), {
        'make',
        'model',
      });
      for (final mod in <Map<String, Object?>>[
        {'protocolVersion': 1.0},
        {
          'formats': ['jpeg', 'jpeg'],
        },
        {
          'editableFields': ['model', 'make', 'make'],
        },
        {
          'editableFieldsByFormat': {
            'jpeg': ['make', 'model'],
          },
        },
        {
          'editableFieldsByFormat': {
            'jpeg': ['make', 'model'],
            'mp4': ['wrong'],
          },
        },
        {
          'editableFieldsByFormat': {
            'jpeg': ['foo'],
            'mp4': ['model'],
          },
        },
      ]) {
        answer({...full, ...mod}, envelope: false);
        await expectLater(bridge.capabilities(), throwsFormatException);
      }
      answer({...full, 'editableFieldsByFormat': null}, envelope: false);
      expect((await bridge.capabilities()).fieldsFor(MediaKind.mp4), {
        'make',
        'model',
        'iso',
      });
    },
  );

  test(
    'Coordinate type and range are checked before showing or using the picker',
    () async {
      answer({'latitude': -90, 'longitude': 180}, envelope: false);
      expect(await bridge.openLocationPicker(latitude: 90, longitude: -180), {
        'latitude': -90.0,
        'longitude': 180.0,
      });
      for (final pair in [
        (90.01, 1.0),
        (1.0, -181.0),
        (double.nan, 0.0),
        (1.0, double.infinity),
        (null, 0.0),
        (50.0, null),
      ]) {
        received = null;
        await expectLater(
          bridge.openLocationPicker(latitude: pair.$1, longitude: pair.$2),
          throwsFormatException,
        );
        expect(received, isNull);
      }
    },
  );
  test(
    'A canceled map is distinct from invalid selected coordinates',
    () async {
      answer(null, envelope: false);
      expect(await bridge.openLocationPicker(), isNull);
      for (final bad in [
        0,
        {},
        {'latitude': 18},
        {'latitude': '1', 'longitude': '2'},
        {'latitude': -91, 'longitude': 0},
        {'latitude': 1, 'longitude': 181},
        {'latitude': double.nan, 'longitude': 18},
      ]) {
        answer(bad, envelope: false);
        await expectLater(bridge.openLocationPicker(), throwsFormatException);
      }
    },
  );
  test('Invalid host values do not become a phantom camera profile', () async {
    final base = {'brand': 'Apple', 'model': 'iPhone'};
    for (final reply in [
      {...base, 'profileId': null},
      {...base, 'profileId': {}},
      {...base, 'model': 0},
      {...base, 'hardware': false},
    ]) {
      answer(reply, envelope: false);
      expect(await bridge.getHostDevice(), isNull);
    }
    answer(base, envelope: false);
    expect(await bridge.getHostDevice(), base);
  });
  test(
    'Only an explicit standalone cancellation can abandon a configuration',
    () async {
      final doc = {'document': 'presets', 'schema': 1};
      answer({'canceled': true});
      expect(await bridge.importDocument(DocumentKind.presets), isNull);
      answer({'document': doc});
      expect(await bridge.importDocument(DocumentKind.presets), doc);
      for (final invalid in [
        {'canceled': true, 'document': doc},
        {'canceled': 'true', 'document': doc},
        {'canceled': true, 'unexpected': 1},
      ]) {
        answer(invalid);
        await expectLater(
          bridge.importDocument(DocumentKind.presets),
          throwsFormatException,
        );
      }
    },
  );
  test('Storage, clearing and output inspection reject invalid counts, entries or preview types', () async {
    final counts = {
      'count': 100,
      'temporary': 0,
      'sources': 13,
      'history': 13,
      'previous': 2,
      'previews': 0,
      'summaries': 0,
    };
    answer(counts);
    expect((await bridge.storageSnapshot()).count, 100);
    expect(received!.method, 'workspace.storageSnapshot');
    expect((await bridge.clearTemporary()).sources, 13);
    expect(received!.method, 'workspace.clearTemporary');
    for (final changes in [
      {'count': 101},
      {'temporary': -1},
      {'history': 0},
      {'previews': '1'},
    ]) {
      answer({...counts, ...changes});
      await expectLater(bridge.clearTemporary(), throwsFormatException);
    }
    final row = {'name': 'ISO', 'value': '50', 'group': 'Exif'};
    final value = {
      'entries': [row],
      'preview': Uint8List.fromList([1, 2, 3]),
    };
    answer(value);
    final report = await bridge.inspectOutput(sourceId, outputId);
    expect(report.tags.single.toMap(), row);
    expect(report.preview, [1, 2, 3]);
    expect(received!.arguments, {
      'version': 2,
      'processingId': outputId,
      'sessionId': sourceId,
    });
    for (final mod in [
      {'entries': List.filled(302, row)},
      {'preview': 0},
      {'preview': Uint8List(0)},
    ]) {
      answer({...value, ...mod});
      await expectLater(
        bridge.inspectOutput(sourceId, outputId),
        throwsFormatException,
      );
    }
  });
  test(
    'Update, handoff and configuration replies carry typed results',
    () async {
      answer({'state': 'published', 'tag': '2.0.1+30'});
      expect((await bridge.checkUpdates()).newer, isTrue);
      answer({'opened': true});
      expect(await bridge.openUpdate(), isTrue);
      answer({'completed': true});
      expect(
        await bridge.shareDocument(DocumentKind.reportText, {'data': 'fields'}),
        isTrue,
      );
      expect(received!.method, 'workspace.shareDocument');
      answer({'completed': null});
      await expectLater(
        bridge.shareDocument(DocumentKind.reportText, {}),
        throwsFormatException,
      );
      answer({
        'items': [
          {
            'id': outputId,
            'kind': 'files',
            'state': 'missing',
            'time': result['createdAt'],
          },
        ],
      });
      final decision = await bridge.checkDestination(
        SaveReceipt(
          outputId,
          Destination.files,
          SaveOutcome.pending,
          DateTime.utc(2026),
        ),
        false,
      );
      expect(decision.single.outcome, SaveOutcome.missing);
      expect(decision.single.receipt, isNull);
      expect(received!.method, 'workspace.resolveDelivery');
      expect(received!.arguments, {
        'version': 2,
        'processingId': outputId,
        'kind': 'files',
        'decision': 'missing',
        'receipt': null,
      });
    },
  );
  test(
    'An explicit save needs both a typed outcome and a fresh confirmation ID',
    () async {
      for (final completed in [true, false]) {
        for (final malformed in [
          {'completed': completed},
          {'completed': completed, 'receipt': false},
          {'completed': completed, 'receipt': 'invalid'},
          {'completed': 1, 'receipt': id},
        ]) {
          answer(malformed);
          await expectLater(
            bridge.deliver(Destination.files, []),
            throwsFormatException,
          );
        }
        answer({'completed': completed, 'receipt': id});
        expect(await bridge.deliver(Destination.files, []), (
          completed: completed,
          receipt: id,
        ));
        expect(received!.method, 'workspace.deliver');
      }
    },
  );
  test('An untyped update handoff is not described as canceled', () async {
    answer({'opened': 'yes'});
    await expectLater(bridge.openUpdate(), throwsFormatException);
  });
  const alpha = 'a0b1c2d3-e4f5-4000-8000-000000000000';
  final original = {...result, 'processing': null, 'id': alpha};
  for (final photos in [true, false]) {
    test(
      'single and multi picker routes retain independent results (photos $photos)',
      () async {
        answer(null, envelope: false);
        expect(await bridge.importMedia(photos: photos), isNull);
        expect(received!.method, photos ? 'importPhotos' : 'importFiles');
        answer({
          ...original,
          'inspection': {
            ...inspection,
            'location': {'present': true},
          },
          'details': {'Field': 'Title'},
        }, envelope: false);
        final file = await bridge.importMedia(photos: photos);
        expect(file!.details, {'Field': 'Title'});
        expect(file.inspection.location, {'present': true});
        answer({
          'sessions': [original],
          'canceled': false,
          'errors': [
            {'name': 'Item 2', 'message': 'Select again'},
          ],
        });
        final imported = await bridge.importBatch(photos: photos);
        expect(received!.method, 'workspace.acquire');
        expect(received!.arguments['source'], photos ? 'original' : 'files');
        expect(imported.sessions.single.id, alpha);
        expect(imported.errors.single, 'Item 2 · Select again');
        expect(imported.canceled, isFalse);
        answer({...original, 'previewPath': false}, envelope: false);
        await expectLater(
          bridge.importMedia(photos: photos),
          throwsFormatException,
        );
      },
    );
  }
  for (final shape in ['old version', 'existing output']) {
    test(
      'standalone picker refuses $shape in a newly imported session',
      () async {
        answer(
          shape == 'existing output'
              ? result
              : {
                  ...original,
                  'previous': [
                    {'id': outputId, 'date': result['createdAt']},
                  ],
                },
          envelope: false,
        );
        await expectLater(
          bridge.importMedia(photos: true),
          throwsFormatException,
        );
      },
    );
  }
  test(
    'legacy camera edits preserve make, model, lens and handle a malformed tag',
    () async {
      const camera = CameraPatch(make: 'QA', model: 'Preview', lens: 'Wide');
      answer({
        ...result,
        'processing': {...copy, 'patch': camera.toMap()},
      }, envelope: false);
      final output = await bridge.process(sourceId, camera);
      expect(received!.method, 'process');
      expect(received!.arguments, {
        'sessionId': sourceId,
        'patch': camera.toMap(),
      });
      expect(output.processing!.patch.toMap(), camera.toMap());
      answer({
        ...result,
        'processing': {
          ...copy,
          'patch': {...camera.toMap(), 'lens': 1},
        },
      }, envelope: false);
      await expectLater(
        bridge.process(sourceId, camera),
        throwsFormatException,
      );
    },
  );
  test('preset import returns only objects and website handoff sends the configured URL', () async {
    answer({'name': 'Studio'}, envelope: false);
    expect((await bridge.importPreset())?['name'], 'Studio');
    answer(['preset'], envelope: false);
    await expectLater(bridge.importPreset(), throwsFormatException);
    answer(null, envelope: false);
    await bridge.openUrl(AppBrand.websiteUrl);
    expect(received!.method, 'openUrl');
    expect(received!.arguments, {'url': AppBrand.websiteUrl});
    expect(
      simplifyUserError('Rating needs a whole number.'),
      contains('without symbols or units'),
    );
  });
  for (final shape in [
    'mixed case alias',
    'old version',
    'existing output',
    'silent empty',
  ]) {
    test('picker reply rejects a non-fresh selection · $shape', () async {
      answer({
        'sessions': switch (shape) {
          'mixed case alias' => [
            original,
            {...original, 'id': alpha.toUpperCase()},
          ],
          'old version' => [
            {
              ...original,
              'previous': [
                {'id': outputId, 'date': result['createdAt']},
              ],
            },
          ],
          'existing output' => [result],
          _ => [],
        },
        'errors': [],
        'canceled': false,
      });
      await expectLater(
        bridge.importBatch(photos: true),
        throwsFormatException,
      );
    });
  }
  test(
    'reconnection requires a different native UUID, even at a different case',
    () async {
      answer({...original, 'id': alpha.toUpperCase()});
      await expectLater(
        bridge.reconnectOriginal(
          sessionId: alpha,
          sourceDigest: fingerprint,
          photos: false,
          expectedName: 'IMG_8242.JPG',
        ),
        throwsFormatException,
      );
    },
  );
  for (final named in [true, false]) {
    test(
      'one native project cannot reserve two names with case variants (named $named)',
      () async {
        final ids = [alpha, alpha.toUpperCase()];
        final names = {
          alpha: 'IMG_0001.JPG',
          alpha.toUpperCase(): 'IMG_0002.JPG',
        };
        answer(named ? {'names': names} : names, envelope: named);
        received = null;
        await expectLater(
          named
              ? bridge.reserveFilenames({
                  alpha: 'IMG_0001',
                  alpha.toUpperCase(): 'IMG_0002',
                })
              : bridge.reserveOutputNames(ids),
          throwsFormatException,
        );
        expect(received, isNull);
      },
    );
  }
  test('Compatibility entry points propagate token fields and reject a malformed preset completion', () async {
    answer(result, envelope: false);
    expect(
      (await bridge.processMetadata(sourceId, patch)).processing?.id,
      outputId,
    );
    expect(received!.method, 'processMetadata');
    expect(received!.arguments, {
      'sessionId': sourceId,
      'patch': patch.toMap(),
    });
    answer(null, envelope: false);
    expect(await bridge.importPreset(), isNull);
    await bridge.openICloud();
    expect(received!.method, 'openICloud');
    await bridge.clearSessions();
    expect(received!.method, 'clearSessions');
    await bridge.cancel();
    expect(received!.method, 'cancel');
    await bridge.deleteSession(sourceId);
    expect(received!.arguments, {'sessionId': sourceId});
    answer({'completed': 1}, envelope: false);
    await expectLater(bridge.exportPreset({}), throwsFormatException);
  });
}
