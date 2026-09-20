import 'package:flutter/material.dart';

/// Reading themes supported by the reader.
enum ReaderTheme { light, dark, sepia }

extension ReaderThemeX on ReaderTheme {
  String get label => switch (this) {
    ReaderTheme.light => '浅色',
    ReaderTheme.dark => '深色',
    ReaderTheme.sepia => '护眼',
  };

  Brightness get brightness =>
      this == ReaderTheme.dark ? Brightness.dark : Brightness.light;

  Color get background => switch (this) {
    ReaderTheme.light => const Color(0xFFF6F8F5),
    ReaderTheme.dark => const Color(0xFF141916),
    ReaderTheme.sepia => const Color(0xFFEEE2CB),
  };

  Color get foreground => switch (this) {
    ReaderTheme.light => const Color(0xFF1B2822),
    ReaderTheme.dark => const Color(0xFFE5EDE6),
    ReaderTheme.sepia => const Color(0xFF4D4034),
  };

  Color get muted => this == ReaderTheme.sepia
      ? const Color(0xFF635341)
      : foreground.withValues(alpha: 0.62);

  Color? get annotationBackground =>
      this == ReaderTheme.sepia ? const Color(0xFFD9C28B) : null;

  Color get divider => foreground.withValues(alpha: 0.12);
}

/// Reading preferences persisted in shared preferences.
class ReaderPreferences {
  const ReaderPreferences({
    this.fontScale = 1.0,
    this.lineHeight = 1.6,
    this.theme = ReaderTheme.light,
  });

  final double fontScale;
  final double lineHeight;
  final ReaderTheme theme;

  ReaderPreferences copyWith({
    double? fontScale,
    double? lineHeight,
    ReaderTheme? theme,
  }) => ReaderPreferences(
    fontScale: fontScale ?? this.fontScale,
    lineHeight: lineHeight ?? this.lineHeight,
    theme: theme ?? this.theme,
  );

  Map<String, dynamic> toJson() => {
    'fontScale': fontScale,
    'lineHeight': lineHeight,
    'theme': theme.name,
  };

  factory ReaderPreferences.fromJson(Map<String, dynamic> json) =>
      ReaderPreferences(
        fontScale: (json['fontScale'] as num?)?.toDouble() ?? 1.0,
        lineHeight: (json['lineHeight'] as num?)?.toDouble() ?? 1.6,
        theme: ReaderTheme.values.firstWhere(
          (value) => value.name == json['theme'],
          orElse: () => ReaderTheme.light,
        ),
      );
}

ThemeData buildAppTheme(ReaderTheme theme) {
  final isSepia = theme == ReaderTheme.sepia;
  final isDark = theme == ReaderTheme.dark;
  final scheme = ColorScheme.fromSeed(
    seedColor: isSepia ? const Color(0xFF785837) : const Color(0xFF216653),
    brightness: theme.brightness,
  );
  final colors = switch (theme) {
    ReaderTheme.sepia => scheme.copyWith(
      surface: theme.background,
      surfaceBright: const Color(0xFFF3E8D3),
      surfaceDim: const Color(0xFFE3D5BC),
      surfaceContainerLowest: const Color(0xFFF3E8D3),
      surfaceContainerLow: const Color(0xFFEBDEC6),
      surfaceContainer: const Color(0xFFE8DBC2),
      surfaceContainerHigh: const Color(0xFFE5D7BE),
      surfaceContainerHighest: const Color(0xFFE1D2B8),
      onSurface: theme.foreground,
      onSurfaceVariant: theme.muted,
      outlineVariant: const Color(0xFFC9B99D),
    ),
    ReaderTheme.light => scheme.copyWith(
      surface: theme.background,
      surfaceContainerLowest: Colors.white,
      surfaceContainerLow: const Color(0xFFF0F4EF),
      surfaceContainer: const Color(0xFFEBF1EB),
      outlineVariant: const Color(0xFFD7E1D8),
      onSurface: theme.foreground,
    ),
    ReaderTheme.dark => scheme.copyWith(
      surface: theme.background,
      surfaceContainerLowest: const Color(0xFF1B231E),
      surfaceContainerLow: const Color(0xFF202923),
      surfaceContainer: const Color(0xFF25312A),
      outlineVariant: const Color(0xFF384A3F),
      onSurface: theme.foreground,
    ),
  };
  final defaults = ThemeData(useMaterial3: true, colorScheme: colors);
  final text = defaults.textTheme;
  final fieldBorder = OutlineInputBorder(
    borderRadius: BorderRadius.circular(12),
    borderSide: BorderSide(color: colors.outlineVariant),
  );
  return defaults.copyWith(
    scaffoldBackgroundColor: theme.background,
    textTheme: text.copyWith(
      titleLarge: text.titleLarge?.copyWith(fontWeight: FontWeight.w700),
      titleMedium: text.titleMedium?.copyWith(fontWeight: FontWeight.w600),
    ),
    textSelectionTheme: isSepia
        ? const TextSelectionThemeData(
            selectionColor: Color(0xFFD6C3A4),
            selectionHandleColor: Color(0xFF795839),
          )
        : null,
    appBarTheme: AppBarTheme(
      backgroundColor: theme.background,
      foregroundColor: theme.foreground,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: text.titleLarge?.copyWith(
        color: theme.foreground,
        fontWeight: FontWeight.w700,
      ),
    ),
    cardTheme: CardThemeData(
      color: colors.surfaceContainerLowest,
      elevation: 0,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: colors.outlineVariant),
        borderRadius: BorderRadius.circular(16),
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: colors.surface,
      modalBackgroundColor: colors.surface,
      surfaceTintColor: Colors.transparent,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
    ),
    inputDecorationTheme: InputDecorationThemeData(
      filled: true,
      fillColor: colors.surface,
      border: fieldBorder,
      enabledBorder: fieldBorder,
      focusedBorder: fieldBorder.copyWith(
        borderSide: BorderSide(color: colors.primary, width: 1.5),
      ),
    ),
    listTileTheme: ListTileThemeData(iconColor: colors.onSurfaceVariant),
    dividerTheme: DividerThemeData(color: colors.outlineVariant),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      backgroundColor: isDark
          ? colors.surfaceContainerHigh
          : colors.inverseSurface,
      contentTextStyle: text.bodyMedium?.copyWith(
        color: isDark ? colors.onSurface : colors.onInverseSurface,
      ),
    ),
  );
}
