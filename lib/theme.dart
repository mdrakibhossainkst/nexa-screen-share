import 'package:flutter/material.dart';

/// Nexa Screen Share design tokens.
/// Solid colours only, no gradients anywhere. Primary is the logo blue.
class NexaColors {
  static const primary = Color(0xFF2F6BFF);
  static const primaryDark = Color(0xFF1F55D6);
  static const green = Color(0xFF22C55E);
  static const red = Color(0xFFEF4444);

  // Dark
  static const darkBg = Color(0xFF0B1220);
  static const darkCard = Color(0xFF141E33);
  static const darkCard2 = Color(0xFF1A2742);
  static const darkBorder = Color(0xFF22314F);
  static const darkText = Color(0xFFF2F6FF);
  static const darkMuted = Color(0xFF93A4C4);

  // Light
  static const lightBg = Color(0xFFF5F8FF);
  static const lightCard = Color(0xFFFFFFFF);
  static const lightCard2 = Color(0xFFEAF1FF);
  static const lightBorder = Color(0xFFD9E4F8);
  static const lightText = Color(0xFF0E1B33);
  static const lightMuted = Color(0xFF5B6B8C);
}

ThemeData nexaTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final scheme = ColorScheme(
    brightness: brightness,
    primary: NexaColors.primary,
    onPrimary: Colors.white,
    secondary: NexaColors.primary,
    onSecondary: Colors.white,
    error: NexaColors.red,
    onError: Colors.white,
    surface: dark ? NexaColors.darkCard : NexaColors.lightCard,
    onSurface: dark ? NexaColors.darkText : NexaColors.lightText,
  );
  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    scaffoldBackgroundColor: dark ? NexaColors.darkBg : NexaColors.lightBg,
    fontFamily: null,
    appBarTheme: AppBarTheme(
      backgroundColor: dark ? NexaColors.darkBg : NexaColors.lightBg,
      foregroundColor: dark ? NexaColors.darkText : NexaColors.lightText,
      elevation: 0,
      centerTitle: false,
    ),
    cardTheme: CardThemeData(
      color: dark ? NexaColors.darkCard : NexaColors.lightCard,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(
            color: dark ? NexaColors.darkBorder : NexaColors.lightBorder),
      ),
      margin: EdgeInsets.zero,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: NexaColors.primary,
        foregroundColor: Colors.white,
        minimumSize: const Size(0, 54),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: dark ? NexaColors.darkText : NexaColors.lightText,
        side: BorderSide(
            color: dark ? NexaColors.darkBorder : NexaColors.lightBorder),
        minimumSize: const Size(0, 50),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: dark ? NexaColors.darkCard : NexaColors.lightCard,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(
            color: dark ? NexaColors.darkBorder : NexaColors.lightBorder),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: BorderSide(
            color: dark ? NexaColors.darkBorder : NexaColors.lightBorder),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: NexaColors.primary, width: 2),
      ),
    ),
    dividerTheme: DividerThemeData(
      color: dark ? NexaColors.darkBorder : NexaColors.lightBorder,
      thickness: 1,
      space: 1,
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: dark ? NexaColors.darkCard2 : NexaColors.lightText,
      contentTextStyle: const TextStyle(color: Colors.white),
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: dark ? NexaColors.darkCard : NexaColors.lightCard,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
    ),
  );
}

extension NexaThemeX on BuildContext {
  bool get isDark => Theme.of(this).brightness == Brightness.dark;
  Color get muted => isDark ? NexaColors.darkMuted : NexaColors.lightMuted;
  Color get card2 => isDark ? NexaColors.darkCard2 : NexaColors.lightCard2;
  Color get border => isDark ? NexaColors.darkBorder : NexaColors.lightBorder;
}
