import 'package:flutter/material.dart';

/// Linguify brand palette (from linguify.la).
///
/// Navy is the main colour for text and surfaces that need weight; gold is
/// only an accent (active controls, progress, highlights), never body text.
class LinguifyColors {
  LinguifyColors._();

  /// Brand name shown in the app.
  static const String appName = 'Linguify';

  /// Darkest navy.
  static const Color navy950 = Color(0xFF060D1F);

  /// Main brand navy.
  static const Color navy = Color(0xFF0A1730);

  /// Navy used for filled controls.
  static const Color navy800 = Color(0xFF122A52);

  /// Lighter navy for secondary emphasis.
  static const Color navy600 = Color(0xFF274A83);

  /// Brand gold accent.
  static const Color gold = Color(0xFFF2A93B);

  /// Lighter gold for soft backgrounds.
  static const Color gold300 = Color(0xFFFFE0A3);

  /// Deeper gold for icons on white (better contrast than [gold]).
  static const Color goldDeep = Color(0xFFD08A1C);

  /// Page background (soft, slightly blue white).
  static const Color background = Color(0xFFF7F8FC);

  /// Cards, sheets and dialogs.
  static const Color surface = Colors.white;

  /// Light outline for cards and inputs.
  static const Color outline = Color(0xFFE2E7F2);

  /// Main text.
  static const Color ink = Color(0xFF0A1730);

  /// Secondary text.
  static const Color inkMuted = Color(0xFF6C7FA6);

  /// Corner radii.
  static const double radiusSmall = 8;

  /// Medium radius for cards and sheets.
  static const double radiusMedium = 14;

  /// Large radius for dialogs.
  static const double radiusLarge = 22;
}
