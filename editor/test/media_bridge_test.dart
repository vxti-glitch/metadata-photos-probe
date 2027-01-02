import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_brand.dart';
import 'package:metadata_editor/media_bridge.dart';
import 'package:metadata_editor/media_models.dart';

import 'fake_media_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel(AppBrand.bridgeChannel);
  final bridge = NativeMediaBridge(channel: channel);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('integrity diagnostics expose only bounded known check labels', () {
    final error = PlatformException(
      code: 'integrity',
      message: 'Copy failed preservation checks.',
      details: {
        'failedChecks': [
          'video_target_iso',
          'video_samples_track_2',
          'video_target_iso',
          'file:///private/clip.mov',
          'video_samples_track_999',
          'video_target_user_secret',
          123,
        ],
      },
    );
    expect(
      readableError(error),
      'Copy failed preservation checks. Checks: Video ISO, Track 2 encoded media.',
    );
  });

  test('movie checks explain recording data and playback separately', () {
    final failure = PlatformException(
      code: 'integrity',
      message: 'Check the copy.',
      details: {
        'failedChecks': [
          'movie_media_bytes',
          'movie_playback_tables',
          'requested_movie_dates',
          'requested_movie_location',
          'requested_movie_removal',
        ],
      },
    );
    expect(
      readableError(failure),
      'Check the copy. Checks: Original recording data, Playback settings, Video dates, Video location, Removed video details.',
    );
  });

  test('malformed and oversized integrity diagnostics remain generic', () {
    for (final details in [
      {'failedChecks': List.filled(33, 'container')},
      {'failedChecks': 'private media'},
      {
        'failedChecks': ['unknown', 'latitude=10.123'],
      },
      null,
    ]) {
      expect(
        readableError(
          PlatformException(
            code: 'integrity',
            message: 'Copy failed preservation checks.',
            details: details,
          ),
        ),
        'Copy failed preservation checks.',
      );
    }
  });

  test('safe history diagnostics round-trip only known labels', () {
    final message = readableError(
      PlatformException(
        code: 'integrity',
        message: 'Copy failed preservation checks.',
        details: {
          'failedChecks': ['video_target_iso', 'video_samples_track_2'],
        },
      ),
    );
    expect(safeIntegrityCheckLabels(message), [
      'Video ISO',
      'Track 2 encoded media',
    ]);
    expect(
      safeIntegrityCheckLabels(
        'Untrusted prefix Checks: Video ISO, Video ISO.',
      ),
      ['Video ISO'],
    );
  });

  test('safe history diagnostics reject arbitrary or malformed summaries', () {
    for (final message in <String?>[
      null,
      'file:///private/user.mov',
      'Failed Checks: Video ISO, file:///private/user.mov.',
      'Failed Checks: Video ISO, latitude=10.123.',
      'Failed Checks: Video ISO.\nprivate file data',
      'Failed Checks: Video ISO',
      'Failed Checks: ',
      'Failed Checks: ${List.filled(9, 'Video ISO').join(', ')}.',
      '${'x' * 4096} Checks: Video ISO.',
    ]) {
      expect(safeIntegrityCheckLabels(message), isEmpty, reason: '$message');
    }
  });

  test(
    'review reserves opaque source IDs and decodes exact native names',
    () async {
      MethodCall? received;
      messenger.setMockMethodCallHandler(channel, (call) async {
        received = call;
        return {sourceId: 'IMG_4827.HEIC'};
      });
      expect(await bridge.reserveOutputNames([sourceId]), {
        sourceId: 'IMG_4827.HEIC',
      });
      expect(received?.method, 'reserveOutputNames');
      expect(received?.arguments, {
        'sessionIds': [sourceId],
      });
    },
  );

  test(
    'review refuses missing, duplicate, unsafe and foreign native names',
    () async {
      for (final response in <Object?>[
        {},
        {outputId: 'IMG_4827.HEIC'},
        {sourceId: '../outside.HEIC'},
        {sourceId: 'IMG_4827.heic'},
        {sourceId: 4827},
        {sourceId: 'IMG_4827.HEIC', outputId: 'IMG_4827.HEIC'},
      ]) {
        messenger.setMockMethodCallHandler(channel, (_) async => response);
        final ids = response is Map && response.length == 2
            ? [sourceId, outputId]
            : [sourceId];
        await expectLater(
          bridge.reserveOutputNames(ids),
          throwsFormatException,
        );
      }
      await expectLater(bridge.reserveOutputNames([]), throwsFormatException);
      await expectLater(
        bridge.reserveOutputNames([sourceId, sourceId]),
        throwsFormatException,
      );
    },
  );

  test(
    'support handoff uses a fixed native method without user data',
    () async {
      MethodCall? received;
      messenger.setMockMethodCallHandler(channel, (call) async {
        received = call;
        return null;
      });
      await bridge.openSupportEmail();
      expect(received?.method, 'openSupportEmail');
      expect(received?.arguments, isNull);
      expect(AppBrand.supportEmail, 'vxti.dev@gmail.com');
      expect(AppBrand.supportSubject, 'Metadata Editor Support');
    },
  );

  test(
    'map picker passes bounded appearance and coordinates to native',
    () async {
      MethodCall? received;
      var calls = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls++;
        received = call;
        return {'latitude': 35.779590, 'longitude': -78.638179};
      });
      expect(
        await bridge.openLocationPicker(
          latitude: 35.7,
          longitude: -78.6,
          appearance: 'dark',
        ),
        {'latitude': 35.779590, 'longitude': -78.638179},
      );
      expect(received?.method, 'openLocationPicker');
      expect(received?.arguments, {
        'latitude': 35.7,
        'longitude': -78.6,
        'appearance': 'dark',
      });
      await bridge.openLocationPicker();
      expect(received?.arguments, {
        'latitude': null,
        'longitude': null,
        'appearance': 'system',
      });
      await expectLater(
        bridge.openLocationPicker(appearance: 'sepia'),
        throwsFormatException,
      );
      expect(calls, 2);
    },
  );

  test(
    'support handoff propagates the native email unavailable message',
    () async {
      messenger.setMockMethodCallHandler(channel, (_) async {
        throw PlatformException(
          code: 'email_unavailable',
          message: 'Install or configure an email app, then try again.',
        );
      });
      await expectLater(
        bridge.openSupportEmail(),
        throwsA(
          isA<PlatformException>().having(
            (error) => error.code,
            'code',
            'email_unavailable',
          ),
        ),
      );
    },
  );

  test(
    'protocol version mismatch fails before accepting engine capabilities',
    () async {
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => {
          'protocolVersion': 999,
          'formats': ['jpeg'],
          'editableFields': ['make', 'model'],
          'videoStatus': 'provisional',
        },
      );
      await expectLater(bridge.capabilities(), throwsFormatException);
    },
  );
  test('exports opaque identifiers and acknowledgment rather than paths or file bytes', () async {
    MethodCall? received;
    messenger.setMockMethodCallHandler(channel, (call) async {
      received = call;
      return {'completed': true};
    });
    expect(await bridge.exportFiles(sourceId, outputId, true), isTrue);
    expect(received?.method, 'exportFiles');
    expect(received?.arguments, {
      'sessionId': sourceId,
      'processingId': outputId,
      'acknowledgeIncomplete': true,
    });
  });
  test(
    'batch export and sharing reject malformed completion responses',
    () async {
      final operations = <String, Future<bool> Function()>{
        'exportFilesBatch': () => bridge.exportBatch(const []),
        'shareFiles': () => bridge.shareFiles(sourceId, outputId, false),
        'shareFilesBatch': () => bridge.shareBatch(const []),
      };
      for (final operation in operations.entries) {
        for (final response in <Object?>[
          <String, Object?>{},
          {'completed': 'false'},
          {'completed': 1},
          null,
        ]) {
          messenger.setMockMethodCallHandler(channel, (call) async {
            expect(call.method, operation.key);
            return response;
          });
          await expectLater(operation.value(), throwsFormatException);
        }
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, operation.key);
          return {'completed': false};
        });
        expect(await operation.value(), isFalse);
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, operation.key);
          return {'completed': true};
        });
        expect(await operation.value(), isTrue);
      }
    },
  );
  test(
    'native picker cancellation remains null rather than a fabricated session',
    () async {
      messenger.setMockMethodCallHandler(channel, (_) async => null);
      expect(await bridge.importMedia(photos: true), isNull);
    },
  );
  test(
    'invalid identifier, format, camera value type and timestamp fail decoding',
    () {
      expect(
        () => MediaSession.decode({...sessionMap(), 'id': '../../outside'}),
        throwsFormatException,
      );
      expect(
        () => MediaSession.decode({...sessionMap(), 'createdAt': 'yesterday'}),
        throwsFormatException,
      );
      expect(
        () => MediaInspection.decode({...inspectionMap(), 'kind': 'raw'}),
        throwsFormatException,
      );
      expect(
        () => MediaInspection.decode({
          ...inspectionMap(),
          'metadata': {'make': 3},
        }),
        throwsFormatException,
      );
    },
  );
  test('malformed optional output labels fail as protocol format errors', () {
    final processing = <String, Object?>{
      'id': outputId,
      'createdAt': '2026-10-08T12:00:00Z',
      'patch': {'make': 'Test Make', 'model': 'Test Camera'},
      'outputInspection': inspectionMap(),
      'integrity': {
        'status': 'verified',
        'checks': [
          {'name': 'Payload', 'status': 'passed', 'detail': 'Matches.'},
        ],
        'limitations': <String>[],
      },
    };
    expect(
      () => Processing.decode({...processing, 'outputDisplayName': 4827}),
      throwsFormatException,
    );
    expect(
      () => Processing.decode({
        ...processing,
        'autoExportFolder': ['Files'],
      }),
      throwsFormatException,
    );
  });
  test(
    'unknown check status and empty check lists cannot certify integrity',
    () {
      expect(
        () => IntegrityReport.decode({
          'status': 'verified',
          'checks': [],
          'limitations': [],
        }),
        throwsFormatException,
      );
      expect(
        () => IntegrityReport.decode({
          'status': 'verified',
          'checks': [
            {
              'name': 'Media',
              'status': 'guessed',
              'detail': 'Not a real result',
            },
          ],
          'limitations': [],
        }),
        throwsFormatException,
      );
    },
  );
  test('duplicate native history identifiers are rejected', () async {
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => [sessionMap(), sessionMap()],
    );
    await expectLater(bridge.listSessions(), throwsFormatException);
  });
  test('missing native engine produces a clear recoverable message', () {
    expect(readableError(MissingPluginException()), contains('unavailable'));
    expect(
      readableError(
        PlatformException(
          code: 'permission',
          message: 'Photos permission is required.',
        ),
      ),
      'Photos permission is required.',
    );
  });

  test(
    'simplifyUserError translates technical errors into actionable guidance',
    () {
      expect(
        simplifyUserError(
          'Dates use YYYY:MM:DD HH:mm:ss for photos or ISO 8601 for videos.',
        ),
        contains('calendar icon'),
      );
      expect(
        simplifyUserError('latitude is out of range.'),
        contains('between -90 and 90'),
      );
      expect(
        simplifyUserError('A field cannot be changed and removed together.'),
        contains('Switch the dropdown to either "Set" or "Remove"'),
      );
      expect(
        simplifyUserError('Choose at least one metadata change.'),
        contains('Pick a camera profile'),
      );
      expect(
        simplifyUserError('iso is out of range.'),
        contains('between 1 and 65535'),
      );
      expect(
        simplifyUserError('EXIF ASCII field make cannot store non-ASCII text'),
        contains('only support standard ASCII characters'),
      );
      expect(
        simplifyUserError(
          'Video dates require ISO 8601 with an explicit time zone',
        ),
        contains('ISO 8601 with time zone'),
      );
      expect(
        simplifyUserError(
          'Native metadata processing or independent integrity verification failed.',
        ),
        contains('preserved'),
      );
      expect(
        simplifyUserError('Integrity checks are incomplete.'),
        contains('processed copy remains available'),
      );
      expect(
        simplifyUserError('altitude is out of range.'),
        contains('-100,000m and 100,000m'),
      );
      expect(
        simplifyUserError('Photos permission is required.'),
        contains('Full Library Access is optional'),
      );
    },
  );
}
