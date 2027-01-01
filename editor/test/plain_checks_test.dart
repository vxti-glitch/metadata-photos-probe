// Dart · plain_checks_test.dart · Flutter · readable consent with full evidence retained
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_theme.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_form.dart';
import 'package:metadata_editor/workspace/save_screen.dart';

import 'delivery_test.dart' show DeliveryLab;
import 'fake_media_bridge.dart';
import 'qa/matrix.dart' show configure, displays, frame;
import 'qa/visual_windows.dart' show prepareEditorAssets;

const formats = [
  (
    MediaKind.jpeg,
    'Opaque EXIF maker notes and XMP fields not exposed by ImageIO are not fully qualified; this result cannot certify arbitrary originals.',
    'Some camera and editing tags can’t be checked. Compare the details with the original.',
  ),
  (
    MediaKind.png,
    'Opaque PNG eXIf/TIFF tags, maker notes and SubIFD graphs are not fully qualified; this result cannot certify arbitrary originals.',
    'Some embedded photo details can’t be checked. Compare them with the original.',
  ),
  (
    MediaKind.heic,
    'HEIC iloc/iinf/iref/iprp item graph, primary item, transformations, tiles, auxiliary images, depth and HDR gain maps require an independent full HEIF verifier.',
    'Check the image, depth effects and HDR against the original. These may differ.',
  ),
  (
    MediaKind.mov,
    'Track signatures do not prove preservation of all opaque container atoms, edit-list semantics, Dolby Vision/HDR side data, metadata namespaces or AVFoundation-invisible tracks.',
    'Some tracks and tags can’t be checked. Compare playback, edits and HDR with the original.',
  ),
];
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  const extra = 'Specific location field unavailable for this file.';
  for (final (route, idx) in [(true, 3), (false, 1), (true, 0), (false, 10)]) {
    for (final (kind, native, summary) in formats) {
      final name = '${route ? 'result' : 'save'}-${kind.name}-$idx';
      testWidgets(
        'Abbreviate a known caveat only with full detail available · $name',
        (t) async {
          configure(
            t,
            displays[idx],
            dark: idx == 1 || idx == 0,
            scale: idx == 0 ? 1.6 : 1,
            reduce: idx == 0,
            bold: idx == 0,
            index: idx,
          );
          final source = fixture(
            kind: kind,
            status: IntegrityStatus.incomplete,
            outputDisplayName: 'Example.${kind.name}',
            limitations: [native, if (idx == 0 || idx == 10) extra],
          );
          final api = DeliveryLab()..sessions = [source];
          final c = EditorController(api);
          addTearDown(c.dispose);
          await c.initialize();
          c.select(source);
          final key = GlobalKey();
          await t.pumpWidget(
            RepaintBoundary(
              key: key,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: idx == 1 || idx == 0
                    ? AppTheme.darkTheme()
                    : AppTheme.lightTheme(),
                home: route
                    ? Scaffold(
                        body: SafeArea(
                          child: ListenableBuilder(
                            listenable: c,
                            builder: (context, _) => MetadataForm(
                              controller: c,
                              session: source,
                              fillAvailableSpace: true,
                            ),
                          ),
                        ),
                      )
                    : SaveScreen(controller: c, copies: [source]),
              ),
            ),
          );
          await t.pumpAndSettle();
          final choice = find.byKey(
            Key(route ? 'acknowledge' : 'acceptOutput_$outputId'),
          );
          Future<void> align(Finder f) async {
            await Scrollable.ensureVisible(t.element(f), alignment: .5);
            await t.pumpAndSettle();
          }

          Future<void> snap(String suffix) async {
            if (Platform.isWindows &&
                Platform.environment.containsKey('EDITOR_QA_OUTPUT')) {
              await frame(t, key, name + suffix, folder: 'checks');
            }
          }

          await align(choice);
          await snap('');
          expect(t.takeException(), isNull);
          expect(t.widget<CheckboxListTile>(choice).value, isFalse);
          expect(c.canExport, isFalse);
          expect(find.text(summary), findsOneWidget);
          expect(find.textContaining(native), findsNothing);
          if (idx == 0 || idx == 10) {
            expect(find.textContaining(extra), findsOneWidget);
          }
          final more = find.byKey(
            Key(
              route
                  ? 'batchIntegrityDetails-$outputId'
                  : 'technicalLimitations_$outputId',
            ),
          );
          await align(more);
          await t.tap(
            find.descendant(of: more, matching: find.byType(ListTile)).first,
          );
          await t.pumpAndSettle();
          final raw = find.textContaining(native);
          expect(raw, findsOneWidget);
          await align(raw);
          await snap('-details');
          expect(t.widget<CheckboxListTile>(choice).value, isFalse);
          expect(api.requested, isEmpty);
          expect(t.takeException(), isNull);
        },
      );
    }
  }
}
