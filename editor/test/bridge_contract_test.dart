// Dart · bridge_contract_test.dart · Flutter test
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_brand.dart';
import 'package:metadata_editor/media_bridge.dart';
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/workspace/delivery.dart';
import 'package:metadata_editor/workspace/workspace_wire.dart';

import 'fake_media_bridge.dart';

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
  for (final receipt in [null, id]) {
    test(
      'Resolve just the reviewed Files attempt (legacy ${receipt == null})',
      () async {
        Map<Object?, Object?>? arguments;
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'workspace.resolveDelivery');
          arguments = (call.arguments as Map).cast<Object?, Object?>();
          return {
            'version': 2,
            'result': {
              'items': [
                {
                  'id': outputId,
                  'kind': 'files',
                  'state': 'seen',
                  'time': '2026-01-01T00:00:01Z',
                  if (receipt != null) 'receipt': receipt,
                },
              ],
            },
          };
        });
        final rows = await bridge.checkDestination(
          SaveReceipt(
            outputId,
            Destination.files,
            SaveOutcome.pending,
            DateTime.utc(2026),
            receipt: receipt,
          ),
          true,
        );
        expect(rows.single.receipt, receipt);
        expect(rows.single.outcome, SaveOutcome.seen);
        expect(arguments, {
          'version': 2,
          'processingId': outputId,
          'kind': 'files',
          'decision': 'seen',
          'receipt': receipt,
        });
      },
    );
  }
  test('version and envelope are strict on the workspace channel', () async {
    for (final invalid in [
      null,
      {},
      {'version': 1, 'result': result},
      {'version': 2.0, 'result': result},
      {'version': 2, 'result': result, 'more': 1},
      {'version': 2, 'result': 'unexpected'},
    ]) {
      messenger.setMockMethodCallHandler(channel, (call) async => invalid);
      await expectLater(
        const WorkspaceWire(channel)
            .verifyReceipt(sessionId: sourceId, processingId: outputId),
        throwsFormatException,
      );
    }
  });
  test(
    'generated request carries typed fields and checks the response identity',
    () async {
      var wrong = false;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'workspace.executePlan');
        expect(call.arguments, {
          'version': 2,
          'sessionId': sourceId,
          'planId': id,
          'attempt': 3,
          'patch': patch.toMap(),
          'expectedName': 'IMG_8242.JPG',
          'sourceDigest': fingerprint,
          'automaticSave': false,
        });
        return {
          'version': 2,
          'result': {...result, if (wrong) 'sourceDigest': 'c' * 64},
        };
      });
      Future<void> execute() async {
        final item = await bridge.executePlan(
          sessionId: sourceId,
          planId: id,
          attempt: 3,
          patch: patch,
          expectedName: 'IMG_8242.JPG',
          sourceDigest: fingerprint,
          automaticSave: false,
        );
        expect(item.processing?.planId, id);
      }

      await execute();
      wrong = true;
      await expectLater(execute(), throwsFormatException);
    },
  );
  test('recovery binds the original, permits picker cancellation and rejects stale replies', () async {
    final match = Map<String, Object?>.of(result)..remove('processing');
    Map<String, Object?> reply = {'canceled': true};
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'workspace.reconnectOriginal');
      expect(call.arguments, {
        'version': 2,
        'sessionId': id,
        'sourceDigest': fingerprint,
        'photos': true,
        'expectedName': 'IMG_8242.JPG',
      });
      return {'version': 2, 'result': reply};
    });
    pick() => bridge.reconnectOriginal(
      sessionId: id,
      sourceDigest: fingerprint,
      photos: true,
      expectedName: 'IMG_8242.JPG',
    );
    expect(await pick(), isNull);
    for (final invalid in [
      result,
      {...match, 'id': id},
      {...match, 'sourceDigest': 'b' * 64},
      {'canceled': true, 'other': true},
    ]) {
      reply = invalid;
      await expectLater(pick(), throwsFormatException);
    }
    reply = match;
    expect((await pick())?.id, sourceId);
  });

  test('a different output cannot satisfy verification', () async {
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => {'version': 2, 'result': result},
    );
    final session = await bridge.verifyReceipt(sourceId, outputId);
    expect(session.processing?.outputDigest, 'b' * 64);
    await expectLater(
      bridge.verifyReceipt(sourceId, id),
      throwsFormatException,
    );
  });
}
