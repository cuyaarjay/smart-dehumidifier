import 'package:flutter/material.dart';

/// Palette inspired by a dark "smart home OS" dashboard: near-black canvas,
/// flat charcoal cards, a lime accent and a cool cyan for water/humidity.
class AppColors {
  static const bg = Color(0xFF0A0B0B);
  static const card = Color(0xFF141716);
  static const card2 = Color(0xFF1C201E);
  static const border = Color(0xFF242927);
  static const surface = card;
  static const text = Color(0xFFF3F5F1);
  static const dim = Color(0xFF8A908C);
  static const lime = Color(0xFFC8F23A);
  static const limeDeep = Color(0xFF9BC21C);
  static const cyan = Color(0xFF3CC3F5);
  static const blue = Color(0xFF2F80ED);
  static const orange = Color(0xFFFF8A4C);
  static const amber = Color(0xFFF6C64E);
  static const rose = Color(0xFFFF5D73);
  static const offBar = Color(0xFF2E3431);
}

/// Where the current RH sits relative to the 40–60% range and the control band.
enum RhZone { none, dry, comfort, elevated, humid }

RhZone zoneOf(double? rh, double rhOn, double rhOff) {
  if (rh == null) return RhZone.none;
  if (rh < 40) return RhZone.dry;
  if (rh >= rhOn) return RhZone.humid;
  if (rh > rhOff) return RhZone.elevated;
  return RhZone.comfort;
}

extension RhZoneX on RhZone {
  String get label => switch (this) {
        RhZone.none => 'No data',
        RhZone.dry => 'Dry',
        RhZone.comfort => 'Comfortable',
        RhZone.elevated => 'Elevated',
        RhZone.humid => 'Humid',
      };

  Color get color => switch (this) {
        RhZone.none => AppColors.dim,
        RhZone.dry => AppColors.amber,
        RhZone.comfort => AppColors.lime,
        RhZone.elevated => AppColors.cyan,
        RhZone.humid => AppColors.orange,
      };
}

ThemeData buildTheme() {
  final base = ThemeData(
    brightness: Brightness.dark,
    useMaterial3: true,
    colorScheme: ColorScheme.fromSeed(
      seedColor: AppColors.lime,
      brightness: Brightness.dark,
      primary: AppColors.lime,
      onPrimary: Colors.black,
      surface: AppColors.card,
    ),
    scaffoldBackgroundColor: AppColors.bg,
  );
  OutlineInputBorder border(Color c, [double w = 1]) =>
      OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide(color: c, width: w));
  return base.copyWith(
    textTheme: base.textTheme.apply(bodyColor: AppColors.text, displayColor: AppColors.text),
    snackBarTheme: const SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: AppColors.card2,
      contentTextStyle: TextStyle(color: AppColors.text),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: AppColors.card2,
      labelStyle: const TextStyle(color: AppColors.dim),
      prefixIconColor: AppColors.dim,
      border: border(AppColors.border),
      enabledBorder: border(AppColors.border),
      focusedBorder: border(AppColors.lime, 1.4),
    ),
  );
}
