import 'package:flutter/material.dart';

/// Shared colors for the editor, Settings and every nested route.
@immutable
class AppTheme {
  const AppTheme._({
    required this.background,
    required this.surface,
    required this.raised,
    required this.border,
    required this.text,
    required this.muted,
    required this.subtle,
    required this.accent,
    required this.success,
    required this.error,
    required this.errorSurface,
    required this.errorBorder,
    required this.warning,
    required this.warningSurface,
  });

  Color get button =>
      this == dark ? const Color(0xff1468D4) : const Color(0xff005FC5);
  final Color background;
  final Color surface;
  final Color raised;
  final Color border;
  final Color text;
  final Color muted;
  final Color subtle;
  final Color accent;
  final Color success;
  final Color error;
  final Color errorSurface;
  final Color errorBorder;
  final Color warning;
  final Color warningSurface;

  static const light = AppTheme._(
    background: Color(0xFFF2F2F7),
    surface: Color(0xFFFFFFFF),
    raised: Color(0xFFE9E9EF),
    border: Color(0xFFD7D7DE),
    text: Color(0xFF101114),
    muted: Color(0xFF606570),
    subtle: Color(0xFF686871),
    accent: Color(0xFF0059BE),
    success: Color(0xFF18733A),
    error: Color(0xFFB4232D),
    errorSurface: Color(0xFFFFEDEF),
    errorBorder: Color(0xFFE8BBC0),
    warning: Color(0xFF895000),
    warningSurface: Color(0xFFFFF4D9),
  );

  static const dark = AppTheme._(
    background: Color(0xFF000000),
    surface: Color(0xFF1C1C1E),
    raised: Color(0xFF2C2C2E),
    border: Color(0xFF38383D),
    text: Color(0xFFF7F7F9),
    muted: Color(0xFFB4B5BD),
    subtle: Color(0xFF9999A2),
    accent: Color(0xFF64ABFF),
    success: Color(0xFF62D58B),
    error: Color(0xFFFFA2AA),
    errorSurface: Color(0xFF2C1419),
    errorBorder: Color(0xFF63313A),
    warning: Color(0xFFFFC173),
    warningSurface: Color(0xFF2C2414),
  );

  static AppTheme of(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark ? dark : light;

  // The Material keyboard clock needs 280 points plus insets in 12-hour mode.
  // Resize only the empty space around it so AM/PM and OK stay on screen.
  static Widget clockDialog(BuildContext context, Widget? child) {
    final width =
        MediaQuery.sizeOf(context).width -
        MediaQuery.paddingOf(context).horizontal;
    final inset = ((width - 312) / 2).clamp(4.0, 24.0);
    final colors = of(context);
    final theme = Theme.of(context);
    return Theme(
      data: theme.copyWith(
        timePickerTheme: theme.timePickerTheme.copyWith(
          padding: EdgeInsets.symmetric(horizontal: inset, vertical: 24),
          // The day-period segment is fixed at 52 by 36 even with large text.
          dayPeriodTextStyle: theme.textTheme.labelLarge?.copyWith(
            fontSize: MediaQuery.textScalerOf(context).scale(14) > 24 ? 12 : 14,
            height: 1.15,
          ),
          dayPeriodColor: WidgetStateColor.resolveWith(
            (states) => states.contains(WidgetState.selected)
                ? colors.button
                : Colors.transparent,
          ),
          dayPeriodTextColor: WidgetStateColor.resolveWith(
            (states) => states.contains(WidgetState.selected)
                ? Colors.white
                : colors.text,
          ),
        ),
      ),
      child: child!,
    );
  }

  static ThemeData lightTheme() => _data(Brightness.light, light);
  static ThemeData darkTheme() => _data(Brightness.dark, dark);

  static ThemeData _data(Brightness brightness, AppTheme colors) {
    final scheme =
        ColorScheme.fromSeed(
          seedColor: colors.accent,
          brightness: brightness,
        ).copyWith(
          primary: colors.accent,
          onPrimary: brightness == Brightness.dark
              ? Colors.black
              : Colors.white,
          surface: colors.surface,
          onSurface: colors.text,
          onSurfaceVariant: colors.muted,
          outline: colors.border,
          error: colors.error,
          errorContainer: colors.errorSurface,
          onErrorContainer: colors.error,
        );
    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: colors.background,
      canvasColor: colors.surface,
      dividerColor: colors.border,
      switchTheme: SwitchThemeData(
        thumbColor: const WidgetStatePropertyAll(Colors.white),
        trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
        trackColor: WidgetStateProperty.resolveWith((states) {
          final color = states.contains(WidgetState.selected)
              ? colors.button
              : const Color(0xff686B74);
          return states.contains(WidgetState.disabled)
              ? color.withValues(alpha: 0.45)
              : color;
        }),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: colors.button,
          foregroundColor: Colors.white,
          disabledBackgroundColor: colors.raised,
          disabledForegroundColor: colors.muted,
          // Switch fill and ink together when an action becomes available.
          // A fading label can disappear against an already-blue fill.
          animationDuration: Duration.zero,
        ),
      ),
      cardTheme: CardThemeData(
        color: colors.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      ),
      iconTheme: IconThemeData(color: colors.text),
      appBarTheme: AppBarTheme(
        backgroundColor: colors.background,
        foregroundColor: colors.text,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        centerTitle: true,
        toolbarHeight: 50,
        titleTextStyle: TextStyle(
          fontFamily: Typography.material2021().black.titleMedium?.fontFamily,
          fontSize: 17,
          fontWeight: FontWeight.w600,
          letterSpacing: -.35,
          color: colors.text,
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: colors.surface,
        surfaceTintColor: Colors.transparent,
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: colors.surface,
        modalBackgroundColor: colors.surface,
        surfaceTintColor: Colors.transparent,
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: colors.surface,
        surfaceTintColor: Colors.transparent,
        textStyle: TextStyle(color: colors.text),
      ),
      listTileTheme: ListTileThemeData(
        textColor: colors.text,
        iconColor: colors.muted,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: colors.surface,
        hintStyle: TextStyle(color: colors.muted),
        labelStyle: TextStyle(color: colors.muted),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: colors.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: colors.border),
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: colors.surface,
        surfaceTintColor: Colors.transparent,
        indicatorColor: colors.accent.withValues(alpha: 0.14),
      ),
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: colors.accent,
        selectionColor: colors.accent.withValues(alpha: 0.25),
        selectionHandleColor: colors.accent,
      ),
    );
  }
}
