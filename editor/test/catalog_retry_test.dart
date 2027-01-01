// Dart · catalog_retry_test.dart · Flutter · recovery after failed lookup
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/camera/lens_picker.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/preferences_screen.dart';

import 'preferences_test.dart' show PreferredLab;
import 'qa/matrix.dart' show press;
import 'workspace_recovery_test.dart' show open;

void main() {
  const path = 'assets/camera_profiles.json';

  testWidgets(
    'the next open retries an unavailable asset and shares a successful retry',
    (t) async {
      var attempts = 0;
      final m = jsonDecode(File(path).readAsStringSync());
      m['profiles'] = (m['profiles'] as List)
          .where((p) => p['id'] == 'apple-iphone-15-pro-max')
          .toList();
      final fixtureBytes = utf8.encode(jsonEncode(m));
      t.binding.defaultBinaryMessenger.setMockMessageHandler('flutter/assets', (
        bytes,
      ) async {
        if (utf8.decode(bytes!.buffer.asUint8List()) != path) return null;
        attempts++;
        return attempts <= 3 ? null : ByteData.sublistView(fixtureBytes);
      });
      addTearDown(
        () => t.binding.defaultBinaryMessenger.setMockMessageHandler(
          'flutter/assets',
          null,
        ),
      );
      final c = await open(PreferredLab(1));
      await t.pumpWidget(MaterialApp(home: EditorDefaults(controller: c)));
      await t.pumpAndSettle();
      expect(attempts, 1);
      await press(t, 'defaultCamera');
      expect(attempts, 2);
      expect(
        find.textContaining('Tap Default camera to retry'),
        findsOneWidget,
      );
      await expectLater(loadCameraProfiles(), throwsA(isA<FlutterError>()));
      expect(attempts, 3);
      final retry = loadCameraProfiles();
      final profiles = await Future.wait([retry, loadCameraProfiles()]);
      expect(attempts, 4);
      expect(profiles.first, same(profiles.last));
      expect(profiles.first, isNotEmpty);
      expect(await loadCameraProfiles(), same(profiles.first));
      t.binding.defaultBinaryMessenger.setMockMessageHandler(
        'flutter/assets',
        null,
      );
      await press(t, 'defaultCamera');
      expect(find.byType(LensPicker), findsOneWidget);
      expect(attempts, 4);
    },
  );
}
