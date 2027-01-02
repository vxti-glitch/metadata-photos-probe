import 'dart:async';
import 'dart:convert';

import 'dart:ui' show SemanticsRole;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_theme.dart';
import 'components/metadata_mark.dart';
import 'components/controls.dart';
import 'components/word_title.dart';
import 'media_bridge.dart';
import 'support/access_help.dart';
import 'support/diagnostics.dart';
import 'support/check_panel.dart';

class LicenseAccess {
  const LicenseAccess({
    required this.allowed,
    required this.reason,
    this.expiresAt,
    this.retryAfterSeconds,
    this.verifiedAt,
    this.hasStoredKey = false,
    this.condition,
  });

  final bool allowed;
  final String reason;
  final DateTime? expiresAt;
  final int? retryAfterSeconds;
  final DateTime? verifiedAt;
  final bool hasStoredKey;
  final String? condition;

  bool validAt(DateTime time) =>
      allowed && expiresAt != null && expiresAt!.isAfter(time);
}

abstract class LicenseBridge {
  Future<LicenseAccess> status();
  Future<LicenseAccess> refresh({String? key});
  Future<void> clear();
}

class NativeLicenseBridge implements LicenseBridge {
  const NativeLicenseBridge();

  static const _channel = MethodChannel(
    'com.vxtiglitch.metadataeditor/license_v1',
  );

  Future<LicenseAccess> _read(String method, [String? key]) async {
    final result = await _channel.invokeMapMethod<String, dynamic>(
      method,
      key == null ? null : {'key': key},
    );
    final seconds = result?['expiresAt'];
    final retry = result?['retryAfterSeconds'];
    final verified = result?['verifiedAt'];
    final reason = result?['reason'];
    return LicenseAccess(
      verifiedAt:
          verified is num &&
              verified.isFinite &&
              verified > 0 &&
              verified < 8640000000000
          ? DateTime.fromMillisecondsSinceEpoch(
              (verified * 1000).floor(),
              isUtc: true,
            )
          : null,
      hasStoredKey: result?['hasStoredKey'] == true,
      condition: result?['condition'] is String
          ? result!['condition'] as String
          : null,
      allowed:
          result?['allowed'] == true &&
          (reason == 'active' || reason == 'offline'),
      reason: result?['reason'] is String
          ? result!['reason'] as String
          : 'bridge_unavailable',
      expiresAt:
          seconds is num &&
              seconds.isFinite &&
              seconds > 0 &&
              seconds < 8640000000000
          ? DateTime.fromMillisecondsSinceEpoch(
              (seconds * 1000).floor(),
              isUtc: true,
            )
          : null,
      retryAfterSeconds:
          retry is num && retry.isFinite && retry > 0 && retry <= 31536000
          ? retry.ceil()
          : null,
    );
  }

  @override
  Future<LicenseAccess> status() => _read('status');

  @override
  Future<LicenseAccess> refresh({String? key}) => _read('refresh', key);

  @override
  Future<void> clear() async {
    final state = await _channel.invokeMapMethod<String, dynamic>('clear');
    if (state?['allowed'] != false ||
        state?['reason'] != 'activation_required' ||
        state?['hasStoredKey'] != false) {
      throw const FormatException('Check secure storage before changing keys.');
    }
  }
}

/// Place inside MaterialApp.builder around the navigator to cover every route.
class ZlarpLicenseGate extends StatefulWidget {
  const ZlarpLicenseGate({
    super.key,
    required this.child,
    this.bridge = const NativeLicenseBridge(),
  });

  final Widget child;
  final LicenseBridge bridge;

  static bool available(BuildContext context) =>
      context.findAncestorStateOfType<_ZlarpLicenseGateState>() != null;

  static LicenseAccess? current(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_AccessStatus>()?.access;

  static bool openedFromActivation(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<_AccessStatus>()
          ?.fromActivation ??
      false;

  static Future<LicenseAccess?> restore(BuildContext context) async {
    final gate = context.findAncestorStateOfType<_ZlarpLicenseGateState>();
    if (gate == null || gate._busy || gate._suspended) return null;
    final epoch = gate._epoch;
    await gate._check(forceRefresh: true);
    // The inherited value still describes the previous frame until rebuild.
    return gate.mounted && gate._epoch == epoch && gate._allowed
        ? gate._access
        : null;
  }

  static Future<void> changeKey(BuildContext context) async {
    final gate = context.findAncestorStateOfType<_ZlarpLicenseGateState>();
    if (gate != null) await gate._changeKey();
  }

  @override
  State<ZlarpLicenseGate> createState() => _ZlarpLicenseGateState();
}

class _AccessStatus extends InheritedWidget {
  const _AccessStatus({
    required this.access,
    required this.fromActivation,
    required super.child,
  });
  final bool fromActivation;
  final LicenseAccess? access;
  @override
  bool updateShouldNotify(_AccessStatus oldWidget) =>
      access != oldWidget.access || fromActivation != oldWidget.fromActivation;
}

class _ZlarpLicenseGateState extends State<ZlarpLicenseGate>
    with WidgetsBindingObserver {
  static const _refreshInterval = Duration(hours: 6);
  static const _replyLimit = Duration(seconds: 30);
  static const _localLimit = Duration(seconds: 8);
  final _key = TextEditingController();
  final _activationFocus = FocusNode();
  LicenseAccess? _access;
  DateTime? _lastRefresh;
  Future<void>? _operation;
  Timer? _timer;
  Timer? _lockTimer;
  int _remaining = 0;
  bool _details = false;
  bool _mailFailed = false;
  bool _missingEntry = false;
  int _copyRequest = 0;
  int _mailRequest = 0;
  int _updateRequest = 0;
  bool _newKey = false;
  final _support = NativeMediaBridge();
  bool _diagnostics = false;
  bool _copyFailed = false;
  bool _updateFailed = false;
  bool _copied = false;
  bool _help = false;
  bool _busy = true;
  bool _covered = true;
  bool _suspended = false;
  bool _reveal = false;
  bool _hasOpened = false;
  bool _fromActivation = false;
  int _epoch = 0;

  bool get _allowed =>
      !_covered && !_suspended && (_access?.validAt(DateTime.now()) ?? false);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Give the launch cover its first frame before starting the reply clock.
    // A lifecycle transition transfers the check to _resume instead.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_suspended && _epoch == 0) {
        unawaited(_check(forceRefresh: true));
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _lockTimer?.cancel();
    _activationFocus.dispose();
    _key.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _epoch++;
      _timer?.cancel();
      _lockTimer?.cancel();
      _reveal = false;
      setState(() {
        _suspended = true;
        _covered = true;
      });
      return;
    }
    _suspended = false;
    unawaited(_resume());
  }

  Future<void> _resume() async {
    await _operation;
    if (!mounted || _suspended) return;
    await _check();
  }

  Future<void> _check({bool forceRefresh = false, String? key}) {
    if (_operation != null) return _operation!;
    final epoch = _epoch;
    setState(() {
      _busy = true;
      _covered = true;
    });
    final operation = () async {
      LicenseAccess result;
      try {
        final inBackoff = _remaining > 0 && key == null;
        final refresh =
            !inBackoff &&
            (forceRefresh ||
                _lastRefresh == null ||
                !(_access?.validAt(DateTime.now()) ?? false) ||
                DateTime.now().difference(_lastRefresh!) >= _refreshInterval);
        result = refresh
            ? await widget.bridge.refresh(key: key).timeout(_replyLimit)
            : await widget.bridge.status().timeout(_localLimit);
        if (refresh) {
          _lastRefresh = DateTime.now();
        } else if ((result.retryAfterSeconds ?? 0) <= 0 &&
            (!result.validAt(DateTime.now()) ||
                result.reason == 'offline' ||
                _access?.reason == 'offline')) {
          // A suspended timer may have missed the server's retry deadline. Native
          // storage still owns backoff and checks expiry on every foreground entry.
          result = await widget.bridge.refresh().timeout(_replyLimit);
          _lastRefresh = DateTime.now();
        }
      } on TimeoutException {
        result = LicenseAccess(
          allowed: false,
          // No native reply arrived. We don't know whether the service was
          // contacted, or even whether the device has a stored key.
          reason: 'verification_timeout',
          hasStoredKey: _access?.hasStoredKey ?? false,
        );
      } catch (_) {
        result = const LicenseAccess(
          allowed: false,
          reason: 'bridge_unavailable',
        );
      }
      if (!mounted || epoch != _epoch) return;
      setState(() {
        _access = result;
        _resetFeedback();
        _diagnostics = false;
        _remaining = result.retryAfterSeconds ?? 0;
        _newKey =
            result.reason != 'verification_timeout' &&
            (!result.hasStoredKey || result.reason == 'invalid_key');
        _reveal = false;
        _busy = false;
        _covered = false;
        if (result.validAt(DateTime.now())) {
          _hasOpened = true;
          _remaining = 0;
          _key.clear();
        } else {
          _fromActivation = true;
          if (result.hasStoredKey || result.reason == 'verification_timeout') {
            _key.clear();
          }
        }
      });
      _schedule();
    }();
    _operation = operation;
    return operation.whenComplete(() => _operation = null);
  }

  void _schedule() {
    _timer?.cancel();
    _lockTimer?.cancel();
    if (!_allowed) {
      if (_remaining > 0) {
        final start = _remaining;
        _lockTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
          if (!mounted || _suspended) {
            timer.cancel();
            return;
          }
          setState(() => _remaining = (start - timer.tick).clamp(0, start));
          if (_remaining == 0) timer.cancel();
        });
      }
      return;
    }
    final expiry = _access!.expiresAt!;
    final refresh = (_lastRefresh ?? DateTime.now()).add(_refreshInterval);
    var next = expiry.isBefore(refresh) ? expiry : refresh;
    final retry = _access!.retryAfterSeconds;
    if (retry != null && retry > 0) {
      final retryAt = DateTime.now().add(Duration(seconds: retry));
      if (retryAt.isBefore(next)) next = retryAt;
    }
    final delay = next.difference(DateTime.now());
    _timer = Timer(delay.isNegative ? Duration.zero : delay, () {
      if (!mounted || _suspended) return;
      // Cover before beginning I/O, including when a cached grant expires.
      unawaited(_check(forceRefresh: true));
    });
  }

  Future<void> _changeKey() {
    if (_busy || _operation != null) return _operation ?? Future<void>.value();
    final clearing = _clearKey();
    _operation = clearing;
    return clearing.whenComplete(() => _operation = null);
  }

  Future<void> _clearKey() async {
    _timer?.cancel();
    setState(() {
      _covered = true;
      _busy = true;
    });
    var cleared = false;
    try {
      await widget.bridge.clear().timeout(_localLimit);
      cleared = true;
    } catch (_) {
      // A clear failure must never reveal the protected app.
    }
    if (!mounted) return;
    setState(() {
      _access = LicenseAccess(
        allowed: false,
        reason: cleared ? 'missing_key' : 'secure_storage_unavailable',
      );
      _resetFeedback();
      _key.clear();
      _newKey = true;
      _reveal = false;
      _lastRefresh = null;
      _fromActivation = true;
      _covered = false;
      _busy = false;
    });
  }

  void _submit() {
    if (_busy || _remaining > 0 || _suspended || _operation != null) return;
    FocusScope.of(context).unfocus();
    final entered = _key.text.trim();
    final entryRequired =
        _access?.hasStoredKey == true ||
        _access?.reason == 'activation_required' ||
        _access?.reason == 'missing_key';
    if (_newKey && entered.isEmpty && entryRequired) {
      _key.clear();
      _activationFocus.requestFocus();
      setState(() {
        _missingEntry = true;
        _reveal = false;
      });
      return;
    }
    if (_newKey && utf8.encode(entered).length > 256) {
      setState(() {
        _resetFeedback();
        _access = LicenseAccess(
          allowed: false,
          reason: 'bad_request',
          hasStoredKey: _access?.hasStoredKey ?? false,
        );
        _reveal = false;
      });
      return;
    }
    unawaited(
      _check(
        forceRefresh: true,
        key: !_newKey || entered.isEmpty ? null : entered,
      ),
    );
  }

  // A platform reply can arrive after the screen is showing a new issue,
  // or after a second tap has already completed.
  void _resetFeedback() {
    _copyRequest++;
    _mailRequest++;
    _updateRequest++;
    _missingEntry = false;
    _copied = false;
    _copyFailed = false;
    _mailFailed = false;
    _updateFailed = false;
  }

  Future<void> _contact() async {
    final request = ++_mailRequest;
    var failed = false;
    try {
      await _support.openSupportEmail();
    } catch (_) {
      failed = true;
    }
    if (mounted && request == _mailRequest) {
      setState(() => _mailFailed = failed);
    }
  }

  Future<void> _copyError(AccessHelp info) async {
    final request = ++_copyRequest;
    var copied = false;
    try {
      await Clipboard.setData(
        ClipboardData(text: '${info.code} · ${info.title}'),
      );
      copied = true;
    } catch (_) {
      // Keep the selectable error in reach if the system declines the copy.
    }
    if (!mounted || request != _copyRequest) return;
    setState(() {
      _copied = copied;
      _copyFailed = !copied;
    });
  }

  Widget _activation(BuildContext context) {
    final c = AppTheme.of(context);
    final info = accessHelp(_access?.reason);
    final waitingForCheck = _access?.reason == 'verification_timeout';
    final enter =
        !waitingForCheck && (_newKey || _access?.hasStoredKey != true);
    final issue = info.code.isNotEmpty;
    final action = MainAction(
      label: _remaining > 0
          ? 'Retry in ${_remaining}s'
          : waitingForCheck
          ? 'Retry verification'
          : enter
          ? 'Activate / retry'
          : 'Restore license',
      onPressed: _remaining > 0 ? null : _submit,
    );
    final compact =
        MediaQuery.sizeOf(context).height <= 720 &&
        MediaQuery.textScalerOf(context).scale(16) >= 19;
    return Center(
      child: Semantics(
        container: true,
        explicitChildNodes: true,
        role: SemanticsRole.region,
        label: 'License options',
        child: SingleChildScrollView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: EdgeInsets.symmetric(
            horizontal: 20,
            vertical: compact ? 12 : 26,
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Center(
                  child: issue
                      ? Icon(info.icon, size: 40, color: c.accent)
                      : MetadataMark(size: compact ? 48 : 68),
                ),
                SizedBox(height: compact ? 10 : 20),
                Semantics(
                  header: true,
                  liveRegion: true,
                  child: WordTitle(
                    info.title,
                    align: TextAlign.center,
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 26,
                      letterSpacing: -.65,
                      color: c.text,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  info.detail,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 15, height: 1.42, color: c.muted),
                ),
                if (waitingForCheck) ...[const SizedBox(height: 18), action],
                if (enter) ...[
                  SizedBox(height: compact ? 12 : 22),
                  Semantics(
                    identifier: 'activation.key',
                    child: TextField(
                      controller: _key,
                      focusNode: _activationFocus,
                      scrollPadding: EdgeInsets.fromLTRB(
                        20,
                        20,
                        20,
                        _access?.hasStoredKey == true ? 84 : 20,
                      ),
                      obscureText: !_reveal,
                      autocorrect: false,
                      enableSuggestions: false,
                      enableIMEPersonalizedLearning: false,
                      autofillHints: null,
                      smartDashesType: SmartDashesType.disabled,
                      smartQuotesType: SmartQuotesType.disabled,
                      textInputAction: TextInputAction.done,
                      onChanged: (_) {
                        if (_missingEntry) {
                          setState(() => _missingEntry = false);
                        }
                      },
                      onSubmitted: (_) => _submit(),
                      decoration: InputDecoration(
                        labelText: 'License key',
                        errorText: _missingEntry
                            ? _access?.hasStoredKey == true
                                  ? 'Enter a different key or restore the saved one.'
                                  : 'Enter your key to activate.'
                            : null,
                        errorMaxLines: 4,
                        suffixIcon: IconButton(
                          tooltip: _reveal
                              ? 'Hide license key'
                              : 'Show license key',
                          onPressed: () => setState(() => _reveal = !_reveal),
                          icon: Icon(
                            _reveal
                                ? Icons.visibility_off_outlined
                                : Icons.visibility_outlined,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
                if (enter && _access?.hasStoredKey == true)
                  TextButton(
                    onPressed: _remaining > 0
                        ? null
                        : () {
                            _key.clear();
                            setState(() => _newKey = false);
                            _submit();
                          },
                    child: const Text('Restore saved license'),
                  ),
                const SizedBox(height: 18),
                InsetGroup(
                  children: [
                    ActionRow(
                      icon: Icons.mail_outline_rounded,
                      title: 'Contact support',
                      onTap: _contact,
                    ),
                    if (issue)
                      ActionRow(
                        icon: Icons.info_outline,
                        title: _details ? 'Hide details' : 'Show details',
                        onTap: () => setState(() => _details = !_details),
                        trailing: Icon(
                          _details
                              ? Icons.keyboard_arrow_up
                              : Icons.keyboard_arrow_down,
                          color: c.muted,
                        ),
                      ),
                    if (_details && issue)
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: SelectableText(
                          '${info.code}  ·  ${info.title}\nYour license key and files stay out of support messages.',
                          style: TextStyle(
                            height: 1.45,
                            color: c.muted,
                            fontSize: 14,
                          ),
                        ),
                      ),
                    if (issue && _details)
                      ActionRow(
                        icon: Icons.copy,
                        title: _copied ? 'Error copied' : 'Copy error',
                        onTap: () => _copyError(info),
                      ),
                    if (issue && _details && _copyFailed)
                      const Padding(
                        padding: EdgeInsets.all(16),
                        child: Text('Select and copy the code above.'),
                      ),
                    if (!enter &&
                        !waitingForCheck &&
                        _access?.hasStoredKey == true)
                      ActionRow(
                        icon: Icons.key_outlined,
                        title: 'Use a different key',
                        onTap: () {
                          _key.clear();
                          setState(() => _newKey = true);
                        },
                      ),
                    ActionRow(
                      icon: Icons.help_outline_rounded,
                      title: 'Installation help',
                      onTap: () => setState(() => _help = !_help),
                      trailing: Icon(
                        _help
                            ? Icons.keyboard_arrow_up
                            : Icons.keyboard_arrow_down,
                        color: c.muted,
                      ),
                    ),
                    if (_help || info.code == 'APP-02')
                      ActionRow(
                        icon: Icons.open_in_new,
                        title: 'Open Zlarp updates',
                        onTap: () async {
                          final request = ++_updateRequest;
                          bool opened = false;
                          try {
                            opened = await _support.openUpdate();
                          } catch (_) {}
                          if (mounted && request == _updateRequest) {
                            setState(() => _updateFailed = !opened);
                          }
                        },
                      ),
                    if (_help)
                      const Padding(
                        padding: EdgeInsets.all(16),
                        child: Text(
                          'Open your purchase on Zlarp to find your key. Restore with the same key after an update. If iOS prevents the app from opening, check your signing tool and installation status first. Keep your existing app and data until you have a backup.',
                          style: TextStyle(fontSize: 14, height: 1.45),
                        ),
                      ),
                  ],
                ),
                if (_diagnostics) ...[
                  const SizedBox(height: 12),
                  CheckPanel(
                    service: _support,
                    report: (checks) => DiagnosticReport(
                      checks: checks,
                      startup: null,
                      activated: false,
                      reason: _access?.reason,
                      lastVerified: _access?.verifiedAt,
                    ),
                  ),
                ],
                if (_updateFailed)
                  const SelectableText(
                    'Open https://zlarp.com/apps/metadata-editor/update in Safari.',
                  ),
                if (_mailFailed)
                  const Padding(
                    padding: EdgeInsets.all(12),
                    child: SelectableText(
                      'Email vxti.dev@gmail.com with the subject Metadata Editor Support. Leave out keys and personal files.',
                    ),
                  ),
                if (!waitingForCheck) ...[const SizedBox(height: 22), action],
                TextButton.icon(
                  key: const Key('activationChecks'),
                  onPressed: () => setState(() => _diagnostics = !_diagnostics),
                  icon: const Icon(Icons.monitor_heart_outlined),
                  label: Text(
                    _diagnostics ? 'Close diagnostics' : 'Diagnostics',
                  ),
                ),
                const Footnote(
                  'Verification sends your key and an installation ID to Zlarp. Your media stays on this device.',
                  centered: true,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final allowed = _allowed;
    return Overlay.wrap(
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (_hasOpened)
            Offstage(
              offstage: !allowed,
              child: ExcludeFocus(
                excluding: !allowed,
                child: _AccessStatus(
                  access: _access,
                  fromActivation: _fromActivation,
                  child: TickerMode(enabled: allowed, child: widget.child),
                ),
              ),
            ),
          if (!allowed)
            BlockSemantics(
              child: Scaffold(
                resizeToAvoidBottomInset: !_suspended && !_busy,
                body: _suspended
                    ? LaunchCover(themed: _access != null)
                    : _busy
                    ? LaunchCover(
                        message: 'Checking your license…',
                        themed: _access != null,
                      )
                    : AnnotatedRegion<SystemUiOverlayStyle>(
                        value: Theme.of(context).brightness == Brightness.dark
                            ? SystemUiOverlayStyle.light
                            : SystemUiOverlayStyle.dark,
                        child: SafeArea(child: _activation(context)),
                      ),
              ),
            ),
        ],
      ),
    );
  }
}
