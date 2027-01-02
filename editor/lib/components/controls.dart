// Dart · controls.dart · Flutter 3.47 · shared iPhone controls
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../app_theme.dart';

class InsetGroup extends StatelessWidget {
  const InsetGroup({
    super.key,
    required this.children,
    this.padding = EdgeInsets.zero,
    this.inset = 52,
  });
  final List<Widget> children;
  final EdgeInsetsGeometry padding;
  final double inset;

  @override
  Widget build(BuildContext context) => Material(
    color: AppTheme.of(context).surface,
    borderRadius: BorderRadius.circular(17),
    clipBehavior: Clip.antiAlias,
    child: Padding(
      padding: padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (i, child) in children.indexed) ...[
            if (i > 0) Divider(height: 1, thickness: .5, indent: inset),
            child,
          ],
        ],
      ),
    ),
  );
}

class ActionRow extends StatelessWidget {
  const ActionRow({
    super.key,
    required this.icon,
    required this.title,
    this.detail,
    this.value,
    this.onTap,
    this.trailing,
    this.accessory = true,
    this.compact = false,
    this.accent = false,
    this.destructive = false,
    this.iconColor,
    this.detailColor,
    this.valueColor,
  });
  final IconData icon;
  final String title;
  final String? detail, value;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool accessory, accent, destructive, compact;
  final Color? iconColor, detailColor, valueColor;

  @override
  Widget build(BuildContext context) {
    final c = AppTheme.of(context);
    final tint = destructive
        ? c.error
        : accent
        ? c.accent
        : c.text;
    return Semantics(
      // A read-only row still needs an independent stop, even beside a button.
      container: onTap == null,
      button: onTap != null,
      child: InkWell(
        onTap: onTap,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: compact ? 48 : 54),
          child: Padding(
            padding: compact
                ? const EdgeInsets.fromLTRB(16, 7, 14, 7)
                : const EdgeInsets.fromLTRB(16, 12, 14, 12),
            child: LayoutBuilder(
              builder: (context, box) {
                final stack =
                    MediaQuery.textScalerOf(context).scale(16) > 21 ||
                    box.maxWidth < 275 ||
                    (value != null && title.length + value!.length > 34);
                final readout = value == null
                    ? null
                    : Text(
                        value!,
                        style: TextStyle(
                          fontSize: 15,
                          height: 1.35,
                          color: valueColor ?? c.muted,
                        ),
                      );
                return Row(
                  children: [
                    Icon(
                      icon,
                      size: 21,
                      color: iconColor ?? (destructive ? c.error : c.accent),
                    ),
                    const SizedBox(width: 13),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            style: TextStyle(
                              fontSize: 16.5,
                              height: 1.25,
                              fontWeight: FontWeight.w500,
                              letterSpacing: -.2,
                              color: tint,
                            ),
                          ),
                          if (detail != null) ...[
                            const SizedBox(height: 3),
                            Text(
                              detail!,
                              style: TextStyle(
                                fontSize: 13.5,
                                height: 1.32,
                                color: detailColor ?? c.muted,
                              ),
                            ),
                          ],
                          if (readout != null && stack) ...[
                            const SizedBox(height: 3),
                            readout,
                          ],
                        ],
                      ),
                    ),
                    if (readout != null && !stack) ...[
                      const SizedBox(width: 8),
                      Flexible(
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: readout,
                        ),
                      ),
                    ],
                    if (trailing != null) ...[
                      const SizedBox(width: 6),
                      trailing!,
                    ] else if (onTap != null && accessory) ...[
                      const SizedBox(width: 8),
                      Icon(
                        CupertinoIcons.chevron_forward,
                        size: 15,
                        color: c.subtle,
                      ),
                    ],
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class MainAction extends StatelessWidget {
  const MainAction({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.busy = false,
    this.compact = false,
  });
  final String label;
  final IconData? icon;
  final VoidCallback? onPressed;
  final bool busy;
  final bool compact;
  @override
  Widget build(BuildContext context) => FilledButton(
    onPressed: busy ? null : onPressed,
    style: FilledButton.styleFrom(
      minimumSize: Size(0, compact ? 48 : 54),
      padding: EdgeInsets.symmetric(horizontal: 14, vertical: compact ? 5 : 14),
      backgroundColor: AppTheme.of(context).button,
      foregroundColor: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (busy)
          const CupertinoActivityIndicator()
        else if (icon != null)
          Icon(icon, size: 20),
        if (busy || icon != null) const SizedBox(width: 8),
        Flexible(
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontWeight: FontWeight.w600,
              fontSize: compact ? 16 : 17,
              height: compact ? 1.2 : 1.24,
              letterSpacing: -.25,
            ),
          ),
        ),
      ],
    ),
  );
}

class SectionLabel extends StatelessWidget {
  const SectionLabel(this.title, {super.key});
  final String title;
  @override
  Widget build(BuildContext context) => Semantics(
    header: true,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(5, 20, 4, 9),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w600,
          color: AppTheme.of(context).muted,
          letterSpacing: -.1,
        ),
      ),
    ),
  );
}

/// Offer a line break before the suffix without changing the name exposed
/// to accessibility, storage or export. Long stems still wrap at full size.
class FileLabel extends StatelessWidget {
  const FileLabel(this.name, {super.key, this.style});
  final String name;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    // Some receipt labels include a status on the next line.
    final newline = name.indexOf('\n');
    final end = newline < 0 ? name.length : newline;
    final dot = name.lastIndexOf('.', end);
    if (dot <= 0 || dot == end - 1) return Text(name, style: style);
    return Text.rich(
      TextSpan(
        text: '${name.substring(0, dot)}\u200b${name.substring(dot)}',
        semanticsLabel: name,
      ),
      style: style,
    );
  }
}

class Footnote extends StatelessWidget {
  const Footnote(this.text, {super.key, this.centered = false});
  final String text;
  final bool centered;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 8, 4, 4),
    child: Text(
      text,
      textAlign: centered ? TextAlign.center : TextAlign.start,
      style: TextStyle(
        fontSize: 13.5,
        height: 1.36,
        color: AppTheme.of(context).muted,
      ),
    ),
  );
}
