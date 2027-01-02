// Dart · detail_checks_test.dart · Flutter · embedded editor evidence and privacy
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_form.dart';

import 'qa/filename_layout.dart' show checkExtension;
import 'qa/matrix.dart' show configure, displays, frame;
import 'qa/visual_windows.dart' show prepareEditorAssets;
import 'workspace_recovery_test.dart' as lab;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  final cases =
      <(String, MediaKind, String?, Map<String, String>, String, double)>[
        ('still', MediaKind.jpeg, 'present', {}, 'GPS found', 1),
        (
          'clip',
          MediaKind.mp4,
          'present',
          {'com.apple.quicktime.location.ISO6709': '+01.0+002.0/'},
          'GPS found',
          2,
        ),
        ('scraps', MediaKind.heic, 'incomplete', {}, 'Location tags', 1),
        (
          'legacy',
          MediaKind.mov,
          null,
          {'latitude': '0', 'longitude': '0'},
          'GPS found',
          1,
        ),
        (
          'partial',
          MediaKind.png,
          'notFound',
          {'latitude': '3'},
          'Location tags',
          1,
        ),
        ('none', MediaKind.png, 'notFound', {}, 'No GPS found', 2),
        ('unknown', MediaKind.heic, null, {}, 'GPS unknown', 3),
        (
          'fields',
          MediaKind.heic,
          'notFound',
          {'GPSAltitude': '1'},
          'Location tags',
          1,
        ),
      ];
  for (final (name, kind, state, extra, label, scale) in cases) {
    testWidgets('source summary reports $name evidence at $scale', (t) async {
      configure(
        t,
        displays[scale > 1 ? 0 : 1],
        dark: true,
        scale: scale,
        reduce: false,
        bold: scale > 1,
        index: 1,
      );
      final original = lab.source(1, null, kind);
      final b = lab.DurableLab(1, kind: kind)
        ..sessions = [
          MediaSession(
            id: original.id,
            displayName: original.displayName,
            origin: original.origin,
            createdAt: original.createdAt,
            notes: const [],
            sourceDigest: original.sourceDigest,
            inspection: MediaInspection(
              kind: kind,
              byteCount: 3500,
              notes: const [],
              structure: kind.isImage
                  ? const {'width': '1125', 'height': '2436'}
                  : const {},
              metadata: {
                'make': 'Example',
                'model': 'Model 123 Camera Mark IV',
                'lensModel': 'Digital Zoom Lens 25–50 mm',
                'iso': '200',
                'fNumber': '1.8',
                'exposureTime': '1/50',
                'focalLength35mm': '27',
                ...extra,
              },
              location: state == null
                  ? null
                  : {
                      'state': state,
                      if (state == 'present') ...{
                        'latitude': 1.0,
                        'longitude': 2.0,
                      },
                    },
            ),
          ),
        ];
      final c = await lab.open(b);
      c.select(c.sessions.first);
      final root = GlobalKey();
      await t.pumpWidget(
        RepaintBoundary(
          key: root,
          child: MaterialApp(
            theme: AppTheme.darkTheme(),
            debugShowCheckedModeBanner: false,
            home: Scaffold(
              body: SafeArea(
                child: SingleChildScrollView(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: MetadataForm(controller: c, session: c.selected!),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      final hud = find.byKey(const Key('mediaInspectorHUD'));
      expect(hud, findsOneWidget);
      if (Platform.isWindows &&
          Platform.environment.containsKey('EDITOR_QA_OUTPUT')) {
        await frame(t, root, 'source-$name', folder: 'observed');
      }
      expect(t.takeException(), isNull);
      checkExtension(t, original.displayName);
      expect(
        find.descendant(of: hud, matching: find.text(label)),
        findsOneWidget,
      );
      if (kind.isImage) {
        expect(
          find.descendant(of: hud, matching: find.text('1125×2436')),
          findsOneWidget,
        );
      }
      expect(
        t.getSize(find.byKey(const Key('quickPrivacyScrubButton'))).height,
        greaterThanOrEqualTo(44),
      );
      for (final paragraph in t.renderObjectList<RenderParagraph>(
        find.descendant(of: hud, matching: find.byType(RichText)),
      )) {
        expect(
          paragraph.didExceedMaxLines,
          isFalse,
          reason: 'Clipped header or privacy status',
        );
      }
    });
  }
}
