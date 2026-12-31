// Dart · inspection_test.dart · Flutter · read-only evidence, conflicts and draft transfer
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/media_bridge.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/workspace/documents.dart';
import 'package:metadata_editor/workspace/inspection.dart';
import 'package:metadata_editor/workspace/inspector_screen.dart';

import 'fake_media_bridge.dart';

void main() {
  const fields = {'make', 'model', 'lensModel', 'iso', 'latitude', 'longitude'};
  test('reports preserve observed values, distinguish duplicates and exclude workspace paths', () {
    final file = fixture(
      additionalMetadata: {
        'iso': '320',
        'software': 'Editor',
        'lens': 'Lens name',
      },
    );
    final report = Inspection(file, fields, [
      const InspectedTag('TIFF', 'Make', 'Original Make'),
      const InspectedTag('EXIF', 'ISOSpeedRatings', '320.0'),
      const InspectedTag('XMP', 'tiff:Model', 'Different Camera'),
      const InspectedTag('Image', 'Embedded preview', 'Present'),
    ]);
    expect(report.repeated.keys, containsAll(['make', 'model', 'iso']));
    expect(report.differs('make'), false);
    expect(report.differs('model'), true);
    expect(
      report.differs('iso'),
      true,
      reason: 'The fixture carries separate ISO=100 and iso=320 readings.',
    );
    expect(
      report.fields.any((e) => e.category == 'Previews and extra images'),
      isTrue,
    );
    expect(
      report.fields.where((e) => e.key == 'software').single.editable,
      isFalse,
    );
    expect(report.jsonText(), isNot(contains(file.id)));
    expect(report.jsonText(), isNot(contains('previewPath')));
    expect(report.lines.join(' '), contains('Different Camera'));
    expect(report.copyValues({'make'}, fields), {'make': 'Original Make'});
    expect(() => report.copyValues({'model'}, fields), throwsFormatException);
    expect(
      () => report.copyValues({'software'}, fields),
      throwsFormatException,
    );
    expect(() => report.copyValues({'codec'}, fields), throwsFormatException);
  });
  test('do not invent missing tags or copy half a coordinate pair', () {
    final source = MediaSession(
      id: sourceId,
      displayName: 'local.mp4',
      origin: 'Files',
      createdAt: DateTime.utc(2026),
      notes: [],
      inspection: const MediaInspection(
        kind: MediaKind.mp4,
        byteCount: 127,
        metadata: {},
        structure: {'trackTypes': 'vide,soun,meta'},
        notes: [],
        location: {
          'state': 'present',
          'latitude': 0.5,
          'longitude': -1.25,
          'summary': 'Recorded GPS',
        },
      ),
    );
    final report = Inspection(source, fields, [
      const InspectedTag('Track 1', 'Codec', 'avc1'),
    ]);
    expect(report.timedLocation, isTrue);
    expect(report.canonicalValues, {'latitude': '0.5', 'longitude': '-1.25'});
    expect(
      report.fields.any(
        (e) => e.key == 'iso' || e.key == 'model' || e.key == 'Dimensions',
      ),
      isFalse,
    );
    expect(report.fields.firstWhere((e) => e.key == 'Codec').editable, isFalse);
    expect(
      () => report.copyValues({'latitude'}, fields),
      throwsFormatException,
    );
    expect(report.copyValues({'latitude', 'longitude'}, fields), {
      'latitude': 0.5,
      'longitude': -1.25,
    });
  });
  test('document bridge requires typed payload and distinguishes picker cancellation', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('test/document');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final api = NativeMediaBridge(channel: channel);
    Object? reply;
    String? method;
    messenger.setMockMethodCallHandler(channel, (call) async {
      method = call.method;
      expect((call.arguments as Map)['version'], 2);
      return {'version': 2, 'result': reply};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    reply = {'completed': true};
    expect(await api.exportDocument(DocumentKind.reportJSON, {'a': 1}), true);
    expect(method, 'workspace.writeDocument');
    reply = {'canceled': true};
    expect(await api.importDocument(DocumentKind.cameras), isNull);
    expect(method, 'workspace.readDocument');
    reply = {
      'document': {'document': 'presets'},
    };
    await expectLater(
      api.importDocument(DocumentKind.cameras),
      throwsFormatException,
    );
    reply = {
      'entries': [
        {'name': 'Codec', 'group': 'Video', 'value': 'hvc1'},
      ],
    };
    expect((await api.inspectTags(sourceId)).single.value, 'hvc1');
    expect(method, 'workspace.inspectTags');
    reply = {
      'entries': [
        {'name': 'Codec', 'group': 'Video', 'value': 0},
      ],
    };
    await expectLater(api.inspectTags(sourceId), throwsFormatException);
  });
  testWidgets(
    'search, compare read-only metadata and copy an explicit field to the draft',
    (tester) async {
      tester.view.physicalSize = const Size(356, 812);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      Map<String, Object>? result;
      final media = [
        fixture(),
        fixture(id: outputId, additionalMetadata: {'make': 'Secondary'}),
      ];
      final capabilities = await FakeMediaBridge().capabilities();
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (ctx) => Scaffold(
              body: TextButton(
                child: const Text('Info'),
                onPressed: () async {
                  result = await Navigator.push<Map<String, Object>>(
                    ctx,
                    MaterialPageRoute(
                      builder: (_) => InspectorScreen(
                        sources: media,
                        capabilities: capabilities,
                        allowed: fields,
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Info'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('inspect-compare')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Secondary'), findsWidgets);
      await tester.tap(find.byKey(const Key('inspect-tags')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(EditableText).first, 'Original Make');
      await tester.pumpAndSettle();
      final selected = find.byKey(const Key('copyField-make'));
      await tester.ensureVisible(selected);
      await tester.pumpAndSettle();
      await tester.tap(selected);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('useTagValues')));
      await tester.pumpAndSettle();
      expect(result, {'make': 'Original Make'});
      expect(tester.takeException(), isNull);
    },
  );
}
