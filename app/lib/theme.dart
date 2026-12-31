import 'dart:math' show min;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// The app's look, chosen in Settings, General; each comes light and dark.
enum ThemePalette {
  /// The Tildeck brand: a deep teal band beside the content.
  tildeck,

  /// One calm surface throughout, the band included.
  midnight,

  /// Bright and open, the band as light as the page.
  daylight,
}

/// The Tildeck design tokens: a light and a dark value per name, per
/// palette. Tildeck's values are the admin panel's
/// (panel/app/assets/css/tailwind.css).
@immutable
class TildeckColors extends ThemeExtension<TildeckColors> {
  const TildeckColors({
    required this.page,
    required this.surface,
    required this.raised,
    required this.line,
    required this.tint,
    required this.ink,
    required this.muted,
    required this.brand,
    required this.brandBright,
    required this.brandContrast,
    required this.success,
    required this.danger,
    required this.desk,
    required this.deskInk,
    required this.deskMuted,
    required this.deskBright,
    required this.shadow,
    this._field,
    this._well,
    this._panel,
    this._cardLine,
    this._cardHover,
    this._tabBand,
    this._groupInk,
    this._navShown,
    this._navShownInk,
    this._navShownIcon,
    this._navFooterLine,
    this._ground,
  });

  /// The window behind everything.
  final Color page;

  /// Panels, dialogs, menus, and fields.
  final Color surface;

  /// What sits on a surface and can be picked: cards, list rows.
  final Color raised;
  final Color line;
  final Color tint;
  final Color ink;
  final Color muted;
  final Color brand;
  final Color brandBright;
  final Color brandContrast;
  final Color success;
  final Color danger;

  /// The band that carries the brand: the sidebar and the phone's bar.
  final Color desk;
  final Color deskInk;
  final Color deskMuted;
  final Color deskBright;

  /// The colour of soft shadows under cards, menus, and panels.
  final Color shadow;

  final Color? _field;
  final Color? _well;
  final Color? _panel;
  final Color? _cardLine;
  final Color? _cardHover;
  final Color? _tabBand;
  final Color? _groupInk;
  final Color? _navShown;
  final Color? _navShownInk;
  final Color? _navShownIcon;
  final Color? _navFooterLine;
  final Color? _ground;

  Color get field => _field ?? surface;
  Color get well => _well ?? page;
  Color get panel => _panel ?? surface;
  Color get cardLine => _cardLine ?? line;
  Color get cardHover => _cardHover ?? raised;
  Color get tabBand => _tabBand ?? Color.alphaBlend(ink.withValues(alpha: 0.035), page);
  Color get groupInk => _groupInk ?? muted;
  Color get navShown => _navShown ?? brand.withValues(alpha: 0.18);
  Color get navShownInk => _navShownInk ?? deskInk;
  Color get navShownIcon => _navShownIcon ?? brandBright;
  Color get navFooterLine => _navFooterLine ?? deskMuted.withValues(alpha: 0.2);

  TildeckColors get onPhone {
    final ground = _ground ?? page;
    return TildeckColors(
      page: ground,
      surface: surface,
      raised: raised.computeLuminance() > 0.9 ? surface : raised,
      line: line,
      tint: tint,
      ink: ink,
      muted: muted,
      brand: brand,
      brandBright: brandBright,
      brandContrast: brandContrast,
      success: success,
      danger: danger,
      desk: ground,
      deskInk: ink,
      deskMuted: brand,
      deskBright: brand,
      shadow: shadow,
      field: raised.computeLuminance() > 0.9 ? surface : raised,
      well: ground,
      panel: _panel,
      cardLine: Colors.transparent,
      cardHover: _cardHover,
      groupInk: ink,
      ground: ground,
    );
  }

  Color get fill => muted.withValues(alpha: ink.computeLuminance() > 0.5 ? 0.17 : 0.12);

  Color get brandOnInk => ink.computeLuminance() > 0.5 ? light.brand : brandBright;

  static const light = TildeckColors(
    page: Color(0xFFEFF4F4),
    surface: Color(0xFFFFFFFF),
    raised: Color(0xFFFFFFFF),
    line: Color(0xFFD2DDDE),
    tint: Color(0xFFDEF1EE),
    ink: Color(0xFF0E181C),
    muted: Color(0xFF54666B),
    brand: Color(0xFF0F766E),
    brandBright: Color(0xFF14B8A6),
    brandContrast: Color(0xFFFFFFFF),
    success: Color(0xFF15803D),
    danger: Color(0xFFB91C1C),
    desk: Color(0xFF13292D),
    deskInk: Color(0xFFE7F4F2),
    deskMuted: Color(0xFF97BCB8),
    deskBright: Color(0xFF5EEAD4),
    shadow: Color(0x1A0E181C),
  );

  static const dark = TildeckColors(
    page: Color(0xFF081013),
    surface: Color(0xFF101C20),
    raised: Color(0xFF142328),
    line: Color(0xFF26383D),
    tint: Color(0xFF112C2D),
    ink: Color(0xFFEBF4F3),
    muted: Color(0xFF8DA4A7),
    brand: Color(0xFF2DD4BF),
    brandBright: Color(0xFF5EEAD4),
    brandContrast: Color(0xFF061A1A),
    success: Color(0xFF4ADE80),
    danger: Color(0xFFF87171),
    desk: Color(0xFF0C1E22),
    deskInk: Color(0xFFE7F4F2),
    deskMuted: Color(0xFF8AB2AE),
    deskBright: Color(0xFF5EEAD4),
    shadow: Color(0x66000000),
  );

  static const midnightDark = TildeckColors(
    page: Color(0xFF0F1C1F),
    surface: Color(0xFF0F1C1F),
    raised: Color(0xFF14252A),
    line: Color(0xFF1D3236),
    tint: Color(0xFF12302F),
    ink: Color(0xFFE6F0EF),
    muted: Color(0xFF8AA3A3),
    brand: Color(0xFF2DD4BF),
    brandBright: Color(0xFF5EEAD4),
    brandContrast: Color(0xFF062022),
    success: Color(0xFF4ADE80),
    danger: Color(0xFFF87171),
    desk: Color(0xFF0B1416),
    deskInk: Color(0xFFE6F0EF),
    deskMuted: Color(0xFF9FB3B3),
    deskBright: Color(0xFF5EEAD4),
    shadow: Color(0x73000000),
    field: Color(0xFF0B1416),
    well: Color(0xFF0B1416),
    panel: Color(0xFF14252A),
    cardLine: Colors.transparent,
    cardHover: Color(0xFF193036),
    tabBand: Color(0xFF081012),
    groupInk: Color(0xFFE6F0EF),
    navShown: Color(0xFF12302F),
    navShownInk: Color(0xFF5EEAD4),
    navFooterLine: Colors.transparent,
    ground: Color(0xFF0B1416),
  );

  static const midnightLight = TildeckColors(
    page: Color(0xFFF6F8F8),
    surface: Color(0xFFFFFFFF),
    raised: Color(0xFFFFFFFF),
    line: Color(0xFFD5DFE0),
    tint: Color(0xFFDDF0EC),
    ink: Color(0xFF0E181C),
    muted: Color(0xFF55676B),
    brand: Color(0xFF0F766E),
    brandBright: Color(0xFF14B8A6),
    brandContrast: Color(0xFFFFFFFF),
    success: Color(0xFF15803D),
    danger: Color(0xFFB91C1C),
    desk: Color(0xFFE9EEEF),
    deskInk: Color(0xFF0E181C),
    deskMuted: Color(0xFF55676B),
    deskBright: Color(0xFF0F766E),
    shadow: Color(0x170E181C),
    well: Color(0xFFE9EEEF),
    tabBand: Color(0xFFE1E7E8),
    groupInk: Color(0xFF0E181C),
    navShown: Color(0xFFDDF0EC),
    navShownInk: Color(0xFF0F766E),
    navShownIcon: Color(0xFF0F766E),
    navFooterLine: Colors.transparent,
    ground: Color(0xFFE9EEEF),
  );

  static const daylightLight = TildeckColors(
    page: Color(0xFFFFFFFF),
    surface: Color(0xFFFFFFFF),
    raised: Color(0xFFF7FAFA),
    line: Color(0xFFE3EAEB),
    tint: Color(0xFFE8F4F2),
    ink: Color(0xFF101A1E),
    muted: Color(0xFF5B6D71),
    brand: Color(0xFF0F766E),
    brandBright: Color(0xFF14B8A6),
    brandContrast: Color(0xFFFFFFFF),
    success: Color(0xFF15803D),
    danger: Color(0xFFB91C1C),
    desk: Color(0xFFF3F6F6),
    deskInk: Color(0xFF101A1E),
    deskMuted: Color(0xFF4C5F63),
    deskBright: Color(0xFF0F766E),
    shadow: Color(0x14101A1E),
    ground: Color(0xFFF1F4F4),
  );

  static const daylightDark = TildeckColors(
    page: Color(0xFF151D20),
    surface: Color(0xFF1A2427),
    raised: Color(0xFF202C30),
    line: Color(0xFF2C3A3E),
    tint: Color(0xFF173533),
    ink: Color(0xFFEEF4F4),
    muted: Color(0xFF9AAEB0),
    brand: Color(0xFF5EEAD4),
    brandBright: Color(0xFF99F6E4),
    brandContrast: Color(0xFF062022),
    success: Color(0xFF4ADE80),
    danger: Color(0xFFF87171),
    desk: Color(0xFF1A2427),
    deskInk: Color(0xFFEEF4F4),
    deskMuted: Color(0xFF9AAEB0),
    deskBright: Color(0xFF5EEAD4),
    shadow: Color(0x59000000),
  );

  static TildeckColors of(ThemePalette palette, Brightness brightness) {
    final dark = brightness == Brightness.dark;
    return switch (palette) {
      ThemePalette.tildeck => dark ? TildeckColors.dark : TildeckColors.light,
      ThemePalette.midnight => dark ? midnightDark : midnightLight,
      ThemePalette.daylight => dark ? daylightDark : daylightLight,
    };
  }

  @override
  TildeckColors copyWith() => this;

  @override
  TildeckColors lerp(TildeckColors? other, double t) => t < 0.5 || other == null ? this : other;
}

const everyCharacterApart = [FontFeature.disable('calt')];

const _materialSegmentHeight = 40.0;

@immutable
class LookShape extends ThemeExtension<LookShape> {
  const LookShape({required this.layered, this.phone = false});

  static LookShape of(ThemePalette palette) =>
      palette == ThemePalette.midnight ? const LookShape(layered: true) : const LookShape(layered: false);

  final bool layered;
  final bool phone;

  LookShape get onPhone => LookShape(layered: layered, phone: true);

  bool get _dense => layered && _desktop;

  double get cardRadius => phone
      ? 14
      : layered
      ? 8
      : 12;
  double get cardPadding => layered ? 8 : 10;
  double get cardGap => layered ? 8 : 12;
  double get mark => phone
      ? 36
      : layered
      ? 32
      : 38;
  double get groupGap => layered ? 14 : 10;
  double get contentCorner => layered ? 10 : 0;
  double get navIcon => _dense ? 18 : 19;
  EdgeInsets? get choicePadding => _dense ? const EdgeInsets.symmetric(horizontal: 12, vertical: 10) : null;
  Duration get arrival => layered ? const Duration(milliseconds: 140) : Duration.zero;

  double text(double usual) => phone
      ? usual + 1.5
      : _dense
      ? min(usual, usual >= 15 ? 13.5 : 13)
      : usual;

  double smallText(double usual) => phone
      ? usual + 1
      : _dense
      ? min(usual, 12)
      : usual;

  List<BoxShadow> cardShadow(TildeckColors c, {required bool lifted}) => [
    if (phone)
      ...[]
    else if (lifted)
      BoxShadow(color: c.shadow, blurRadius: 14, offset: const Offset(0, 4))
    else if (layered)
      BoxShadow(color: c.shadow, blurRadius: 6, offset: const Offset(0, 2)),
  ];

  @override
  LookShape copyWith() => this;

  @override
  LookShape lerp(LookShape? other, double t) => t < 0.5 || other == null ? this : other;
}

extension TildeckTheme on BuildContext {
  TildeckColors get colors => Theme.of(this).extension<TildeckColors>()!;
  LookShape get shape => Theme.of(this).extension<LookShape>()!;
}

/// Whether the app is laid out for a mouse: smaller controls and text.
bool get _desktop => switch (defaultTargetPlatform) {
  TargetPlatform.windows || TargetPlatform.linux || TargetPlatform.macOS => true,
  _ => false,
};

TextTheme _scale(TextTheme t, Color ink, Color muted, LookShape shape) {
  final d = _desktop;
  final dense = shape._dense;
  TextStyle? s(TextStyle? base, double size, FontWeight weight, {double height = 1.4, Color? color}) =>
      base?.copyWith(fontSize: size, fontWeight: weight, height: height, letterSpacing: 0, color: color ?? ink);
  return t.copyWith(
    displayLarge: s(t.displayLarge, d ? 44 : 48, FontWeight.w800, height: 1.15),
    displayMedium: s(t.displayMedium, d ? 36 : 40, FontWeight.w800, height: 1.15),
    displaySmall: s(t.displaySmall, d ? 30 : 32, FontWeight.w800, height: 1.2),
    headlineLarge: s(t.headlineLarge, d ? 26 : 30, FontWeight.w800, height: 1.2),
    headlineMedium: s(t.headlineMedium, d ? 22 : 26, FontWeight.w800, height: 1.25),
    headlineSmall: s(t.headlineSmall, d ? 20 : 22, FontWeight.w700, height: 1.25),
    titleLarge: s(t.titleLarge, d ? 18 : 20, FontWeight.w700, height: 1.3),
    titleMedium: s(t.titleMedium, dense ? 13.5 : (d ? 14.5 : 16), FontWeight.w600),
    titleSmall: s(t.titleSmall, dense ? 12 : (d ? 13 : 14), FontWeight.w600),
    bodyLarge: s(t.bodyLarge, dense ? 13 : (d ? 14 : 16), FontWeight.w400, height: 1.5),
    bodyMedium: s(t.bodyMedium, dense ? 13 : (d ? 13.5 : 14), FontWeight.w400, height: 1.5),
    bodySmall: s(t.bodySmall, d ? 12 : 12.5, FontWeight.w400, color: muted),
    labelLarge: s(t.labelLarge, dense ? 13 : (d ? 13.5 : 14), FontWeight.w600),
    labelMedium: s(t.labelMedium, d ? 12 : 12.5, FontWeight.w600),
    labelSmall: s(t.labelSmall, d ? 11 : 11.5, FontWeight.w600, color: muted),
  );
}

ThemeData buildTheme(Brightness brightness, {ThemePalette palette = ThemePalette.tildeck}) =>
    themeOf(TildeckColors.of(palette, brightness), brightness, LookShape.of(palette));

ThemeData themeOf(TildeckColors c, Brightness brightness, LookShape shape) {
  final d = _desktop;
  final dense = shape._dense;
  final layered = shape.layered;
  final phone = shape.phone;
  final radius = phone ? 13.0 : 8.0;
  final control = layered ? (d ? 36.0 : 48.0) : (d ? 38.0 : 46.0);
  final buttonDensity = layered ? VisualDensity.standard : null;
  final rounded = RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius));
  final scheme = ColorScheme.fromSeed(
    seedColor: c.brand,
    brightness: brightness,
    primary: c.brand,
    onPrimary: c.brandContrast,
    surface: c.surface,
    onSurface: c.ink,
    onSurfaceVariant: c.muted,
    outline: c.line,
    outlineVariant: c.line,
    surfaceContainerLowest: c.page,
    surfaceContainerLow: c.surface,
    surfaceContainer: c.surface,
    surfaceContainerHigh: c.raised,
    surfaceContainerHighest: c.raised,
    secondaryContainer: c.tint,
    onSecondaryContainer: c.ink,
    error: c.danger,
  );
  final base = ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    fontFamily: 'Heebo',
    scaffoldBackgroundColor: c.page,
    canvasColor: c.page,
    dividerColor: c.line,
    visualDensity: d ? VisualDensity.compact : VisualDensity.standard,
    extensions: [c, shape],
  );
  final fieldPadding = phone ? 9.0 : (layered ? (d ? 12.25 : 12.0) : (d ? 12.0 : 14.0));
  final label = TextStyle(fontFamily: 'Heebo', fontWeight: FontWeight.w600, fontSize: dense ? 13 : (d ? 13.5 : 15));
  final buttonPadding = EdgeInsets.symmetric(horizontal: d ? 14 : 18);
  final fieldLine = phone ? Colors.transparent : c.line;
  final fieldMuted = phone ? Color.lerp(c.muted, c.ink, 0.15)! : c.muted;
  final fieldLabel = phone ? Color.lerp(c.brand, c.ink, 0.25)! : c.brand;
  OutlineInputBorder border(Color color, [double width = 1]) {
    final corners = BorderRadius.circular(radius), side = BorderSide(color: color, width: width);
    return phone
        ? _LabelInsideBorder(borderRadius: corners, borderSide: side)
        : OutlineInputBorder(borderRadius: corners, borderSide: side);
  }

  final look = base.copyWith(
    textTheme: _scale(base.textTheme, c.ink, c.muted, shape),
    iconTheme: IconThemeData(color: c.muted, size: dense ? 18 : (d ? 20 : 22)),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: phone ? c.fill : c.field,
      isDense: d,
      contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: fieldPadding),
      prefixIconConstraints: dense ? const BoxConstraints(minWidth: 40, minHeight: 36) : null,
      suffixIconConstraints: dense ? const BoxConstraints(minWidth: 36, minHeight: 36) : null,
      hintStyle: TextStyle(color: fieldMuted),
      labelStyle: TextStyle(color: fieldMuted),
      floatingLabelStyle: TextStyle(color: fieldLabel, fontWeight: FontWeight.w600),
      helperStyle: TextStyle(color: c.muted, fontSize: d ? 12 : 12.5),
      helperMaxLines: 8,
      errorMaxLines: 8,
      border: border(fieldLine),
      enabledBorder: border(fieldLine),
      disabledBorder: phone ? border(fieldLine) : null,
      focusedBorder: border(c.brand, 1.6),
      errorBorder: border(c.danger),
      focusedErrorBorder: border(c.danger, 1.6),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: c.brand,
        foregroundColor: c.brandContrast,
        minimumSize: Size(0, control),
        visualDensity: buttonDensity,
        padding: buttonPadding,
        shape: rounded,
        textStyle: label.copyWith(fontWeight: FontWeight.w700),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        backgroundColor: phone ? c.fill : c.surface,
        foregroundColor: phone ? c.brand : c.ink,
        minimumSize: Size(0, control),
        visualDensity: buttonDensity,
        padding: buttonPadding,
        shape: rounded,
        side: phone ? BorderSide.none : BorderSide(color: c.line),
        textStyle: label,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: c.brand,
        minimumSize: Size(0, layered ? control : (d ? 32 : 40)),
        visualDensity: buttonDensity,
        padding: EdgeInsets.symmetric(horizontal: d ? 10 : 12),
        shape: rounded,
        textStyle: label,
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(foregroundColor: c.muted, shape: rounded),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: SegmentedButton.styleFrom(
        backgroundColor: phone ? c.fill : c.field,
        foregroundColor: c.muted,
        selectedBackgroundColor: !phone
            ? c.tint
            : brightness == Brightness.dark
            ? c.ink.withValues(alpha: 0.28)
            : c.raised,
        selectedForegroundColor: c.ink,
        side: phone ? BorderSide.none : BorderSide(color: c.line),
        shape: rounded,
        minimumSize: Size(0, control),
        visualDensity: dense ? VisualDensity(vertical: (control - _materialSegmentHeight) / 4) : buttonDensity,
        textStyle: label,
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: c.raised,
      selectedColor: c.tint,
      side: phone ? BorderSide.none : BorderSide(color: c.line),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(phone ? 18 : 6)),
      labelStyle: TextStyle(fontFamily: 'Heebo', fontSize: dense ? 12 : (d ? 12.5 : 13), color: c.ink),
      padding: const EdgeInsets.symmetric(horizontal: 4),
    ),
    cardTheme: CardThemeData(
      color: c.raised,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(phone ? shape.cardRadius : 10),
        side: BorderSide(color: c.cardLine),
      ),
    ),
    listTileTheme: ListTileThemeData(
      iconColor: c.muted,
      textColor: c.ink,
      dense: d,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius)),
      contentPadding: EdgeInsets.symmetric(horizontal: d ? 12 : 16),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: c.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 12,
      shadowColor: c.shadow,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(phone ? 22 : 14),
        side: phone ? BorderSide.none : BorderSide(color: c.line),
      ),
      titleTextStyle: TextStyle(fontFamily: 'Heebo', fontSize: d ? 18 : 20, fontWeight: FontWeight.w700, color: c.ink),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: c.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 8,
      shadowColor: c.shadow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(phone ? 14 : 10),
        side: BorderSide(color: c.line),
      ),
      textStyle: TextStyle(fontFamily: 'Heebo', fontSize: dense ? 13 : (d ? 13.5 : 14.5), color: c.ink),
    ),
    menuTheme: MenuThemeData(
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(c.surface),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        shadowColor: WidgetStatePropertyAll(c.shadow),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: BorderSide(color: c.line),
          ),
        ),
      ),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(color: c.ink.withValues(alpha: 0.92), borderRadius: BorderRadius.circular(6)),
      textStyle: TextStyle(fontFamily: 'Heebo', fontSize: 12, color: c.page),
      waitDuration: const Duration(milliseconds: 400),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: c.ink,
      contentTextStyle: TextStyle(fontFamily: 'Heebo', fontSize: 14, color: c.page),
      actionTextColor: c.brandOnInk,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(phone ? 14 : 10)),
    ),
    dividerTheme: DividerThemeData(color: c.line, thickness: 1, space: 1),
    appBarTheme: AppBarTheme(
      backgroundColor: c.page,
      foregroundColor: c.ink,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      // No title style here: the default (titleLarge, already this size)
      // takes each bar's foreground, which a style of its own would hide on
      // the bars drawn in the band's colour.
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? c.brandContrast : c.muted),
      trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? c.brand : c.surface),
      trackOutlineColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? Colors.transparent : c.line,
      ),
    ),
    scrollbarTheme: ScrollbarThemeData(
      thickness: const WidgetStatePropertyAll(6),
      radius: const Radius.circular(3),
      thumbColor: WidgetStatePropertyAll(c.muted.withValues(alpha: 0.35)),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(color: c.brand, linearTrackColor: c.line),
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {
        TargetPlatform.windows: FadeForwardsPageTransitionsBuilder(),
        TargetPlatform.linux: FadeForwardsPageTransitionsBuilder(),
        TargetPlatform.macOS: FadeForwardsPageTransitionsBuilder(),
        TargetPlatform.android: FadeForwardsPageTransitionsBuilder(),
      },
    ),
  );
  return phone ? _onPhone(look, c) : look;
}

class _LabelInsideBorder extends OutlineInputBorder {
  const _LabelInsideBorder({super.borderRadius, super.borderSide});

  @override
  bool get isOutline => false;

  @override
  void paint(
    Canvas canvas,
    Rect rect, {
    double? gapStart,
    double gapExtent = 0,
    double gapPercentage = 0,
    TextDirection? textDirection,
  }) => super.paint(canvas, rect, textDirection: textDirection);
}

ThemeData _onPhone(ThemeData look, TildeckColors c) {
  Color shown(Set<WidgetState> states) => states.contains(WidgetState.selected) ? c.brand : c.muted;
  return look.copyWith(
    splashFactory: NoSplash.splashFactory,
    highlightColor: c.ink.withValues(alpha: 0.07),
    appBarTheme: look.appBarTheme.copyWith(
      centerTitle: true,
      toolbarHeight: 50,
      iconTheme: IconThemeData(color: c.brand, size: 24),
      actionsIconTheme: IconThemeData(color: c.brand, size: 24),
      titleTextStyle: TextStyle(fontFamily: 'Heebo', fontSize: 17, fontWeight: FontWeight.w700, color: c.ink),
    ),
    actionIconTheme: ActionIconThemeData(
      backButtonIconBuilder: (_) => const Icon(Icons.arrow_back_ios_new_rounded, size: 22),
    ),
    navigationBarTheme: NavigationBarThemeData(
      height: 60,
      backgroundColor: c.surface,
      surfaceTintColor: Colors.transparent,
      indicatorColor: Colors.transparent,
      overlayColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.focused) ? c.brand.withValues(alpha: 0.16) : Colors.transparent,
      ),
      iconTheme: WidgetStateProperty.resolveWith((states) => IconThemeData(size: 25, color: shown(states))),
      labelTextStyle: WidgetStateProperty.resolveWith(
        (states) => TextStyle(
          fontFamily: 'Heebo',
          fontSize: 11.5,
          fontWeight: states.contains(WidgetState.selected) ? FontWeight.w800 : FontWeight.w500,
          color: shown(states),
        ),
      ),
    ),
    popupMenuTheme: look.popupMenuTheme.copyWith(
      labelTextStyle: WidgetStateProperty.resolveWith(
        (states) => TextStyle(
          fontFamily: 'Heebo',
          fontSize: 16.5,
          color: states.contains(WidgetState.disabled) ? c.muted.withValues(alpha: 0.6) : c.ink,
        ),
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: c.page,
      modalBackgroundColor: c.page,
      surfaceTintColor: Colors.transparent,
      dragHandleColor: c.muted.withValues(alpha: 0.45),
      dragHandleSize: const Size(38, 5),
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        side: BorderSide(color: c.line),
      ),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((states) {
        final thumb = states.contains(WidgetState.selected) ? c.brandContrast : Colors.white;
        return states.contains(WidgetState.disabled) ? thumb.withValues(alpha: 0.6) : thumb;
      }),
      thumbIcon: const WidgetStatePropertyAll(Icon(Icons.circle, color: Colors.transparent)),
      trackColor: WidgetStateProperty.resolveWith((states) {
        final disabled = states.contains(WidgetState.disabled);
        return states.contains(WidgetState.selected)
            ? c.brand.withValues(alpha: disabled ? 0.4 : 1)
            : c.muted.withValues(alpha: disabled ? 0.18 : 0.35);
      }),
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
    ),
  );
}
