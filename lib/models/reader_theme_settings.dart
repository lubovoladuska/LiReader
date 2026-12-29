import 'package:flutter/material.dart';

enum ReaderFontFamily {
  literata('Literata', 'Literata', 'Книжная антиква'),
  ptSerif('PT Serif', 'PT Serif', 'Русская классика'),
  merriweather('Merriweather', 'Merriweather', 'Тёплая с засечками'),
  inter('Inter', 'Inter', 'Чёткий без засечек'),
  jetBrainsMono('JetBrains Mono', 'JetBrains Mono', 'Моноширинный');

  final String label;
  final String fontFamily;
  final String subtitle;
  const ReaderFontFamily(this.label, this.fontFamily, this.subtitle);

  static ReaderFontFamily fromStoredName(String? raw) {
    if (raw == null) return ReaderFontFamily.literata;
    // Backwards-compatible migration from v1.0–v1.3 names
    if (raw == 'serif') return ReaderFontFamily.literata;
    if (raw == 'sansSerif') return ReaderFontFamily.inter;
    if (raw == 'monospace') return ReaderFontFamily.jetBrainsMono;
    return ReaderFontFamily.values.firstWhere(
      (e) => e.name == raw,
      orElse: () => ReaderFontFamily.literata,
    );
  }
}

enum ReaderLayoutMode {
  scroll('Вертикальный скролл'),
  paged('Постранично');

  final String label;
  const ReaderLayoutMode(this.label);
}

enum ReaderColorPreset {
  paper('Тёплая бумага (Sepia)', Color(0xFFF7F1E5), Color(0xFF2E2620)),
  white('Светлый (Дневной)', Color(0xFFFAF8F7), Color(0xFF221E20)),
  graphite('Графит (Мягкий тёмный)', Color(0xFF242023), Color(0xFFEDE6E8)),
  night('Глубокий чёрный (OLED)', Color(0xFF0F0E0F), Color(0xFFE5DEE1)),
  mint('Мятный релакс', Color(0xFFEFF5F0), Color(0xFF1E2B21)),
  lavender('Пастельная лаванда', Color(0xFFF5F0F8), Color(0xFF2B2032));

  final String label;
  final Color backgroundColor;
  final Color textColor;
  const ReaderColorPreset(this.label, this.backgroundColor, this.textColor);
}

enum ReaderBackgroundFit {
  cover('Заполнение'),
  contain('Вписать'),
  tile('Плитка'),
  fill('Растянуть');

  final String label;
  const ReaderBackgroundFit(this.label);
}

class ReaderThemeSettings {
  final ReaderFontFamily fontFamily;
  final String? customFontFamily;
  final ReaderLayoutMode layoutMode;
  final double fontSize;
  final double lineHeight;
  final double letterSpacing;
  final double paragraphSpacing;
  final double firstLineIndent;
  final bool enableHyphenation;
  final TextAlign textAlign;
  final double horizontalPadding;
  final ReaderColorPreset colorPreset;
  final Color customBackgroundColor;
  final Color customTextColor;
  final bool isCustomColors;

  // Background Image Customization
  final String? backgroundImagePath;
  final ReaderBackgroundFit backgroundFit;
  final double backgroundDimming; // 0.0 to 0.9
  final double backgroundBlur; // 0.0 to 15.0
  final bool isAssetBackground;
  final int backgroundRotation; // 0, 90, 180, 270 degrees

  const ReaderThemeSettings({
    this.fontFamily = ReaderFontFamily.literata,
    this.customFontFamily,
    this.layoutMode = ReaderLayoutMode.scroll,
    this.fontSize = 18.0,
    this.lineHeight = 1.65,
    this.letterSpacing = 0.2,
    this.paragraphSpacing = 14.0,
    this.firstLineIndent = 20.0,
    this.enableHyphenation = true,
    this.textAlign = TextAlign.justify,
    this.horizontalPadding = 28.0,
    this.colorPreset = ReaderColorPreset.paper,
    this.customBackgroundColor = const Color(0xFFF7F1E5),
    this.customTextColor = const Color(0xFF2E2620),
    this.isCustomColors = false,
    this.backgroundImagePath,
    this.backgroundFit = ReaderBackgroundFit.cover,
    this.backgroundDimming = 0.35,
    this.backgroundBlur = 0.0,
    this.isAssetBackground = false,
    this.backgroundRotation = 0,
  });

  bool get hasCustomFont => customFontFamily != null && customFontFamily!.isNotEmpty;
  String get effectiveFontFamily => hasCustomFont ? customFontFamily! : fontFamily.fontFamily;

  bool get hasBackgroundImage => backgroundImagePath != null && backgroundImagePath!.isNotEmpty;

  Color get activeBackground => isCustomColors ? customBackgroundColor : colorPreset.backgroundColor;
  Color get activeText => isCustomColors ? customTextColor : colorPreset.textColor;

  Map<String, dynamic> toMap() {
    return {
      'fontFamily': fontFamily.name,
      'customFontFamily': customFontFamily,
      'layoutMode': layoutMode.name,
      'fontSize': fontSize,
      'lineHeight': lineHeight,
      'letterSpacing': letterSpacing,
      'paragraphSpacing': paragraphSpacing,
      'firstLineIndent': firstLineIndent,
      'enableHyphenation': enableHyphenation ? 1 : 0,
      'textAlign': textAlign.name,
      'horizontalPadding': horizontalPadding,
      'colorPreset': colorPreset.name,
      'customBackgroundColor': customBackgroundColor.toARGB32(),
      'customTextColor': customTextColor.toARGB32(),
      'isCustomColors': isCustomColors ? 1 : 0,
      'backgroundImagePath': backgroundImagePath,
      'backgroundFit': backgroundFit.name,
      'backgroundDimming': backgroundDimming,
      'backgroundBlur': backgroundBlur,
      'isAssetBackground': isAssetBackground ? 1 : 0,
      'backgroundRotation': backgroundRotation,
    };
  }

  factory ReaderThemeSettings.fromMap(Map<String, dynamic> map) {
    return ReaderThemeSettings(
      fontFamily: ReaderFontFamily.fromStoredName(map['fontFamily'] as String?),
      customFontFamily: map['customFontFamily'] as String?,
      layoutMode: ReaderLayoutMode.values.firstWhere(
        (e) => e.name == map['layoutMode'],
        orElse: () => ReaderLayoutMode.scroll,
      ),
      fontSize: (map['fontSize'] as num?)?.toDouble() ?? 18.0,
      lineHeight: (map['lineHeight'] as num?)?.toDouble() ?? 1.65,
      letterSpacing: (map['letterSpacing'] as num?)?.toDouble() ?? 0.2,
      paragraphSpacing: (map['paragraphSpacing'] as num?)?.toDouble() ?? 14.0,
      firstLineIndent: (map['firstLineIndent'] as num?)?.toDouble() ?? 20.0,
      enableHyphenation: map['enableHyphenation'] == null ? true : map['enableHyphenation'] == 1,
      textAlign: TextAlign.values.firstWhere(
        (e) => e.name == map['textAlign'],
        orElse: () => TextAlign.justify,
      ),
      horizontalPadding: (map['horizontalPadding'] as num?)?.toDouble() ?? 28.0,
      colorPreset: ReaderColorPreset.values.firstWhere(
        (e) => e.name == map['colorPreset'],
        orElse: () => ReaderColorPreset.paper,
      ),
      customBackgroundColor: map['customBackgroundColor'] != null
          ? Color(map['customBackgroundColor'])
          : const Color(0xFFF7F1E5),
      customTextColor: map['customTextColor'] != null
          ? Color(map['customTextColor'])
          : const Color(0xFF2E2620),
      isCustomColors: map['isCustomColors'] == 1,
      backgroundImagePath: map['backgroundImagePath'] as String?,
      backgroundFit: ReaderBackgroundFit.values.firstWhere(
        (e) => e.name == map['backgroundFit'],
        orElse: () => ReaderBackgroundFit.cover,
      ),
      backgroundDimming: (map['backgroundDimming'] as num?)?.toDouble() ?? 0.35,
      backgroundBlur: (map['backgroundBlur'] as num?)?.toDouble() ?? 0.0,
      isAssetBackground: map['isAssetBackground'] == 1,
      backgroundRotation: (map['backgroundRotation'] as num?)?.toInt() ?? 0,
    );
  }

  ReaderThemeSettings copyWith({
    ReaderFontFamily? fontFamily,
    String? customFontFamily,
    bool clearCustomFont = false,
    ReaderLayoutMode? layoutMode,
    double? fontSize,
    double? lineHeight,
    double? letterSpacing,
    double? paragraphSpacing,
    double? firstLineIndent,
    bool? enableHyphenation,
    TextAlign? textAlign,
    double? horizontalPadding,
    ReaderColorPreset? colorPreset,
    Color? customBackgroundColor,
    Color? customTextColor,
    bool? isCustomColors,
    String? backgroundImagePath,
    bool clearBackgroundImage = false,
    ReaderBackgroundFit? backgroundFit,
    double? backgroundDimming,
    double? backgroundBlur,
    bool? isAssetBackground,
    int? backgroundRotation,
  }) {
    return ReaderThemeSettings(
      fontFamily: fontFamily ?? this.fontFamily,
      customFontFamily: clearCustomFont ? null : (customFontFamily ?? this.customFontFamily),
      layoutMode: layoutMode ?? this.layoutMode,
      fontSize: fontSize ?? this.fontSize,
      lineHeight: lineHeight ?? this.lineHeight,
      letterSpacing: letterSpacing ?? this.letterSpacing,
      paragraphSpacing: paragraphSpacing ?? this.paragraphSpacing,
      firstLineIndent: firstLineIndent ?? this.firstLineIndent,
      enableHyphenation: enableHyphenation ?? this.enableHyphenation,
      textAlign: textAlign ?? this.textAlign,
      horizontalPadding: horizontalPadding ?? this.horizontalPadding,
      colorPreset: colorPreset ?? this.colorPreset,
      customBackgroundColor: customBackgroundColor ?? this.customBackgroundColor,
      customTextColor: customTextColor ?? this.customTextColor,
      isCustomColors: isCustomColors ?? this.isCustomColors,
      backgroundImagePath: clearBackgroundImage ? null : (backgroundImagePath ?? this.backgroundImagePath),
      backgroundFit: backgroundFit ?? this.backgroundFit,
      backgroundDimming: backgroundDimming ?? this.backgroundDimming,
      backgroundBlur: backgroundBlur ?? this.backgroundBlur,
      isAssetBackground: clearBackgroundImage ? false : (isAssetBackground ?? this.isAssetBackground),
      backgroundRotation: clearBackgroundImage ? 0 : (backgroundRotation ?? this.backgroundRotation),
    );
  }
}
