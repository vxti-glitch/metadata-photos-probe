// Dart · driven.dart · Live Flutter engine in a disposable Debug Simulator.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show FrameTiming, ImageByteFormat;

import 'package:flutter/rendering.dart';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/camera/library.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/components/controls.dart';
import 'package:metadata_editor/editor_app.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/license_gate.dart';
import 'package:metadata_editor/media_bridge.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/workspace/delivery.dart';
import 'package:metadata_editor/workspace/filenames.dart';
import 'package:metadata_editor/workspace/inspector_screen.dart';
import 'package:metadata_editor/workspace/storage.dart';

Future<void> driveDisposableApp(String phase, String root) async {
  final binding = WidgetsFlutterBinding.ensureInitialized();
  final run = _Drive(LiveWidgetController(binding), phase, root);
  final previous = FlutterError.onError;
  FlutterError.onError = (details) {
    run.uiIssue = true;
    previous?.call(details);
  };
  binding.addTimingsCallback(run.observe);
  try {
    await run.run();
  } catch (error, stack) {
    run.failure(error, stack);
  } finally {
    binding.removeTimingsCallback(run.observe);
    FlutterError.onError = previous;
  }
}

// Hold one real native reply after the durable commit. This forces the
// termination into the lost-reply window even when simctl takes 45s.
class _DelayedReply extends NativeMediaBridge {
  int committed = 0;
  int? stopAt;
  Future<void> Function()? onHeld;
  Future<void> Function(String id, String name)? beforeNext;
  bool detachedInNative = false;
  String? inspected;
  bool removalVerified = false;

  @override
  Future<OutputReview> inspectOutput(
    String sessionId,
    String processingId,
  ) async {
    final result = await super.inspectOutput(sessionId, processingId);
    inspected = processingId;
    final values = result.tags.map((e) => e.value).toSet();
    removalVerified =
        result.preview != null &&
        values.containsAll({'Lab', 'Atlas', 'Test'}) &&
        !values.contains('Draft');
    return result;
  }

  @override
  Future<MediaSession> restoreVersion(
    String sessionId,
    String processingId,
  ) async {
    final switched = await super.restoreVersion(sessionId, processingId);
    final beforeReply = await loadEditorState();
    final jobs = beforeReply['queue'];
    detachedInNative =
        beforeReply['schemaVersion'] == 1 &&
        beforeReply['activeRun'] == null &&
        jobs is List &&
        jobs.isEmpty;
    return switched;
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
    final before = beforeNext;
    beforeNext = null;
    if (before != null) await before(sessionId, expectedName);
    final receipt = await super.executePlan(
      sessionId: sessionId,
      planId: planId,
      attempt: attempt,
      patch: patch,
      expectedName: expectedName,
      sourceDigest: sourceDigest,
      automaticSave: automaticSave,
    );
    if (++committed == (stopAt ?? 4) && onHeld != null) {
      await onHeld!();
    }
    return receipt;
  }
}

class _Drive {
  _Drive(this.driver, this.phase, this.root);
  final LiveWidgetController driver;
  late final c = EditorController(
    phase == 'checkpoint' || phase == 'profile' || phase == 'workflows'
        ? _DelayedReply()
        : NativeMediaBridge(),
  );
  final String phase;
  int get volumeCount => phase == 'profile' ? 100 : 50;
  final String root;
  int memory({bool peak = false}) {
    try {
      return peak ? ProcessInfo.maxRss : ProcessInfo.currentRss;
    } on UnsupportedError {
      return -1;
    }
  }

  final surface = GlobalKey();
  final watch = Stopwatch()..start();
  String current = 'start';
  bool uiIssue = false;

  File file(String part) => File('$root/$part');
  void event(String name, [int count = 0]) {
    final row = [
      watch.elapsedMilliseconds,
      name,
      count,
      memory(),
      memory(peak: true),
    ];
    file('$phase.events').writeAsStringSync(
      '${jsonEncode(row)}\n',
      mode: FileMode.append,
      flush: true,
    );
  }

  void observe(List<FrameTiming> frames) {
    if (frames.isEmpty) return;
    file('$phase.times').writeAsStringSync(
      frames
          .map(
            (t) =>
                '${t.buildDuration.inMicroseconds} ${t.rasterDuration.inMicroseconds}\n',
          )
          .join(),
      mode: FileMode.append,
    );
  }

  void failure(Object e, StackTrace stack) {
    final frame = RegExp(r'driven\.dart:(\d+):').firstMatch('$stack')?[1];
    event('line', int.tryParse(frame ?? '0') ?? 0);
    event('error-status', c.error == null ? 0 : 1);
    event('saved', c.queueCompletedCount);
    event('failed', c.queueFailedCount);
    event('waiting', c.queueWaitingCount);
    event('attention', c.queueAttentionCount);
    event(
      'exception',
      e is TimeoutException
          ? 1
          : e is StateError
          ? 2
          : e is FileSystemException
          ? 3
          : 4,
    );
    event('stop-$current');
  }

  void stage(String name) {
    current = name;
    event('step-$name');
  }

  void check(bool ok, String label) {
    if (!ok || uiIssue || c.statePersistenceError != null) {
      current = uiIssue
          ? 'framework'
          : c.statePersistenceError != null
          ? 'persistence'
          : label;
      throw StateError(current);
    }
    event('check-$label');
  }

  Future<void> waitFor(
    bool Function() predicate, {
    int seconds = 75,
    bool errors = false,
  }) async {
    final limit = watch.elapsedMilliseconds + seconds * 1000;
    while (watch.elapsedMilliseconds < limit) {
      await driver
          .pump(const Duration(milliseconds: 85))
          .timeout(Duration(seconds: phase == 'profile' ? 205 : 45));
      if (uiIssue ||
          c.statePersistenceError != null ||
          (!errors && c.error != null)) {
        if (uiIssue) current = 'framework';
        throw StateError('controller');
      }
      if (predicate()) return;
    }
    throw TimeoutException('Waiting for $current');
  }

  Future<void> shot(String label, {bool settled = true}) async {
    await driver.pump(Duration(milliseconds: settled ? 550 : 16));
    // A full simctl screenshot can stall for tens of seconds under heavy
    // runner load. Snapshot the rendered Flutter layer inside the app. The
    // separate simctl recording includes the keyboard and system sheets.
    final layer =
        surface.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await layer.toImage(pixelRatio: 2);
    try {
      final bytes = (await image.toByteData(format: ImageByteFormat.png))!;
      await file('$phase-$label.png')
          .writeAsBytes(bytes.buffer.asUint8List(), flush: true);
    } finally {
      image.dispose();
    }
    event('view-$label');
  }

  Finder key(String name) => find.byKey(Key(name));
  Future<void> tap(String name, {Finder? finder}) async {
    stage(name.toLowerCase());
    final target = finder ?? key(name);
    await waitFor(() {
      final w = target.evaluate().singleOrNull?.widget;
      return w != null &&
          !c.busy &&
          (w is! ButtonStyleButton || w.onPressed != null) &&
          (w is! MainAction || w.onPressed != null);
    });
    await Scrollable.ensureVisible(
      target.evaluate().single,
      alignment: .5,
      duration: const Duration(milliseconds: 250),
    );
    await waitFor(() => target.hitTestable().evaluate().length == 1);
    await driver.tap(target);
  }

  Future<void> run() async {
    if (!file('disposable').existsSync()) throw StateError('Wrong workspace');
    stage('launch');
    runApp(
      RepaintBoundary(
        key: surface,
        child: MetadataEditorApp(
          controller: c,
          applicationBuilder: (_, child) => ZlarpLicenseGate(child: child!),
        ),
      ),
    );
    if (phase != 'restart') {
      await waitFor(() => find.byType(EditableText).evaluate().length == 1);
      await shot('welcome');
      await tap('enter', finder: find.byType(EditableText));
      await driver.pump(const Duration(milliseconds: 550));
      final editor = driver.state<EditableTextState>(find.byType(EditableText));
      editor.updateEditingValue(
        const TextEditingValue(
          text: 'sample',
          selection: TextSelection.collapsed(offset: 6),
        ),
      );
      await shot('typing');
      FocusManager.instance.primaryFocus?.unfocus();
      await driver.pump(const Duration(milliseconds: 450));
      await tap('activate', finder: find.text('Activate / retry'));
    }
    await waitFor(() => c.ready && !c.busy);
    check(
      !c.receiptIssue && c.isolatedSessions == 0 && c.damagedJobs == 0,
      'journal',
    );
    check((await const NativeLicenseBridge().status()).allowed, 'access');
    await shot('home');
    switch (phase) {
      case 'profile':
      case 'checkpoint':
        await checkpoint();
      case 'restart':
        await recover();
      case 'workflows':
        await workflows();
      default:
        throw StateError('Unsupported phase');
    }
    check(
      !uiIssue && c.error == null && c.statePersistenceError == null,
      'clean-finish',
    );
    await driver.pump(const Duration(milliseconds: 680));
    event('complete');
  }

  Future<void> checkCustomLens() async {
    final sample = customCamera({
      'brand': 'Lab',
      'make': 'Lab',
      'model': 'Travel camera',
      'lensMake': 'Lab',
      'cameras': [
        for (final (position, label) in [
          ('main', 'Main Camera'),
          ('ultra', 'Wide 0.5x'),
          ('tele', 'Telephoto 2.5x'),
        ])
          {
            'position': position,
            'name': label,
            'fields': {'lensModel': label},
          },
      ],
    });
    check(
      await c.saveCameras(
        CameraLibrary(
          custom: [sample],
          favorites: {sample.id},
          recent: [sample.id],
          primary: sample.id,
          lens: 'main',
        ),
      ),
      'sample-lenses',
    );
    await tap('openSettings');
    await tap('editingDefaults');
    await tap('defaultCamera');
    await waitFor(() => key('lensGuide').hitTestable().evaluate().isNotEmpty);
    await driver.pump(const Duration(milliseconds: 520));
    await tap('choose-profile', finder: find.text('Travel camera'));
    await waitFor(() => find.byType(ChoiceChip).evaluate().isNotEmpty);
    await driver.pump(const Duration(milliseconds: 500));
    final choice = find.widgetWithText(ChoiceChip, 'Recent');
    await tap('recent-profile', finder: choice);
    await driver.pump(const Duration(milliseconds: 550));
    final chip = driver.getRect(choice);
    final page = driver.getRect(find.byType(Scaffold).last);
    check(
      driver.widget<ChoiceChip>(choice).selected &&
          chip.left >= page.left &&
          chip.right <= page.right &&
          find
              .text('Favorite · Personal · Default · 3 lenses')
              .hitTestable()
              .evaluate()
              .isNotEmpty,
      'visible-favorite',
    );
    await shot('recent-favorite');
    await tap(
      'use-profile',
      finder: find.widgetWithText(ListTile, 'Travel camera'),
    );
    await waitFor(() => key('lensGuide').hitTestable().evaluate().isNotEmpty);
    await driver.pump(const Duration(milliseconds: 510));
    await revealPreference(key('lens-tele'));
    await tap('lens-tele');
    await driver.pump(const Duration(milliseconds: 550));
    for (final (position, value) in [('ultra', '0.5×'), ('tele', '2.5×')]) {
      check(
        find
                .descendant(
                  of: key('lens-$position'),
                  matching: find.text(value),
                )
                .evaluate()
                .length ==
            1,
        'fractional-$position',
      );
    }
    await shot('fractional-zoom');
    await tap('useCamera');
    await waitFor(
      () => c.cameras.lens == 'tele' && key('useCamera').evaluate().isEmpty,
    );
    final saved = CameraLibrary.restore(
      (await c.bridge.loadEditorState())['cameras'],
    );
    check(
      saved.primary == sample.id &&
          saved.favorites.contains(sample.id) &&
          saved.lens == 'tele' &&
          saved.custom.single.cameras.last.name == 'Telephoto 2.5x',
      'fractional-saved',
    );
    await driver.pump(const Duration(milliseconds: 500));
    await shot('fractional-default');
    await tap('settingsDestinationBack');
    await tap('settingsBackButton');
    await waitFor(() => key('browseFiles').hitTestable().evaluate().isNotEmpty);
  }

  Future<void> checkRemovalResult(Processing output) async {
    final bridge = c.bridge as _DelayedReply;
    final canExport = c.canExport;
    final consent = c.acknowledged;
    await tap('show-comparison', finder: key('compare-${output.id}'));
    await waitFor(
      () =>
          bridge.inspected == output.id &&
          find.text('Compare copies').evaluate().length == 1,
    );
    check(bridge.removalVerified, 'compared-copy');
    await shot('result-comparison');
    final filter = find.widgetWithText(FilterChip, 'Changes only');
    await revealPreference(filter);
    check(driver.widget<FilterChip>(filter).selected, 'compare-changes-only');
    await tap('show-retained', finder: filter);
    await waitFor(() => !driver.widget<FilterChip>(filter).selected);
    await shot('result-retained');
    await tap('comparison-back', finder: find.byTooltip('Back').last);
    await waitFor(
      () =>
          key('exportFiles').evaluate().isNotEmpty &&
          find.text('Compare copies').evaluate().isEmpty,
    );
    check(
      c.canExport == canExport &&
          c.acknowledged == consent &&
          c.selected?.processing?.id == output.id &&
          c.queue.single.matches(c.selected!),
      'compared-receipt-intact',
    );
  }

  Future<void> workflows() async {
    check(
      c.sessions.isEmpty && c.appearance == 'dark' && !c.automaticSave,
      'fresh-workspace',
    );
    await checkCustomLens();
    final model = (await loadCameraProfiles()).firstWhere(
      (p) => p.id == 'apple-iphone-15-pro-max',
    );
    check(
      await c.saveCameras(
        CameraLibrary(primary: model.id, lens: model.cameras.first.id),
      ),
      'primary-camera',
    );
    final records = <Map<String, Object?>>[];
    Future<void> open(String group) async {
      file('source').writeAsStringSync(group);
      stage('select-$group');
      await tap('browseFiles');
      if (group == 'partial') {
        await waitFor(() => !c.busy && c.pendingImport != null);
        check(
          c.pendingImport!.ids.length == 1 &&
              c.pendingImport!.errors.isNotEmpty &&
              c.selected == null,
          'isolated-rejection',
        );
        await shot('partial');
        await tap('incompleteImport');
        await waitFor(() => key('openPrepared').evaluate().isNotEmpty);
        await shot('rejected');
        await tap('openPrepared');
      }
      await waitFor(
        () =>
            !c.busy &&
            c.selected != null &&
            key('primaryeditAction').evaluate().isNotEmpty,
      );
      check(
        c.pendingImport == null &&
            !c.isBatchMode &&
            c.selected!.processing == null &&
            c.sessions.length == records.length + 1,
        'selected-$group',
      );
      await shot('$group-editor');
    }

    Future<void> replaceField(String name, String text) async {
      await tap(name);
      final editable = find.descendant(
        of: key(name),
        matching: find.byType(EditableText),
      );
      await waitFor(() => editable.evaluate().length == 1);
      final state = driver.state<EditableTextState>(editable);
      state.updateEditingValue(
        TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: text.length),
        ),
      );
      await driver.pump(const Duration(milliseconds: 420));
      check(state.widget.controller.text == text, 'manual-$name');
      await shot('$name-typing');
      FocusManager.instance.primaryFocus?.unfocus();
      await driver.pump(const Duration(milliseconds: 480));
    }

    Future<void> export(String group) async {
      await tap('primaryeditAction');
      await waitFor(() => key('primaryreviewAction').evaluate().isNotEmpty);
      await shot('$group-review');
      if (group == 'partial') {
        await retryBlockedScreenshot();
      } else {
        await tap('primaryreviewAction');
      }
      stage('processing-$group');
      await waitFor(
        () =>
            !c.busy &&
            c.selected?.processing != null &&
            key('exportFiles').evaluate().isNotEmpty,
        seconds: 100,
      );
      final s = c.selected!, out = s.processing!, q = c.queue.single;
      check(
        q.matches(s) &&
            q.finished &&
            !out.integrity.hasMismatch &&
            !out.needsRecheck,
        'plan-$group',
      );
      if (group == 'partial') {
        check(
          q.attempt == 4 && c.error == null && c.queueCompletedCount == 1,
          'single-recovered',
        );
      }
      if (group == 'video') {
        check(
          q.patch.values['software'] == 'Studio 2.0' &&
              q.patch.values['model'] == model.model &&
              q.patch.values['make'] == 'Apple',
          'manual-movie',
        );
      }
      if (group == 'removal') {
        check(
          q.patch.removals.length == 1 &&
              q.patch.removals.single == 'software' &&
              q.patch.values.isEmpty,
          'only-software',
        );
      }
      if (group == 'reopen') {
        check(
          q.patch.values.length == 1 &&
              q.patch.values['artist'] == 'Creator' &&
              q.patch.removals.containsAll({
                'latitude',
                'longitude',
                'altitude',
                'imageDirection',
              }),
          'privacy-applied',
        );
      }
      await shot('$group-result');
      if (group == 'removal') await checkRemovalResult(out);
      if (out.integrity.needsAcknowledgment) {
        check(!c.canExport, 'held-$group');
        await tap('reviewChecks');
        await shot('$group-checks');
        check(!c.canExport && !c.acknowledged, 'held-review-$group');
        await tap('acknowledge');
        await waitFor(() => c.acknowledged && c.canExport);
        await shot('$group-accepted');
      }
      check(c.canExport && !c.preferences.confirmSave, 'ready-$group');
      file('sink').writeAsStringSync('solo');
      await tap('exportFiles');
      await waitFor(
        () =>
            !c.busy &&
            c.receipts.any(
              (r) =>
                  r.output == out.id &&
                  r.outcome == SaveOutcome.saved &&
                  r.destination == Destination.files,
            ),
      );
      check(
        c.receipts.where((r) => r.output == out.id).length == 1,
        'one-copy-$group',
      );
      await shot('$group-saved');
      records.add({
        'group': group,
        'id': s.id,
        'processing': out.id,
        'source': s.sourceDigest,
        'name': out.outputDisplayName,
        'digest': out.outputDigest,
        'kind': s.inspection.kind.name,
        'patch': q.patch.toMap(),
        'status': out.integrity.status.name,
        'limitations': out.integrity.limitations,
        'unavailable': [
          for (final k in out.integrity.checks)
            if (k.status == 'notChecked') k.name,
        ],
        'rejected': [
          for (final k in out.integrity.checks)
            if (k.status == 'failed' || k.status == 'warning') k.name,
        ],
      });
      file('series.json').writeAsStringSync(jsonEncode(records), flush: true);
      await goHome();
    }

    await open('video');
    await tap('manualEditing');
    await driver.pump(const Duration(milliseconds: 520));
    await tap('advancedMetadata');
    await driver.pump(const Duration(milliseconds: 540));
    await replaceField('software', 'Studio 2.0');
    await tap('undoEdit');
    await driver.pump(const Duration(milliseconds: 260));
    check(
      driver.widget<TextField>(key('software')).controller!.text !=
          'Studio 2.0',
      'undo-manual',
    );
    await tap('redoEdit');
    await driver.pump(const Duration(milliseconds: 260));
    check(
      driver.widget<TextField>(key('software')).controller!.text ==
          'Studio 2.0',
      'redo-manual',
    );
    await export('video');
    await c.setAppearance('light');
    await open('removal');
    await tap('manualEditing');
    await driver.pump(const Duration(milliseconds: 470));
    await tap('privacyScrubFromManual');
    // This is the first row. A scroll here can target the outgoing editor
    // before Privacy has even built its list on a busy Simulator.
    await waitFor(() {
      final row = key('checkOriginalTags')
          .hitTestable()
          .evaluate()
          .singleOrNull;
      if (row == null) return false;
      final page = ModalRoute.of(row);
      return page != null &&
          page.isCurrent &&
          page.animation?.isCompleted == true;
    });
    await tap('checkOriginalTags');
    await waitFor(() => find.text('File information').evaluate().isNotEmpty);
    final inspection = driver.widget<InspectorScreen>(
      find.byType(InspectorScreen),
    );
    check(
      inspection.startPrivacy &&
          !inspection.canApply &&
          inspection.allowed.isEmpty &&
          inspection.sources.single.id == c.selected?.id,
      'privacy-original',
    );
    await shot('removal-original');
    await tap('inspector-back', finder: find.byTooltip('Back').last);
    await waitFor(() => key('checkOriginalTags').evaluate().isNotEmpty);
    await driver.pump(const Duration(milliseconds: 450));
    await tap('expand-camera', finder: find.text('Camera and software'));
    await driver.pump(const Duration(milliseconds: 370));
    await tap('remove-software');
    await shot('select-software');
    if (key('removalOnly').evaluate().isEmpty) {
      await driver.scrollUntilVisible(
        key('removalOnly'),
        160,
        scrollable: find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first,
        maxScrolls: 12,
        duration: const Duration(milliseconds: 160),
      );
    }
    await tap('removalOnly');
    await shot('removal-only');
    await tap('applyPrivacyScrub');
    await driver.pump(const Duration(milliseconds: 460));
    await export('removal');
    await open('partial');
    await c.setAppearance('dark');
    await shot('partial-dark');
    await setLeapDay();
    await tap('manualEditing');
    await driver.pump(const Duration(milliseconds: 520));
    await tap('advancedMetadata');
    await driver.pump(const Duration(milliseconds: 540));
    await tap('expand-description', finder: find.text('Description').last);
    await driver.pump(const Duration(milliseconds: 540));
    const edits = <String, String>{
      'description': 'First screenshot',
      'artist': 'Studio',
      'copyright': 'Lab',
      'comments': 'Été 検証',
    };
    for (final item in edits.entries) {
      final action = '${item.key}Mode';
      if (driver.widget<DropdownButton<String>>(key(action)).value != 'set') {
        await tap(action);
        await driver.pump(const Duration(milliseconds: 660));
        await tap('set-${item.key}', finder: find.text('Set').last);
        await driver.pump(const Duration(milliseconds: 660));
      }
      await replaceField(item.key, item.value);
    }
    await tap('collapse', finder: find.text('Manual editing'));
    await driver.pump(const Duration(milliseconds: 540));
    await export('partial');
    final patch = records.last['patch'] as Map<String, Object?>;
    final values = patch['values'] as Map<String, Object>;
    check(edits.entries.every((e) => values[e.key] == e.value), 'screen-text');
    check(
      values['dateTimeOriginal'].toString().startsWith('2024:02:29 09:15:'),
      'typed-clock',
    );
    check(
      records.length == 3 &&
          c.sessions.length == 3 &&
          c.queueCompletedCount == 1 &&
          !c.hasWorkToResume &&
          c.unconfirmedSaves.isEmpty,
      'consecutive',
    );
    await shot('final-home');
    await repeatedBatches();
    // The import is already complete. Navigate through the production
    // project list and history using the copy previously sent to Files.
    final savedId = records[1]['id'] as String;
    MediaSession project() => c.sessions.singleWhere((s) => s.id == savedId);
    final prior = project().processing!;
    await c.savePreset('Byline', MetadataPatch(values: {'artist': 'Creator'}));
    c.dismissMessage();
    await tap('openSettings');
    await tap('editingDefaults');
    await tap('defaultPreset');
    await tap('choose-byline', finder: key('choice_1'));
    await waitFor(() => !c.busy && c.defaultPreset?.name == 'Byline');
    await driver.pump(const Duration(milliseconds: 450));
    await tap('location-preference', finder: key('setting_removeLocation'));
    await tap('remove-default', finder: key('choice_1'));
    await waitFor(() => !c.busy && c.preferences.removeLocation);
    await shot('reopen-default');
    await tap('settingsDestinationBack');
    await tap('localProjectsRow');
    final retained = key('localProject_$savedId');
    await waitFor(() => retained.evaluate().isNotEmpty);
    await shot('project-list');
    await tap('retained-project', finder: retained);
    await waitFor(
      () =>
          c.selected?.id == savedId &&
          key('primaryresultAction').evaluate().isNotEmpty,
    );
    await shot('previous');
    await tap('primaryresultAction');
    await waitFor(
      () => find.text('Default preset · Byline').evaluate().isNotEmpty,
    );
    await shot('new-draft');
    check(
      c.selected?.processing?.id == prior.id && project().previous.isEmpty,
      'draft-only',
    );
    await export('reopen');
    final next = project().processing!;
    check(
      next.id != prior.id &&
          project().previous.single.id == prior.id &&
          next.outputDigest != prior.outputDigest &&
          c.unconfirmedSaves.isEmpty &&
          !c.hasWorkToResume,
      'saved-new-version',
    );
    await tap('openSettings');
    await tap('activityRow');
    await tap('versionDetails');
    final earlier = key('version_${prior.id}');
    await waitFor(() => earlier.evaluate().isNotEmpty);
    check(
      c.queue.single.processingId == next.id && c.activity.active != null,
      'active-before-switch',
    );
    await shot('versions');
    await tap('previous-version', finder: earlier);
    await shot('confirm-version');
    await tap('confirm-version', finder: find.text('Check and reopen'));
    await waitFor(
      () => !c.busy && find.text('Compare copies').evaluate().isNotEmpty,
    );
    await shot('checked-version');
    final restored = project();
    check((c.bridge as _DelayedReply).detachedInNative, 'atomic-switch');
    check(
      restored.processing?.id == prior.id &&
          restored.processing?.outputDigest == prior.outputDigest &&
          restored.previous.single.id == next.id &&
          restored.processing?.needsRecheck == false &&
          c.sessions.length == 13 &&
          c.selected == null &&
          c.queue.isEmpty &&
          c.unconfirmedSaves.isEmpty &&
          !c.hasWorkToResume,
      'switched-and-retained',
    );
  }

  // Create a real case-insensitive collision after review, leave it in
  // place for a retry, then change only the disposable managed input. The
  // production channel, file checks, error mapping and receipts all run.
  Future<void> retryBlockedScreenshot() async {
    final support = Directory(root).parent;
    final container = support.parent.parent;
    final before = c.receipts.length;
    final id = c.selected!.id;
    check(
      RegExp(r'^[0-9a-fA-F-]{36}$').hasMatch(id) &&
          support.path.endsWith('/Library/Application Support') &&
          file('disposable').existsSync(),
      'fault-sandbox',
    );
    final original = File('${support.path}/MediaWorkspace2/$id/source.png');
    final provider = file('partial/Canvas.png');
    check(
      original.existsSync() && original.lengthSync() == provider.lengthSync(),
      'fixture-source',
    );
    final folder = Directory('${container.path}/Documents/Processed Media');
    await folder.create(recursive: true);
    const marker = 'Reserved by another copy';
    late File collision;
    late String name;
    late String plan;
    (c.bridge as _DelayedReply).beforeNext = (sourceId, filename) async {
      check(
        sourceId == id &&
            validReservation(filename, c.selected!.inspection.kind),
        'fault-target',
      );
      name = filename;
      plan = c.queue.single.planId!;
      collision = File('${folder.path}/${name.toLowerCase()}');
      await collision.create(exclusive: true);
      await collision.writeAsString(marker, flush: true);
    };

    Future<void> blocked(int attempt, String code, String label) async {
      await waitFor(
        () =>
            !c.busy &&
            c.queueFailedCount == 1 &&
            c.queue.single.attempt == attempt &&
            key('retrySingleEdit').evaluate().isNotEmpty,
        errors: true,
      );
      final q = c.queue.single;
      await shot(label);
      check(
        q.sessionId == id &&
            q.planId == plan &&
            q.reservedName == name &&
            q.attempt == attempt &&
            q.canRetry &&
            c.ready &&
            !c.canExport &&
            c.selected?.processing == null &&
            c.receipts.length == before &&
            c.error != null &&
            c.lastErrorCode == code &&
            key('viewSolutionButton').evaluate().length == 1,
        label,
      );
      if (code == 'ERR_NAME_IN_USE') {
        check(
          c.error!.contains(name) && collision.readAsStringSync() == marker,
          'collision-unchanged',
        );
      }
    }

    Future<void> retry() async {
      final control = key('retrySingleEdit');
      await Scrollable.ensureVisible(control.evaluate().single, alignment: .5);
      await waitFor(
        () => control.hitTestable().evaluate().length == 1,
        errors: true,
      );
      await driver.tap(control);
      await driver.pump(const Duration(milliseconds: 220));
    }

    await tap('primaryreviewAction');
    await blocked(1, 'ERR_NAME_IN_USE', 'name-taken');
    await retry();
    await blocked(2, 'ERR_NAME_IN_USE', 'still-taken');
    await collision.rename(file('held-name').path);
    final stash = await original.rename(file('held-input').path);
    try {
      await original.create(exclusive: true);
      await original.writeAsString('Disposable substituted bytes', flush: true);
      await retry();
      await blocked(3, 'ERR_PROCESSING', 'source-changed');
      check(!c.error!.contains(name), 'current-reason');
      check(
        find.text('Working file changed.').hitTestable().evaluate().length ==
                1 &&
            find.text('Edit failed.').evaluate().isEmpty &&
            find.textContaining('You can retry').evaluate().isEmpty &&
            key('openRecovery').hitTestable().evaluate().length == 1 &&
            c.error == 'The working file changed. Skip this edit and select the original again.',
        'brief-cause',
      );
    } finally {
      if (original.existsSync()) {
        await original.rename(file('substituted').path);
      }
      await stash.rename(original.path);
    }
    // Hold before the fourth write so even a very fast PNG retry renders
    // long enough to inspect the transition without changing the engine.
    final writing = Completer<void>();
    (c.bridge as _DelayedReply).beforeNext = (_, _) =>
        writing.future.timeout(const Duration(seconds: 30));
    try {
      await retry();
      await waitFor(() => c.busy && c.queue.single.stage == WorkStage.running);
      await shot('retry-running');
      check(
        c.queue.single.attempt == 4 &&
            c.operation == EditorOperation.processing &&
            key('cancel').hitTestable().evaluate().length == 1 &&
            find.text(c.progressLabel).evaluate().length == 1 &&
            find.textContaining('You can retry').evaluate().isEmpty &&
            key('openRecovery').evaluate().isEmpty &&
            key('exportFiles').evaluate().isEmpty,
        'retry-running',
      );
    } finally {
      writing.complete();
    }
  }

  Future<void> goHome() async {
    await tap('backToHome');
    await waitFor(
      () =>
          key('browseFiles').evaluate().isNotEmpty ||
          key('discardDraft').evaluate().isNotEmpty,
    );
    if (key('discardDraft').evaluate().isNotEmpty) await tap('discardDraft');
    await waitFor(
      () => c.selected == null && key('browseFiles').evaluate().isNotEmpty,
    );
    c.dismissMessage();
  }

  Future<void> setLeapDay() async {
    const settle = Duration(milliseconds: 520);
    await tap('randomizationSummary');
    await driver.pump(settle);
    await tap('advanced-options', finder: find.text('Advanced'));
    await driver.pump(settle);
    await tap('date-range', finder: find.text('Date range'));
    await shot('calendar');
    Future<void> enterPair(
      Finder dialog,
      String first,
      String second,
      String mark,
    ) async {
      final inputs = find.descendant(
        of: dialog,
        matching: find.byType(EditableText),
      );
      await waitFor(() => inputs.evaluate().length == 2);
      for (final (position, value) in [(0, first), (1, second)]) {
        final field = inputs.at(position);
        await tap('typed-$mark', finder: field);
        await driver.pump(settle);
        final state = driver.state<EditableTextState>(field);
        state.updateEditingValue(
          TextEditingValue(
            text: value,
            selection: TextSelection.collapsed(offset: value.length),
          ),
        );
        await driver.pump(settle);
        check(
          int.tryParse(value) != null
              ? int.tryParse(state.widget.controller.text) == int.parse(value)
              : state.widget.controller.text == value,
          'input-$mark',
        );
      }
      await shot('typed-$mark');
      FocusManager.instance.primaryFocus?.unfocus();
      await driver.pump(settle);
    }

    final date = find.byType(DateRangePickerDialog);
    await waitFor(() => date.evaluate().length == 1);
    final loc = MaterialLocalizations.of(date.evaluate().single);
    await tap(
      'type-date',
      finder: find.byTooltip(loc.inputDateModeButtonLabel),
    );
    await driver.pump(settle);
    final day = loc.formatCompactDate(DateTime(2024, 2, 29));
    await enterPair(date, day, day, 'leap-day');
    await tap('use-date', finder: find.text(loc.okButtonLabel));
    await driver.pump(settle);
    for (final part in ['From', 'Until']) {
      final mark = part.toLowerCase();
      await tap('set-$mark', finder: find.text(part));
      await shot('dial-$mark');
      final clock = find.byType(TimePickerDialog);
      await waitFor(() => clock.evaluate().length == 1);
      final ctx = clock.evaluate().single;
      final labels = MaterialLocalizations.of(ctx);
      await tap(
        'type-time',
        finder: find.byTooltip(labels.inputTimeModeButtonLabel),
      );
      await driver.pump(settle);
      await enterPair(clock, '09', '15', mark);
      final am = find.text(labels.anteMeridiemAbbreviation);
      if (am.evaluate().isNotEmpty) await tap('am', finder: am);
      await driver.pump(settle);
      await tap('use-time', finder: find.text(labels.okButtonLabel));
      await driver.pump(settle);
    }
    await shot('clock-range');
    await tap('rollAll');
    await driver.pump(settle);
    await shot('regenerated');
    await tap('useGenerator');
    await waitFor(
      () => key('primaryeditAction').evaluate().isNotEmpty && !c.busy,
    );
    await shot('updated-plan');
  }

  Future<void> stageClockEdits() async {
    const settle = Duration(milliseconds: 550);
    await tap('chooseMainCamera');
    await tap('lens-ultra');
    await shot('clock-lens');
    await tap('lensGuide');
    await waitFor(
      () => find.byTooltip('Back').hitTestable().evaluate().isNotEmpty,
    );
    await shot('clock-guide');
    await tap('guide-back', finder: find.byTooltip('Back').last);
    await driver.pump(settle);
    await tap('useCamera');
    await driver.pump(settle);
    await tap('manualEditing');
    await driver.pump(settle);
    await tap('shiftTime');
    await shot('clock-shift');
    await tap('apply-shift', finder: find.text('Apply shift'));
    await driver.pump(settle);
    await tap('batchTimestampStagger');
    await driver.pump(settle);
    await tap('spacing', finder: find.text('+10s').last);
    await driver.pump(settle);
    await tap('privacyScrubFromManual');
    await tap('date-panel', finder: find.text('Dates and time zones'));
    await driver.pump(settle);
    await tap('remove-modifyDate');
    await shot('clock-select');
    await tap('applyPrivacyScrub');
    await driver.pump(settle);
    await tap('advancedMetadata');
    await driver.pump(settle);
    await tap('date-actions', finder: find.text('Dates').last);
    await driver.pump(settle);
    final original = key('dateTimeOriginalMode');
    await waitFor(() => original.evaluate().length == 1);
    await Scrollable.ensureVisible(original.evaluate().single, alignment: .25);
    await shot('clock-fields');
    check(
      driver.widget<DropdownButton<String>>(original).value == 'shift' &&
          driver.widget<DropdownButton<String>>(key('createDateMode')).value ==
              'shift' &&
          driver.widget<DropdownButton<String>>(key('modifyDateMode')).value ==
              'remove' &&
          driver
                  .widget<DropdownButton<int>>(key('batchTimestampStagger'))
                  .value ==
              10,
      'clock-fields',
    );
    await tap('collapse-clock', finder: find.text('Manual editing'));
    await driver.pump(settle);
  }

  Future<void> chooseNaming(String label) async {
    await waitFor(() => key('nameStyle').evaluate().isNotEmpty);
    await driver.pump(const Duration(milliseconds: 580));
    await tap('nameStyle');
    await driver.pump(const Duration(milliseconds: 630));
    await tap('select-style', finder: find.text(label).last);
    await driver.pump(const Duration(milliseconds: 630));
    await tap('saveNames');
    await waitFor(() => !c.busy && key('nameStyle').evaluate().isEmpty);
    await driver.pump(const Duration(milliseconds: 540));
  }

  Future<void> revealPreference(Finder target) async {
    if (target.evaluate().isEmpty) {
      await driver.scrollUntilVisible(
        target,
        220,
        scrollable: find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first,
        maxScrolls: 16,
        duration: const Duration(milliseconds: 175),
      );
    }
  }

  Future<void> inspectHistory() async {
    final entry = c.activity.entries.first;
    check(
      entry.files.length == 2 &&
          entry.mixed &&
          entry.fields.contains('iso') &&
          entry.reusable?.values.containsKey('iso') == false &&
          entry.reusable!.values.isNotEmpty,
      'history-exception',
    );
    await tap('openSettings');
    await tap('activityRow');
    await waitFor(() => key('retentionDetails').evaluate().isNotEmpty);
    await driver.pump(const Duration(milliseconds: 550));
    final run = key('run_${entry.id}');
    await revealPreference(run);
    await tap('batch-history', finder: run);
    await waitFor(() => key('activityFields').evaluate().isNotEmpty);
    await shot('history-values');
    await tap('activityFields');
    final varied = find.text('Varies by file');
    await waitFor(() => varied.evaluate().isNotEmpty);
    await driver.pump(const Duration(milliseconds: 500));
    await Scrollable.ensureVisible(varied.evaluate().first, alignment: .45);
    await shot('individual-iso');
    await tap(
      'collapse-history',
      finder: find.text('${entry.fields.length} fields'),
    );
    await waitFor(() => varied.evaluate().isEmpty);
    await tap('reuseRun');
    await waitFor(() => key('reuseFiles').hitTestable().evaluate().isNotEmpty);
    await shot('reuse-sheet');
    check(
      key('reusePhotos').hitTestable().evaluate().length == 1 &&
          key('reuseCurrent').evaluate().isEmpty,
      'history-choices',
    );
    await driver.tapAt(const Offset(24, 107));
    await waitFor(() => key('reuseFiles').evaluate().isEmpty);
    await tap('settingsDestinationBack');
    await waitFor(() => key('retentionDetails').evaluate().isNotEmpty);
    await driver.pump(const Duration(milliseconds: 550));
    await tap('settingsDestinationBack');
    await tap('settingsBackButton');
    await waitFor(() => key('browseFiles').hitTestable().evaluate().isNotEmpty);
    check(
      c.selected == null &&
          c.activity.entries.first.id == entry.id &&
          c.unconfirmedSaves.isEmpty &&
          !c.hasWorkToResume,
      'history-preserved',
    );
  }

  Future<void> setDefaultNames(NamingStyle choice) async {
    await tap('openSettings');
    await tap('editingDefaults');
    await waitFor(() => key('defaultCamera').evaluate().isNotEmpty);
    await driver.pump(const Duration(milliseconds: 550));
    await revealPreference(key('defaultNames'));
    await tap('defaultNames');
    await chooseNaming(choice.label);
    await waitFor(() => c.preferences.names.style == choice);
    await tap('settingsDestinationBack');
    await tap('settingsBackButton');
    await waitFor(() => key('browseFiles').hitTestable().evaluate().isNotEmpty);
  }

  Future<void> repairBatchName() async {
    await waitFor(
      () => !c.busy && key('repairNames').hitTestable().evaluate().length == 1,
    );
    check(key('processCopy').evaluate().isEmpty && c.isBatchMode, 'held-names');
    await shot('invalid-name');
    await tap('repairNames');
    await waitFor(
      () => find
          .textContaining('Use a shorter name without paths')
          .evaluate()
          .isNotEmpty,
    );
    await shot('remedy');
    await chooseNaming(NamingStyle.camera.label);
    await tap('undoEdit');
    await waitFor(() => key('repairNames').evaluate().length == 1);
    await tap('redoEdit');
    await waitFor(() => key('primaryeditAction').evaluate().length == 1);
    check(
      c.preferences.names.style == NamingStyle.original,
      'preserved-default',
    );
    await shot('repaired');
  }

  Future<void> stageOneException() async {
    const fileName = 'Pair..A.png';
    final imported = c.sessions
        .where((s) => c.batchSelection.contains(s.id))
        .toList();
    check(
      imported.length == 2 && imported.every((s) => s.displayName == fileName),
      'duplicate-source',
    );
    final first = imported.singleWhere(
      (s) => s.inspection.structure['width'] == '1125',
    );
    final position = c.batchSelection.toList().indexOf(first.id) + 1;
    final label = '$position · $fileName';
    check(
      find
                  .descendant(
                    of: key('reviewFile-${first.id}'),
                    matching: find.text(label),
                  )
                  .evaluate()
                  .length ==
              1 &&
          find.text('${3 - position} · $fileName').evaluate().length == 1,
      'separate-review',
    );
    await tap('open-file', finder: key('reviewFile-${first.id}'));
    await driver.pump(const Duration(milliseconds: 500));
    await tap('customize', finder: key('editFile-${first.id}'));
    await waitFor(() => key('useExceptions').evaluate().isNotEmpty);
    await driver.pump(const Duration(milliseconds: 500));
    check(find.text(label).evaluate().length == 1, 'separate-exception');
    final search = find.byWidgetPredicate(
      (w) => w is TextField && w.decoration?.hintText == 'Find a field',
    );
    Future<void> type(Finder field, String text, String stageName) async {
      await tap(stageName, finder: field);
      await driver.pump(const Duration(milliseconds: 420));
      final input = driver.state<EditableTextState>(
        find.descendant(of: field, matching: find.byType(EditableText)),
      );
      input.updateEditingValue(
        TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: text.length),
        ),
      );
      await driver.pump(const Duration(milliseconds: 370));
      check(input.widget.controller.text == text, 'typed-$stageName');
      await shot('$stageName-typing');
      FocusManager.instance.primaryFocus?.unfocus();
      await driver.pump(const Duration(milliseconds: 500));
    }

    await type(search, 'ISO', 'field-search');
    await tap('exceptionMode-iso');
    await driver.pump(const Duration(milliseconds: 580));
    await tap('set-iso', finder: find.text('Set value').last);
    await driver.pump(const Duration(milliseconds: 580));
    final field = key('exceptionValue-iso');
    await type(field, '65536', 'out-of-range');
    await tap('useExceptions');
    await waitFor(
      () => find.textContaining('ISO must be between').evaluate().isNotEmpty,
    );
    await shot('invalid-iso');
    await type(field, '2101', 'correct-iso');
    await tap('useExceptions');
    await waitFor(
      () =>
          key('useExceptions').evaluate().isEmpty &&
          !c.busy &&
          find.textContaining(' · Custom').evaluate().length == 1,
    );
    await shot('exception-review');
    await tap('returnToEdit');
    await waitFor(() => find.text('1 file customized').evaluate().isNotEmpty);
    await shot('exception-scope');
    await tap('primaryeditAction');
    await waitFor(() => key('primaryreviewAction').evaluate().isNotEmpty);
    check(
      find.textContaining(' · Custom').evaluate().length == 1,
      'only-one-exception',
    );
    await shot('rechecked-exception');
  }

  Future<void> repeatedBatches() async {
    final delayed = c.bridge as _DelayedReply;
    final all = <String>{for (final s in c.sessions) s.id};
    final archive = <Map<String, Object?>>[];
    for (final group in ['odd', 'conflict', 'custom', 'clock']) {
      final custom = group == 'custom';
      if (custom) await setDefaultNames(NamingStyle.original);
      final cancel = group == 'conflict';
      final count = cancel ? 4 : 2;
      final sink = custom
          ? 'individual'
          : group == 'clock'
          ? 'timed'
          : cancel
          ? 'saved'
          : 'copies';
      final theme = cancel || custom ? 'dark' : 'light';
      final start = delayed.committed;
      final started = all.length;
      stage('import-$group');
      file('source').writeAsStringSync(group);
      await tap('browseFiles');
      await waitFor(
        () =>
            !c.busy &&
            c.sessions.length == started + count &&
            key(custom ? 'repairNames' : 'primaryeditAction')
                .evaluate()
                .isNotEmpty,
      );
      if (custom) await repairBatchName();
      check(
        c.isBatchMode && c.pendingImport == null && c.selected != null,
        'new-$group',
      );
      final selected = c.selected!.id;
      await shot('$group-editor');
      await tap('openSettings');
      await tap('appearanceRow');
      await tap('theme-$theme', finder: key('appearance_$theme'));
      await waitFor(() => c.appearance == theme);
      await shot('$group-appearance');
      await tap('settingsDestinationBack');
      await tap('settingsBackButton');
      await waitFor(
        () => key('primaryeditAction').hitTestable().evaluate().isNotEmpty,
      );
      check(
        c.selected?.id == selected && c.isBatchMode && c.appearance == theme,
        'retained-$group',
      );
      await shot('$group-return');
      if (group == 'clock') await stageClockEdits();
      await tap('primaryeditAction');
      await waitFor(() => key('primaryreviewAction').evaluate().isNotEmpty);
      await shot('$group-review');
      if (custom) await stageOneException();
      final held = Completer<void>();
      final release = Completer<void>();
      if (cancel) {
        delayed.stopAt = start + 2;
        delayed.onHeld = () async {
          held.complete();
          await release.future.timeout(const Duration(seconds: 130));
        };
      }
      await tap('primaryreviewAction');
      stage('start-$group');
      if (cancel) {
        try {
          await waitFor(
            () =>
                held.isCompleted &&
                c.queueRunningCount == 1 &&
                key('cancel').evaluate().isNotEmpty,
            seconds: 100,
          );
          check(
            c.queue.length == count &&
                c.queueCompletedCount == 1 &&
                c.queueWaitingCount == 2,
            'half-committed',
          );
          await Scrollable.ensureVisible(
            key('cancel').evaluate().single,
            alignment: .5,
          );
          await waitFor(
            () => key('cancel').hitTestable().evaluate().length == 1,
          );
          await shot('before-cancel');
          await driver.tap(key('cancel'));
          await waitFor(() => c.cancellationRequested);
          await shot('stop-request');
        } finally {
          release.complete();
        }
        stage('reconcile');
        await waitFor(
          () => !c.busy && key('openRecovery').evaluate().isNotEmpty,
        );
        await shot('stop-complete');
        check(
          c.queueCompletedCount == 1 &&
              c.queueWaitingCount == 2 &&
              c.queueAttentionCount == 1 &&
              c.completedCopies.length == 1,
          'delayed-receipt',
        );
        final plans = [for (final r in c.queue) r.planId];
        final names = [for (final r in c.queue) r.reservedName];
        await tap('openRecovery');
        await waitFor(() => find.text('Check copy').evaluate().isNotEmpty);
        await shot('stop-held');
        await tap('check-existing', finder: find.text('Check copy'));
        await waitFor(() => !c.busy && c.queueCompletedCount == 2);
        check(
          c.completedCopies.length == 2 &&
              c.queueWaitingCount == 2 &&
              delayed.committed == start + 2 &&
              c.queueAttentionCount == 0,
          'verified-existing',
        );
        await shot('stop-verified');
        await tap('resumeWaiting');
        stage('finish-series');
        await waitFor(
          () => !c.busy && c.queueCompletedCount == count,
          seconds: 120,
        );
        check(
          c.queue.asMap().entries.every(
            (e) =>
                e.value.planId == plans[e.key] &&
                e.value.reservedName == names[e.key],
          ),
          'stable-plan',
        );
        await shot('stop-resumed');
        await tap('close-recovery', finder: find.byTooltip('Back').last);
        await waitFor(
          () => key('backToHome').hitTestable().evaluate().length == 1,
        );
      }
      await waitFor(
        () => !c.busy && c.queueCompletedCount == count,
        seconds: 120,
      );
      final copies = c.completedCopies;
      check(
        !c.hasWorkToResume &&
            copies.length == count &&
            c.queue.length == count &&
            delayed.committed == start + count &&
            c.queue.every(
              (r) =>
                  r.attempt == 1 &&
                  r.matches(copies.singleWhere((s) => s.id == r.sessionId)),
            ) &&
            copies.every((s) => all.add(s.id)) &&
            all.length == c.sessions.length,
        'exact-$group',
      );
      await shot('$group-finished');
      file('sink').writeAsStringSync(sink);
      await c.deliverCopies(
        Destination.files,
        copies,
        acknowledgedIds: {
          for (final s in copies)
            if (s.processing!.integrity.needsAcknowledgment) s.processing!.id,
        },
      );
      check(
        copies.every(
              (s) =>
                  c.receipts
                      .where(
                        (r) =>
                            r.output == s.processing!.id &&
                            r.outcome == SaveOutcome.saved &&
                            r.destination == Destination.files,
                      )
                      .length ==
                  1,
            ) &&
            c.unconfirmedSaves.isEmpty,
        'one-each-$group',
      );
      archive.addAll([
        for (final s in copies)
          {
            'group': group,
            'plan': c.queue.singleWhere((r) => r.sessionId == s.id).planId,
            'processing': s.processing!.id,
            'id': s.id,
            'name': s.processing!.outputDisplayName,
            'kind': s.inspection.kind.name,
            'digest': s.processing!.outputDigest,
            'source': s.sourceDigest,
            'status': s.processing!.integrity.status.name,
            'patch': c.queue
                .singleWhere((r) => r.sessionId == s.id)
                .patch
                .toMap(),
            'limitations': s.processing!.integrity.limitations,
            'unavailable': [
              for (final k in s.processing!.integrity.checks)
                if (k.status == 'notChecked') k.name,
            ],
            'rejected': [
              for (final k in s.processing!.integrity.checks)
                if (k.status == 'failed' || k.status == 'warning') k.name,
            ],
          },
      ]);
      file('multi.json').writeAsStringSync(jsonEncode(archive), flush: true);
      await shot('$group-saved');
      await goHome();
      await shot('$group-home');
      if (custom) {
        await inspectHistory();
        await setDefaultNames(NamingStyle.camera);
      }
    }
    check(
      archive.length == 10 &&
          c.sessions.length == 13 &&
          c.appearance == 'light' &&
          !c.hasWorkToResume,
      'batch-series',
    );
  }

  Future<void> assignNames() async {
    await tap('manualEditing');
    await waitFor(() => key('editFilenames').evaluate().length == 1);
    await driver.pump(const Duration(milliseconds: 520));
    await tap('editFilenames');
    await waitFor(() => key('nameStyle').evaluate().length == 1);
    await shot('names');
    Future<void> select(String label, String stageName) async {
      await tap('nameStyle');
      await driver.pump(const Duration(milliseconds: 650));
      await tap(stageName, finder: find.text(label).last);
      await driver.pump(const Duration(milliseconds: 650));
    }

    Finder named(String label) => find.byWidgetPredicate(
      (w) => w is TextField && w.decoration?.labelText == label,
    );
    Future<void> change(String label, String value, String stageName) async {
      final target = named(label);
      await tap(stageName, finder: target);
      await driver.pump(const Duration(milliseconds: 550));
      final editable = find.descendant(
        of: target,
        matching: find.byType(EditableText),
      );
      final state = driver.state<EditableTextState>(editable);
      state.updateEditingValue(
        TextEditingValue(
          text: value,
          selection: TextSelection.collapsed(offset: value.length),
        ),
      );
      await driver.pump(const Duration(milliseconds: 550));
      check(state.widget.controller.text == value, 'typed-$stageName');
    }

    await select('Sequential', 'counter');
    await change('Starting number', '', 'empty-counter');
    await shot('empty');
    check(find.textContaining('999999999').evaluate().isNotEmpty, 'validation');
    final close = find.byTooltip('Dismiss keyboard');
    if (close.evaluate().isNotEmpty) {
      await tap('dismiss-pad', finder: close);
    } else {
      FocusManager.instance.primaryFocus?.unfocus();
    }
    await driver.pump(const Duration(milliseconds: 650));
    await select('Random numbers', 'unused-count');
    check(
      driver.widget<MainAction>(key('saveNames')).onPressed != null &&
          named('Starting number').evaluate().isEmpty,
      'hidden-input',
    );
    await shot('random');
    await select('Sequential', 'use-sequence');
    await change('Starting number', '41', 'first-number');
    await change('Prefix', 'Lab_', 'set-prefix');
    await shot('typing-prefix');
    FocusManager.instance.primaryFocus?.unfocus();
    await driver.pump(const Duration(milliseconds: 600));
    await shot('planned');
    await tap('saveNames');
    await waitFor(() => !c.busy && key('nameStyle').evaluate().isEmpty);
    await tap('collapse', finder: find.text('Manual editing'));
    await driver.pump(const Duration(milliseconds: 600));
    event('named');
  }

  Future<void> inspectSavedPlan() async {
    await tap('open-menu', finder: find.byTooltip('Batch options'));
    await shot('options');
    await tap('show-plan', finder: find.text('Review settings'));
    await waitFor(() => find.text('Batch settings').evaluate().isNotEmpty);
    await shot('saved-plan');
    final first = find.text(c.queue.first.reservedName!).last;
    await tap('expand-plan', finder: first);
    await waitFor(() => find.byType(SelectableText).evaluate().isNotEmpty);
    await shot('expanded-plan');
    check(
      find
          .byType(SelectableText)
          .evaluate()
          .any((e) => (e.widget as SelectableText).data == 'Apple'),
      'rendered-make',
    );
    await tap('close-plan', finder: first);
    await waitFor(() => find.byType(SelectableText).evaluate().isEmpty);
    await tap('reopen-plan', finder: first);
    await waitFor(() => find.byType(SelectableText).evaluate().isNotEmpty);
    final values = find.byType(SelectableText);
    await Scrollable.ensureVisible(
      values.first.evaluate().single,
      alignment: .3,
      duration: const Duration(milliseconds: 350),
    );
    await shot('reopened-plan');
    Navigator.of(values.first.evaluate().single).pop();
    await waitFor(() => find.text('Batch settings').evaluate().isEmpty);
    event('checked-plan');
  }

  Future<void> checkpoint() async {
    check(
      c.sessions.isEmpty && c.appearance == 'dark' && !c.automaticSave,
      'upgrade',
    );
    stage('configure');
    final model = (await loadCameraProfiles()).firstWhere(
      (p) => p.id == 'apple-iphone-15-pro-max',
    );
    check(
      await c.saveCameras(
        CameraLibrary(primary: model.id, lens: model.cameras.first.id),
      ),
      'save-device',
    );
    await c.savePreset(
      'Lab',
      MetadataPatch(values: {'make': 'Apple', 'model': model.model}),
      recipe: ProfileRecipe(
        model.id,
        model.cameras.first.id,
        const RandomizationSettings(),
        overrides: MetadataPatch(values: {'software': 'Studio QA 2.0'}),
      ),
    );
    check(c.presets.length == 1, 'create-recipe');
    await c.changePreset(
      c.presets.single.revised(
        name: 'Studio',
        folder: 'Favorites',
        favorite: true,
      ),
    );
    await c.changePreference('preset', c.presets.single.id);
    check(c.defaultPreset?.name == 'Studio', 'modify-recipe');
    c.dismissMessage();
    file('source').writeAsStringSync('volume');
    await tap('browseFiles');
    await waitFor(
      () =>
          c.sessions.length == volumeCount &&
          !c.busy &&
          key('primaryeditAction').evaluate().isNotEmpty,
      seconds: 240,
    );
    check(c.pendingImport == null && c.isBatchMode, 'volume-imported');
    await waitFor(
      () => find.text('Default preset · Studio').evaluate().isNotEmpty,
    );
    check(
      find.textContaining('couldn’t be applied').evaluate().isEmpty,
      'applied-studio',
    );
    check(
      c.sessions.map((s) => s.displayName).toSet().length < volumeCount,
      'same-name',
    );
    check(c.sessions.any((s) => s.displayName.contains('東京')), 'international');
    await shot('editor');
    if (phase == 'checkpoint') await assignNames();
    await c.setAppearance('light');
    await shot('light');
    await tap('primaryeditAction');
    await waitFor(() => key('primaryreviewAction').evaluate().isNotEmpty);
    await shot('review');
    if (phase == 'profile') {
      await foregroundBatch();
      return;
    }
    var notified = false;
    (c.bridge as _DelayedReply).onHeld = () async {
      if (!notified && c.queueCompletedCount >= 3 && c.queueRunningCount == 1) {
        notified = true;
        file('plan.json').writeAsStringSync(
          jsonEncode(c.queue.map((r) => r.toMap()).toList()),
          flush: true,
        );
        event('interrupt', c.queueCompletedCount);
      }
      await Future<void>.delayed(const Duration(seconds: 210));
      throw TimeoutException('Lost reply test was not interrupted');
    };
    await tap('primaryreviewAction');
    stage('begin-writes');
    await waitFor(
      () => notified || (!c.busy && c.queue.isNotEmpty),
      seconds: 175,
    );
    // The parent must terminate this process while more jobs are outstanding.
    await Future<void>.delayed(const Duration(seconds: 195));
    throw TimeoutException('Process not interrupted');
  }

  // On restart only the interrupted commit has been read back in this
  // process. Enter through Settings and recheck its three older siblings
  // without asking for permission to save or launching a second edit.
  Future<void> reviewRestoredCopies() async {
    final ready = c.completedCopies;
    final outputs = {for (final s in ready) s.id: s.processing!.id};
    final attempts = [for (final row in c.queue) row.attempt];
    final receipts = c.receipts.length;
    check(
      ready.length == 4 &&
          ready.where((s) => s.processing!.needsRecheck).length == 3,
      'deferred-readback',
    );
    await tap('openSettings');
    await tap('localProjectsRow');
    await waitFor(
      () => key('resumeStoredBatch').hitTestable().evaluate().length == 1,
    );
    await shot('projects-resume');
    await tap('resumeStoredBatch');
    await waitFor(
      () => key('exportReadyBatchCopies').hitTestable().evaluate().length == 1,
    );
    await shot('reopened-results');
    check(
      c.batchSelection.length == 50 &&
          find.text('Check copies').evaluate().length == 1 &&
          find.textContaining('Check before saving').evaluate().isNotEmpty,
      'pending-results',
    );
    await tap('exportReadyBatchCopies');
    await waitFor(
      () => find.text('Check selected copies').evaluate().isNotEmpty,
    );
    await shot('before-recheck');
    await tap('deliverSelection');
    await waitFor(
      () =>
          !c.busy &&
          c.completedCopies.every((s) => !s.processing!.needsRecheck) &&
          find.text('Check selected copies').evaluate().isEmpty,
    );
    await shot('after-recheck');
    final checked = c.completedCopies;
    final button =
        key('deliverSelection').evaluate().single.widget as MainAction;
    check(
      checked.length == 4 &&
          checked.every((s) => outputs[s.id] == s.processing!.id) &&
          (!checked.any((s) => s.processing!.integrity.needsAcknowledgment) ||
              button.onPressed == null) &&
          c.receipts.length == receipts &&
          c.queueWaitingCount == 46 &&
          c.queueCompletedCount == 4 &&
          c.queue.asMap().entries.every(
            (e) => attempts[e.key] == e.value.attempt,
          ),
      'readback-without-save',
    );
    Navigator.of(key('deliverSelection').evaluate().single).pop();
    await waitFor(() => key('backToHome').hitTestable().evaluate().length == 1);
    await driver.pump(const Duration(milliseconds: 480));
    check(
      find.text('Check copies').evaluate().isEmpty &&
          key('acknowledgeBatchExport')
              .evaluate()
              .every((e) => (e.widget as CheckboxListTile).value == false),
      'fresh-review',
    );
    await tap('backToHome');
    await waitFor(() => c.selected == null && !c.isBatchMode);
  }

  Future<void> recover() async {
    check(
      c.defaultPreset?.favorite == true &&
          c.defaultPreset?.name == 'Studio' &&
          c.appearance == 'light',
      'persisted',
    );
    final saved = (jsonDecode(file('plan.json').readAsStringSync()) as List)
        .map(QueueItem.decode)
        .toList();
    void frozen(String point) {
      check(
        saved.length == 50 && c.queue.length == 50 && c.sessions.length == 50,
        'length-$point',
      );
      for (var i = 0; i < saved.length; i++) {
        final a = saved[i], b = c.queue[i];
        if (a.sessionId != b.sessionId ||
            a.planId != b.planId ||
            a.reservedName != b.reservedName ||
            a.sourceDigest != b.sourceDigest ||
            !a.patch.equivalent(b.patch) ||
            (a.processingId != null &&
                (b.processingId != a.processingId || b.attempt != a.attempt))) {
          event('index', i);
          check(false, 'frozen-$point');
        }
      }
      check(
        c.queue.map((r) => r.reservedName).toSet().length == 50,
        'distinct-$point',
      );
    }

    frozen('restart');
    event('recovered', c.queueCompletedCount);
    check(
      c.queueCompletedCount == 4 &&
          c.queueWaitingCount == 46 &&
          c.queueAttentionCount == 0,
      'unfinished',
    );
    await reviewRestoredCopies();
    frozen('readback');
    await tap('resumeHome');
    await waitFor(() => key('resumeWaiting').evaluate().isNotEmpty);
    await shot('interrupted');
    await inspectSavedPlan();
    frozen('review');
    await tap('resumeWaiting');
    await waitFor(() => c.canPause && c.queueRunningCount == 1);
    await shot('resuming', settled: false);
    await tapPause();
    await waitFor(() => !c.busy);
    check(c.queueWaitingCount > 0 && c.queueAttentionCount == 0, 'paused');
    await shot('paused');
    await tap('resumeWaiting');
    stage('finish-writes');
    await waitFor(() => !c.busy && c.queueWaitingCount == 0, seconds: 600);
    await shot('finished');
    check(
      c.queueCompletedCount == 50 && c.queueAttentionCount == 0,
      'processed-all',
    );
    frozen('after');
    await exportBatch();
  }

  // Use a real simulator background/foreground cycle while the fourth write
  // is outstanding. Keep the post-commit reply pending until iOS has paused.
  Future<void> foregroundBatch() async {
    var left = false;
    var returned = false;
    final observer = AppLifecycleListener(
      onPause: () {
        left = true;
        event('background', c.queueCompletedCount);
      },
      onResume: () {
        if (left) {
          returned = true;
          event('foreground', c.queueCompletedCount);
        }
      },
    );
    try {
      (c.bridge as _DelayedReply).onHeld = () async {
        check(
          c.queueCompletedCount == 3 && c.queueRunningCount == 1,
          'left-mid-batch',
        );
        file('plan.json').writeAsStringSync(
          jsonEncode(c.queue.map((r) => r.toMap()).toList()),
          flush: true,
        );
        event('leave', c.queueCompletedCount);
        final deadline = watch.elapsedMilliseconds + 180000;
        while (!returned && watch.elapsedMilliseconds < deadline) {
          await Future<void>.delayed(const Duration(milliseconds: 110));
        }
        check(left && returned, 'real-lifecycle');
      };
      await tap('primaryreviewAction');
      await waitFor(() => !c.busy && returned, seconds: 260);
      check(
        c.queueCompletedCount == 4 &&
            c.queueWaitingCount == volumeCount - 4 &&
            c.notice?.contains('background') == true &&
            !c.pauseRequested &&
            c.queueFailedCount == 0,
        'paused-background',
      );
      await waitFor(() => key('retryUnfinishedBatch').evaluate().length == 1);
      await shot('interrupted');
      // Measure the actual resumed writes even on a cold Instruments host.
      // A failed attachment still runs the batch and fails the outer check.
      event('start-trace', c.queueCompletedCount);
      final trigger = file('sampling-ready');
      await waitFor(trigger.existsSync, seconds: 90);
      event(
        trigger.readAsStringSync() == 'active' ? 'sampling' : 'missed-trace',
        c.queueCompletedCount,
      );
      await tap('retryUnfinishedBatch');
      event('continuing', c.queueCompletedCount);
      var completed = c.queueCompletedCount;
      final limit = watch.elapsedMilliseconds + 540000;
      while ((c.busy || completed < volumeCount) &&
          watch.elapsedMilliseconds < limit) {
        await driver.pump(const Duration(milliseconds: 110));
        if (c.queueCompletedCount != completed) {
          check(
            completed < c.queueCompletedCount && c.queueFailedCount == 0,
            'monotonic',
          );
          completed = c.queueCompletedCount;
          event('durable', completed);
        }
        if (uiIssue || c.error != null || c.statePersistenceError != null) {
          throw StateError('Resuming');
        }
      }
      check(
        !c.busy &&
            c.queueCompletedCount == volumeCount &&
            !c.hasWorkToResume &&
            c.queue.every((q) => q.attempt == 1),
        'single-attempt',
      );
      await shot('completed');
      await exportBatch();
    } finally {
      observer.dispose();
    }
  }

  Future<void> exportBatch() async {
    stage('recheck');
    final pending = c.sessions
        .where((s) => s.processing?.needsRecheck == true)
        .toList();
    if (pending.isNotEmpty) await c.checkRecoveredCopies(pending);
    final copies = c.completedCopies;
    check(
      copies.length == volumeCount &&
          copies.every((s) => !s.processing!.integrity.hasMismatch),
      'exportable',
    );
    check(
      c.queue.every(
        (r) =>
            r.patch.values['model'] == 'iPhone 15 Pro Max' &&
            r.patch.values['iso'] != null &&
            r.patch.values['make'] == 'Apple',
      ),
      'camera-plan',
    );
    check(
      c.queue.map((r) => r.patch.values['iso']).toSet().length == 1,
      'shared-iso',
    );
    file('plans.json').writeAsStringSync(
      jsonEncode([
        for (final s in copies)
          {
            'id': s.id,
            'name': s.processing!.outputDisplayName,
            'kind': s.inspection.kind.name,
            'digest': s.processing!.outputDigest,
            'source': s.sourceDigest,
            'status': s.processing!.integrity.status.name,
            'patch': c.queue
                .singleWhere((r) => r.sessionId == s.id)
                .patch
                .toMap(),
            'limitations': s.processing!.integrity.limitations,
            'unavailable': [
              for (final k in s.processing!.integrity.checks)
                if (k.status == 'notChecked') k.name,
            ],
            'rejected': [
              for (final k in s.processing!.integrity.checks)
                if (k.status == 'failed' || k.status == 'warning') k.name,
            ],
          },
      ]),
      flush: true,
    );
    final acknowledged = {
      for (final item in copies)
        if (item.processing!.integrity.needsAcknowledgment) item.processing!.id,
    };
    Future<void> sendTo(
      String sink, {
      Destination to = Destination.files,
    }) async {
      stage('send-$sink');
      file('sink').writeAsStringSync(sink);
      await c.deliverCopies(to, copies, acknowledgedIds: acknowledged);
    }

    await sendTo('reject');
    check(
      c.error != null &&
          c.receipts
                  .where(
                    (r) =>
                        r.destination == Destination.files &&
                        r.outcome == SaveOutcome.failed,
                  )
                  .length ==
              volumeCount,
      'failed-provider',
    );
    await shot('failure');
    if (phase == 'restart') {
      check(
        find.text('Review saves').evaluate().length == 1 &&
            find.text('$volumeCount saves failed').evaluate().length == 1 &&
            find
                    .text('$volumeCount of $volumeCount processed')
                    .evaluate()
                    .length ==
                1 &&
            find.textContaining('Files · Save failed').evaluate().isNotEmpty &&
            find
                .byWidgetPredicate(
                  (w) => w is Icon && w.semanticLabel == 'Ready',
                )
                .evaluate()
                .isEmpty,
        'failed-save-feedback',
      );
    }
    c.dismissMessage();
    file('sink').writeAsStringSync('copies');
    stage('export');
    await Future.wait([
      for (var i = 0; i < 4; i++)
        c.deliverCopies(
          Destination.files,
          copies,
          acknowledgedIds: acknowledged,
        ),
    ]);
    check(
      c.error == null &&
          c.receipts
                  .where(
                    (r) =>
                        r.destination == Destination.files &&
                        r.outcome == SaveOutcome.saved,
                  )
                  .length ==
              volumeCount,
      'retried-once',
    );
    if (phase == 'restart') {
      await waitFor(
        () =>
            find.text('Save options').evaluate().isNotEmpty &&
            find.textContaining('Files · Saved').evaluate().isNotEmpty,
      );
      check(
        find.text('Review saves').evaluate().isEmpty &&
            find.textContaining('Files · Save failed').evaluate().isEmpty,
        'recovered-save-feedback',
      );
    }
    await sendTo('copies');
    check(
      c.error != null &&
          c.receipts
                  .where(
                    (r) =>
                        r.destination == Destination.files &&
                        r.outcome == SaveOutcome.saved,
                  )
                  .length ==
              volumeCount,
      'duplicate-prevented',
    );
    c.dismissMessage();
    if (phase == 'restart') {
      await exportThroughReview(copies, acknowledged);
    } else {
      await sendTo('bundle', to: Destination.archive);
    }
    check(
      c.error == null &&
          c.receipts
                  .where(
                    (r) =>
                        r.destination == Destination.archive &&
                        r.outcome == SaveOutcome.saved,
                  )
                  .length ==
              volumeCount &&
          c.unconfirmedSaves.isEmpty,
      'zip-saved',
    );
    await shot('saved');
  }

  Future<void> exportThroughReview(
    List<MediaSession> copies,
    Set<String> incomplete,
  ) async {
    await tap('saveReady');
    await waitFor(() => key('chooseDestination').evaluate().length == 1);
    await shot('destination');
    await tap('clear-all', finder: find.text('Clear selection'));
    await waitFor(() => find.text('0 copies selected').evaluate().isNotEmpty);
    bool enabled() =>
        driver.widget<MainAction>(key('deliverSelection')).onPressed != null;
    check(!enabled(), 'empty-held');
    await tap('restore-all', finder: find.text('Select all'));
    await waitFor(() => find.text('50 copies selected').evaluate().isNotEmpty);
    check(!enabled() && incomplete.isNotEmpty, 'limited-held');
    await tap('chooseDestination');
    await shot('destinations');
    await tap('archive-option', finder: key('pick_archive'));
    await waitFor(() => find.text('ZIP archive').evaluate().length == 1);
    await shot('archive');
    final list = find
        .descendant(
          of: find.byType(ListView),
          matching: find.byType(Scrollable),
        )
        .first;
    var count = 0;
    for (final copy in copies) {
      final id = copy.processing!.id;
      if (!incomplete.contains(id)) continue;
      stage('show-limitation');
      final accept = key('acceptOutput_$id');
      if (accept.evaluate().isEmpty) {
        await driver.scrollUntilVisible(
          accept,
          320,
          scrollable: list,
          maxScrolls: 30,
          duration: const Duration(milliseconds: 110),
        );
      }
      check(!enabled(), 'not-all-accepted');
      if (count == 0) {
        await Scrollable.ensureVisible(
          accept.evaluate().single,
          alignment: .65,
          duration: const Duration(milliseconds: 220),
        );
        await shot('partial-check');
      }
      await tap('accept', finder: accept);
      await driver.pump(const Duration(milliseconds: 180));
      check(driver.widget<CheckboxListTile>(accept).value == true, 'accepted');
      count++;
    }
    check(count == incomplete.length && enabled(), 'reviewed-all');
    event('accepted', count);
    file('sink').writeAsStringSync('bundle');
    await shot('accepted');
    await tap('deliverSelection');
    if (c.preferences.confirmSave) await tap('confirmDelivery');
    await waitFor(
      () =>
          !c.busy &&
          c.receipts
                  .where(
                    (r) =>
                        r.destination == Destination.archive &&
                        r.outcome == SaveOutcome.saved,
                  )
                  .length ==
              50,
      seconds: 180,
    );
    await shot('zip-confirmed');
    await tap('deliverSelection');
    await waitFor(() => key('confirmDelivery').evaluate().length == 1);
    check(
      find.text('Send another copy?').evaluate().isNotEmpty,
      'repeat-guard',
    );
    await shot('duplicate');
    await tap('cancel-repeat', finder: find.text('Cancel').last);
    await waitFor(() => key('confirmDelivery').evaluate().isEmpty);
    await driver.pump(const Duration(milliseconds: 420));
    check(!c.busy && c.error == null, 'repeat-dismissed');
    Navigator.of(key('deliverSelection').evaluate().single).pop();
    await waitFor(() => key('saveReady').evaluate().isNotEmpty);
    await waitFor(
      () =>
          find.text('Save options').evaluate().isNotEmpty &&
          find.textContaining('ZIP archive · Saved').evaluate().isNotEmpty,
    );
    check(
      find
          .textContaining('Review unchecked details before saving')
          .evaluate()
          .isEmpty,
      'stale-batch-review',
    );
    event('reviewed-zip');
  }

  Future<void> tapPause() async {
    stage('pause-request');
    final button = key('pauseBatch');
    await waitFor(() => button.hitTestable().evaluate().length == 1);
    await driver.tap(button);
  }
}
