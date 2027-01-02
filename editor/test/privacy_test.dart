// Dart · privacy_test.dart · Flutter · remove intentions survive review
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_form.dart';
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/workspace/generation.dart';
import 'package:metadata_editor/workspace/removal.dart';
import 'package:metadata_editor/workspace/inspector_screen.dart';

import 'fake_media_bridge.dart';

class _Recording extends FakeMediaBridge {
  MetadataPatch? written;

  @override
  Future<MediaSession> processMetadata(String id, MetadataPatch patch) {
    written = patch;
    return super.processMetadata(id, patch);
  }
}

void main() {
  for (final ambiguous in [false, true]) {
    testWidgets(
      'Privacy review opens a read-only original with a timed track and competing stores=$ambiguous',
      (t) async {
        final sources = [
          fixture(
            kind: MediaKind.mov,
            additionalStructure: {
              'trackTypes': 'vide, soun, mdta',
              if (ambiguous) 'competingMetadata': 'true',
            },
          ),
        ];
        final caps = await FakeMediaBridge().capabilities();
        final inventory = RemovalInventory(sources, caps);
        expect(inventory.timed, 1);
        expect(inventory.select(linkedLocationFields), isEmpty);
        expect(inventory.allowed.isEmpty, ambiguous);
        await t.pumpWidget(
          MaterialApp(
            theme: AppTheme.darkTheme(),
            home: RemovalScreen(
              sources: sources,
              capabilities: caps,
              current: const {},
            ),
          ),
        );
        await t.pumpAndSettle();
        expect(find.textContaining('A timed track may'), findsOneWidget);
        expect(
          find.textContaining('Multiple metadata stores'),
          ambiguous ? findsOneWidget : findsNothing,
        );
        expect(
          t.widget<ListTile>(find.byKey(const Key('allRemovable'))).enabled,
          !ambiguous,
        );
        await t.tap(find.byKey(const Key('checkOriginalTags')));
        await t.pumpAndSettle();
        final page = t.widget<InspectorScreen>(find.byType(InspectorScreen));
        expect(page.startPrivacy, isTrue);
        expect(page.canApply, isFalse);
        expect(page.allowed, isEmpty);
        expect(page.sources.single.session, same(sources.single));
        await t.pageBack();
        await t.pumpAndSettle();
        expect(find.byType(RemovalScreen), findsOneWidget);
        expect(t.takeException(), isNull);
      },
    );
  }
  test('categories cover all declared fields without adding unknown or presentation tags', () async {
    final caps = await FakeMediaBridge().capabilities();
    final inventory = RemovalInventory([
      fixture(),
      fixture(kind: MediaKind.mov),
    ], caps);
    expect(inventory.allowed, metadataFields.map((e) => e.key).toSet());
    expect(
      inventory.groups['Camera and software'],
      containsAll(['make', 'model', 'lensMake', 'lensModel', 'software']),
    );
    expect(inventory.allowed.contains('orientation'), isFalse);
    expect(inventory.found['make'], 2);
    expect(inventory.select(['longitude']), linkedLocationFields);
    expect(inventory.select(['createDate']), {'createDate', 'movieCreateDate'});
    expect(inventory.select(['unknown']), isEmpty);
  });
  test(
    'duplicate stores, unsupported fields and timed GPS are excluded up front',
    () async {
      final caps = await FakeMediaBridge().capabilities();
      final conflict = RemovalInventory([
        fixture(),
        fixture(additionalStructure: const {'competingMetadata': 'true'}),
      ], caps);
      expect(conflict.allowed, isEmpty);
      final timed = RemovalInventory([
        fixture(
          kind: MediaKind.mov,
          additionalStructure: const {'trackTypes': 'vide,soun,meta'},
        ),
      ], caps);
      expect(timed.select(linkedLocationFields), isEmpty);
      expect(timed.select(['software']), {'software'});
      final partial = RemovalInventory(
        [fixture()],
        const MediaCapabilities([], [
          'longitude',
          'latitude',
          'unrecognized',
          'software',
        ], ''),
      );
      expect(partial.allowed, {'longitude', 'latitude', 'software'});
    },
  );

  Future<void> tap(WidgetTester t, String key) async {
    final x = find.byKey(Key(key));
    if (x.evaluate().isEmpty) {
      await t.scrollUntilVisible(
        x,
        100,
        scrollable: find.byType(Scrollable).first,
      );
    }
    await t.ensureVisible(x);
    await t.pumpAndSettle();
    await t.tap(x);
    await t.pumpAndSettle();
  }

  testWidgets(
    'privacy-only review clears generated fields, sends removals and leaves input intact',
    (t) async {
      await t.runAsync(loadCameraProfiles);
      final item = fixture(
        additionalMetadata: const {'altitude': '321', 'imageDirection': '12'},
      );
      final bridge = _Recording()..sessions = [item];
      final c = EditorController(bridge);
      addTearDown(c.dispose);
      await c.initialize();
      c.select(item);
      await t.pumpWidget(
        MaterialApp(
          theme: AppTheme.darkTheme(),
          home: Scaffold(
            body: MetadataForm(
              controller: c,
              session: item,
              fillAvailableSpace: true,
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      await tap(t, 'manualEditing');
      await tap(t, 'privacyScrubFromManual');
      await tap(t, 'category-Location');
      await tap(t, 'removalOnly');
      await tap(t, 'applyPrivacyScrub');
      expect(find.text('Remove metadata'), findsOneWidget);
      await tap(t, 'processCopy');
      expect(bridge.written, isNull);
      await tap(t, 'primaryreviewAction');
      expect(bridge.written!.values, isEmpty);
      expect(bridge.written!.removals.toSet(), linkedLocationFields);
      expect(item.inspection.metadata['altitude'], '321');
      expect(t.takeException(), isNull);
    },
  );
  testWidgets(
    'removals can be deselected and an unavailable group cannot be forced',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(320, 568);
      t.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(t.view.resetDevicePixelRatio);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      final caps = await FakeMediaBridge().capabilities();
      RemovalPlan? plan;
      await t.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme(),
          home: Builder(
            builder: (ctx) => Scaffold(
              body: TextButton(
                key: const Key('open'),
                onPressed: () async {
                  plan = await Navigator.push<RemovalPlan>(
                    ctx,
                    MaterialPageRoute(
                      builder: (_) => RemovalScreen(
                        capabilities: caps,
                        sources: [
                          fixture(
                            kind: MediaKind.mp4,
                            additionalStructure: const {
                              'trackTypes': 'vide,meta',
                            },
                          ),
                        ],
                        current: const {'artist'},
                      ),
                    ),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tap(t, 'open');
      await tap(t, 'allRemovable');
      await tap(t, 'allRemovable');
      await tap(t, 'category-Camera and software');
      await tap(t, 'applyPrivacyScrub');
      expect(plan!.fields, containsAll(['make', 'model', 'lensModel']));
      expect(plan!.fields.intersection(linkedLocationFields), isEmpty);
      expect(plan!.fields, isNot(contains('artist')));
      expect(t.takeException(), isNull);
    },
  );
}
