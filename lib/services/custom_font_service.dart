import 'dart:convert';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'database_helper.dart';

class CustomReaderFont {
  final String familyName;
  final String displayName;
  final String filePath;

  const CustomReaderFont({
    required this.familyName,
    required this.displayName,
    required this.filePath,
  });

  Map<String, dynamic> toMap() => {
        'familyName': familyName,
        'displayName': displayName,
        'filePath': filePath,
      };

  factory CustomReaderFont.fromMap(Map<String, dynamic> map) {
    return CustomReaderFont(
      familyName: map['familyName'] as String? ?? '',
      displayName: map['displayName'] as String? ?? 'Свой шрифт',
      filePath: map['filePath'] as String? ?? '',
    );
  }
}

class CustomFontService {
  static final CustomFontService instance = CustomFontService._();
  CustomFontService._();

  static const String _settingsKey = 'custom_reader_fonts_v1';
  final List<CustomReaderFont> _fonts = [];
  final Set<String> _registeredFamilies = {};
  bool _initialized = false;

  List<CustomReaderFont> get fonts => List.unmodifiable(_fonts);

  /// Validates TTF (`00 01 00 00`, `true`, `ttcf`) or OTF (`OTTO`) header magic bytes.
  @visibleForTesting
  static bool isValidFontBytes(Uint8List bytes) {
    if (bytes.length < 12) return false;
    final b0 = bytes[0], b1 = bytes[1], b2 = bytes[2], b3 = bytes[3];
    // TrueType 1.0
    if (b0 == 0x00 && b1 == 0x01 && b2 == 0x00 && b3 == 0x00) return true;
    // OpenType CFF ('OTTO')
    if (b0 == 0x4F && b1 == 0x54 && b2 == 0x54 && b3 == 0x4F) return true;
    // Apple TrueType ('true')
    if (b0 == 0x74 && b1 == 0x72 && b2 == 0x75 && b3 == 0x65) return true;
    // TrueType Collection ('ttcf')
    if (b0 == 0x74 && b1 == 0x74 && b2 == 0x63 && b3 == 0x66) return true;
    return false;
  }

  Future<Directory> _getFontsDir() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docs.path, 'LiReader', 'fonts'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<void> ensureInitialized() async {
    if (_initialized) return;
    _initialized = true;
    try {
      final raw = await DatabaseHelper.instance.getSetting(_settingsKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! List) return;

      _fonts.clear();
      for (final item in decoded) {
        if (item is Map<String, dynamic>) {
          final font = CustomReaderFont.fromMap(item);
          if (font.familyName.isNotEmpty && File(font.filePath).existsSync()) {
            final loaded = await _registerFontInEngine(font.familyName, font.filePath);
            if (loaded) {
              _fonts.add(font);
            }
          }
        }
      }
    } catch (e) {
      debugPrint('Error loading saved custom fonts: $e');
    }
  }

  Future<bool> _registerFontInEngine(String familyName, String filePath) async {
    if (_registeredFamilies.contains(familyName)) return true;
    try {
      final bytes = await File(filePath).readAsBytes();
      if (!isValidFontBytes(bytes)) return false;

      final loader = FontLoader(familyName);
      loader.addFont(Future.value(ByteData.sublistView(bytes)));
      await loader.load();
      _registeredFamilies.add(familyName);
      return true;
    } catch (e) {
      debugPrint('Error registering font $familyName: $e');
      return false;
    }
  }

  Future<void> _persistList() async {
    final encoded = jsonEncode(_fonts.map((f) => f.toMap()).toList());
    await DatabaseHelper.instance.saveSetting(_settingsKey, encoded);
  }

  /// Lets the user pick a `.ttf` or `.otf` file, validates and registers it immediately.
  Future<CustomReaderFont?> pickAndImportFont() async {
    await ensureInitialized();
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['ttf', 'otf'],
        allowMultiple: false,
      );
      if (result == null || result.files.isEmpty || result.files.single.path == null) {
        return null;
      }

      final sourcePath = result.files.single.path!;
      final sourceFile = File(sourcePath);
      if (!await sourceFile.exists()) return null;

      final bytes = await sourceFile.readAsBytes();
      if (!isValidFontBytes(bytes)) {
        return null;
      }

      final rawBase = p.basenameWithoutExtension(sourcePath).trim();
      final displayName = rawBase
          .replaceAll(RegExp(r'[-_]+(Regular|Medium|Book|Roman)$', caseSensitive: false), '')
          .replaceAll('_', ' ')
          .trim();
      final cleanDisplay = displayName.isNotEmpty ? displayName : 'Свой шрифт';
      final sanitizedSlug = rawBase.replaceAll(RegExp(r'[^a-zA-Z0-9а-яА-Я]'), '_');
      final familyName = 'UserFont_$sanitizedSlug';

      final fontsDir = await _getFontsDir();
      final ext = p.extension(sourcePath).toLowerCase();
      final destPath = p.join(fontsDir.path, '$familyName${ext.isNotEmpty ? ext : '.ttf'}');
      await File(destPath).writeAsBytes(bytes);

      final ok = await _registerFontInEngine(familyName, destPath);
      if (!ok) return null;

      final customFont = CustomReaderFont(
        familyName: familyName,
        displayName: cleanDisplay,
        filePath: destPath,
      );

      _fonts.removeWhere((f) => f.familyName == familyName);
      _fonts.add(customFont);
      await _persistList();
      return customFont;
    } catch (e) {
      debugPrint('Error importing custom font: $e');
      return null;
    }
  }

  Future<void> removeCustomFont(String familyName) async {
    final idx = _fonts.indexWhere((f) => f.familyName == familyName);
    if (idx == -1) return;
    final removed = _fonts.removeAt(idx);
    try {
      final f = File(removed.filePath);
      if (await f.exists()) {
        await f.delete();
      }
    } catch (_) {}
    await _persistList();
  }
}
