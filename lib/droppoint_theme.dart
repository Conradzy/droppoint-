// ─────────────────────────────────────────────────────────────────────────────
// DropPoint — Centralized Design System
//
// Drop-in theme + reusable widgets. Import this once and use the helpers
// (DPColors, DPText, DPGradients, DPShadows, DPSpacing, DPRadius, dpButton,
// dpCard, dpInputDecoration, etc.) anywhere in the app.
//
// All visual tokens live here so screens stay clean and consistent.
// No business logic, streams, or Firestore calls — purely visual.
// ─────────────────────────────────────────────────────────────────────────────

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

// ── BRAND PALETTE ────────────────────────────────────────────────────────────

class DPColors {
  // Core blues (matches DropPoint landing page identity)
  static const Color navy        = Color(0xFF0C2F56); // primary deep blue
  static const Color navyDeep    = Color(0xFF011129); // ink
  static const Color blue        = Color(0xFF1E5A8C); // mid blue
  static const Color blueLight   = Color(0xFF73ADD2); // sky blue
  static const Color blueSoft    = Color(0xFFB8DDF0); // wash
  static const Color blueAccent  = Color(0xFF1C8AF1); // CTA blue
  static const Color blueAccent2 = Color(0xFF1565C0); // deep accent

  // Neutrals
  static const Color ink         = Color(0xFF0F172A);
  static const Color text        = Color(0xFF1F2937);
  static const Color textMuted   = Color(0xFF64748B);
  static const Color textFaint   = Color(0xFF94A3B8);
  static const Color border      = Color(0xFFE2E8F0);
  static const Color borderSoft  = Color(0xFFEEF2F7);
  static const Color surface     = Colors.white;
  static const Color surfaceTint = Color(0xFFF6F9FC);
  static const Color surfaceAlt  = Color(0xFFF3F7FB);

  // Status
  static const Color success     = Color(0xFF16A34A);
  static const Color successSoft = Color(0xFFE8F5E9);
  static const Color warning     = Color(0xFFE65100);
  static const Color warningSoft = Color(0xFFFFF3E0);
  static const Color danger      = Color(0xFFD32F2F);
  static const Color dangerSoft  = Color(0xFFFFEBEE);
  static const Color info        = Color(0xFF0288D1);
  static const Color infoSoft    = Color(0xFFE3F2FD);
}

// Backwards-compat alias for screens that reference `kBrandBlue`.
const Color kBrandBlue = DPColors.blueLight;

// ── GRADIENTS ────────────────────────────────────────────────────────────────

class DPGradients {
  /// Hero / landing gradient. Bottom→top, deep navy → sky.
  static const LinearGradient brand = LinearGradient(
    begin: Alignment.bottomCenter,
    end: Alignment.topCenter,
    colors: [DPColors.navy, DPColors.blue, DPColors.blueLight],
  );

  /// Auth / verification gradient. Diagonal, navy → sky → ink.
  static const LinearGradient brandDiagonal = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [DPColors.navy, DPColors.blueLight, DPColors.navyDeep],
  );

  /// Dashboard hero card. Subtle navy → blue accent.
  static const LinearGradient heroCard = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [DPColors.navy, DPColors.blueAccent2],
  );

  /// Soft surface gradient for tinted cards.
  static const LinearGradient softTint = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFFE3F2FD), Color(0xFFBBDEFB)],
  );
}

// ── SHADOWS ──────────────────────────────────────────────────────────────────

class DPShadows {
  static List<BoxShadow> get sm => [
        BoxShadow(
          color: Colors.black.withOpacity(0.04),
          blurRadius: 6,
          offset: const Offset(0, 2),
        ),
      ];

  static List<BoxShadow> get md => [
        BoxShadow(
          color: Colors.black.withOpacity(0.06),
          blurRadius: 12,
          offset: const Offset(0, 4),
        ),
      ];

  static List<BoxShadow> get lg => [
        BoxShadow(
          color: Colors.black.withOpacity(0.08),
          blurRadius: 20,
          offset: const Offset(0, 8),
        ),
      ];

  static List<BoxShadow> get card => [
        BoxShadow(
          color: const Color(0xFF0C2F56).withOpacity(0.06),
          blurRadius: 14,
          offset: const Offset(0, 4),
        ),
      ];

  static List<BoxShadow> get hero => [
        BoxShadow(
          color: const Color(0xFF0C2F56).withOpacity(0.18),
          blurRadius: 24,
          offset: const Offset(0, 10),
        ),
      ];
}

// ── SPACING & RADII ──────────────────────────────────────────────────────────

class DPSpacing {
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 20;
  static const double xxl = 24;
  static const double xxxl = 32;
}

class DPRadius {
  static const Radius xs = Radius.circular(8);
  static const Radius sm = Radius.circular(12);
  static const Radius md = Radius.circular(16);
  static const Radius lg = Radius.circular(20);
  static const Radius xl = Radius.circular(24);
  static const Radius pill = Radius.circular(999);

  static BorderRadius all(double r) => BorderRadius.circular(r);
}

// ── TYPOGRAPHY (Poppins) ─────────────────────────────────────────────────────

class DPText {
  static TextStyle _p({
    double size = 14,
    FontWeight weight = FontWeight.w500,
    Color color = DPColors.text,
    double? height,
    double? letterSpacing,
  }) =>
      GoogleFonts.poppins(
        fontSize: size,
        fontWeight: weight,
        color: color,
        height: height,
        letterSpacing: letterSpacing,
      );

  // Display
  static TextStyle display(Color c) =>
      _p(size: 32, weight: FontWeight.w800, color: c, height: 1.2);

  static TextStyle h1({Color color = DPColors.ink}) =>
      _p(size: 26, weight: FontWeight.w800, color: color, height: 1.25);

  static TextStyle h2({Color color = DPColors.ink}) =>
      _p(size: 22, weight: FontWeight.w800, color: color, height: 1.3);

  static TextStyle h3({Color color = DPColors.ink}) =>
      _p(size: 18, weight: FontWeight.w700, color: color, height: 1.35);

  static TextStyle h4({Color color = DPColors.ink}) =>
      _p(size: 16, weight: FontWeight.w700, color: color, height: 1.4);

  // Body
  static TextStyle body({Color color = DPColors.text}) =>
      _p(size: 14, weight: FontWeight.w500, color: color, height: 1.5);

  static TextStyle bodyStrong({Color color = DPColors.text}) =>
      _p(size: 14, weight: FontWeight.w600, color: color, height: 1.5);

  static TextStyle small({Color color = DPColors.textMuted}) =>
      _p(size: 12, weight: FontWeight.w500, color: color, height: 1.45);

  static TextStyle smallStrong({Color color = DPColors.text}) =>
      _p(size: 12, weight: FontWeight.w700, color: color, height: 1.4);

  static TextStyle eyebrow({Color color = DPColors.textMuted}) => _p(
        size: 11,
        weight: FontWeight.w800,
        color: color,
        letterSpacing: 0.8,
      );

  static TextStyle button({Color color = Colors.white}) =>
      _p(size: 15, weight: FontWeight.w700, color: color, letterSpacing: 0.2);

  static TextStyle metric({Color color = DPColors.ink}) =>
      _p(size: 22, weight: FontWeight.w800, color: color, height: 1.1);

  static TextStyle price({Color color = DPColors.ink}) =>
      _p(size: 18, weight: FontWeight.w800, color: color);
}

// ── INPUT DECORATIONS ────────────────────────────────────────────────────────

InputDecoration dpInputDecoration({
  required String label,
  String? hint,
  Widget? prefixIcon,
  Widget? suffixIcon,
  bool dense = false,
}) {
  return InputDecoration(
    labelText: label,
    hintText: hint ?? label,
    hintStyle: GoogleFonts.poppins(
      color: DPColors.textFaint,
      fontSize: dense ? 13 : 14,
      fontWeight: FontWeight.w400,
    ),
    labelStyle: GoogleFonts.poppins(
      color: DPColors.textMuted,
      fontSize: dense ? 13 : 14,
      fontWeight: FontWeight.w500,
    ),
    floatingLabelStyle: GoogleFonts.poppins(
      color: DPColors.navy,
      fontWeight: FontWeight.w600,
      fontSize: dense ? 13 : 14,
    ),
    prefixIcon: prefixIcon,
    suffixIcon: suffixIcon,
    floatingLabelBehavior: FloatingLabelBehavior.auto,
    filled: true,
    fillColor: Colors.white,
    isDense: dense,
    contentPadding: EdgeInsets.symmetric(
      horizontal: dense ? 12 : 16,
      vertical: dense ? 12 : 16,
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: const BorderSide(color: DPColors.border, width: 1),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: const BorderSide(color: DPColors.blueAccent, width: 1.6),
    ),
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: const BorderSide(color: DPColors.border, width: 1),
    ),
    errorBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: const BorderSide(color: DPColors.danger, width: 1.4),
    ),
  );
}

/// Variant for the auth/landing screens (translucent on the dark gradient).
InputDecoration dpAuthInputDecoration({
  required String label,
  String? hint,
  bool dense = false,
}) {
  return InputDecoration(
    labelText: label,
    hintText: hint ?? label,
    hintStyle: GoogleFonts.poppins(
      color: const Color(0xFF7D8793),
      fontSize: dense ? 13 : 14,
    ),
    labelStyle: GoogleFonts.poppins(
      color: const Color(0xFF6B7480),
      fontSize: dense ? 13 : 14,
      fontWeight: FontWeight.w500,
    ),
    floatingLabelStyle: GoogleFonts.poppins(
      color: DPColors.navy,
      fontWeight: FontWeight.w700,
      fontSize: dense ? 13 : 14,
    ),
    floatingLabelBehavior: FloatingLabelBehavior.auto,
    filled: true,
    fillColor: const Color(0xFFF1F8FF),
    isDense: dense,
    contentPadding: EdgeInsets.symmetric(
      horizontal: dense ? 12 : 14,
      vertical: dense ? 12 : 16,
    ),
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(dense ? 12 : 14),
      borderSide: BorderSide.none,
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(dense ? 12 : 14),
      borderSide: BorderSide.none,
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(dense ? 12 : 14),
      borderSide: const BorderSide(color: DPColors.blueAccent, width: 1.5),
    ),
  );
}

// ── BUTTON STYLES ────────────────────────────────────────────────────────────

ButtonStyle dpPrimaryButtonStyle({
  Color background = DPColors.navy,
  Color foreground = Colors.white,
  double radius = 14,
  EdgeInsets padding = const EdgeInsets.symmetric(vertical: 16),
}) {
  return FilledButton.styleFrom(
    backgroundColor: background,
    foregroundColor: foreground,
    elevation: 0,
    padding: padding,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius)),
    textStyle: GoogleFonts.poppins(
      fontSize: 15,
      fontWeight: FontWeight.w700,
      letterSpacing: 0.2,
    ),
  );
}

ButtonStyle dpOutlineButtonStyle({
  Color foreground = DPColors.navy,
  Color border = DPColors.navy,
  double radius = 14,
  EdgeInsets padding = const EdgeInsets.symmetric(vertical: 14),
}) {
  return OutlinedButton.styleFrom(
    foregroundColor: foreground,
    side: BorderSide(color: border, width: 1.4),
    padding: padding,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius)),
    textStyle: GoogleFonts.poppins(
      fontSize: 15,
      fontWeight: FontWeight.w700,
    ),
  );
}

// ── REUSABLE WIDGET HELPERS ──────────────────────────────────────────────────

/// Standard white surface card with soft shadow.
class DPCard extends StatelessWidget {
  const DPCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.margin,
    this.radius = 18,
    this.color = Colors.white,
    this.border,
    this.shadow,
    this.onTap,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final EdgeInsetsGeometry? margin;
  final double radius;
  final Color color;
  final BoxBorder? border;
  final List<BoxShadow>? shadow;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final inner = Container(
      padding: padding,
      margin: margin,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(radius),
        boxShadow: shadow ?? DPShadows.card,
        border: border,
      ),
      child: child,
    );
    if (onTap == null) return inner;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(radius),
        onTap: onTap,
        child: inner,
      ),
    );
  }
}

/// Hero gradient card (used on dashboards).
class DPHeroCard extends StatelessWidget {
  const DPHeroCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(20),
    this.gradient = DPGradients.heroCard,
    this.radius = 24,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final LinearGradient gradient;
  final double radius;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        gradient: gradient,
        borderRadius: BorderRadius.circular(radius),
        boxShadow: DPShadows.hero,
      ),
      child: child,
    );
  }
}

/// Pill-shaped status / category badge.
class DPBadge extends StatelessWidget {
  const DPBadge({
    super.key,
    required this.label,
    this.icon,
    this.color = DPColors.navy,
    this.background,
  });

  final String label;
  final IconData? icon;
  final Color color;
  final Color? background;

  @override
  Widget build(BuildContext context) {
    final bg = background ?? color.withOpacity(0.10);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 13, color: color),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: GoogleFonts.poppins(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: color,
              letterSpacing: 0.2,
            ),
          ),
        ],
      ),
    );
  }
}

/// Quick metric tile (icon + label + value).
class DPMetricCard extends StatelessWidget {
  const DPMetricCard({
    super.key,
    required this.label,
    required this.value,
    required this.icon,
    this.leading,
    this.tint = DPColors.blueAccent,
  });

  final String label;
  final String value;
  final IconData icon;
  /// When set (e.g. peso glyph), replaces [icon] in the leading badge.
  final Widget? leading;
  final Color tint;

  @override
  Widget build(BuildContext context) {
    return DPCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: tint.withOpacity(0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Center(
              child: leading ??
                  Icon(icon, color: tint, size: 20),
            ),
          ),
          const SizedBox(height: 12),
          Text(label, style: DPText.small()),
          const SizedBox(height: 2),
          Text(
            value,
            style: DPText.metric(color: DPColors.ink),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}

/// Light section header (eyebrow style).
class DPSectionHeader extends StatelessWidget {
  const DPSectionHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.action,
  });

  final String title;
  final String? subtitle;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: DPText.h3()),
              if (subtitle != null) ...[
                const SizedBox(height: 2),
                Text(subtitle!, style: DPText.small()),
              ],
            ],
          ),
        ),
        if (action != null) action!,
      ],
    );
  }
}
