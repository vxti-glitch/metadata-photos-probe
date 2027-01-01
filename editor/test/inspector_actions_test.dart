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
  Completer<List<InspectedTag>>? hold;
  @override
  Future<List<InspectedTag>> inspectTags(String id) async {
    reads.add(id);
    if (failRead) throw StateError('unavailable');
    if (hold != null) return hold!.future;
    return const [InspectedTag('XMP', 'Artist', 'Studio')];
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
                          sources: media.take(count).toList(),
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

  Future<void> search(WidgetTester t, String term) async {
    await t.enterText(find.byType(EditableText).first, term);
    await t.pumpAndSettle();
  }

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
