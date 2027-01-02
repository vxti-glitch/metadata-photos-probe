// Dart · journal_boundaries_test.dart · Flutter iOS · preference retries and reports
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/support/diagnostics.dart';
import 'package:metadata_editor/workspace/generation.dart';
import 'package:metadata_editor/workspace/presets.dart';

import 'support_test.dart' show SupportLab, sample;
import 'workspace_recovery_test.dart' show open, patch, idFor;

class _UpdateLab extends SupportLab {
  final pendingVersions = <Completer<PublishedBuild>>[];

  @override
  Future<PublishedBuild> checkUpdates() {
    final next = Completer<PublishedBuild>();
    pendingVersions.add(next);
    return next.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final action in ['preference', 'workflow', 'updates']) {
    test(
      'Rejected $action stays rolled back after an unrelated save and restart',
      () async {
        final b = SupportLab();
        final c = await open(b);
        Future<void> change() => switch (action) {
          'preference' => c.changePreference('pauseOnError', true),
          'workflow' => c.workflows({'credit'}),
          _ => c.updateNotifications(true),
        };
        b.stateSaveError = const FormatException('No space');
        await change();
        expect(c.error, isNotNull);
        expect(c.preferences.pauseOnError, isFalse);
        expect(c.disabledWorkflows, isEmpty);
        expect(c.checkForUpdates, isFalse);
        expect(b.requests, 0);
        b.stateSaveError = null;
        await c.setAppearance('dark');
        final after = await open(b);
        expect(after.appearance, 'dark');
        expect(after.preferences.pauseOnError, isFalse);
        expect(after.disabledWorkflows, isEmpty);
        expect(after.checkForUpdates, isFalse);
        expect(b.requests, 0);
        await change();
        final saved = await open(b);
        expect(saved.preferences.pauseOnError, action == 'preference');
        expect(
          saved.disabledWorkflows.contains('credit'),
          action == 'workflow',
        );
        expect(saved.checkForUpdates, action == 'updates');
        expect(b.requests, action == 'updates' ? 1 : 0);
      },
    );
  }

  for (final lateFailure in [true, false]) {
    test(
      'After opt-out discard an automatic update response, failure $lateFailure',
      () async {
        final b = _UpdateLab();
        final c = await open(b);
        final pending = c.updateNotifications(true);
        await Future<void>.delayed(Duration.zero);
        expect(b.pendingVersions, hasLength(1));
        await c.updateNotifications(false);
        expect(c.checkForUpdates, isFalse);
        if (lateFailure) {
          b.pendingVersions.single.completeError(
            const FormatException('offline'),
          );
        } else {
          b.pendingVersions.single.complete(
            PublishedBuild.read({'state': 'published', 'tag': '2.0.1+30'}),
          );
        }
        await pending;
        expect(c.checkingUpdate, isFalse);
        expect(c.showUpdate, isFalse);
        expect(c.release, isNull);
        await c.setAppearance('dark');
        expect(b.editorState.containsKey('updateChecked'), isFalse);
        final next = c.updateNotifications(true);
        await Future<void>.delayed(Duration.zero);
        expect(b.pendingVersions, hasLength(2));
        b.pendingVersions.last.complete(
          PublishedBuild.read({
            'state': 'published',
            'tag': PublishedBuild.installed,
          }),
        );
        await next;
        expect(c.release?.summary, contains('No newer build'));
        expect(c.showUpdate, isFalse);
      },
    );
  }

  for (final reset in [true, false]) {
    test(
      'A new request wins after a pending update is canceled by reset $reset',
      () async {
        final b = _UpdateLab();
        final c = await open(b);
        final old = c.updateNotifications(true);
        await Future<void>.delayed(Duration.zero);
        if (reset) {
          await c.resetPreferences();
        } else {
          await c.updateNotifications(false);
        }
        expect(c.checkingUpdate, isFalse);
        final current = c.updateNotifications(true);
        await Future<void>.delayed(Duration.zero);
        expect(b.pendingVersions, hasLength(2));
        b.pendingVersions.first.completeError(const FormatException('offline'));
        await old;
        expect(c.checkingUpdate, isTrue);
        expect(c.release, isNull);
        expect(b.editorState.containsKey('updateChecked'), isFalse);
        b.pendingVersions.last.complete(
          PublishedBuild.read({'state': 'published', 'tag': '2.0.1+31'}),
        );
        await current;
        expect(c.showUpdate, isTrue);
        expect(c.checkingUpdate, isFalse);
        expect(b.editorState.containsKey('updateChecked'), isTrue);
        await c.resetPreferences();
        expect(c.release, isNull);
        expect(c.showUpdate, isFalse);
        expect(b.editorState.containsKey('updateChecked'), isFalse);
      },
    );
  }

  test('An interrupted update request stays retryable and a saved dismissal is per build', () async {
    final b = _UpdateLab();
    final c = await open(b);
    final pending = c.updateNotifications(true);
    await Future<void>.delayed(Duration.zero);
    b.pendingVersions.single.completeError(const FormatException('offline'));
    await pending;
    expect(c.release, PublishedBuild.unavailable);
    final retry = c.findUpdates();
    b.pendingVersions.last.complete(
      PublishedBuild.read({'state': 'published', 'tag': '2.0.1+30'}),
    );
    await retry;
    expect(c.showUpdate, isTrue);
    b.stateSaveError = const FormatException('No space');
    await c.hideUpdate();
    expect(c.statePersistenceError, isNotNull);
    expect(b.editorState.containsKey('dismissedUpdate'), isFalse);
    b.stateSaveError = null;
    final d = await open(b);
    final checked = d.findUpdates();
    b.pendingVersions.last.complete(
      PublishedBuild.read({'state': 'published', 'tag': '2.0.1+30'}),
    );
    await checked;
    expect(d.showUpdate, isTrue);
    await d.hideUpdate();
    expect(b.editorState['dismissedUpdate'], '2.0.1+30');
    final newer = d.findUpdates();
    b.pendingVersions.last.complete(
      PublishedBuild.read({'state': 'published', 'tag': '2.0.1+31'}),
    );
    await newer;
    expect(d.showUpdate, isTrue);
  });

  test('A startup and database failure stay separate in the shared report', () {
    final report = DiagnosticReport(
      checks: DiagnosticChecks.read({
        ...sample,
        'ledger': 'failed',
        'storage': 'failed',
        'engine': 'skipped',
      }),
      startup: false,
      activated: true,
      reason: null,
    );
    expect(report.rows['Workspace database'], startsWith('STO-04'));
    expect(report.rows['Temporary storage'], startsWith('STO-05'));
    expect(report.rows['JPEG write and readback'], 'Not tested');
    expect(report.rows['Startup'], startsWith('APP-04'));
    expect(report.preview, isNot(contains('private-photo')));
    expect(report.preview, isNot(contains('secret')));
  });

  test('A preset clock window survives JSON while an unreviewed nested field stops import', () {
    final window = CaptureWindow(
      DateTime.utc(2024, 2, 29),
      DateTime.utc(2025, 2, 28),
      firstMinute: 41,
      lastMinute: 975,
    );
    final recipe = ProfileRecipe(
      'iphone-15',
      'main',
      RandomizationSettings(sampling: SamplingOptions(window: window)),
    );
    final preset = SavedPreset(idFor(9), 'Event', patch, recipe: recipe);
    final doc = jsonDecode(jsonEncode(preset.toMap())) as Map<String, Object?>;
    expect(
      PresetBundle.read(doc).single.recipe?.settings.sampling.window?.toMap(),
      window.toMap(),
    );
    final data = doc['recipe'] as Map;
    data['settings']['sampling']['window']['extra'] = true;
    expect(() => PresetBundle.read(doc), throwsFormatException);
  });
}
