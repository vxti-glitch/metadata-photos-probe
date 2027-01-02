// Dart · error_reference.dart · Flutter · lookup by symptom, code or recent issue
part of '../settings_screen.dart';

// License and diagnostic codes are shown only when specifically requested.
// The default categories stay focused on editing media.
final _supportNotes = <String, String>{
  for (final reason in const [
    'invalid',
    'not_entitled',
    'device_limit',
    'unavailable',
    'expired',
    'revoked',
    'clock_changed',
    'bad_token',
    'verification_failed',
    'incompatible',
    'bad_request',
    'verification_in_progress',
    'not_configured',
    'rate_limited',
    'offline',
    'temporarily_unavailable',
    'timeout',
    'verification_timeout',
    'protected_data',
    'installation_identity',
    'storage',
    'unknown',
  ])
    accessHelp(reason).code: accessHelp(reason).detail,
  'APP-04': 'Unlock your iPhone. Finish any task in progress and tap Retry startup. Keep your local projects if the problem continues.',
  'APP-05': 'Finish other work, then run Diagnostics again.',
  'NET-05': 'The reply was unexpected. Check for an update and contact support if this happens again.',
  'NET-06': 'Check for an official update before trying again. Contact support if verification still fails.',
  'STO-04': 'The project database check failed. Keep the app installed and contact support before clearing anything.',
  'STO-05': 'The temporary file check failed. Unlock your phone and check available storage before retrying.',
  'MET-05': 'The JPEG test failed. Keep your originals and contact support with the reviewed diagnostic report.',
  'BAT-01': 'Open the batch and review each failed file. Retry the affected files when ready.',
  'REC-01': 'Review unfinished files or pending saves before trying again. Use Locate original if a source is missing.',
};

String _lookupQuery(String raw) {
  final text = raw.trim().toLowerCase();
  // A copied error and the corresponding compact code should resolve to
  // the same item. Preserve spaces and punctuation in symptom searches.
  final first = text.split('·').first.trim();
  if (RegExp(r'^[a-z]{3}-[0-9]{2}$').hasMatch(first)) return first;
  return text;
}

void openErrorGuidePage(
  BuildContext context, {
  String? highlightedCode,
  required EditorController controller,
  VoidCallback? onOpenEditor,
}) {
  Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (_) => ErrorGuidePage(
        controller: controller,
        highlightedCode: highlightedCode,
        onOpenEditor: onOpenEditor,
      ),
    ),
  );
}

/// A Settings subpage; the editor remains mounted beneath the route.
class ErrorGuidePage extends StatelessWidget {
  const ErrorGuidePage({
    super.key,
    required this.controller,
    this.highlightedCode,
    this.onOpenEditor,
  });

  final EditorController controller;
  final String? highlightedCode;
  final VoidCallback? onOpenEditor;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      leading: IconButton(
        key: const Key('errorGuideBackButton'),
        tooltip: 'Back to Settings',
        icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20),
        onPressed: () => Navigator.of(context).pop(),
      ),
      title: const Text('Error Codes & Fixes', style: TextStyle(fontSize: 18)),
    ),
    body: ErrorGuideSheet(
      controller: controller,
      highlightedCode: highlightedCode,
      isModal: false,
      onOpenEditor: onOpenEditor == null
          ? null
          : () {
              Navigator.of(context).pop();
              onOpenEditor!();
            },
    ),
  );
}

void openErrorGuideSheet(
  BuildContext context, {
  String? highlightedCode,
  EditorController? controller,
}) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (context) => ErrorGuideSheet(
      highlightedCode: highlightedCode,
      isModal: true,
      controller: controller,
    ),
  );
}

class ErrorGuideSheet extends StatefulWidget {
  const ErrorGuideSheet({
    super.key,
    this.highlightedCode,
    this.isModal = true,
    this.controller,
    this.onOpenEditor,
  });

  final String? highlightedCode;
  final bool isModal;
  final EditorController? controller;
  final VoidCallback? onOpenEditor;

  @override
  State<ErrorGuideSheet> createState() => _ErrorGuideSheetState();
}

class _ErrorGuideSheetState extends State<ErrorGuideSheet> {
  static final _categories = [
    'All',
    ...kErrorGuideCatalog.map((item) => item.category).toSet(),
  ];

  late final TextEditingController _searchController;
  final ScrollController _scrollController = ScrollController();
  final GlobalKey _latestDetailsKey = GlobalKey();
  final Set<String> _expandedCodes = {};
  String _selectedCategory = 'All';
  String? _lastHighlight;
  bool _latestExpanded = false;
  late bool _catalogOpen;

  String? get _activeHighlight => widget.controller != null
      ? widget.controller!.lastErrorCode
      : widget.highlightedCode;

  bool get _hasFilters =>
      _searchController.text.trim().isNotEmpty || _selectedCategory != 'All';

  @override
  void initState() {
    super.initState();
    _searchController = TextEditingController();
    _lastHighlight = _activeHighlight;
    _catalogOpen = _lastHighlight == null;
    widget.controller?.addListener(_handleControllerChange);
  }

  @override
  void dispose() {
    widget.controller?.removeListener(_handleControllerChange);
    _searchController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant ErrorGuideSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?.removeListener(_handleControllerChange);
      widget.controller?.addListener(_handleControllerChange);
    }
    _updateHighlight();
  }

  void _updateHighlight() {
    final active = _activeHighlight;
    if (active == _lastHighlight) return;
    _lastHighlight = active;
    _latestExpanded = false;
    _catalogOpen = active == null;
    _expandedCodes.clear();
    _selectedCategory = 'All';
    _searchController.clear();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scrollController.hasClients) {
        _scrollController.jumpTo(0);
      }
    });
  }

  void _handleControllerChange() {
    if (mounted) setState(_updateHighlight);
  }

  List<ErrorGuideItem> _filteredItems(String query) {
    return kErrorGuideCatalog.where((item) {
      if (_selectedCategory != 'All' && item.category != _selectedCategory) {
        return false;
      }
      if (query.isEmpty) return true;
      return [
        item.code,
        shortCode(item.code),
        item.title,
        ?item.previousTitle,
        item.category,
        item.cause,
        item.proTip,
        ...item.steps,
      ].any((text) => text.toLowerCase().contains(query));
    }).toList();
  }

  void _resetFilters() {
    setState(() {
      _searchController.clear();
      _selectedCategory = 'All';
    });
  }

  void _showLatestSteps() {
    setState(() => _latestExpanded = !_latestExpanded);
    if (!_latestExpanded) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final detailsContext = _latestDetailsKey.currentContext;
      if (mounted && detailsContext != null) {
        Scrollable.ensureVisible(
          detailsContext,
          duration: const Duration(milliseconds: 250),
        );
      }
    });
  }

  Widget _latestIssue() {
    final code = _activeHighlight;
    final controller = widget.controller;
    final item = kErrorGuideCatalog
        .where((entry) => entry.code == code)
        .firstOrNull;
    final needsStartup = controller != null && !controller.ready;
    final hasIssue = code != null || needsStartup;
    final location = code == 'ERR_UNSUPPORTED_MEDIA'
        ? movieLocationHelp(controller?.lastErrorMessage)
        : null;
    final failedChecks = code == 'ERR_MEDIA_INTEGRITY'
        ? safeIntegrityCheckLabels(controller?.lastErrorMessage)
        : const <String>[];
    return Container(
      key: const Key('latestIssueCard'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.of(context).surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: hasIssue
              ? AppTheme.of(context).errorBorder
              : AppTheme.of(context).border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                hasIssue
                    ? Icons.info_outline_rounded
                    : Icons.check_circle_outline_rounded,
                size: 22,
                color: hasIssue
                    ? AppTheme.of(context).error
                    : AppTheme.of(context).muted,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      code == null ? 'No recent errors' : 'Latest issue',
                      style: TextStyle(
                        fontSize: 12,
                        color: AppTheme.of(context).muted,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      code == null
                          ? needsStartup
                                ? 'Startup required'
                                : 'Nothing to troubleshoot yet'
                          : location?.summary ??
                                item?.title ??
                                'An operation could not finish',
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            code == null && !needsStartup
                ? 'If an operation fails, its code and next steps will appear here.'
                : needsStartup
                ? 'The editor needs to refresh local history before you can continue.'
                : location?.step ?? 'Your original is unchanged. Review the steps, then return to your edits.',
            style: TextStyle(
              fontSize: 13,
              height: 1.45,
              color: AppTheme.of(context).muted,
            ),
          ),
          if (code != null) ...[
            const SizedBox(height: 8),
            WordTitle(
              item == null ? 'Code: $code' : '${shortCode(code)} · $code',
              style: TextStyle(
                fontSize: 11,
                fontFamily: 'monospace',
                color: AppTheme.of(context).muted,
              ),
            ),
          ],
          if (failedChecks.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(
              'Failed checks',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: AppTheme.of(context).muted,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              failedChecks.join(', '),
              key: const Key('safeFailedChecks'),
              style: TextStyle(
                fontSize: 13,
                height: 1.4,
                color: AppTheme.of(context).text,
              ),
            ),
          ],
          if (hasIssue) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (needsStartup)
                  FilledButton.icon(
                    key: const Key('retryStartupFromGuide'),
                    onPressed: controller.busy ? null : controller.initialize,
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('Retry startup'),
                  ),
                if (item != null)
                  Semantics(
                    expanded: _latestExpanded,
                    child: OutlinedButton.icon(
                      key: const Key('viewLatestSteps'),
                      onPressed: _showLatestSteps,
                      icon: Icon(
                        _latestExpanded
                            ? Icons.keyboard_arrow_up_rounded
                            : Icons.keyboard_arrow_down_rounded,
                        size: 18,
                      ),
                      label: Text(
                        _latestExpanded ? 'Hide steps' : 'View steps',
                      ),
                    ),
                  ),
                if (item != null)
                  TextButton.icon(
                    key: const Key('copyLatestError'),
                    icon: const Icon(Icons.copy, size: 16),
                    label: const Text('Copy error'),
                    onPressed: () => copyError(context, item.code, item.title),
                  ),
                if (widget.onOpenEditor != null)
                  TextButton(
                    key: const Key('returnToEditorFromGuide'),
                    onPressed: widget.onOpenEditor,
                    child: const Text('Return to editor'),
                  ),
              ],
            ),
          ],
          if (item == null && code != null) ...[
            const SizedBox(height: 8),
            Text(
              'This code has no catalog entry. Keep the original and share the code with the developer; avoid sharing private media or location data.',
              style: TextStyle(
                fontSize: 12,
                color: AppTheme.of(context).muted,
                height: 1.4,
              ),
            ),
          ],
          if (_latestExpanded && item != null) ...[
            const SizedBox(height: 16),
            Divider(height: 1, color: AppTheme.of(context).border),
            Padding(
              key: _latestDetailsKey,
              padding: const EdgeInsets.only(top: 16),
              child: _buildGuidance(item),
            ),
          ],
          if (code != null && controller != null) ...[
            const SizedBox(height: 4),
            TextButton(
              key: const Key('clearGuideHistory'),
              onPressed: controller.clearLastError,
              child: const Text('Clear error history'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _catalogControls(int count) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: TextField(
          key: const Key('errorSearchInput'),
          controller: _searchController,
          style: TextStyle(fontSize: 14, color: AppTheme.of(context).text),
          textInputAction: TextInputAction.search,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            hintText: MediaQuery.textScalerOf(context).scale(14) > 19
                ? 'Search'
                : 'Search code or symptom',
            hintStyle: TextStyle(
              fontSize: 13,
              color: AppTheme.of(context).muted,
            ),
            prefixIcon: Icon(
              Icons.search_rounded,
              size: 18,
              color: AppTheme.of(context).muted,
            ),
            suffixIcon: _searchController.text.isNotEmpty
                ? IconButton(
                    key: const Key('clearSearchButton'),
                    tooltip: 'Clear search',
                    icon: Icon(
                      Icons.close_rounded,
                      size: 18,
                      color: AppTheme.of(context).muted,
                    ),
                    onPressed: () {
                      _searchController.clear();
                      setState(() {});
                    },
                  )
                : null,
            isDense: true,
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide(
                color: AppTheme.of(context).accent,
                width: 2,
              ),
            ),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 8,
              vertical: 14,
            ),
          ),
        ),
      ),
      const SizedBox(height: 8),
      Wrap(
        spacing: 12,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          PopupMenuButton<String>(
            key: const Key('errorCategoryFilter'),
            tooltip: 'Filter by category',
            initialValue: _selectedCategory,
            onSelected: (category) =>
                setState(() => _selectedCategory = category),
            itemBuilder: (_) => _categories
                .map(
                  (category) => PopupMenuItem<String>(
                    key: Key('categoryPill_$category'),
                    value: category,
                    child: Row(
                      children: [
                        Expanded(child: Text(category)),
                        if (category == _selectedCategory)
                          const Icon(Icons.check_rounded, size: 18),
                      ],
                    ),
                  ),
                )
                .toList(),
            child: Container(
              constraints: const BoxConstraints(minHeight: 44),
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.filter_list_rounded,
                    size: 18,
                    color: AppTheme.of(context).muted,
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      _selectedCategory == 'All'
                          ? 'All categories'
                          : _selectedCategory,
                      style: TextStyle(
                        fontSize: 13,
                        color: AppTheme.of(context).muted,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    Icons.keyboard_arrow_down_rounded,
                    size: 18,
                    color: AppTheme.of(context).muted,
                  ),
                ],
              ),
            ),
          ),
          Text(
            _hasFilters
                ? '$count ${count == 1 ? 'match' : 'matches'}'
                : '$count error codes',
            style: TextStyle(fontSize: 12, color: AppTheme.of(context).muted),
          ),
          if (_hasFilters)
            TextButton(
              key: const Key('resetFiltersButton'),
              onPressed: _resetFilters,
              child: const Text('Reset filters'),
            ),
        ],
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final query = _lookupQuery(_searchController.text);
    final items = _filteredItems(query);
    final code = query.toUpperCase();
    final note = _selectedCategory == 'All' ? _supportNotes[code] : null;
    final sheetContent = Material(
      color: AppTheme.of(context).background,
      borderRadius: widget.isModal
          ? const BorderRadius.vertical(top: Radius.circular(28))
          : BorderRadius.zero,
      clipBehavior: Clip.antiAlias,
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          key: const Key('errorGuideScroll'),
          controller: _scrollController,
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.isModal) ...[
                const Padding(
                  padding: EdgeInsets.fromLTRB(4, 0, 48, 20),
                  child: Text(
                    'Error Codes & Fixes',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                  ),
                ),
              ],
              _latestIssue(),
              const SizedBox(height: 20),
              const Text(
                'Error reference guide',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 4),
              Semantics(
                expanded: _catalogOpen,
                child: TextButton(
                  key: const Key('browseErrorCatalog'),
                  onPressed: () => setState(() => _catalogOpen = !_catalogOpen),
                  style: TextButton.styleFrom(alignment: Alignment.centerLeft),
                  child: Row(
                    children: [
                      Icon(
                        _catalogOpen
                            ? Icons.keyboard_arrow_up_rounded
                            : Icons.keyboard_arrow_down_rounded,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _catalogOpen
                              ? 'Hide reference guide'
                              : 'Browse all errors',
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (_catalogOpen) ...[
                const SizedBox(height: 8),
                _catalogControls(items.length + (note == null ? 0 : 1)),
                const SizedBox(height: 8),
                if (note != null)
                  Material(
                    key: Key('supportNote_$code'),
                    color: AppTheme.of(context).surface,
                    borderRadius: BorderRadius.circular(12),
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            code,
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          const SizedBox(height: 6),
                          Text(note),
                        ],
                      ),
                    ),
                  )
                else if (items.isEmpty)
                  Padding(
                    padding: EdgeInsets.symmetric(vertical: 24),
                    child: Column(
                      children: [
                        Icon(
                          Icons.search_off_rounded,
                          size: 28,
                          color: AppTheme.of(context).muted,
                        ),
                        SizedBox(height: 10),
                        Text(
                          'No matching error codes found',
                          textAlign: TextAlign.center,
                        ),
                        SizedBox(height: 6),
                        Text(
                          'Try another code, symptom, or category.',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 13,
                            color: AppTheme.of(context).muted,
                          ),
                        ),
                      ],
                    ),
                  )
                else
                  ...items.map(
                    (item) => Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: _buildErrorCard(
                        item,
                        _expandedCodes.contains(item.code),
                      ),
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
    if (!widget.isModal) {
      return Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: SizedBox.expand(child: sheetContent),
        ),
      );
    }
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Align(
        alignment: Alignment.bottomCenter,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.90,
            maxWidth: 720,
          ),
          child: Stack(
            children: [
              sheetContent,
              Positioned(
                top: 10,
                right: 12,
                child: Material(
                  color: AppTheme.of(context).surface,
                  borderRadius: BorderRadius.circular(24),
                  child: IconButton(
                    key: const Key('closeErrorGuideButton'),
                    tooltip: 'Close',
                    icon: Icon(
                      Icons.close_rounded,
                      color: AppTheme.of(context).muted,
                    ),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildErrorCard(ErrorGuideItem item, bool isExpanded) => Material(
    key: Key('errorTile_${item.code}'),
    color: AppTheme.of(context).surface,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(12),
      side: BorderSide(
        color: isExpanded
            ? AppTheme.of(context).accent.withValues(alpha: 0.4)
            : AppTheme.of(context).border,
      ),
    ),
    clipBehavior: Clip.antiAlias,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          button: true,
          expanded: isExpanded,
          child: InkWell(
            onTap: () => setState(() {
              if (!_expandedCodes.add(item.code)) {
                _expandedCodes.remove(item.code);
              }
            }),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          item.title,
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '${shortCode(item.code)} · ${item.category}',
                          style: TextStyle(
                            fontSize: 11,
                            color: AppTheme.of(context).muted,
                            height: 1.4,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Icon(
                    isExpanded
                        ? Icons.keyboard_arrow_up_rounded
                        : Icons.keyboard_arrow_down_rounded,
                    color: AppTheme.of(context).muted,
                    size: 20,
                  ),
                ],
              ),
            ),
          ),
        ),
        if (isExpanded) ...[
          Divider(height: 1, color: AppTheme.of(context).border),
          Padding(
            padding: const EdgeInsets.all(14),
            child: _buildGuidance(item, includeId: true),
          ),
        ],
      ],
    ),
  );

  Widget _buildGuidance(ErrorGuideItem item, {bool includeId = false}) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Why this happens',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: AppTheme.of(context).muted,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            item.cause,
            style: TextStyle(
              fontSize: 13,
              color: AppTheme.of(context).text,
              height: 1.45,
            ),
          ),
          const SizedBox(height: 18),
          Text(
            'What to try',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: AppTheme.of(context).accent,
            ),
          ),
          const SizedBox(height: 10),
          ...item.steps.asMap().entries.map(
            (entry) => Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(right: 10),
                    child: Text(
                      '${entry.key + 1}.',
                      style: TextStyle(
                        fontSize: 13,
                        color: AppTheme.of(context).muted,
                        height: 1.45,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      entry.value,
                      style: TextStyle(
                        fontSize: 13,
                        color: AppTheme.of(context).text,
                        height: 1.45,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (includeId)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                item.code,
                style: TextStyle(
                  fontSize: 12,
                  color: AppTheme.of(context).muted,
                ),
              ),
            ),
          const SizedBox(height: 8),
          Text(
            'Keep in mind',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: AppTheme.of(context).muted,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            item.proTip,
            style: TextStyle(
              fontSize: 12,
              color: AppTheme.of(context).muted,
              height: 1.45,
            ),
          ),
        ],
      );
}
