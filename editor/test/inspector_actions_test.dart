// Dart · inspector_actions_test.dart · Flutter · file inspection, transfer and review screens
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/workspace/documents.dart';
import 'package:metadata_editor/workspace/inspection.dart';
import 'package:metadata_editor/workspace/inspector_screen.dart';

import 'fake_media_bridge.dart';
import 'qa/matrix.dart' show configure, displays, frame;
import 'qa/visual_windows.dart' show prepareEditorAssets;

class _Reports implements DocumentExchange {
  final reads = <String>[];
  final exports = <(DocumentKind, Map<String, Object?>)>[];
  bool? success = true;
  bool failRead = false;
  List<InspectedTag> tags = const [InspectedTag('XMP', 'Artist', 'Studio')];
  Completer<List<InspectedTag>>? hold;
  @override
  Future<List<InspectedTag>> inspectTags(String id) async {
    reads.add(id);
    if (failRead) throw StateError('unavailable');
    if (hold != null) return hold!.future;
    return tags;
  }

  @override
  Future<bool> exportDocument(
    DocumentKind kind,
    Map<String, Object?> document,
  ) async {
    exports.add((kind, document));
    if (success == null) throw StateError('export');
    return success!;
  }

  @override
  Future<Map<String, Object?>?> importDocument(DocumentKind kind) =>
      throw StateError('unexpected import');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  final render =
      Platform.isWindows &&
      Platform.environment.containsKey('EDITOR_QA_OUTPUT');
  const allowed = {'make', 'model', 'latitude', 'longitude', 'iso'};
  final media = [
    fixture(additionalMetadata: {'latitude': '0.25', 'longitude': '-1.5'}),
    fixture(
      id: outputId,
      kind: MediaKind.jpeg,
      additionalMetadata: {'make': 'Mirrorless'},
    ),
    fixture(
      id: nextOutputId,
      kind: MediaKind.png,
      additionalMetadata: {'make': 'Studio B'},
    ),
  ];
  late _Reports docs;
  late GlobalKey boundary;
  Map<String, Object>? result;
  String? copied;
  bool denyCopy = false;
  setUp(() {
    docs = _Reports();
    result = null;
    boundary = GlobalKey();
    copied = null;
    denyCopy = false;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        if (denyCopy) throw PlatformException(code: 'denied');
        copied = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
  });
  Future<void> start(
    WidgetTester t, {
    int display = 4,
    double scale = 1,
    bool dark = false,
    int count = 1,
    bool privacy = false,
    bool settle = true,
    List<MediaSession>? selection,
  }) async {
    configure(
      t,
      displays[display],
      dark: dark,
      scale: scale,
      reduce: false,
      bold: scale > 1,
      index: 0,
    );
    final cap = await FakeMediaBridge().capabilities();
    await t.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          theme: dark ? AppTheme.darkTheme() : AppTheme.lightTheme(),
          debugShowCheckedModeBanner: false,
          home: Builder(
            builder: (ctx) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () async {
                    result = await Navigator.push<Map<String, Object>>(
                      ctx,
                      MaterialPageRoute(
                        builder: (_) => InspectorScreen(
                          sources: selection ?? media.take(count).toList(),
                          capabilities: cap,
                          allowed: allowed,
                          documents: docs,
                          startPrivacy: privacy,
                        ),
                      ),
                    );
                  },
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('Open'));
    await t.pump();
    if (settle) {
      await t.pumpAndSettle();
    } else {
      await t.pump(const Duration(milliseconds: 500));
    }
  }

  Future<void> snap(WidgetTester t, String name) async {
    if (render) await frame(t, boundary, name, folder: 'reports');
  }

  Future<void> hit(WidgetTester t, Finder f) async {
    expect(f, findsOneWidget);
    await Scrollable.ensureVisible(t.element(f), alignment: .42);
    await t.pumpAndSettle();
    expect(f.hitTestable(), findsOneWidget);
    await t.tap(f);
    await t.pumpAndSettle();
  }

  Future<void> menu(WidgetTester t, String command) async {
    await hit(t, find.byTooltip('Report options'));
    await hit(t, find.text(command));
    expect(find.text('Review report'), findsOneWidget);
  }

  Finder valueInRow(String label) => find.descendant(
    of: find.byType(ListTile),
    matching: find.textContaining(label),
  );
  Future<void> search(WidgetTester t, String term) async {
    if (find.byType(EditableText).evaluate().isEmpty) {
      await t.dragUntilVisible(
        find.byKey(const Key('tagSearch')),
        find.byType(ListView).first,
        const Offset(0, 160),
      );
      await t.pumpAndSettle();
    }
    await t.enterText(find.byType(EditableText).first, term);
    await t.pumpAndSettle();
  }

  testWidgets(
    'Failed scans stay marked on confirmation, JSON, text and the clipboard until retry',
    (t) async {
      docs.failRead = true;
      await start(t, display: 0, dark: true);
      await menu(t, 'Export JSON');
      await snap(t, 'partial');
      expect(
        find
            .text('Incomplete report. Some tags could not be inspected.')
            .hitTestable(),
        findsOneWidget,
      );
      await hit(t, find.text('Save report to Files'));
      final data = docs.exports.single.$2;
      await t.pump(const Duration(seconds: 5));
      await menu(t, 'Export text');
      await hit(t, find.text('Save report to Files'));
      final lines = docs.exports.last.$2['lines'] as List<String>;
      await t.pump(const Duration(seconds: 5));
      await menu(t, 'Copy report');
      await hit(t, find.text('Copy report'));
      expect(data['partial'], isTrue);
      expect(data['scope'], contains('Incomplete'));
      expect(lines.join('\n'), contains('Incomplete'));
      expect(copied, contains('Incomplete'));
      await t.pump(const Duration(seconds: 5));
      docs.failRead = false;
      await hit(t, find.text('Try again'));
      await menu(t, 'Export JSON');
      await snap(t, 'rescanned');
      await hit(t, find.text('Save report to Files'));
      expect(docs.exports.last.$2['partial'], isNot(isTrue));
      expect(docs.exports.last.$2['scope'], isNot(contains('Incomplete')));
    },
  );
  testWidgets(
    'A failed second scan cannot taint the report for A or make a missing reading definitive',
    (t) async {
      await start(t, count: 2);
      docs.failRead = true;
      await hit(t, find.byKey(const Key('inspect-compare')));
      await search(t, 'Studio');
      await snap(t, 'half-a');
      await menu(t, 'Export JSON');
      await hit(t, find.text('Save report to Files'));
      expect(docs.exports.single.$2['partial'], isNot(isTrue));
      await t.pump(const Duration(seconds: 5));
      await hit(t, find.byTooltip('Swap files'));
      await snap(t, 'half-b');
      expect(
        find.textContaining('Not found'),
        findsNothing,
        reason: 'The other file was never read.',
      );
      expect(find.textContaining('Not verified'), findsWidgets);
      await hit(t, valueInRow('Not verified'));
      expect(find.text('Not verified'), findsOneWidget);
      expect(find.byTooltip('Copy A value'), findsNothing);
      await hit(t, find.text('Done'));
      await menu(t, 'Export JSON');
      await hit(t, find.text('Save report to Files'));
      expect(docs.exports.last.$2['partial'], isTrue);
    },
  );
  testWidgets(
    'Inspector exposes a native field limit before sharing, without a pointless retry',
    (t) async {
      docs.tags = const [
        InspectedTag('Inspection', 'Limit', 'Additional tags were omitted.'),
      ];
      await start(t, display: 0, scale: 1.6, count: 2);
      await snap(t, 'capped');
      final limit = find.text(
        'Additional tags were omitted. Only the available readings are shown.',
      );
      await Scrollable.ensureVisible(t.element(limit), alignment: .5);
      await t.pumpAndSettle();
      await snap(t, 'capped-note');
      expect(find.text('Try again'), findsNothing);
      expect(
        find.textContaining('Additional tags were omitted'),
        findsOneWidget,
      );
      await menu(t, 'Copy report');
      await hit(t, find.text('Copy report'));
      expect(copied, contains('Incomplete'));
    },
  );
  testWidgets(
    'Repeated fields explain a conflict and search with no hits is distinct from a missing tag',
    (t) async {
      docs.tags = const [InspectedTag('XMP', 'tiff:Make', 'Another make')];
      await start(
        t,
        count: 2,
        selection: [
          fixture(
            additionalStructure: {'competingMetadata': 'true'},
            additionalMetadata: {'latitude': '0.25', 'longitude': '-1.5'},
          ),
          media[1],
        ],
      );
      await hit(t, find.text('Additional metadata found'));
      expect(find.textContaining('Some copies'), findsOneWidget);
      await snap(t, 'stores');
      await search(t, 'Original Make');
      expect(find.byKey(const Key('copyField-make')), findsNothing);
      await hit(t, valueInRow('Original Make'));
      expect(find.text('Other readings'), findsOneWidget);
      expect(find.text('Another make'), findsOneWidget);
      await snap(t, 'others');
      await hit(t, find.text('Done'));
      await search(t, 'XXXXXXXX');
      expect(find.text('No matching readable fields.'), findsOneWidget);
      await hit(t, find.byKey(const Key('inspect-compare')));
      expect(find.text('No differences match this search.'), findsOneWidget);
      await search(t, '0.25');
      await hit(t, valueInRow('0.25'));
      await snap(t, 'missing');
      expect(find.text('Not found'), findsOneWidget);
      expect(find.byTooltip('Copy B value'), findsNothing);
      await hit(t, find.text('Done'));
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'Duplicate filenames in the inspector can be distinguished after reordering',
    (t) async {
      await start(
        t,
        count: 3,
        selection: [
          fixture(),
          fixture(id: outputId, additionalMetadata: {'make': 'Second'}),
          fixture(id: nextOutputId, additionalMetadata: {'make': 'Third'}),
        ],
      );
      await hit(t, find.text('Change'));
      await snap(t, 'twins');
      await hit(t, find.textContaining('3 · controlled.heic'));
      await hit(t, find.byKey(const Key('inspect-compare')));
      await snap(t, 'twins-after');
      expect(find.text('A · 3 · controlled.heic'), findsOneWidget);
      expect(find.text('B · 2 · controlled.heic'), findsOneWidget);
      await search(t, 'Third');
      await hit(t, valueInRow('Third'));
      expect(find.text('A · 3 · controlled.heic'), findsAtLeast(1));
      await hit(t, find.byTooltip('Copy A value'));
      expect(copied, 'Third');
      await menu(t, 'Export JSON');
      await hit(t, find.text('Save report to Files'));
      final json = jsonEncode(docs.exports.single.$2);
      expect(json, contains('controlled.heic'));
      expect(json, isNot(contains('3 · controlled.heic')));
    },
  );
  testWidgets(
    'Out of range source field keeps the inspector open and allows correction',
    (t) async {
      await start(
        t,
        display: 0,
        scale: 2,
        selection: [
          fixture(additionalMetadata: {'latitude': '92.25', 'longitude': '-1'}),
        ],
      );
      await search(t, '92.25');
      await hit(t, find.byKey(const Key('copyField-latitude')));
      await hit(t, find.byKey(const Key('useTagValues')));
      await snap(t, 'range');
      expect(result, isNull);
      expect(find.textContaining('must be between'), findsOneWidget);
      await hit(t, find.byKey(const Key('copyField-latitude')));
      expect(find.textContaining('must be between'), findsNothing);
      expect(find.byKey(const Key('useTagValues')), findsNothing);
      await search(t, 'Original Make');
      await hit(t, find.byKey(const Key('copyField-make')));
      await hit(t, find.byKey(const Key('useTagValues')));
      expect(result, {'make': 'Original Make'});
      expect(t.takeException(), isNull);
    },
  );

  test('The native exposure bias and focal length aliases refer to editable exposure fields', () {
    const targets = {'exposureCompensation', 'focalLength35mm', 'exposureTime'};
    final data = Inspection(
      fixture(
        additionalMetadata: {
          'exposureBias': '-0.5',
          'focalLength35mm': '24',
          'exposureTime': '0.008',
        },
      ),
      targets,
      const [
        InspectedTag('Exif', 'FocalLenIn35mmFilm', '28'),
        InspectedTag('Exif', 'ExposureBiasValue', '-1/2'),
        InspectedTag('ImageIO tags', 'exif:ExposureTime', '1/125'),
      ],
    );
    expect(data.differs('focalLength35mm'), isTrue);
    expect(data.differs('exposureCompensation'), isFalse);
    expect(data.differs('exposureTime'), isFalse);
    expect(data.copyValues({'exposureCompensation', 'exposureTime'}, targets), {
      'exposureCompensation': -0.5,
      'exposureTime': 0.008,
    });
    expect(
      () => data.copyValues({'focalLength35mm'}, targets),
      throwsFormatException,
    );
  });
  test('An exposure fraction cannot conflict with its own decimal, but an invalid divisor remains separate', () {
    const target = {'exposureTime'};
    Inspection read(String raw) => Inspection(
      fixture(additionalMetadata: {'exposureTime': '0.008'}),
      target,
      [InspectedTag('ImageIO tags', 'exif:ExposureTime', raw)],
    );
    expect(read('1/125').differs('exposureTime'), isFalse);
    expect(read('1/126').differs('exposureTime'), isTrue);
    expect(read('1/0').differs('exposureTime'), isTrue);
  });
  test('Native exposureBias survives readback into the compensation field', () {
    const target = {'exposureCompensation'};
    final file = fixture(additionalMetadata: {'exposureBias': '-0.5'});
    final data = Inspection(file, target);
    expect(data.copyValues(target, target), {'exposureCompensation': -0.5});
  });
  test(
    'A decimal shortened by the native reader represents the same fraction',
    () {
      Inspection read(String raw) => Inspection(
        fixture(additionalMetadata: {'exposureTime': '0.0166666666667'}),
        const {'exposureTime'},
        [InspectedTag('Exif', 'ExposureTime', raw)],
      );
      expect(read('1/60').differs('exposureTime'), isFalse);
      expect(read('0.0166666666664').differs('exposureTime'), isTrue);
      expect(read('1/61').differs('exposureTime'), isTrue);
    },
  );
  group('Geotag inspection', () {
    const coordinates = {'latitude', 'longitude'};
    final signed = fixture(
      additionalMetadata: {
        'latitude': '-0.25',
        'longitude': '-1.5',
        'altitude': '-2.5',
        'imageDirection': '170',
      },
    );
    Inspection read(List<InspectedTag> tags) => Inspection(signed, {
      ...coordinates,
      'altitude',
      'imageDirection',
    }, tags);
    test('ImageIO magnitudes with corresponding references and decimal minute tags agree', () {
      final data = read(const [
        InspectedTag('GPS', 'Latitude', '0.25'),
        InspectedTag('GPS', 'LatitudeRef', 'S'),
        InspectedTag('GPS', 'Longitude', '1.5'),
        InspectedTag('GPS', 'LongitudeRef', 'W'),
        InspectedTag('GPS', 'Altitude', '2.5'),
        InspectedTag('GPS', 'AltitudeRef', '1'),
        InspectedTag('GPS', 'ImgDirection', '170'),
        InspectedTag('GPS', 'ImgDirectionRef', 'T'),
        InspectedTag('ImageIO tags', 'exif:GPSLatitude', '0,15S'),
        InspectedTag('ImageIO tags', 'exif:GPSLongitude', '1,30.0W'),
        InspectedTag('ImageIO tags', 'exif:GPSAltitude', '5/2'),
        InspectedTag('ImageIO tags', 'exif:GPSAltitudeRef', '1'),
      ]);
      for (final k in data.allowed) {
        expect(data.differs(k), isFalse, reason: k);
      }
      expect(data.copyValues(data.allowed, data.allowed), {
        'latitude': -0.25,
        'longitude': -1.5,
        'altitude': -2.5,
        'imageDirection': 170,
      });
    });
    test('A magnetic compass reading is never copied as true north', () {
      for (final ref in ['M', '?', null]) {
        final data = read([
          const InspectedTag('GPS', 'ImgDirection', '170'),
          if (ref != null) InspectedTag('GPS', 'ImgDirectionRef', ref),
        ]);
        expect(
          data.canTransfer('imageDirection', data.allowed),
          isFalse,
          reason: 'ref $ref',
        );
        expect(
          () => data.copyValues({'imageDirection'}, data.allowed),
          throwsFormatException,
        );
        expect(data.canTransfer('latitude', data.allowed), isTrue);
      }
    });
    test('Only explicit agreeing direction references may be transferred', () {
      const heading = InspectedTag('GPS', 'ImgDirection', '170');
      const north = InspectedTag('GPS', 'ImgDirectionRef', 'T');
      final data = read(const [heading, north]);
      expect(data.copyValues({'imageDirection'}, data.allowed), {
        'imageDirection': 170,
      });
      for (final tags in [
        const <InspectedTag>[],
        const [heading, north, InspectedTag('GPS', 'ImgDirectionRef', 'M')],
        const [
          heading,
          north,
          InspectedTag('ImageIO tags', 'exif:GPSImgDirection', '170/1'),
          InspectedTag('ImageIO tags', 'exif:GPSImgDirectionRef', 'M'),
        ],
      ]) {
        final data = read(tags);
        expect(data.canTransfer('imageDirection', data.allowed), isFalse);
      }
    });
    test(
      'Contrary hemisphere, altitude reference and direction stay distinct',
      () {
        final data = read(const [
          InspectedTag('GPS', 'Latitude', '0.25'),
          InspectedTag('GPS', 'LatitudeRef', 'N'),
          InspectedTag('GPS', 'Longitude', '1.5'),
          InspectedTag('GPS', 'LongitudeRef', 'W'),
          InspectedTag('GPS', 'Altitude', '2.5'),
          InspectedTag('GPS', 'AltitudeRef', '0'),
          InspectedTag('GPS', 'ImgDirection', '171'),
        ]);
        expect(data.differs('latitude'), isTrue);
        expect(data.differs('longitude'), isFalse);
        expect(data.differs('altitude'), isTrue);
        expect(data.differs('imageDirection'), isTrue);
        expect(
          () => data.copyValues(coordinates, coordinates),
          throwsFormatException,
        );
      },
    );
    test(
      'Repeated incompatible or malformed GPS is never silently transferable',
      () {
        for (final reading in [
          '2,30W',
          '0,90W',
          '1,30E',
          '1,30S',
          '1,30,0W extra',
          'invalid',
          '+1.5',
        ]) {
          final data = read([
            InspectedTag('ImageIO tags', 'exif:GPSLongitude', reading),
          ]);
          expect(data.differs('longitude'), isTrue, reason: reading);
          expect(
            () => data.copyValues(coordinates, coordinates),
            throwsFormatException,
          );
        }
      },
    );
    test(
      'Inputs with unresolved native GPS must not guess an unsigned hemisphere',
      () {
        final data = Inspection(
          MediaSession(
            id: sourceId,
            displayName: 'controlled.jpg',
            origin: 'Files',
            createdAt: DateTime.utc(2026),
            notes: const [],
            inspection: const MediaInspection(
              kind: MediaKind.jpeg,
              byteCount: 100,
              notes: [],
              structure: {},
              metadata: {'latitude': '0.25', 'longitude': '1.5'},
              location: {
                'state': 'incomplete',
                'summary': 'GPS fields incomplete',
              },
            ),
          ),
          coordinates,
        );
        expect(
          () => data.copyValues(coordinates, coordinates),
          throwsFormatException,
        );
      },
    );
    testWidgets(
      'A conflicting longitude prevents selecting either axis but leaves other fields usable',
      (t) async {
        docs.tags = const [
          InspectedTag('ImageIO tags', 'exif:GPSLongitude', '1,30E'),
        ];
        await start(t, privacy: true, selection: [signed]);
        await search(t, '-0.25');
        await snap(t, 'east-west');
        expect(find.byKey(const Key('copyField-latitude')), findsNothing);
        await search(t, '-1.5');
        expect(find.byKey(const Key('copyField-longitude')), findsNothing);
        expect(find.text('Different values found'), findsOneWidget);
        await search(t, 'Original Make');
        await hit(t, find.byKey(const Key('copyField-make')));
        await hit(t, find.byKey(const Key('useTagValues')));
        expect(result, {'make': 'Original Make'});
      },
    );
  });
  for (final display in [1, 9, 11]) {
    for (final dark in [false, true]) {
      testWidgets(
        'report preview $display dark=$dark shows disclosure before accepting export',
        (t) async {
          await start(
            t,
            display: display,
            dark: dark,
            scale: display == 1 ? 1 : 2.2,
          );
          await menu(t, 'Export JSON');
          await snap(t, 'review-$display-$dark');
          expect(docs.exports, isEmpty);
          expect(t.takeException(), isNull);
          final viewport = t.getRect(find.byType(SingleChildScrollView).last);
          expect(
            viewport.height,
            greaterThanOrEqualTo(110),
            reason: 'Review and privacy disclosure need space.',
          );
          final notice = t.getRect(find.textContaining('filename and any'));
          expect(notice.bottom, lessThanOrEqualTo(viewport.bottom));
          final content = t.getTopLeft(find.byType(SelectableText).last);
          expect(
            viewport.bottom - content.dy,
            greaterThanOrEqualTo(2 * 13.5 * 1.45 * (display == 1 ? 1 : 2.2)),
            reason: 'Show the first JSON property, not only its opening brace.',
          );
          expect(find.text('Cancel').hitTestable(), findsOneWidget);
          expect(
            find.text('Save report to Files').hitTestable(),
            findsOneWidget,
          );
          await hit(t, find.text('Cancel'));
          expect(docs.exports, isEmpty);
          await menu(t, 'Export text');
          await hit(t, find.text('Save report to Files'));
          expect(docs.exports.single.$1, DocumentKind.reportText);
          expect(
            docs.exports.single.$2['lines'],
            contains(contains('Original Make')),
          );
          expect(find.text('Report saved to Files.'), findsOneWidget);
          expect(t.takeException(), isNull);
        },
      );
    }
  }
  testWidgets('JSON, text, cancellation and clipboard have distinct outcomes', (
    t,
  ) async {
    await start(t);
    docs.success = false;
    await menu(t, 'Export JSON');
    await hit(t, find.text('Save report to Files'));
    expect(find.text('Save canceled.'), findsOneWidget);
    expect(docs.exports.single.$1, DocumentKind.reportJSON);
    final text = jsonEncode(docs.exports.single.$2);
    expect(text, contains('Studio'));
    expect(text, isNot(contains(sourceId)));
    await t.pump(const Duration(seconds: 5));
    docs.success = null;
    await menu(t, 'Export text');
    await hit(t, find.text('Save report to Files'));
    expect(find.textContaining('could not be confirmed'), findsOneWidget);
    await t.pump(const Duration(seconds: 5));
    await menu(t, 'Copy report');
    expect(copied, isNull);
    await hit(t, find.text('Copy report'));
    expect(copied, contains('Original Make'));
    expect(copied, isNot(contains(sourceId)));
    expect(docs.exports, hasLength(2));
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'failed scan never enables transfer, retry loads fresh tags and exposes field details',
    (t) async {
      docs.failRead = true;
      await start(t);
      await search(t, 'Original Make');
      final box = find.byKey(const Key('copyField-make'));
      expect(box, findsNothing);
      await snap(t, 'retry');
      docs.failRead = false;
      await hit(t, find.text('Try again'));
      expect(docs.reads, [sourceId, sourceId]);
      expect(box, findsOneWidget);
      await hit(
        t,
        find.descendant(
          of: find.byType(ListTile),
          matching: find.text('Original Make'),
        ),
      );
      await snap(t, 'field');
      await hit(t, find.text('Select for edits'));
      await hit(
        t,
        find.descendant(
          of: find.byType(ListTile),
          matching: find.text('Original Make'),
        ),
      );
      await hit(t, find.text('Deselect from edits'));
      expect(find.byKey(const Key('useTagValues')), findsNothing);
      denyCopy = true;
      await hit(t, find.byTooltip('Copy make'));
      expect(find.text('Could not copy this value.'), findsOneWidget);
      expect(copied, isNull);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets('late tag results stay detached after leaving the screen', (
    t,
  ) async {
    docs.hold = Completer();
    await start(t, settle: false);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    await t.tap(find.byTooltip('Back'));
    await t.pumpAndSettle();
    docs.hold!.completeError(StateError('dropped'));
    await t.pumpAndSettle();
    expect(find.text('Open'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
  testWidgets(
    'GPS from privacy view is transferred as a complete signed pair',
    (t) async {
      await start(t, privacy: true);
      await search(t, '0.25');
      await hit(t, find.byKey(const Key('copyField-latitude')));
      await snap(t, 'pair');
      await hit(t, find.text('Apply 2 fields to edits'));
      expect(result, {'latitude': 0.25, 'longitude': -1.5});
    },
  );
  testWidgets('swap compare clears a pending transfer and exports file A', (
    t,
  ) async {
    await start(t, count: 2, dark: true);
    await search(t, 'Original Make');
    await hit(t, find.byKey(const Key('copyField-make')));
    await hit(t, find.byKey(const Key('inspect-compare')));
    await hit(t, find.byTooltip('Swap files'));
    expect(find.byKey(const Key('useTagValues')), findsNothing);
    await snap(t, 'comparison');
    await hit(t, find.textContaining('Mirrorless'));
    await snap(t, 'difference');
    await hit(t, find.byTooltip('Copy A value'));
    expect(copied, 'Mirrorless');
    await menu(t, 'Export JSON');
    await hit(t, find.text('Save report to Files'));
    final report = jsonEncode(docs.exports.single.$2);
    expect(report, contains('Mirrorless'));
    expect(report, isNot(contains('Original Make')));
    expect(t.takeException(), isNull);
  });
  testWidgets('multi-file picker exchanges sides and caches per import', (
    t,
  ) async {
    await start(t, count: 3);
    await hit(t, find.byKey(const Key('inspect-compare')));
    await hit(t, find.text('B · controlled.jpeg'));
    expect(find.text('controlled.heic'), findsNothing);
    await hit(t, find.text('controlled.png'));
    await hit(t, find.text('A · controlled.heic'));
    await hit(t, find.text('controlled.png'));
    expect(find.text('A · controlled.png'), findsOneWidget);
    expect(find.text('B · controlled.heic'), findsOneWidget);
    await hit(t, find.byKey(const Key('inspect-privacy')));
    await hit(t, find.text('Change'));
    await hit(t, find.text('controlled.jpeg'));
    await hit(t, find.byKey(const Key('inspect-summary')));
    expect(docs.reads, [sourceId, outputId, nextOutputId]);
    expect(find.text('controlled.jpeg'), findsAtLeast(1));
    expect(t.takeException(), isNull);
  });
  test(
    'a coordinate counterpart must be writable, present and unambiguous',
    () {
      final data = Inspection(media.first, allowed, const []);
      expect(
        () => data.copyValues({'latitude', 'longitude'}, {'longitude'}),
        throwsFormatException,
      );
    },
  );
}
