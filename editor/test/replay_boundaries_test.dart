// Dart · replay_boundaries_test.dart · Flutter VM
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:metadata_editor/editor_controller.dart';
import 'package:metadata_editor/media_models.dart';
import 'package:metadata_editor/metadata_patch.dart';
import 'package:metadata_editor/workspace/filenames.dart';

import 'workspace_recovery_test.dart' as lab;

class _Race extends lab.DurableLab implements NamedCopies {
  _Race() : super(2);
  final listing = Completer<void>(), release = Completer<void>();
  bool block = false, rejectCancel = false;
  int renames = 0;
  Completer<Map<String, String>?>? delayedDevice;
  @override
  Future<Map<String, String>?> getHostDevice() =>
      delayedDevice?.future ?? super.getHostDevice();
  @override
  Future<Map<String, String>> reserveFilenames(
    Map<String, String> stems,
  ) async {
    renames++;
    return {for (final e in stems.entries) e.key: '${e.value}.HEIC'};
  }

  @override
  Future<List<MediaSession>> listSessions() async {
    if (block && !listing.isCompleted) {
      listing.complete();
      await release.future;
    }
    return super.listSessions();
  }

  @override
  Future<void> cancel() async {
    await super.cancel();
    if (rejectCancel) throw const FormatException('Could not cancel.');
  }
}

void main() {
  final one = lab.idFor(1), two = lab.idFor(2);
  test(
    'Cancel rejection followed by a failed write keeps both rows resumable',
    () async {
      final b = _Race()
        ..metadataLease = Completer<void>()
        ..rejectCancel = true;
      final c = await lab.open(b);
      c.select(c.sessions.first);
      final saving = c.processBatch(lab.plan(b));
      for (var i = 0; i < 20 && b.calls.isEmpty; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(b.calls, [one]);
      await c.cancel();
      expect(c.error, isNotNull);
      b.metadataLease!.completeError(const FormatException('Write stopped.'));
      await saving;
      expect(c.queue.map((e) => e.stage), [
        WorkStage.interrupted,
        WorkStage.interrupted,
      ]);
      expect(c.canExport, isFalse);
      expect(b.calls, [one]);
      b.metadataLease = null;
      final fresh = await lab.open(b);
      await fresh.resumeWaiting();
      expect(b.calls, [one, one, two]);
      expect(fresh.queueCompleted, 2);
    },
  );
  test('Cancel during a lost reply refresh requires explicit receipt review without duplication', () async {
    final b = _Race()..lostReply.add(one);
    final c = await lab.open(b);
    b.block = true;
    c.select(c.sessions.first);
    final saving = c.processBatch(lab.plan(b));
    await b.listing.future.timeout(const Duration(seconds: 4));
    await c.cancel();
    b.release.complete();
    await saving;
    expect(b.calls, [one]);
    expect(c.canExport, isFalse);
    expect(c.queue.map((e) => e.stage), [
      WorkStage.review,
      WorkStage.interrupted,
    ]);
    final fresh = await lab.open(b);
    expect(fresh.queue.first.stage, WorkStage.review);
    await fresh.useExistingCopy(one);
    await fresh.resumeWaiting();
    expect(b.checks, contains(one));
    expect(b.calls, [one, two]);
    expect(fresh.queueCompleted, 2);
  });
  test('A missing second source after recovery is never written', () async {
    final b = _Race()..reject.add(one);
    final c = await lab.open(b);
    b.block = true;
    final saving = c.processBatch(lab.plan(b));
    await b.listing.future.timeout(const Duration(seconds: 4));
    b.sessions = [b.sessions.first];
    b.release.complete();
    await saving;
    expect(b.calls, [one]);
    expect(c.queue.map((e) => e.stage), [WorkStage.failed, WorkStage.missing]);
    expect(c.queue.last.canReconnect, isTrue);
    final fresh = await lab.open(b);
    expect(fresh.queue.last.stage, WorkStage.missing);
    b.reject.clear();
    await fresh.retryFailures();
    expect(b.calls, [one, one]);
    expect(fresh.queueCompleted, 1);
    expect(fresh.queue.last.stage, WorkStage.missing);
  });
  test('A failed receipt locks the plan and filename until removed', () async {
    final b = _Race()..reject.add(one);
    final c = await lab.open(b);
    c.select(c.sessions.first);
    await c.processMetadata(lab.patch);
    expect(c.queue.single.canRetry, isTrue);
    await c.processBatch({
      one: MetadataPatch(values: {'make': 'Changed'}),
    }, retry: true);
    expect(c.error, contains('waiting or failed'));
    expect(b.calls, [one]);
    expect(await c.reserveOutputNames([one], stems: {one: 'New'}), isEmpty);
    expect(b.renames, 0);
    await c.delete(c.sessions.firstWhere((s) => s.id == one));
    expect(c.queue, isEmpty);
    final fresh = await lab.open(b);
    expect(fresh.sessions.single.id, two);
    expect(fresh.hasWorkToResume, isFalse);
    expect(fresh.queue, isEmpty);
  });
  test(
    'Unsupported and invalid single edits do not reserve or write a copy',
    () async {
      final b = _Race()
        ..fieldsByFormat = {
          'heic': ['make'],
        };
      final c = await lab.open(b);
      c.select(c.sessions.first);
      await c.processMetadata(MetadataPatch(values: {'iso': -1}));
      expect(c.error, isNotNull);
      expect(c.error, isNot(contains('unsupported')));
      await c.processMetadata(lab.patch);
      expect(c.error, contains('unsupported'));
      expect(b.calls, isEmpty);
      expect(b.reservations, 0);
    },
  );
  test(
    'State write rejection rolls back automatic saving across restart',
    () async {
      final b = _Race();
      final c = await lab.open(b);
      b.stateSaveError = const FormatException('Unavailable.');
      await c.setAutomaticSave(false);
      expect(c.error, isNotNull);
      expect(c.automaticSave, isTrue);
      b.stateSaveError = null;
      final fresh = await lab.open(b);
      expect(fresh.automaticSave, isTrue);
      await fresh.setAutomaticSave(false);
      final again = await lab.open(b);
      expect(again.automaticSave, isFalse);
    },
  );
  test(
    'Import persists a validated preset and routes an explicit link once',
    () async {
      final maker = await lab.open(_Race());
      await maker.savePreset('Cloudy', lab.patch);
      final b = _Race()..nextImportedPreset = maker.presets.single.toMap();
      final c = await lab.open(b);
      await c.importPreset();
      expect(b.presetImports, 1);
      expect(c.presets.single.name, 'Cloudy');
      final fresh = await lab.open(b);
      expect(fresh.presets.single.patch.equivalent(lab.patch), isTrue);
      await fresh.openUrl('https://example.invalid/help');
      expect(b.openedUrls, ['https://example.invalid/help']);
    },
  );
  test(
    'A late host response cannot overwrite a later manual camera selection',
    () async {
      final b = _Race()..delayedDevice = Completer<Map<String, String>?>();
      final c = await lab.open(b);
      final pending = c.matchHostDevice();
      await c.rememberSelectedProfile(
        brand: 'Apple',
        profileId: 'apple-iphone-14-pro',
        cameraId: 'wide',
      );
      b.delayedDevice!.complete({
        'brand': 'Apple',
        'profileId': 'apple-iphone-15-pro-max',
        'model': 'iPhone 15 Pro Max',
      });
      await pending;
      expect(c.selectedProfileId, 'apple-iphone-14-pro');
      expect(c.selectedCameraId, 'wide');
      expect(c.notice ?? '', isNot(contains('Matched device')));
      final again = await lab.open(b);
      expect(again.selectedProfileId, 'apple-iphone-14-pro');
    },
  );
  test(
    'Interrupted host lookup and empty identifiers never clear a manual choice',
    () async {
      final b = _Race();
      final c = await lab.open(b);
      await c.rememberSelectedProfile(
        brand: 'Apple',
        profileId: 'apple-iphone-14-pro',
        cameraId: 'wide',
      );
      for (final profile in ['', '  ']) {
        b.nextHostDevice = {'profileId': profile};
        await c.matchHostDevice();
        expect(c.selectedProfileId, 'apple-iphone-14-pro');
      }
      b.delayedDevice = Completer<Map<String, String>?>();
      final pending = c.matchHostDevice();
      await c.resetPresets();
      b.delayedDevice!.complete({'profileId': 'apple-iphone-15-pro-max'});
      await pending;
      expect(c.selectedProfileId, isNull);
      expect(c.notice, contains('reset'));
    },
  );
  test('Successful host recognition notifies listeners with the final matched notice', () async {
    final c = await lab.open(_Race());
    final notices = <String?>[];
    c.addListener(() => notices.add(c.notice));
    await c.matchHostDevice();
    expect(c.selectedProfileId, 'apple-iphone-15-pro-max');
    expect(c.notice, contains('iPhone 15 Pro Max'));
    expect(notices.last, c.notice);
  });
  test(
    'A rejected profile write does not claim durable device selection',
    () async {
      final b = _Race();
      final c = await lab.open(b);
      b.stateSaveError = const FormatException('Unavailable.');
      await c.matchHostDevice();
      expect(c.statePersistenceError, isNotNull);
      expect(c.notice ?? '', isNot(contains('Matched device')));
    },
  );
}
