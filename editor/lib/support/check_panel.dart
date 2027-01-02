// Dart · check_panel.dart · Flutter · reports may be reviewed even during recovery
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_theme.dart';
import '../components/controls.dart';
import '../workspace/storage.dart';
import '../workspace/documents.dart';
import 'diagnostics.dart';

class CheckPanel extends StatefulWidget {
  const CheckPanel({
    super.key,
    required this.service,
    required this.report,
    this.disabled = false,
    this.exporter,
    this.sharing,
  });
  final SupportService service;
  final DiagnosticReport Function(DiagnosticChecks) report;
  final DocumentExchange? exporter;
  final DocumentSharing? sharing;
  final bool disabled;

  @override
  State<CheckPanel> createState() => _CheckPanelState();
}

class _CheckPanelState extends State<CheckPanel> {
  bool running = false, reviewing = false;
  String? status;
  DiagnosticReport? report;
  int? available;

  Future<void> _run() async {
    if (running || widget.disabled) return;
    setState(() {
      running = true;
      status = null;
      reviewing = false;
      report = null;
      available = null;
    });
    try {
      final checks = await widget.service.runDiagnostics();
      if (!mounted) return;
      report = widget.report(checks);
      available = checks.localAvailable;
    } catch (_) {
      status = 'APP-05 · Checks couldn’t finish. Wait for other work to finish and retry.';
    } finally {
      if (mounted) {
        setState(() {
          running = false;
        });
      }
    }
  }

  Future<void> _deliver(String kind) async {
    final current = report;
    if (!reviewing || current == null || running || widget.disabled) return;
    setState(() {
      running = true;
      status = null;
    });
    try {
      if (kind == 'copy') {
        await Clipboard.setData(ClipboardData(text: current.preview));
        status = 'Report copied.';
      } else if (kind == 'files') {
        final saved = await widget.exporter!.exportDocument(
          DocumentKind.diagnostics,
          current.document,
        );
        status = saved ? 'Report exported.' : 'Export canceled.';
      } else if (kind == 'share') {
        final sent = await widget.sharing!.shareDocument(
          DocumentKind.diagnostics,
          current.document,
        );
        status = sent
            ? 'Report handed to the selected app.'
            : 'Sharing canceled.';
      }
    } catch (_) {
      status = switch (kind) {
        'copy' =>
          'Couldn’t copy the report. Try again or select the text above.',
        'files' => 'Couldn’t export the report. Check the destination or copy the report.',
        _ => 'Couldn’t share the report. Try again or copy the report.',
      };
    } finally {
      if (mounted) {
        setState(() {
          running = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context);
    final current = report;
    final disabled = running || widget.disabled;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        MainAction(
          key: const Key('runDiagnostics'),
          label: current == null ? 'Run diagnostics' : 'Run again',
          icon: Icons.monitor_heart_outlined,
          busy: running,
          onPressed: disabled ? null : _run,
        ),
        const Footnote(
          'Checks this device and the public Zlarp key online. No license key, files or report are sent.',
        ),
        if (current != null) ...[
          const SectionLabel('Check results'),
          InsetGroup(
            inset: 16,
            children: [
              for (final entry in {
                ...current.rows,
                'Space available on this device': available == null
                    ? 'Unknown'
                    : readableSize(available!),
              }.entries)
                Semantics(
                  container: true,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 11,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          entry.key,
                          style: TextStyle(color: c.muted, fontSize: 13),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          entry.value,
                          style: TextStyle(
                            color: c.text,
                            fontWeight: FontWeight.w500,
                            fontSize: 16,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
          const Footnote(
            'The connection test checks the service’s public key. Only Restore license verifies your subscription. A JPEG check doesn’t test every format.',
          ),
          OutlinedButton.icon(
            key: const Key('reviewDiagnostic'),
            onPressed: disabled
                ? null
                : () => setState(() {
                    reviewing = !reviewing;
                    status = null;
                  }),
            icon: const Icon(Icons.description_outlined),
            label: Text(reviewing ? 'Close preview' : 'Review support report'),
          ),
          if (reviewing) ...[
            const Footnote(
              'Only the information below will be copied or shared. Storage space stays on this phone.',
            ),
            DecoratedBox(
              decoration: BoxDecoration(
                color: c.surface,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: SelectableText(
                  current.preview,
                  key: const Key('diagnosticPreview'),
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 13,
                    height: 1.45,
                    color: c.text,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            InsetGroup(
              children: [
                if (widget.exporter != null)
                  ActionRow(
                    key: const Key('exportDiagnostic'),
                    title: 'Export diagnostics',
                    detail: 'Save a JSON report in Files',
                    icon: Icons.folder_open,
                    onTap: disabled ? null : () => _deliver('files'),
                  ),
                if (widget.sharing != null)
                  ActionRow(
                    key: const Key('shareDiagnostic'),
                    title: 'Share report',
                    icon: Icons.ios_share,
                    onTap: disabled ? null : () => _deliver('share'),
                  ),
                ActionRow(
                  key: const Key('copyDiagnostic'),
                  title: 'Copy report',
                  icon: Icons.copy,
                  onTap: disabled ? null : () => _deliver('copy'),
                ),
              ],
            ),
          ],
        ],
        if (status != null)
          Semantics(liveRegion: true, child: Footnote(status!)),
      ],
    );
  }
}
