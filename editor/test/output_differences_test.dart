// Dart · output_differences_test.dart · Flutter · comparison receipts and reduced-width layouts
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_form.dart';
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/workspace/review.dart';

import 'fake_media_bridge.dart';
import 'qa/matrix.dart' show configure, displays, frame, press;
import 'qa/visual_windows.dart' show prepareEditorAssets;
import 'workspace_recovery_test.dart' show open;

MediaSession edited({
  required Map<String, String> before,
  required Map<String, String> after,
  required MetadataPatch plan,
  Map<String, Object?>? location,
  Map<String, Object?>? newLocation,
  Map<String, String> details = const {},
  bool limited = false,
  MediaKind kind = MediaKind.png,
}) {
  final input = fixture(kind: kind, status: IntegrityStatus.verified);
  MediaInspection scan(
    Map<String, String> values,
    Map<String, Object?>? place,
  ) => MediaInspection(
    kind: kind,
    byteCount: 4096,
    metadata: values,
    structure: const {},
    notes: const [],
    location: place,
  );
  return MediaSession(
    id: input.id,
    displayName: input.displayName,
    origin: input.origin,
    createdAt: input.createdAt,
    inspection: scan(before, location),
    notes: const [],
    details: details,
    processing: Processing(
      id: outputId,
      createdAt: input.createdAt,
      patch: input.processing!.patch,
      outputDisplayName: input.processing!.outputDisplayName,
      metadataPatch: plan,
      inspection: scan(after, newLocation),
      integrity: limited
          ? const IntegrityReport(
              IntegrityStatus.incomplete,
              [
                IntegrityCheck(
                  'Readback',
                  'notChecked',
                  'Location was unavailable.',
                ),
              ],
              ['Limited location information.'],
            )
          : input.processing!.integrity,
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  final layer = GlobalKey();
  Future<void> show(WidgetTester t, MediaSession media, int display) async {
    configure(
      t,
      displays[display],
      dark: display != 0,
      scale: display == 0 ? 2 : 1,
      reduce: false,
      bold: display == 0,
      index: display,
    );
    final bridge = FakeMediaBridge()..sessions = [media];
    final c = await open(bridge);
    c.select(c.sessions.single);
    await t.pumpWidget(
      RepaintBoundary(
        key: layer,
        child: MaterialApp(
          theme: display == 0 ? AppTheme.lightTheme() : AppTheme.darkTheme(),
          debugShowCheckedModeBanner: false,
          home: Scaffold(
            body: SafeArea(
              child: MetadataForm(
                controller: c,
                session: c.sessions.single,
                fillAvailableSpace: true,
              ),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.byKey(const Key('metadataDiffTile')), findsOneWidget);
  }

  Future<void> snapshot(WidgetTester t, String name) async {
    final target = find.byKey(const Key('metadataDiffTile'));
    await Scrollable.ensureVisible(t.element(target), alignment: .05);
    await t.pumpAndSettle();
    if (Platform.isWindows &&
        Platform.environment.containsKey('EDITOR_QA_OUTPUT')) {
      await frame(t, layer, name, folder: 'reported');
    }
  }

  for (final display in [5, 0]) {
    testWidgets(
      'metadata receipt counts observed tags only at display $display',
      (t) async {
        final media = edited(
          before: {
            'make': 'Example',
            'lens': 'One',
            'lensModel': 'One',
            'iso': '125',
            'fNumber': '1.8',
            'artist': 'K',
            'exposureCompensation': '0.5',
          },
          after: {
            'make': 'Example',
            'lens': 'Two',
            'lensModel': 'Two',
            'iso': '125.0',
            'fNumber': '1.80',
            'title': 'Sunrise',
          },
          plan: MetadataPatch(
            values: {'lensModel': 'Two', 'title': 'Sunrise', 'iso': 125},
            removals: {
              'hostComputer',
              'exposureCompensation',
              'artist',
              'offsetTimeDigitized',
            },
          ),
        );
        await show(t, media, display);
        await snapshot(t, 'counts-$display');
        await press(t, 'metadataDiffTile');
        await snapshot(t, 'detail-$display');
        expect(t.takeException(), isNull);
        expect(
          find.text('2 changed · 2 removed · 3 unchanged'),
          findsOneWidget,
        );
        expect(find.text('Lens'), findsOneWidget);
        expect(find.text('Title'), findsOneWidget);
        expect(find.text('Host computer'), findsNothing);
        expect(find.text('Exposure compensation'), findsOneWidget);
        expect(find.textContaining('One  →  Two'), findsOneWidget);
        expect(find.textContaining('Artist'), findsOneWidget);
        expect(find.textContaining('Digitized time zone'), findsNothing);
        await press(t, 'compare-$outputId');
        expect(find.text('Compare copies'), findsOneWidget);
        await t.scrollUntilVisible(
          find.text('Lens'),
          120,
          scrollable: find.byType(Scrollable).first,
        );
        await t.pumpAndSettle();
        if (Platform.isWindows &&
            Platform.environment.containsKey('EDITOR_QA_OUTPUT')) {
          await frame(t, layer, 'compare-$display', folder: 'reported');
        }
        expect(find.text('Lens'), findsOneWidget);
        expect(find.text('Host computer'), findsNothing);
        expect(find.textContaining('One  →  Two'), findsOneWidget);
        expect(t.takeException(), isNull);
      },
    );
  }
  testWidgets(
    'readback cannot say a removal succeeded when data remains or was never present',
    (t) async {
      final media = edited(
        before: {'make': 'Same', 'artist': 'Kept'},
        after: {'make': 'Same', 'artist': 'Kept'},
        plan: MetadataPatch(removals: {'artist', 'software'}),
      );
      await show(t, media, 5);
      await snapshot(t, 'still-there');
      await press(t, 'metadataDiffTile');
      await snapshot(t, 'still-there-open');
      expect(find.textContaining('0 removed'), findsOneWidget);
      expect(find.textContaining('Still present'), findsOneWidget);
      expect(find.text('Software'), findsNothing);
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'incomplete location evidence never becomes confirmed GPS removal',
    (t) async {
      final media = edited(
        before: {},
        after: {},
        plan: MetadataPatch(removals: {'latitude', 'longitude'}),
        location: {'state': 'present', 'latitude': 4.0, 'longitude': 7.0},
        newLocation: {'state': 'incomplete'},
        limited: true,
      );
      await show(t, media, 5);
      await snapshot(t, 'gps-unknown');
      await press(t, 'metadataDiffTile');
      await snapshot(t, 'gps-unknown-open');
      expect(find.textContaining('0 removed'), findsOneWidget);
      expect(find.textContaining('Removal not confirmed'), findsNWidgets(2));
      await press(t, 'compare-$outputId');
      await t.scrollUntilVisible(
        find.text('Latitude'),
        120,
        scrollable: find.byType(Scrollable).first,
      );
      await t.pumpAndSettle();
      expect(find.textContaining('Removal not confirmed'), findsWidgets);
      expect(find.textContaining('→  Removed'), findsNothing);
      expect(t.takeException(), isNull);
    },
  );
  test('only comparable values support a removal and import details never inflate counts', () {
    final media = edited(
      before: {
        'com.apple.quicktime.make': 'Apple',
        'com.apple.quicktime.model': 'Original',
        'lens': 'Wide',
        'description': 'Previous',
      },
      after: {'make': 'Apple', 'model': 'Updated'},
      details: {'author': 'Only imported'},
      plan: MetadataPatch(
        values: {'model': 'Updated', 'title': 'New'},
        removals: {'description', 'author'},
      ),
      kind: MediaKind.mov,
    );
    final rows = reportedChanges(media, media.processing!);
    expect(
      {for (final row in rows) row.key: row.kind},
      {
        'make': ChangeKind.retained,
        'model': ChangeKind.changed,
        'description': ChangeKind.removed,
        'lensModel': ChangeKind.unreported,
        'title': ChangeKind.writeUnconfirmed,
      },
    );
    expect(
      rows.singleWhere((e) => e.key == 'description').description,
      'Removed',
    );
    expect(
      rows.singleWhere((e) => e.key == 'lensModel').description,
      'Not reported in copy',
    );
    expect(rows.where((e) => e.needsReview), hasLength(2));
    final limited = edited(
      before: {'artist': 'A'},
      after: {},
      plan: MetadataPatch(removals: {'artist'}),
      limited: true,
    );
    expect(
      reportedChanges(limited, limited.processing!).single.kind,
      ChangeKind.removalUnconfirmed,
    );
    final blank = edited(before: {}, after: {}, plan: MetadataPatch());
    expect(reportedChanges(blank, blank.processing!), isEmpty);
  });

  test(
    'GPS removal respects all readback states without printing old coordinates',
    () {
      for (final state in [null, 'incomplete', 'present', 'notFound']) {
        final media = edited(
          before: {},
          after: {},
          location: {'state': 'present', 'latitude': 4.231, 'longitude': 7.076},
          newLocation: state == null
              ? null
              : {
                  'state': state,
                  if (state == 'present') ...{
                    'latitude': 4.231,
                    'longitude': 7.076,
                  },
                },
          plan: MetadataPatch(removals: {'latitude', 'longitude'}),
        );
        final rows = reportedChanges(media, media.processing!);
        expect(rows, hasLength(2));
        for (final row in rows) {
          expect(row.kind, switch (state) {
            'present' => ChangeKind.stillPresent,
            'notFound' => ChangeKind.removed,
            _ => ChangeKind.removalUnconfirmed,
          });
          expect(row.description, isNot(contains(row.before!)));
        }
      }
    },
  );

  test('readback omits absent removals and collapses equivalent aliases', () {
    for (final k in MediaKind.values) {
      final media = edited(
        before: {'lens': 'Wide', 'iso': '320'},
        after: {'lensModel': 'Wide', 'iso': '320.0'},
        plan: MetadataPatch(removals: {'artist', 'software'}),
        kind: k,
      );
      final rows = changesFor(media, media.processing!.metadataPatch!, {
        'artist',
        'software',
        'lensModel',
        'iso',
      }, result: media.processing!.inspection);
      expect(rows.map((e) => e.key), unorderedEquals(['lensModel', 'iso']));
      expect(rows.every((e) => e.kind == ChangeKind.retained), isTrue);
    }
  });
}
