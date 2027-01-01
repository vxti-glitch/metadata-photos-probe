// Dart · simulator_flow.dart · Flutter · simulator-only editor journey
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show listEquals, setEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/camera/library.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/editor_app.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/license_gate.dart';
import 'package:metadata_editor/main.dart' as production;
import 'package:metadata_editor/media_bridge.dart';
import 'package:metadata_editor/media_models.dart' show MediaKind;
import 'package:metadata_editor/workspace/delivery.dart';

import 'qa/driven.dart';
import 'simulator_fields.dart';

// The default simulator launch still tests the unmodified activation screen.
void main() {
  if (Platform.isIOS && Platform.environment.containsKey('EDITOR_QA_DRIVE')) {
    unawaited(driveDisposableApp());
  } else {
    production.main();
  }
}

const _control = MethodChannel('editor.qa.control.v1');

@pragma('vm:entry-point')
Future<void> exerciseEditor() async {
  final binding = WidgetsFlutterBinding.ensureInitialized();
  final flow = _Flow(LiveWidgetController(binding));
  final previous = FlutterError.onError;
  FlutterError.onError = (details) {
    flow.uiFailure ??= details.exceptionAsString();
    previous?.call(details);
  };
  try {
    for (var i = 0; i < 40; i++) {
      try {
        if (await _control.invokeMethod<bool>('start') == true) break;
      } on MissingPluginException {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
    await flow.run();
    await _control.invokeMethod<void>(
      'passed',
      'single=1 mixed=${flow.total} recovery=1 files=2 zip=1',
    );
  } catch (error, stack) {
    await _control.invokeMethod<void>(
      'failed',
      '${flow.stage} ${flow.description} $error ${stack.toString().split("\n").take(5).join(" ")}',
    );
  } finally {
    FlutterError.onError = previous;
  }
}

class _Flow {
  _Flow(this.driver);
  final LiveWidgetController driver;
  EditorController? current;
  EditorController get c => current!;
  String stage = 'launch';
  String? uiFailure;
  int total = 0;

  String get description => current == null
      ? 'startup'
      : 'ready=${c.ready} busy=${c.busy} sessions=${c.sessions.length} '
            'status=${c.error} journal=${c.statePersistenceError} '
            'queue=${c.queue.map((r) => "${r.stage.name} ${r.message ?? ""}").join(",")}';

  Future<void> step(String label) async {
    stage = label;
    await _control.invokeMethod<void>('step', label);
  }

  void require(bool value, String message) {
    if (!value) throw StateError(message);
    if (uiFailure != null) throw StateError(uiFailure!);
  }

  Future<void> waitFor(bool Function() condition) async {
    final timer = Stopwatch()..start();
    do {
      await driver
          .pump(const Duration(milliseconds: 70))
          .timeout(const Duration(seconds: 12));
      require(
        c.error == null && c.statePersistenceError == null,
        'Editor reported a failure',
      );
      if (condition()) return;
    } while (timer.elapsed < const Duration(seconds: 45));
    throw TimeoutException('No progress at $stage');
  }

  Future<void> tap(String key) async {
    await step(key);
    final target = find.byKey(Key(key));
    await waitFor(() {
      final w = target.evaluate().singleOrNull?.widget;
      return w != null &&
          !c.busy &&
          (w is! ButtonStyleButton || w.onPressed != null);
    });
    await Scrollable.ensureVisible(target.evaluate().single, alignment: .5);
    await waitFor(() => target.hitTestable().evaluate().length == 1);
    await driver.tap(target);
  }

  Future<int> open(String workspace) async {
    await step(workspace);
    if (current != null) {
      runApp(const SizedBox.shrink());
      await driver.pump(const Duration(milliseconds: 220));
      c.dispose();
      current = null;
    }
    final count = (await _control.invokeMethod<int>('workspace', workspace))!;
    current = EditorController(NativeMediaBridge());
    runApp(
      MetadataEditorApp(
        controller: c,
        applicationBuilder: (_, child) => ZlarpLicenseGate(child: child!),
      ),
    );
    await waitFor(() => c.ready && !c.busy);
    require(!c.receiptIssue && c.damagedJobs == 0, 'Damaged startup data');
    for (final kind in MediaKind.values) {
      final expected = kind.isImage ? imageFields : videoFields;
      require(
        setEquals(c.capabilities!.fieldsFor(kind), expected),
        'Unsupported field list for ${kind.name}',
      );
    }
    if (workspace != 'resume') {
      require(c.sessions.isEmpty, 'Unexpected initial workspace');
      final model = (await loadCameraProfiles()).firstWhere(
        (p) => p.id == 'apple-iphone-15-pro-max',
      );
      require(
        await c.saveCameras(
          CameraLibrary(primary: model.id, lens: model.cameras.first.id),
        ),
        'Could not persist the chosen phone',
      );
      await c.setAppearance(workspace == 'single' ? 'light' : 'dark');
      await driver.pump(const Duration(milliseconds: 420));
    }
    return count;
  }

  Future<void> edit(int count, {bool pause = false}) async {
    await tap('browseFiles');
    await tap('primaryeditAction');
    require(
      c.sessions.length == count && c.isBatchMode == (count > 1),
      'Wrong file selection',
    );
    var stopped = false;
    void interrupt() {
      if (!stopped &&
          c.canPause &&
          c.queue.any((r) => r.stage == WorkStage.running)) {
        stopped = true;
        c.pauseForResources(memoryPressure: true);
      }
    }

    if (pause) c.addListener(interrupt);
    try {
      await tap('primaryreviewAction');
      await step('write $count');
      await waitFor(() => !c.busy && c.queue.isNotEmpty);
    } finally {
      if (pause) c.removeListener(interrupt);
    }
    require(c.queue.length == count && (!pause || stopped), 'Queue checkpoint');
    require(c.queueCompletedCount == (pause ? 1 : count), 'Execution count');
    if (pause) require(c.queueWaitingCount == count - 1, 'Paused jobs lost');
    for (final row in c.queue) {
      require(
        row.patch.values['model'] == 'iPhone 15 Pro Max' &&
            row.patch.values['make'] == 'Apple',
        'Camera not applied',
      );
      final item = c.sessions.firstWhere((s) => s.id == row.sessionId);
      if (item.inspection.kind.isImage) {
        require(
          row.patch.values.keys.toSet().containsAll({
            'iso',
            'exposureTime',
            'dateTimeOriginal',
          }),
          'Missing automatic image edits',
        );
      }
    }
  }

  Future<void> export(int count, Destination to) async {
    await step('export ${to.name}');
    final copies = c.completedCopies;
    require(
      copies.length == count && c.queue.every((r) => r.attempt == 1),
      'Missing or repeated output',
    );
    final outputs = {
      for (final item in copies)
        item.processing!.outputDisplayName!: item.processing!.outputDigest!,
    };
    require(outputs.length == count, 'Duplicate filenames');
    final ids = {for (final item in copies) item.processing!.id};
    final accepted = {
      for (final item in copies)
        if (item.processing!.integrity.needsAcknowledgment) item.processing!.id,
    };
    await c.deliverCopies(to, copies, acknowledgedIds: accepted);
    require(
      c.error == null && c.statePersistenceError == null && !c.receiptIssue,
      'Delivery failed',
    );
    require(
      c.receipts
              .where(
                (r) =>
                    ids.contains(r.output) &&
                    r.destination == to &&
                    r.outcome == SaveOutcome.saved,
              )
              .length ==
          count,
      'Missing delivery receipt',
    );
    if (to == Destination.files) {
      await _control.invokeMethod<void>('check', {
        'outputs': outputs,
        'plans': [
          for (final item in copies)
            {
              'name': item.processing!.outputDisplayName!,
              'digest': item.processing!.outputDigest!,
              'source': item.sourceDigest!,
              'kind': item.inspection.kind.name,
              'patch': c.queue
                  .singleWhere((row) => row.sessionId == item.id)
                  .patch
                  .toMap(),
              'status': item.processing!.integrity.status.name,
              'rejected': [
                for (final check in item.processing!.integrity.checks)
                  if (check.status == 'failed' || check.status == 'warning')
                    check.name,
              ],
              'unavailable': [
                for (final check in item.processing!.integrity.checks)
                  if (check.status == 'notChecked') check.name,
              ],
              'limitations': item.processing!.integrity.limitations,
            },
        ],
      });
    }
  }

  Future<void> run() async {
    require(await open('single') == 1, 'Missing screenshot');
    await edit(1);
    await export(1, Destination.files);
    total = await open('mixed');
    require(total >= 5, 'Missing formats');
    await edit(total, pause: true);
    final first = c.queue.first.processingId;
    final names = c.queue.map((r) => r.reservedName).toList();
    await open('resume');
    require(
      c.appearance == 'dark' &&
          c.queue.length == total &&
          c.queueWaitingCount == total - 1,
      'Restart state',
    );
    await step('resume unfinished');
    await c.resumeWaiting();
    require(
      c.error == null &&
          c.queueCompletedCount == total &&
          c.queue.first.processingId == first &&
          listEquals(names, c.queue.map((r) => r.reservedName).toList()),
      'Frozen plan changed on resume',
    );
    await step('verify recovered output');
    final pending = c.sessions
        .where((s) => s.processing?.needsRecheck == true)
        .toList();
    if (pending.isNotEmpty) await c.checkRecoveredCopies(pending);
    await export(total, Destination.files);
    await export(total, Destination.archive);
    await driver.pump(const Duration(milliseconds: 350));
    require(c.unconfirmedSaves.isEmpty, 'Unconfirmed delivery');
  }
}
