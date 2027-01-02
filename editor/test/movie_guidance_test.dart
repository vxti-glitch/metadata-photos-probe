// Dart · movie_guidance_test.dart · Flutter · location corrections and latest-job diagnostics
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/editor_app.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_bridge.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/settings_screen.dart';

import 'qa/matrix.dart' show configure, displays, frame, press;
import 'qa/visual_windows.dart' show prepareEditorAssets;
import 'workspace_recovery_test.dart' show DurableLab, open;

const pin =
    "This video's location cannot be changed safely with only a map pin. In Manual editing, set Altitude along with the map location, or select Remove for latitude, longitude, and altitude together.";
const erase =
    'This video has ISO location data. To remove its location, select Remove for latitude, longitude, and altitude together.';
const point =
    'To set altitude on this video, set a map pin or enter both latitude and longitude.';
const extra =
    'This video has extra metadata that prevents a location change. Leave Location unchanged or choose another video.';
const timed =
    'This video has a timed metadata track, so its location cannot be changed safely. Leave Location unchanged or choose another video.';
final edit = MetadataPatch(values: {'latitude': 15.5, 'longitude': -117.125});

class _Rejected extends DurableLab {
  _Rejected(this.reason, {this.code = 'unsupported'})
    : super(1, kind: MediaKind.mp4);
  String reason;
  final String code;
  bool failReload = false;

  @override
  Future<List<MediaSession>> listSessions() {
    if (failReload) throw const FormatException('Read failed.');
    return super.listSessions();
  }

  @override
  Future<MediaSession> executePlan({
    required String sessionId,
    required String planId,
    required int attempt,
    required MetadataPatch patch,
    required String expectedName,
    required String sourceDigest,
    required bool automaticSave,
  }) async {
    calls.add(sessionId);
    throw PlatformException(
      code: code,
      message: reason,
      details: {
        'failedChecks': ['video_track_count', 'private-asset.mov'],
      },
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);

  for (final value in ['provided', 'removed']) {
    test('An incomplete coordinate pair says both axes must be $value', () {
      final incomplete = value == 'provided'
          ? MetadataPatch(values: {'longitude': 0})
          : MetadataPatch(removals: ['latitude']);
      final issue = incomplete.validate()!;
      expect(simplifyUserError(issue), contains('$value together'));
    });
  }

  for (final batch in [true, false]) {
    test(
      'Local validation replaces the previous blocked copy message with batch = $batch',
      () async {
        final b = _Rejected(pin);
        final c = await open(b);
        c.select(c.sessions.single);
        c.recordError(
          'Prior verification failed.',
          code: 'ERR_MEDIA_INTEGRITY',
        );
        final invalid = MetadataPatch(values: {'latitude': 2.5});
        if (batch) {
          await c.processBatch({c.sessions.single.id: invalid});
        } else {
          await c.processMetadata(invalid);
        }
        expect(c.error, contains('provided together'));
        expect(c.lastErrorCode, 'ERR_GPS_BOUNDS');
        expect(c.lastErrorMessage, c.error);
        expect(c.recentFailures, ['ERR_GPS_BOUNDS', 'ERR_MEDIA_INTEGRITY']);
        expect(b.calls, isEmpty);
        expect(c.queue, isEmpty);
        expect(c.canExport, isFalse);
      },
    );
  }

  test(
    'After a failed job, failure to refresh history takes precedence',
    () async {
      final b = _Rejected(pin);
      final c = await open(b);
      c.select(c.sessions.single);
      b.failReload = true;
      await c.processMetadata(edit);
      expect(c.ready, isFalse);
      expect(c.error, contains('history'));
      expect(c.lastErrorCode, 'ERR_WORKSPACE_READ');
      expect(c.recentFailures, ['ERR_WORKSPACE_READ', 'ERR_UNSUPPORTED_MEDIA']);
      expect(c.canExport, isFalse);
    },
  );

  test('Dart rejects whole-field trailing date and offset separators while permitting multiline notes', () {
    for (final entry in {
      'offsetTime': '+14:00',
      'offsetTimeDigitized': '-03:30',
      'offsetTimeOriginal': '+00:00',
      'movieModifyDate': '2024-02-29T00:00:00.100Z',
      'dateTimeOriginal': '2024:02:29 00:01:02',
      'createDate': '2024-02-29T00:00:00-04:00',
    }.entries) {
      MetadataPatch patch(String tail) =>
          MetadataPatch(values: {entry.key: entry.value + tail});
      expect(patch('').validate(), isNull, reason: entry.key);
      for (final tail in [
        '\r',
        '\n',
        '\r\n',
        '\u2028',
        '\u2029',
        ' ',
        '\t',
        'Z',
      ]) {
        expect(
          patch(tail).validate(),
          isNotNull,
          reason: '${entry.key} accepted ${tail.codeUnits}',
        );
      }
    }
    expect(
      MetadataPatch(values: {'description': 'First\nSecond\n'}).validate(),
      isNull,
    );
  });

  test('Heading advice agrees with the fractional compass limit', () {
    final issue = MetadataPatch(values: {'imageDirection': 360}).validate()!;
    expect(simplifyUserError(issue), contains('less than 360'));
    expect(
      MetadataPatch(values: {'imageDirection': 359.999999}).validate(),
      isNull,
    );
  });

  test('Movie location guidance is distinct from invalid coordinates', () {
    expect(
      movieLocationHelp(extra)?.step,
      contains('Leave Location unchanged'),
    );
    expect(movieLocationHelp('$extra private.mov'), isNull);
    for (final message in [pin, erase, timed, extra, point]) {
      expect(simplifyUserError(message), isNot(contains('range')));
      expect(simplifyUserError(message).length, lessThan(46));
    }
    expect(
      simplifyUserError('Latitude out of range.'),
      contains('between -90 and 90'),
    );
    expect(simplifyUserError('Altitude out of range.'), contains('100,000'));
    expect(
      simplifyUserError('$pin private-asset.mov'),
      isNot(contains('private-asset')),
    );
  });

  test(
    'Durable job failure replaces an old issue once, including after restart',
    () async {
      final bridge = _Rejected(pin);
      final controller = await open(bridge);
      controller.recordError('Previous failure.', code: 'ERR_STORAGE_FULL');
      controller.select(controller.sessions.single);
      await controller.processMetadata(edit);
      expect(bridge.calls, hasLength(1));
      expect(controller.error, pin);
      expect(controller.canExport, isFalse);
      expect(controller.lastErrorCode, 'ERR_UNSUPPORTED_MEDIA');
      expect(controller.lastErrorMessage, pin);
      expect(controller.recentFailures, [
        'ERR_UNSUPPORTED_MEDIA',
        'ERR_STORAGE_FULL',
      ]);
      final reloaded = await open(bridge);
      expect(reloaded.lastErrorMessage, pin);
      expect(reloaded.lastErrorCode, 'ERR_UNSUPPORTED_MEDIA');
      expect(reloaded.recentFailures, controller.recentFailures);
    },
  );

  test('Failed verification retains only the closed check names in recent diagnostics', () async {
    final bridge = _Rejected('private-asset.mov', code: 'integrity');
    final c = await open(bridge);
    c.select(c.sessions.single);
    await c.processMetadata(edit);
    expect(c.lastErrorCode, 'ERR_MEDIA_INTEGRITY');
    expect(safeIntegrityCheckLabels(c.lastErrorMessage), ['Video track count']);
    expect(c.lastErrorMessage, isNot(contains('private')));
    expect(c.recentFailures, hasLength(1));
  });

  for (final (size, scale, text) in [
    (3, 1.0, pin),
    (0, 2.0, erase),
    (11, 1.0, timed),
    (1, 1.6, point),
  ]) {
    testWidgets('Movie guidance is available from Details at $size', (t) async {
      configure(
        t,
        displays[size],
        dark: size != 0,
        scale: scale,
        reduce: true,
        bold: scale > 1,
        index: 0,
      );
      final root = GlobalKey();
      Future<void> capture(String name) async {
        if (Platform.isWindows &&
            Platform.environment.containsKey('EDITOR_QA_OUTPUT')) {
          await frame(t, root, '$name-$size', folder: 'advice');
        }
      }

      final b = _Rejected(text);
      final c = EditorController(b);
      addTearDown(c.dispose);
      await t.pumpWidget(
        RepaintBoundary(
          key: root,
          child: MetadataEditorApp(controller: c),
        ),
      );
      await t.pumpAndSettle();
      c.select(c.sessions.single);
      await t.pumpAndSettle();
      await c.processMetadata(edit);
      await t.pumpAndSettle();
      expect(b.calls, hasLength(1));
      expect(find.byKey(const Key('diagnosticErrorBanner')), findsOneWidget);
      await capture('alert');
      await press(t, 'viewSolutionButton');
      await capture('details');
      expect(find.textContaining('out of range.'), findsNothing);
      final latest = find.byKey(const Key('latestIssueCard'));
      final guidance = find.descendant(
        of: latest,
        matching: find.textContaining(
          text == timed
              ? 'Leave Location'
              : text == point
              ? 'map pin'
              : 'altitude together',
        ),
      );
      expect(guidance, findsOneWidget);
      await Scrollable.ensureVisible(t.element(guidance), alignment: 0);
      await t.pumpAndSettle();
      await capture('direction');
      expect(find.textContaining('ERR_UNSUPPORTED_MEDIA'), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  }

  void codeOnOneLine(WidgetTester t, Finder f) {
    final text = t.widget<Text>(f).data!;
    final boxes = t
        .renderObject<RenderParagraph>(f)
        .getBoxesForSelection(
          TextSelection(
            baseOffset: text.indexOf('ERR_'),
            extentOffset: text.length,
          ),
        );
    expect(boxes.map((r) => r.top.round()).toSet(), hasLength(1));
  }

  for (final detail in [true, false]) {
    testWidgets(
      'At 2x the long identifier stays intact in ${detail ? "Details" : "Settings"}',
      (t) async {
        configure(
          t,
          displays[0],
          dark: true,
          scale: 2,
          reduce: true,
          bold: true,
          index: 0,
        );
        final root = GlobalKey();
        final c = EditorController(_Rejected(pin));
        addTearDown(c.dispose);
        await t.pumpWidget(
          RepaintBoundary(
            key: root,
            child: MetadataEditorApp(controller: c),
          ),
        );
        await t.pumpAndSettle();
        c.error = pin;
        c.recordError(pin, code: 'ERR_UNSUPPORTED_MEDIA');
        await t.pumpAndSettle();
        await press(t, detail ? 'viewSolutionButton' : 'openSettings');
        final target = detail
            ? find.descendant(
                of: find.byKey(const Key('latestIssueCard')),
                matching: find.textContaining('ERR_UNSUPPORTED_MEDIA'),
              )
            : find.text('ERR_UNSUPPORTED_MEDIA');
        if (target.evaluate().isEmpty) {
          await t.scrollUntilVisible(
            target,
            140,
            scrollable: find.byType(Scrollable).last,
          );
        }
        await Scrollable.ensureVisible(t.element(target), alignment: 0.5);
        await t.pumpAndSettle();
        if (Platform.isWindows &&
            Platform.environment.containsKey('EDITOR_QA_OUTPUT')) {
          await frame(t, root, 'code-$detail', folder: 'advice');
        }
        codeOnOneLine(t, target);
        expect(t.takeException(), isNull);
      },
    );
  }

  testWidgets('An unrecognized suffix cannot flow from history to the guide', (
    t,
  ) async {
    final c = await open(_Rejected(pin));
    c.recordError('$pin private-asset.mov', code: 'ERR_UNSUPPORTED_MEDIA');
    await t.pumpWidget(MaterialApp(home: ErrorGuidePage(controller: c)));
    await t.pumpAndSettle();
    expect(find.textContaining('private-asset'), findsNothing);
    expect(find.textContaining('altitude together'), findsNothing);
  });
}
