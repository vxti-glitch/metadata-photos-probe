// Dart · simulator_flow.dart · Flutter · simulator-only editor journey
import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals, setEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/app_brand.dart';
import 'package:metadata_editor/camera/library.dart';
import 'package:metadata_editor/camera_profiles.dart';
import 'package:metadata_editor/editor_app.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/license_gate.dart';
import 'package:metadata_editor/main.dart' as production;
import 'package:metadata_editor/media_bridge.dart';
import 'package:metadata_editor/media_models.dart' show MediaKind;
import 'package:metadata_editor/workspace/delivery.dart';
import 'package:metadata_editor/workspace/inspection.dart';

import 'simulator_fields.dart';

// The default simulator launch still tests the unmodified activation screen.
void main() => production.main();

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

  Future<void> verifyRejectedRequests() async {
    const wire = MethodChannel(AppBrand.bridgeChannel);
    const unknown = '00000000-0000-4000-8000-000000000001';
    const output = '00000000-0000-4000-8000-000000000002';
    const copy = {
      'sessionId': unknown,
      'processingId': output,
      'acknowledgeIncomplete': true,
    };
    var rejected = 0;
    Future<void> reject(
      String name,
      Map<String, Object?> body, [
      String code = 'invalid_argument',
    ]) async {
      try {
        await wire
            .invokeMethod<Object?>(name, body)
            .timeout(const Duration(seconds: 8));
        throw StateError('Unexpected success on $name');
      } on PlatformException catch (error) {
        require(error.code == code, 'Wrong error on $name: ${error.code}');
        rejected++;
      }
    }

    for (final name in ['verifyOriginal', 'exportPreset', 'deleteSession']) {
      await reject(name, {});
    }
    await reject('openUrl', {'url': ''});
    for (final point in [(true, 0), (91, 0), (0, -181), (null, 0)]) {
      await reject('openLocationPicker', {
        'latitude': point.$1,
        'longitude': point.$2,
        'appearance': 'system',
      });
    }
    for (final attempt in [
      <String, Object?>{},
      {'receipt': 'invalid'},
      {'receipt': null},
    ]) {
      await reject('workspace.resolveDelivery', {
        'version': 2,
        'processingId': output,
        'kind': 'files',
        'decision': 'seen',
        ...attempt,
      });
    }
    await reject('process', {
      'sessionId': unknown,
      'patch': {'make': 'Apple', 'model': 'Test'},
    }, 'not_found');
    await reject('processMetadata', {
      'sessionId': unknown,
      'patch': {
        'values': {'make': 'Apple'},
        'removals': <String>[],
      },
    }, 'not_found');
    for (final name in ['exportFiles', 'shareFiles']) {
      await reject(name, copy, 'not_found');
      await reject('${name}Batch', {
        'items': [copy],
      }, 'not_found');
    }
    final sessions = await wire.invokeListMethod<Object?>('listSessions');
    require(
      sessions != null && sessions.isEmpty,
      'Rejected request changed workspace',
    );
    await _control.invokeMethod<void>('checkedHandoffs', rejected);
  }

  Future<void> validateWorkspaceChannels() async {
    final api = c.bridge as NativeMediaBridge;
    const wire = MethodChannel(AppBrand.bridgeChannel);
    await step('workspace contract');
    const names = [
      'executePlan',
      'acquire',
      'inspectTags',
      'inspectFiles',
      'inspectPhotos',
      'runDiagnostics',
      'checkUpdates',
      'openUpdate',
      'storageSnapshot',
      'deliver',
      'deliveryHistory',
      'resolveDelivery',
      'clearTemporary',
      'restoreVersion',
      'inspectOutput',
      'reserveFilenames',
      'writeDocument',
      'shareDocument',
      'readDocument',
      'verifyReceipt',
      'reconnectOriginal',
    ];
    for (final name in names) {
      for (final bad in [
        {'version': 1},
        {'version': true},
        {'version': 2, 'unexpected': 0},
      ]) {
        try {
          await wire.invokeMethod<Object?>('workspace.$name', bad);
          throw StateError('Malformed contract accepted $name');
        } on PlatformException catch (error) {
          require(
            error.code == 'invalid_argument',
            'Wrong argument mapping $name',
          );
        }
      }
    }
    await verifyRejectedRequests();
    await step('disposable diagnostics');
    final checks = await api.runDiagnostics();
    for (final key in [
      'Temporary storage',
      'Workspace database',
      'JPEG write and readback',
    ]) {
      require(checks.rows[key] == 'Passed', 'Failed $key');
    }
    require(
      checks.rows['Zlarp connection'] == 'NET-01 · Wait and retry',
      'Controlled service status',
    );
    require(
      checks.rows['Editable formats'] == 'JPEG, HEIC, PNG, MP4, MOV',
      'Diagnostic capability intersection',
    );
    final published = await api.checkUpdates();
    require(
      published.status == 'published' && published.tag == '2.1.0+321',
      'Controlled release marker',
    );
    final host = await api.getHostDevice();
    require(
      host?['brand'] == 'Apple' &&
          (await loadCameraProfiles()).any(
            (p) => p.id == host?['profileId'] && p.model == host?['model'],
          ),
      'Host to catalog',
    );
    require((await api.listSessions()).isEmpty, 'Diagnostics wrote a project');
    await step('read only inspection');
    await _control.invokeMethod<void>('observe');
    final reports = await api.inspectFiles((_) {});
    require(
      reports.length == 2 &&
          reports[0].image &&
          !reports[1].image &&
          reports.every(
            (r) => r.tags.isNotEmpty && r.bytes > 0 && !r.fromPhotos,
          ) &&
          reports.first.preview != null,
      'Independent observations',
    );
    require(
      (await api.listSessions()).isEmpty &&
          (await api.storageSnapshot()).count == 0,
      'Observation persisted temporary input',
    );
    await step('inspect editable image fields');
    await _control.invokeMethod<void>('tagInput');
    final source = await api.importMedia(photos: false);
    require(
      source != null && source.inspection.kind == MediaKind.jpeg,
      'No field source',
    );
    final tags = await api.inspectTags(source!.id);
    final doc = Inspection(source, imageFields, tags);
    const expected = {
      'latitude': -0.25,
      'longitude': -1.5,
      'altitude': -2.5,
      'imageDirection': 170,
      'exposureCompensation': -0.5,
      'exposureTime': 1 / 60,
      'focalLength35mm': 24,
    };
    require(
      !doc.partial &&
          tags.any((e) => e.group == 'GPS' && e.name == 'LongitudeRef'),
      'Missing Apple raw GPS evidence',
    );
    for (final key in expected.keys) {
      require(doc.repeated.containsKey(key), 'No independent tag for $key');
      require(!doc.differs(key), 'Repeated reading disagrees for $key');
    }
    final transferred = doc.copyValues(expected.keys.toSet(), imageFields);
    require(
      transferred.length == expected.length &&
          expected.entries.every(
            (e) => ((transferred[e.key] as num) - e.value).abs() <= 1e-12,
          ),
      'Incorrect source transfer',
    );
    await api.deleteSession(source.id);
    require(
      (await api.listSessions()).isEmpty &&
          (await api.storageSnapshot()).count == 0,
      'Comparison retained a session',
    );
    await _control.invokeMethod<void>('tagsChecked', transferred.length);
    await _control.invokeMethod<void>('checkedChannels', names.length * 3);
  }

  Future<void> checkTemporaryAndInspect() async {
    await step('review and cleanup');
    final api = c.bridge as NativeMediaBridge;
    final before = await api.storageSnapshot();
    final ids = {for (final s in c.sessions) s.id: s.processing!.id};
    require(
      before.count == ids.length && before.sources > 0 && before.history > 0,
      'Wrong disk use before cleanup',
    );
    for (final image in [true, false]) {
      final item = c.sessions.firstWhere(
        (s) => s.inspection.kind.isImage == image,
      );
      final tags = await api.inspectTags(item.id);
      final reviewed = await api.inspectOutput(item.id, ids[item.id]!);
      require(
        tags.isNotEmpty &&
            reviewed.tags.isNotEmpty &&
            (!image || reviewed.preview != null),
        'Output details',
      );
      try {
        await api.inspectOutput(
          item.id,
          ids.entries.firstWhere((other) => other.key != item.id).value,
        );
        throw StateError('Incorrect output reference');
      } on PlatformException catch (failure) {
        require(failure.code == 'not_found', 'Unexpected missing output code');
      }
    }
    final after = await api.clearTemporary();
    require(
      after.count == before.count &&
          after.history == before.history &&
          after.sources == before.sources &&
          after.temporary == 0 &&
          after.previews == 0,
      'Unexpected cleanup effects',
    );
    final restored = await api.listSessions();
    require(
      restored.length == ids.length &&
          restored.every((s) => ids[s.id] == s.processing?.id),
      'Changed outputs after cleanup',
    );
    await _control.invokeMethod<void>('checkedStorage', ids.length);
  }

  Future<void> run() async {
    require(await open('single') == 1, 'Missing screenshot');
    final isolated =
        await _control.invokeMethod<bool>('isolatedSupport') == true;
    if (isolated) await validateWorkspaceChannels();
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
    if (isolated) await checkTemporaryAndInspect();
  }
}
