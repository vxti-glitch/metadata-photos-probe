// Dart · support_actions.dart · Flutter · bounded failure history and optional public version check
part of '../editor_controller.dart';

extension SupportActions on EditorController {
  void _noteFailure(String code) {
    if (!supportCodes.containsKey(code)) return;
    recentFailures.insert(0, code);
    if (recentFailures.length > 5) {
      recentFailures.removeRange(5, recentFailures.length);
    }
  }

  bool get checkingUpdate => _updateRequest != null;
  bool get showUpdate =>
      checkForUpdates &&
      release?.newer == true &&
      _dismissedUpdate != release?.tag;

  Future<void> findUpdates({bool automatic = false}) async {
    final service = bridge;
    if (_disposed || !ready || checkingUpdate || service is! SupportService) {
      return;
    }
    final now = DateTime.now();
    final last = _lastUpdateCheck;
    if (automatic &&
        (!checkForUpdates ||
            (last != null &&
                !now.isBefore(last) &&
                now.difference(last) < const Duration(days: 1)))) {
      return;
    }
    // A reset, reload or opt-out may detach this request and start another.
    final request = (id: Object(), automatic: automatic);
    _updateRequest = request;
    _emit();
    PublishedBuild result;
    try {
      result = await (service as SupportService).checkUpdates();
    } catch (_) {
      result = PublishedBuild.unavailable;
    }
    if (_disposed || _updateRequest != request) return;
    _updateRequest = null;
    if (!automatic || checkForUpdates) {
      release = result;
      _lastUpdateCheck = now;
      // A concurrent operation carries the timestamp on its next checkpoint.
      if (ready && !busy && checkForUpdates) {
        try {
          await _persist();
        } catch (_) {
          /* The persistence warning is visible in Settings. */
        }
      }
    }
    _emit();
  }

  Future<void> updateNotifications(bool enabled) async {
    await _run(EditorOperation.preferences, (_) async {
      final old = checkForUpdates;
      checkForUpdates = enabled;
      try {
        await _persist();
      } catch (_) {
        checkForUpdates = old;
        rethrow;
      }
      if (!enabled && _updateRequest?.automatic == true) {
        _updateRequest = null;
      }
    });
    if (enabled && checkForUpdates) await findUpdates(automatic: true);
  }

  Future<void> hideUpdate() async {
    if (!showUpdate || busy) return;
    _dismissedUpdate = release!.tag;
    _emit();
    try {
      await _persist();
    } catch (_) {
      _emit();
    }
  }
}
