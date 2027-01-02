// Dart · reopened_defaults_test.dart · Flutter · fresh edits on retained projects
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'catalog_recovery_test.dart' show openProject, InterruptedLibrary;
import 'preferences_test.dart' show PreferredLab;
import 'qa/matrix.dart' show frame, press;
import 'qa/visual_windows.dart' show prepareEditorAssets;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(prepareEditorAssets);
  testWidgets(
    'synchronous catalog interruption on a retained project still applies the default credit',
    (t) async {
      final b = PreferredLab(1);
      final library = InterruptedLibrary();
      final (c, _) = await openProject(
        t,
        b,
        saved: true,
        preset: true,
        cameras: library,
      );
      expect(library.interrupted, isTrue);
      expect(find.textContaining('camera catalog'), findsOneWidget);
      expect(find.textContaining('Default preset · Byline'), findsOneWidget);
      await press(t, 'processCopy');
      expect(b.calls, isEmpty);
      await press(t, 'primaryreviewAction');
      expect(b.calls, hasLength(1));
      final pending = c.queue.single;
      expect(pending.patch.values['artist'], 'Creator');
      expect(pending.patch.removals, containsAll(['latitude', 'longitude']));
      expect(pending.reservedName, 'Day_0001.HEIC');
      expect(t.takeException(), isNull);
    },
  );
  for (final fixed in [true, false]) {
    testWidgets(
      'opening an old result for a new edit respects location removal, preset=$fixed',
      (t) async {
        final b = PreferredLab(1);
        final (c, key) = await openProject(t, b, saved: true, preset: fixed);
        if (Platform.isWindows &&
            Platform.environment.containsKey('EDITOR_QA_OUTPUT')) {
          await frame(t, key, 'reopen-$fixed', folder: 'catalog');
        }
        expect(b.calls, isEmpty);
        await press(t, 'primaryeditAction');
        await press(t, 'primaryreviewAction');
        expect(b.calls, hasLength(1));
        final patch = c.queue.single.patch;
        expect(patch.removals, containsAll(['latitude', 'longitude']));
        if (fixed) expect(patch.values['artist'], 'Creator');
      },
    );
  }
}
