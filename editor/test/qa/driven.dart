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
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/workspace/delivery.dart';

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

class _Drive {
  _Drive(this.driver, this.phase, this.root);
  final LiveWidgetController driver;
  final c = EditorController(NativeMediaBridge());
  final String phase;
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
          .timeout(const Duration(seconds: 45));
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
    if (phase == 'checkpoint') {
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
      case 'checkpoint':
        await checkpoint();
      case 'restart':
        await recover();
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
          c.sessions.length == 50 &&
          !c.busy &&
          key('primaryeditAction').evaluate().isNotEmpty,
      seconds: 240,
    );
    check(c.pendingImport == null && c.isBatchMode, 'fifty-imported');
    check(
      c.sessions.map((s) => s.displayName).toSet().length < 50,
      'same-name',
    );
    check(c.sessions.any((s) => s.displayName.contains('東京')), 'international');
    await shot('editor');
    await c.setAppearance('light');
    await shot('light');
    await tap('primaryeditAction');
    await waitFor(() => key('primaryreviewAction').evaluate().isNotEmpty);
    await shot('review');
    var notified = false;
    void changed() {
      if (!notified && c.queueCompletedCount >= 3 && c.queueRunningCount == 1) {
        notified = true;
        file('plan.json').writeAsStringSync(
          jsonEncode(c.queue.map((r) => r.toMap()).toList()),
          flush: true,
        );
        event('interrupt', c.queueCompletedCount);
      }
    }

    c.addListener(changed);
    await tap('primaryreviewAction');
    stage('begin-writes');
    await waitFor(
      () => notified || (!c.busy && c.queue.isNotEmpty),
      seconds: 175,
    );
    // The parent must terminate this process while more jobs are outstanding.
    await Future<void>.delayed(const Duration(seconds: 24));
    throw TimeoutException('Process not interrupted');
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
      c.queueCompletedCount >= 3 &&
          c.queueWaitingCount > 0 &&
          c.queueAttentionCount == 0,
      'unfinished',
    );
    await tap('resumeHome');
    await waitFor(() => key('resumeWaiting').evaluate().isNotEmpty);
    await shot('interrupted');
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
    stage('recheck');
    final pending = c.sessions
        .where((s) => s.processing?.needsRecheck == true)
        .toList();
    if (pending.isNotEmpty) await c.checkRecoveredCopies(pending);
    final copies = c.completedCopies;
    check(
      copies.length == 50 &&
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
              50,
      'failed-provider',
    );
    await shot('failure');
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
              50,
      'retried-once',
    );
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
              50,
      'duplicate-prevented',
    );
    c.dismissMessage();
    await sendTo('bundle', to: Destination.archive);
    check(
      c.error == null &&
          c.receipts
                  .where(
                    (r) =>
                        r.destination == Destination.archive &&
                        r.outcome == SaveOutcome.saved,
                  )
                  .length ==
              50 &&
          c.unconfirmedSaves.isEmpty,
      'zip-saved',
    );
    await shot('saved');
  }

  Future<void> tapPause() async {
    stage('pause-request');
    final button = key('pauseBatch');
    await waitFor(() => button.hitTestable().evaluate().length == 1);
    await driver.tap(button);
  }
}
