import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart' show CupertinoIcons;

import 'components/controls.dart';
import 'workspace/selection_card.dart';
import 'workspace/import_feedback.dart'
    show TransferProgress, confirmReplacement;
import 'workspace/documents.dart';
import 'workspace/save_screen.dart';
import 'workspace/field_input.dart';
import 'workspace/delivery.dart';
import 'workspace/filenames.dart';
import 'workspace/naming_screen.dart';
import 'workspace/generation.dart';
import 'workspace/override_editor.dart';
import 'workspace/selection_editor.dart';
import 'workspace/storage.dart';
import 'workspace/places.dart';
import 'workspace/presets.dart';
import 'workspace/preset_library.dart';
import 'settings_destinations.dart' show confirmSettingsAction;
import 'workspace/location_editor.dart';
import 'workspace/review.dart';
import 'workspace/removal.dart';
import 'workspace/post_review.dart';
import 'workspace/generation_screen.dart';
import 'workspace/generator.dart';
import 'workspace/inspection.dart';
import 'workspace/inspector_screen.dart';
import 'workspace/batch_screen.dart';

import 'camera_profiles.dart';
import 'camera/lens_picker.dart';
import 'camera/profile_browser.dart';
import 'editor_controller.dart';
import 'media_bridge.dart'
    show changedSourceMessage, nameConflictMessage, simplifyUserError;
import 'media_models.dart';
import 'metadata_patch.dart';
import 'metadata_dates.dart';
import 'editor_app.dart' show WorkflowNote;
import 'app_theme.dart';
import 'media_preview.dart';

part 'workspace/draft_history.dart';
part 'workspace/manual_fields.dart';
part 'workspace/preset_draft.dart';
part 'workspace/review_stage.dart';
part 'workspace/draft_loading.dart';
part 'workspace/draft_values.dart';
part 'workspace/draft_time.dart';
part 'workspace/commit_draft.dart';
part 'workspace/camera_choices.dart';
part 'workspace/processing_report.dart';
part 'workspace/editor_controls.dart';
part 'workspace/result_stage.dart';
part 'workspace/edit_stage.dart';
part 'workspace/field_panels.dart';
part 'workspace/preset_panel.dart';
part 'workspace/recipe_actions.dart';
part 'workspace/generation_actions.dart';
part 'workspace/inspector_summary.dart';
part 'workspace/brand_picker.dart';

enum _FormStage { edit, review, result }

/// Caller-owned text controllers must outlive the dialog's exit animation.
/// Navigator.pop completes the push future before its overlay is unmounted.
Future<T?> _ownedControllerDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
}) async {
  final navigator = Navigator.of(context, rootNavigator: true);
  final route = DialogRoute<T>(
    context: context,
    builder: builder,
    themes: InheritedTheme.capture(from: context, to: navigator.context),
  );
  final result = await navigator.push<T>(route);
  await route.completed;
  return result;
}

/// Editors keep a separate explicit intent for every field. Empty text never
/// silently deletes metadata; removal is a deliberate operation.
typedef DraftStatus = ({int count, bool edited, bool preparing, bool result});

class MetadataForm extends StatefulWidget {
  const MetadataForm({
    super.key,
    required this.controller,
    required this.session,
    this.batch = false,
    this.onDraftStatus,
    this.fillAvailableSpace = false,
  });
  final EditorController controller;
  final MediaSession session;
  final bool batch;
  final ValueChanged<DraftStatus>? onDraftStatus;
  final bool fillAvailableSpace;
  @override
  State<MetadataForm> createState() => _MetadataFormState();
}

class _MetadataFormState extends State<MetadataForm>
    with SingleTickerProviderStateMixin {
  final inputs = <String, TextEditingController>{};
  final modes = <String, String>{};
  final random = Random.secure();
  late final Future<List<CameraProfile>> catalog;
  late final TabController _tabController;
  int _tabIndex = 0;
  _FormStage _stage = _FormStage.edit;
  Map<String, MetadataPatch>? _reviewedPatches;
  String? _reviewedDraftSignature;
  Map<String, String?>? _reviewVersions;
  bool _requiresFreshReview = false;
  Map<String, String> _reviewedNames = {};
  NameOptions _nameOptions = const NameOptions();
  // A review may omit untouched sources. Retain all names in the editable selection.
  Map<String, String> _draftNames = const {};
  int _renameCount = 0;
  bool _preparingDraft = false;
  bool _startingCopy = false;
  int _consumingRev = -1;
  String? _presetId, _appliedSignature;
  DraftStatus? _lastStatus;
  bool get _named => _renameCount > 0;
  bool _locationReview = false;
  bool _catalogUnavailable = false;
  static const _catalogMessage =
      'The camera catalog is unavailable. Check these edits or reopen the file to retry.';
  String? _defaultIssue;
  bool _nameAdjusted = false;
  static const _adjustedNameMessage =
      'A name is already in use. Review the adjusted filenames before continuing.';
  bool get _reviewBeforeProcessing =>
      widget.controller.preferences.reviewFirst ||
      _requiresFreshReview ||
      _catalogUnavailable ||
      _locationReview ||
      _defaultIssue != null ||
      _nameAdjusted ||
      _presetId != null;
  static const _keptLocation =
      'Location could not be removed automatically. These copies may still include a location. Check before sharing.';
  String? _nameFailure;
  void _publishStatus() {
    if (widget.onDraftStatus == null) return;
    final current = (
      count: _sources.length,
      edited:
          _stage == _FormStage.review ||
          (_stage == _FormStage.edit && (_history.canUndo || _named)),
      preparing: _updatingReview || _startingCopy,
      result: _stage == _FormStage.result,
    );
    if (_lastStatus == current) return;
    _lastStatus = current;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _lastStatus == current) {
        widget.onDraftStatus?.call(current);
      }
    });
  }

  bool _autoMatched = false;
  bool _viewingExistingCopy = false;
  Map<String, String?> _processingIdsBefore = {};
  Set<String> _attemptedBatchIds = {};
  final _checkAnchor = GlobalKey();
  final _batchResults = ScrollController();
  Map<String, Processing>? _acknowledgedBatchOutputs;
  bool get _acknowledgeBatchExport => _acknowledgedBatchOutputs != null;
  bool _quickDateSelected = false;
  // An offset from the calendar can change on another date. A typed one is intentional.
  final _calendarFields = <String>{};
  int _batchStaggerSeconds = 0;
  CameraProfile? profile;
  ProfileCamera? camera;
  String? brand;
  late RandomizationSettings settings;
  final _issueAnchor = GlobalKey();
  String? _formError;
  String? get formError => _formError;

  set formError(String? value) {
    _formError = value;
    if (value == null || !widget.fillAvailableSpace) return;
    // Actions may return to a long, scrolled form from another route.
    // Reveal the issue even if a second attempt produced the same message.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _formError != value) return;
      final target = _issueAnchor.currentContext;
      if (target != null) Scrollable.ensureVisible(target, alignment: .22);
    });
  }

  MetadataPatch? profileBaseline;
  MetadataPatch? _generatedDateFamily;
  final explicitOverrides = <String>{};
  final _locks = <String>{};
  final _history = EditHistory<_Snapshot>((s) => s.signature);
  Duration? _relativeShift;
  Map<String, FileOverride> _exceptions = {};
  Set<String> _excluded = {};
  bool _showChangesOnly = true;
  bool _updatingReview = false;
  bool _reviewUpdateFailed = false;
  int? _capacity;
  final _expandedReviews = <String>{};
  int _visibleReviews = 10;
  bool _appliedFeedback = false;
  int _matchRequest = 0;
  bool _matchUnavailable = false;
  Timer? _appliedTimer;
  @override
  void initState() {
    super.initState();
    final defaults = widget.controller.preferences;
    settings =
        (defaults.useLastRanges
            ? widget.controller.lastGeneration?.withoutLocation()
            : null) ??
        const RandomizationSettings();
    settings = settings.withAutomaticDates(defaults.randomDates);
    _nameOptions = defaults.names;
    _showChangesOnly = !defaults.showUnchanged;
    _preparingDraft = widget.fillAvailableSpace;
    if (widget.fillAvailableSpace &&
        !widget.batch &&
        widget.session.processing != null) {
      _viewingExistingCopy = true;
      _stage = _FormStage.result;
      _processingIdsBefore = {widget.session.id: null};
    }
    if (widget.fillAvailableSpace &&
        widget.batch &&
        widget.controller.queue.any(
          (item) => widget.controller.batchSelection.contains(item.sessionId),
        )) {
      _viewingExistingCopy = true;
      _stage = _FormStage.result;
      _attemptedBatchIds = widget.controller.queue
          .where(
            (item) => widget.controller.batchSelection.contains(item.sessionId),
          )
          .map((item) => item.sessionId)
          .toSet();
      _processingIdsBefore = {for (final id in _attemptedBatchIds) id: null};
    }
    _tabIndex = widget.fillAvailableSpace ? 1 : 0;
    _tabController = TabController(
      length: 2,
      vsync: this,
      initialIndex: _tabIndex,
    );
    _tabController.addListener(() {
      if (mounted && _tabController.index != _tabIndex) {
        setState(() => _tabIndex = _tabController.index);
      }
    });
    widget.controller.addListener(_refresh);
    for (final f in metadataFields) {
      final source =
          widget.session.inspection.metadata[f.key] ??
          (f.key == 'lensModel'
              ? widget.session.inspection.metadata['lens']
              : null) ??
          '';
      inputs[f.key] = TextEditingController(text: source);
      modes[f.key] = 'keep';
    }
    final patch = widget.session.processing?.metadataPatch;
    if (patch != null && !widget.fillAvailableSpace) {
      _apply(patch, notify: false);
    }

    List<CameraProfile> combine(List<CameraProfile> builtIn) {
      if (!mounted) return const [];
      try {
        return widget.controller.cameras.all(builtIn);
      } catch (_) {
        // A failed merge must still prepare the filename and fixed presets.
        // Cached loads can invoke this callback synchronously.
        _catalogUnavailable = true;
        return const [];
      }
    }

    catalog = loadCameraProfiles()
        .then(
          combine,
          onError: (Object failure) {
            // Camera data is optional. A failed bundle lookup must not bypass
            // privacy defaults, independent presets or filename reservations.
            if (mounted) _catalogUnavailable = true;
            return combine(const []);
          },
        )
        .then((profiles) async {
          if (mounted) {
            if (widget.fillAvailableSpace) {
              await _prepareAutomaticDraft(profiles);
            } else {
              await _restoreSavedProfile(profiles);
            }
          }
          return profiles;
        })
        .catchError((Object failure) {
          if (mounted) {
            setState(() {
              _preparingDraft = false;
              _defaultIssue = 'Some editing defaults could not be loaded. Review the proposed changes.';
              // The full editor already shows this at the top and in Review.
              if (!widget.fillAvailableSpace) formError = _defaultIssue;
              if (widget.fillAvailableSpace) {
                // A late failure must not reset a fixed preset or silently
                // replace an unreserved name pattern with a random name.
                if (profileBaseline == null && _presetId == null) {
                  _initializeValues(datesOnly: true);
                }
                _applyLocationDefault();
                if (_draftNames.isEmpty &&
                    widget.controller.bridge is NamedCopies &&
                    !_nameOptions.usesAutomaticStem) {
                  _nameFailure =
                      'Check the filename pattern before processing.';
                }
              }
            });
          }
          return <CameraProfile>[];
        });
  }

  void _refresh() {
    if (mounted) {
      if (!widget.controller.busy && _reviewVersions != null) {
        _checkReviewVersions();
      }
      setState(() {
        if (_acknowledgeBatchExport &&
            !mapEquals(_acknowledgedBatchOutputs, _batchReports())) {
          _acknowledgedBatchOutputs = null;
        }
      });
    }
  }

  // Rechecking can replace a report without changing either file ID.
  // Acceptance belongs to the displayed receipts, never to future checks.
  Map<String, Processing> _batchReports([List<MediaSession>? ready]) => {
    for (final session in ready ?? _newBatchOutputs())
      session.id: session.processing!,
  };

  Set<String> _acceptedLimits(Iterable<MediaSession> sessions) => {
    for (final session in sessions)
      if (identical(
            _acknowledgedBatchOutputs?[session.id],
            session.processing,
          ) &&
          session.processing?.needsRecheck == false &&
          session.processing!.integrity.needsAcknowledgment)
        session.processing!.id,
  };

  @override
  void dispose() {
    _appliedTimer?.cancel();
    _tabController.dispose();
    _batchResults.dispose();
    widget.controller.removeListener(_refresh);
    for (final c in inputs.values) {
      c.dispose();
    }
    super.dispose();
  }

  static final _dateFieldKeys = {
    ...sharedDateOffsets.keys,
    ...sharedDateOffsets.values,
    ...movieDateKeys,
    'quickTimeCreationDate',
  };

  @override
  Widget build(BuildContext context) {
    if (widget.fillAvailableSpace &&
        _stage == _FormStage.edit &&
        !_preparingDraft) {
      _history.observe(_snapshot());
    }
    if (widget.fillAvailableSpace) _consumePreset();
    _publishStatus();
    if (_stage == _FormStage.result &&
        !widget.batch &&
        widget.controller.operation == EditorOperation.processing) {
      // During a retry the workspace already shows progress and Cancel.
      // Remove the old failure, retry guidance and result toolbar together.
      return widget.fillAvailableSpace
          ? const SizedBox.shrink()
          : TransferProgress(controller: widget.controller);
    }
    final content = _stageContent(context);
    if (!widget.fillAvailableSpace) return content;
    return Column(
      children: [
        Expanded(
          child: content is ListView
              ? content
              : SingleChildScrollView(
                  // A successful retry changes the receipt without changing
                  // stages. Start that receipt at the top, even at large type.
                  key: ValueKey((
                    _stage,
                    _stage == _FormStage.result && !widget.batch
                        ? _singleResultSession.processing?.id
                        : null,
                  )),
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
                  child: content,
                ),
        ),
        _primaryActionBar(),
      ],
    );
  }

  void _updateDraft(VoidCallback change) => setState(change);
}
