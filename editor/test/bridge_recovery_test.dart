// Dart · bridge_recovery_test.dart · Flutter · native read timeout boundaries
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test.read.only');
  final bridge = NativeMediaBridge(channel: channel);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  for (final failure in {
    'workspace_open': 'ERR_WORKSPACE_OPEN',
    'workspace_read': 'ERR_WORKSPACE_READ',
    'disk_full': 'ERR_STORAGE_FULL',
  }.entries) {
    testWidgets(
      'startup isolates ${failure.key} without an extra save warning',
      (tester) async {
        var writes = 0;
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'loadEditorState') {
            throw PlatformException(
              code: failure.key,
              message: 'Retry startup.',
            );
          }
          if (call.method == 'saveEditorState') writes++;
          return null;
        });
        final controller = EditorController(bridge);
        addTearDown(controller.dispose);
        await controller.initialize();
        await tester.pump();
        expect(controller.ready, isFalse);
        expect(controller.lastErrorCode, failure.value);
        expect(controller.statePersistenceError, isNull);
        expect(writes, 0);
      },
    );
  }

  testWidgets(
    'a stalled local read releases startup, retry ignores stale data and cannot lose preferences',
    (tester) async {
      final late = Completer<Object?>();
      var reads = 0;
      var writes = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'loadEditorState':
            if (++reads == 1) return late.future;
            return {'schemaVersion': 1, 'appearance': 'light'};
          case 'capabilities':
            return {
              'protocolVersion': 1,
              'formats': ['jpeg'],
              'editableFields': ['make', 'model'],
              'videoStatus': 'device-validation-required',
            };
          case 'listSessions':
            return [];
          case 'workspace.deliveryHistory':
            return {
              'version': 2,
              'result': {'items': []},
            };
          case 'saveEditorState':
            writes++;
            return null;
          default:
            throw StateError(call.method);
        }
      });
      final controller = EditorController(bridge);
      addTearDown(controller.dispose);
      final start = controller.initialize();
      await tester.pump();
      expect(controller.busy, isTrue);
      await tester.pump(const Duration(seconds: 61));
      await start;
      expect(controller.busy, isFalse);
      expect(controller.ready, isFalse);
      expect(controller.error, contains('too long'));
      expect(writes, 0);
      await controller.initialize();
      expect(controller.ready, isTrue);
      expect(controller.error, isNull);
      expect(controller.appearance, 'light');
      late.complete({'schemaVersion': 1, 'appearance': 'dark'});
      await tester.pump();
      expect(controller.appearance, 'light');
      expect(controller.receiptIssue, isFalse);
    },
  );

  testWidgets(
    'missing host lookup is optional and late delivery history fails closed',
    (tester) async {
      final host = Completer<Object?>(), history = Completer<Object?>();
      messenger.setMockMethodCallHandler(
        channel,
        (call) async =>
            call.method == 'getHostDevice' ? host.future : history.future,
      );
      final phone = bridge.getHostDevice();
      final result = expectLater(
        bridge.deliveryHistory(),
        throwsA(
          isA<PlatformException>().having(
            (e) => e.code,
            'code',
            'read_timeout',
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 6));
      expect(await phone, isNull);
      await tester.pump(const Duration(seconds: 25));
      await result;
      host.complete({'profileId': 'old-device'});
      history.complete({
        'version': 2,
        'result': {'items': []},
      });
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'saving remains serialized beyond the read timeout without retry',
    (tester) async {
      final reply = Completer<Object?>();
      var calls = 0;
      var done = false;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'saveEditorState');
        calls++;
        return reply.future;
      });
      final pending = bridge.saveEditorState({'schemaVersion': 1}).then((_) {
        done = true;
      });
      await tester.pump(const Duration(minutes: 6));
      expect(done, isFalse);
      expect(calls, 1);
      reply.complete(null);
      await tester.pump();
      await pending;
      expect(done, isTrue);
      expect(calls, 1);
    },
  );
}
