import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'package:flutter/foundation.dart';
import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';
import 'package:xml/xml.dart';
import '../models/book_item.dart';
import 'comic_parser_service.dart';

class BookChapter {
  final int index;
  final String title;
  final String content;

  BookChapter({
    required this.index,
    required this.title,
    required this.content,
  });
}

class BookParsedData {
  final String title;
  final String author;
  final List<BookChapter> chapters;
  final Map<String, String> footnotes;

  BookParsedData({
    required this.title,
    required this.author,
    required this.chapters,
    this.footnotes = const {},
  });
}

class BookParserService {
  static const _uuid = Uuid();

  /// Copies a book file to permanent app documents storage so it is never lost by cache cleaners.
  static Future<String> copyToPermanentStorage(String sourcePath) async {
    try {
      final sourceFile = File(sourcePath);
      if (!sourceFile.existsSync()) return sourcePath;

      final appDocsDir = await getApplicationDocumentsDirectory();
      final booksDir = Directory(p.join(appDocsDir.path, 'LiReader', 'books'));
      if (!await booksDir.exists()) {
        await booksDir.create(recursive: true);
      }
      final fileName = p.basename(sourcePath);
      final sourceLen = sourceFile.lengthSync();
      var destPath = p.join(booksDir.path, fileName);
      var destFile = File(destPath);
      if (await destFile.exists() && destFile.lengthSync() > 0) {
        if (p.equals(sourceFile.path, destFile.path) || destFile.lengthSync() == sourceLen) {
          return destPath;
        }
        // Avoid overwriting or returning an unrelated book that shares the same basename
        final stem = p.basenameWithoutExtension(sourcePath);
        final ext = p.extension(sourcePath);
        destPath = p.join(booksDir.path, '${stem}_$sourceLen$ext');
        destFile = File(destPath);
        if (await destFile.exists() && destFile.lengthSync() == sourceLen) {
          return destPath;
        }
      }
      final copied = await sourceFile.copy(destPath);
      return copied.path;
    } catch (e) {
      debugPrint('Error copying book to permanent storage: $e');
      return sourcePath;
    }
  }

  /// Automatically locates a book file if its original path is missing or points to a deleted cache folder.
  static Future<File?> resolveBookFile(String originalPath) async {
    final direct = File(originalPath);
    if (direct.existsSync() && direct.lengthSync() > 0) return direct;

    final fileName = p.basename(originalPath);
    final candidates = <String>[
      '/storage/emulated/0/Download/$fileName',
      '/sdcard/Download/$fileName',
      '/storage/emulated/0/Download/Telegram/$fileName',
      '/sdcard/Download/Telegram/$fileName',
      '/storage/emulated/0/Documents/$fileName',
      '/sdcard/Documents/$fileName',
    ];

    try {
      final appDocs = await getApplicationDocumentsDirectory();
      candidates.add(p.join(appDocs.path, 'LiReader', 'books', fileName));
    } catch (_) {}

    try {
      final extDir = await getExternalStorageDirectory();
      if (extDir != null) {
        candidates.add(p.join(extDir.path, fileName));
      }
    } catch (_) {}

    for (final path in candidates) {
      try {
        final f = File(path);
        if (f.existsSync() && f.lengthSync() > 0) {
          return f;
        }
      } catch (_) {}
    }

    // Fuzzy check: search in /storage/emulated/0/Download/
    try {
      final downloadDir = Directory('/storage/emulated/0/Download');
      if (downloadDir.existsSync()) {
        final files = downloadDir.listSync(followLinks: false);
        final baseWithoutExt = p.basenameWithoutExtension(originalPath).toLowerCase();
        for (final entity in files) {
          if (entity is File) {
            final name = p.basename(entity.path).toLowerCase();
            if (name.contains(baseWithoutExt) || baseWithoutExt.contains(p.basenameWithoutExtension(name))) {
              if (p.extension(entity.path).toLowerCase() == p.extension(originalPath).toLowerCase()) {
                return entity;
              }
            }
          }
        }
      }
    } catch (_) {}

    return null;
  }

  static Future<BookItem> createBookItemFromFile(String filePath) async {
    final permanentPath = await copyToPermanentStorage(filePath);
    final ext = p.extension(permanentPath).toLowerCase();
    final lowerPath = permanentPath.toLowerCase();
    final fileName = p.basenameWithoutExtension(permanentPath);

    BookFormat format = BookFormat.unknown;
    String title = fileName;
    String author = 'Неизвестный автор';
    int totalUnits = 1;

    String? coverPath;

    if (ext == '.epub') {
      format = BookFormat.epub;
      final parsed = await parseEpub(permanentPath);
      title = parsed.title.isNotEmpty ? parsed.title : fileName;
      author = parsed.author.isNotEmpty ? parsed.author : 'Автор не указан';
      totalUnits = parsed.chapters.length;
      coverPath = await _extractEpubCover(permanentPath);
    } else if (ext == '.fb2' || lowerPath.endsWith('.fb2.zip')) {
      format = BookFormat.fb2;
      final parsed = await parseFb2(permanentPath);
      title = parsed.title.isNotEmpty ? parsed.title : fileName;
      author = parsed.author.isNotEmpty ? parsed.author : 'Автор не указан';
      totalUnits = parsed.chapters.length;
      coverPath = await _extractFb2Cover(permanentPath);
    } else if (ext == '.cbz' || ext == '.cbr') {
      format = BookFormat.cbz;
      final meta = await ComicParserService.inspectComic(permanentPath);
      title = meta.title.isNotEmpty ? meta.title : fileName;
      author = meta.author.isNotEmpty ? meta.author : 'Комикс / Манга';
      totalUnits = meta.totalPages;
      coverPath = meta.coverPath;
    } else if (ext == '.zip') {
      try {
        final bytes = await File(permanentPath).readAsBytes();
        final archive = ZipDecoder().decodeBytes(bytes, verify: false);
        final hasFb2 = archive.files.any((f) => f.name.toLowerCase().endsWith('.fb2'));
        final hasEpub = archive.files.any((f) => f.name.toLowerCase().endsWith('.opf') || f.name.toLowerCase().endsWith('.ncx'));
        final hasImages = archive.files.any((f) => ComicParserService.isImageFile(f.name));
        if (hasFb2) {
          format = BookFormat.fb2;
          final parsed = await parseFb2(permanentPath);
          title = parsed.title.isNotEmpty ? parsed.title : fileName;
          author = parsed.author.isNotEmpty ? parsed.author : 'Автор не указан';
          totalUnits = parsed.chapters.length;
          coverPath = await _extractFb2Cover(permanentPath);
        } else if (hasEpub) {
          format = BookFormat.epub;
          final parsed = await parseEpub(permanentPath);
          title = parsed.title.isNotEmpty ? parsed.title : fileName;
          author = parsed.author.isNotEmpty ? parsed.author : 'Автор не указан';
          totalUnits = parsed.chapters.length;
          coverPath = await _extractEpubCover(permanentPath);
        } else if (hasImages) {
          format = BookFormat.cbz;
          final meta = await ComicParserService.inspectComic(permanentPath);
          title = meta.title.isNotEmpty ? meta.title : fileName;
          author = meta.author.isNotEmpty ? meta.author : 'Комикс / Манга';
          totalUnits = meta.totalPages;
          coverPath = meta.coverPath;
        }
      } catch (e) {
        debugPrint('Error inspecting ZIP container: $e');
      }
    } else if (ext == '.txt') {
      format = BookFormat.txt;
      final parsed = await parseTxt(permanentPath);
      totalUnits = parsed.chapters.length;
    } else if (ext == '.md') {
      format = BookFormat.markdown;
      final parsed = await parseTxt(permanentPath);
      totalUnits = parsed.chapters.length;
    } else if (ext == '.pdf') {
      format = BookFormat.pdf;
    }

    return BookItem(
      id: _uuid.v4(),
      title: title,
      author: author,
      filePath: permanentPath,
      format: format,
      totalChaptersOrPages: totalUnits > 0 ? totalUnits : 1,
      currentChapterOrPage: 0,
      scrollProgress: 0.0,
      addedAt: DateTime.now(),
      lastReadAt: DateTime.now(),
      coverPath: coverPath,
    );
  }

  static Future<Directory> _getCoversDirectory() async {
    String baseDirPath;
    try {
      final appDocsDir = await getApplicationDocumentsDirectory();
      baseDirPath = appDocsDir.path;
    } catch (_) {
      final userProfile = Platform.environment['USERPROFILE'] ?? Platform.environment['APPDATA'] ?? '.';
      baseDirPath = p.join(userProfile, 'Documents');
    }
    final coversDirPath = p.join(baseDirPath, 'LiReader', 'covers');
    final dir = Directory(coversDirPath);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  static Future<String?> _extractEpubCover(String filePath) async {
    try {
      final bytes = await File(filePath).readAsBytes();
      final archive = ZipDecoder().decodeBytes(bytes);

      // 1. First locate OPF file via META-INF/container.xml
      final containerFile = archive.findFile('META-INF/container.xml');
      String? opfPath;
      if (containerFile != null) {
        try {
          final cXml = XmlDocument.parse(utf8.decode(containerFile.content as List<int>, allowMalformed: true));
          final rootfile = cXml.findAllElements('rootfile').firstOrNull;
          opfPath = rootfile?.getAttribute('full-path');
        } catch (_) {}
      }
      opfPath ??= 'content.opf';
      final opfFile = archive.findFile(opfPath) ?? archive.files.firstWhere(
        (f) => f.name.endsWith('.opf'),
        orElse: () => archive.files.first,
      );

      String opfDir = p.dirname(opfFile.name);
      if (opfDir == '.') opfDir = '';

      ArchiveFile? coverArchiveFile;

      if (opfFile.name.endsWith('.opf')) {
        try {
          final opfXml = XmlDocument.parse(utf8.decode(opfFile.content as List<int>, allowMalformed: true));
          
          // Look for <meta name="cover" content="item_id"/>
          String? coverItemId;
          for (final meta in opfXml.findAllElements('meta')) {
            if (meta.getAttribute('name')?.toLowerCase() == 'cover') {
              coverItemId = meta.getAttribute('content');
              break;
            }
          }

          // Map manifest items
          final manifestItems = <String, String>{};
          for (final item in opfXml.findAllElements('item')) {
            final id = item.getAttribute('id');
            final href = item.getAttribute('href');
            if (id != null && href != null) {
              manifestItems[id] = href;
              // Check if properties="cover-image" (EPUB 3 standard)
              final properties = item.getAttribute('properties');
              if (properties != null && properties.contains('cover-image')) {
                coverItemId = id;
              }
            }
          }

          if (coverItemId != null && manifestItems.containsKey(coverItemId)) {
            final href = Uri.decodeFull(manifestItems[coverItemId]!);
            final fullCoverPath = opfDir.isEmpty ? href : p.join(opfDir, href).replaceAll(r'\', '/');
            coverArchiveFile = archive.findFile(fullCoverPath);
          }
        } catch (_) {}
      }

      // 2. Fallback heuristic: search for file containing cover/titlepage in filename
      if (coverArchiveFile == null) {
        for (final f in archive.files) {
          final n = f.name.toLowerCase();
          if ((n.contains('cover') || n.contains('titlepage')) &&
              (n.endsWith('.jpg') || n.endsWith('.jpeg') || n.endsWith('.png'))) {
            coverArchiveFile = f;
            break;
          }
        }
      }

      // 3. Last fallback: any image file
      if (coverArchiveFile == null) {
        for (final f in archive.files) {
          final n = f.name.toLowerCase();
          if (n.endsWith('.jpg') || n.endsWith('.jpeg') || n.endsWith('.png')) {
            coverArchiveFile = f;
            break;
          }
        }
      }

      if (coverArchiveFile != null) {
        final coversDir = await _getCoversDirectory();
        final ext = p.extension(coverArchiveFile.name).isNotEmpty ? p.extension(coverArchiveFile.name) : '.jpg';
        final targetPath = p.join(coversDir.path, '${p.basenameWithoutExtension(filePath)}_cover$ext');
        await File(targetPath).writeAsBytes(coverArchiveFile.content as List<int>);
        return targetPath;
      }
    } catch (e) {
      debugPrint('Error extracting EPUB cover: $e');
    }
    return null;
  }

  static Future<List<int>> _loadFb2Bytes(String filePath) async {
    final file = File(filePath);
    final bytes = await file.readAsBytes();
    if (bytes.length >= 4 &&
        bytes[0] == 0x50 &&
        bytes[1] == 0x4B &&
        bytes[2] == 0x03 &&
        bytes[3] == 0x04) {
      // It's a ZIP archive (.fb2.zip or .zip)
      try {
        final archive = ZipDecoder().decodeBytes(bytes);
        ArchiveFile? fb2File;
        for (final f in archive.files) {
          if (f.name.toLowerCase().endsWith('.fb2')) {
            fb2File = f;
            break;
          }
        }
        if (fb2File == null) {
          for (final f in archive.files) {
            if (f.isFile && (fb2File == null || f.size > fb2File.size)) {
              fb2File = f;
            }
          }
        }
        if (fb2File != null && fb2File.content != null) {
          return fb2File.content as List<int>;
        }
      } catch (e) {
        debugPrint('Error unpacking ZIP for FB2: $e');
      }
    }
    return bytes;
  }

  static String _decodeCp1251(List<int> bytes) {
    const cp1251Table = <int, int>{
      0x80: 0x0402, 0x81: 0x0403, 0x82: 0x201A, 0x83: 0x0453,
      0x84: 0x201E, 0x85: 0x2026, 0x86: 0x2020, 0x87: 0x2021,
      0x88: 0x20AC, 0x89: 0x2030, 0x8A: 0x0409, 0x8B: 0x2039,
      0x8C: 0x040A, 0x8D: 0x040C, 0x8E: 0x040B, 0x8F: 0x040F,
      0x90: 0x0452, 0x91: 0x2018, 0x92: 0x2019, 0x93: 0x201C,
      0x94: 0x201D, 0x95: 0x2022, 0x96: 0x2013, 0x97: 0x2014,
      0x99: 0x2122, 0x9A: 0x0459, 0x9B: 0x203A, 0x9C: 0x045A,
      0x9D: 0x045C, 0x9E: 0x045B, 0x9F: 0x045F, 0xA0: 0x00A0,
      0xA1: 0x040E, 0xA2: 0x045E, 0xA3: 0x0408, 0xA4: 0x00A4,
      0xA5: 0x0490, 0xA6: 0x00A6, 0xA7: 0x00A7, 0xA8: 0x0401,
      0xA9: 0x00A9, 0xAA: 0x0404, 0xAB: 0x00AB, 0xAC: 0x00AC,
      0xAD: 0x00AD, 0xAE: 0x00AE, 0xAF: 0x0407, 0xB0: 0x00B0,
      0xB1: 0x00B1, 0xB2: 0x0406, 0xB3: 0x0456, 0xB4: 0x0491,
      0xB5: 0x00B5, 0xB6: 0x00B6, 0xB7: 0x00B7, 0xB8: 0x0451,
      0xB9: 0x2116, 0xBA: 0x0454, 0xBB: 0x00BB, 0xBC: 0x0458,
      0xBD: 0x0405, 0xBE: 0x0455, 0xBF: 0x0457,
    };

    final charCodes = <int>[];
    for (final b in bytes) {
      if (b < 0x80) {
        charCodes.add(b);
      } else if (b >= 0xC0 && b <= 0xFF) {
        charCodes.add(0x0410 + (b - 0xC0));
      } else {
        charCodes.add(cp1251Table[b] ?? b);
      }
    }
    return String.fromCharCodes(charCodes);
  }

  static String _decodeFb2Bytes(List<int> bytes) {
    final prefixLen = bytes.length < 1024 ? bytes.length : 1024;
    final prefix = ascii.decode(bytes.sublist(0, prefixLen), allowInvalid: true).toLowerCase();

    final isCp1251 = prefix.contains('windows-1251') || prefix.contains('cp1251');
    if (isCp1251) {
      return _decodeCp1251(bytes);
    }

    try {
      return utf8.decode(bytes, allowMalformed: false);
    } catch (_) {
      return _decodeCp1251(bytes);
    }
  }

  static Future<String?> _extractFb2Cover(String filePath) async {
    try {
      final bytes = await _loadFb2Bytes(filePath);
      final rawContent = _decodeFb2Bytes(bytes);

      String? imageId;
      final coverMatch = RegExp(r'<coverpage[^>]*>[\s\S]*?<image[^>]+href=["'']#?([^"'']+)["'']', caseSensitive: false).firstMatch(rawContent);
      if (coverMatch != null) {
        imageId = coverMatch.group(1);
      }

      String? base64Data;
      if (imageId != null) {
        final binMatch = RegExp('<binary[^>]+id=["\'](?:#)?${RegExp.escape(imageId)}["\'][^>]*>([\\s\\S]*?)</binary>', caseSensitive: false).firstMatch(rawContent);
        if (binMatch != null) {
          base64Data = binMatch.group(1);
        }
      }

      if (base64Data == null) {
        final firstBinMatch = RegExp(r'<binary[^>]*>([\s\S]*?)</binary>', caseSensitive: false).firstMatch(rawContent);
        if (firstBinMatch != null) {
          base64Data = firstBinMatch.group(1);
        }
      }

      if (base64Data != null) {
        final cleanBase64 = base64Data.replaceAll(RegExp(r'\s+'), '');
        final imgBytes = base64Decode(cleanBase64);
        final coversDir = await _getCoversDirectory();
        final targetPath = p.join(coversDir.path, '${p.basenameWithoutExtension(filePath)}_cover.jpg');
        await File(targetPath).writeAsBytes(imgBytes);
        return targetPath;
      }
    } catch (e) {
      debugPrint('Error extracting FB2 cover: $e');
    }
    return null;
  }

  static Future<String?> extractCoverForBook(BookItem book) async {
    final file = await resolveBookFile(book.filePath);
    if (file == null) return null;
    final path = file.path;

    if (book.format == BookFormat.epub) {
      return await _extractEpubCover(path);
    } else if (book.format == BookFormat.fb2) {
      return await _extractFb2Cover(path);
    } else if (book.format == BookFormat.cbz) {
      final meta = await ComicParserService.inspectComic(path);
      return meta.coverPath;
    }
    return null;
  }

  static Future<BookParsedData> parseBook(BookItem book) async {
    final file = await resolveBookFile(book.filePath);
    if (file == null) {
      throw FileSystemException('Файл книги не найден на устройстве', book.filePath);
    }
    final path = file.path;

    switch (book.format) {
      case BookFormat.epub:
        return await parseEpub(path);
      case BookFormat.fb2:
        return await parseFb2(path);
      case BookFormat.cbz:
        return await ComicParserService.parseComic(book);
      case BookFormat.txt:
      case BookFormat.markdown:
        return await parseTxt(path);
      default:
        return BookParsedData(
          title: book.title,
          author: book.author,
          chapters: [
            BookChapter(index: 0, title: 'Документ', content: 'Формат просматривается встроенным просмотрщиком.'),
          ],
        );
    }
  }

  static String _decodeTextBytesAuto(List<int> bytes) {
    if (bytes.isEmpty) return '';
    if (bytes.length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF) {
      return utf8.decode(bytes.sublist(3), allowMalformed: true);
    }
    try {
      return utf8.decode(bytes, allowMalformed: false);
    } catch (_) {
      return _decodeCp1251(bytes);
    }
  }

  /// Exposed for unit testing of TXT encoding & chapter splitting.
  @visibleForTesting
  static BookParsedData parseTxtBytesForTest(List<int> bytes, String fallbackTitle) {
    return _parseTxtFromBytes(bytes, fallbackTitle);
  }

  static Future<BookParsedData> parseTxt(String filePath) async {
    return Isolate.run(() {
      final bytes = File(filePath).readAsBytesSync();
      final fileName = p.basenameWithoutExtension(filePath);
      return _parseTxtFromBytes(bytes, fileName);
    });
  }

  static final RegExp _chapterHeadingRegex = RegExp(
    r'^(?:Том|Книга|Часть|Глава|Пролог|Эпилог|Volume|Book|Part|Chapter|Prologue|Epilogue)(?:\s+[0-9IVXLCDMА-Яа-яA-Za-z.\-]+)?(?:\s*[:.\-—].*)?$',
    caseSensitive: false,
  );

  static BookParsedData _parseTxtFromBytes(List<int> bytes, String fileName) {
    final rawText = _decodeTextBytesAuto(bytes);
    final rawChunks = <(String title, String content)>[];

    final lines = const LineSplitter().convert(rawText);
    final buffer = StringBuffer();
    String currentTitle = 'Глава 1';

    for (final line in lines) {
      final trimmed = line.trim();
      final isMarkdownH = trimmed.startsWith('# ') || trimmed.startsWith('## ') || trimmed.startsWith('### ');
      final isBookHeading = trimmed.length <= 90 && _chapterHeadingRegex.hasMatch(trimmed);

      if (isMarkdownH || isBookHeading) {
        final content = sanitizeReadingText(buffer.toString());
        if (content.isNotEmpty) {
          rawChunks.add((currentTitle, content));
        }
        currentTitle = trimmed.replaceAll(RegExp(r'^#+\s*'), '').trim();
        buffer.clear();
      }
      buffer.writeln(line);
    }

    if (buffer.isNotEmpty || rawChunks.isEmpty) {
      final content = sanitizeReadingText(buffer.toString());
      if (content.isNotEmpty || rawChunks.isEmpty) {
        rawChunks.add((currentTitle, content.isNotEmpty ? content : 'Пустой документ'));
      }
    }

    final chapters = <BookChapter>[];
    for (final chunk in rawChunks) {
      final pieces = _splitOversizedTextChunk(chunk.$1, chunk.$2);
      for (final piece in pieces) {
        chapters.add(BookChapter(
          index: chapters.length,
          title: piece.$1,
          content: piece.$2,
        ));
      }
    }

    return BookParsedData(
      title: fileName,
      author: 'Текстовый документ',
      chapters: chapters,
    );
  }

  /// Splits monolithic or oversized chapters (>40k chars) cleanly along headings or paragraph boundaries
  /// so multi-volume books without `<section>` tags never freeze or trap the reader in a 1-chapter wall.
  static List<(String, String)> _splitOversizedTextChunk(String baseTitle, String content) {
    const int maxSingleChapterChars = 40000;
    const int targetChunkChars = 26000;

    if (content.length <= maxSingleChapterChars) {
      return [(baseTitle, content)];
    }

    final paragraphs = content.split('\n\n').where((p) => p.trim().isNotEmpty).toList();
    if (paragraphs.length <= 1) {
      return [(baseTitle, content)];
    }

    final byHeadings = <(String, List<String>)>[];
    String activeTitle = baseTitle;
    var activeParas = <String>[];
    for (final para in paragraphs) {
      final trimmed = para.trim();
      final isHeading = trimmed.length <= 90 && !trimmed.contains('\n') && _chapterHeadingRegex.hasMatch(trimmed);
      if (isHeading && activeParas.isNotEmpty) {
        byHeadings.add((activeTitle, activeParas));
        activeTitle = trimmed;
        activeParas = [para];
      } else {
        activeParas.add(para);
      }
    }
    if (activeParas.isNotEmpty) {
      byHeadings.add((activeTitle, activeParas));
    }

    final result = <(String, String)>[];
    for (final group in byHeadings) {
      final gTitle = group.$1;
      final gParas = group.$2;
      final joined = gParas.join('\n\n');
      if (joined.length <= maxSingleChapterChars) {
        result.add((gTitle, joined));
        continue;
      }

      final partBuffers = <String>[];
      final currentBuf = StringBuffer();
      for (final pText in gParas) {
        if (currentBuf.length >= targetChunkChars) {
          partBuffers.add(currentBuf.toString().trim());
          currentBuf.clear();
        }
        if (currentBuf.isNotEmpty) currentBuf.write('\n\n');
        currentBuf.write(pText);
      }
      if (currentBuf.isNotEmpty) {
        partBuffers.add(currentBuf.toString().trim());
      }

      for (int i = 0; i < partBuffers.length; i++) {
        final suffix = partBuffers.length > 1 ? ' (ч. ${i + 1})' : '';
        result.add(('$gTitle$suffix', partBuffers[i]));
      }
    }

    return result;
  }

  static String _normalizeEpubArchivePath(String baseDir, String rawHref) {
    final cleanHref = Uri.decodeFull(rawHref.split('#').first).replaceAll(r'\', '/');
    final joined = baseDir.isEmpty ? cleanHref : p.posix.join(baseDir, cleanHref);
    return p.posix.normalize(joined);
  }

  /// Exposed for unit testing of EPUB parsing & footnote extraction.
  @visibleForTesting
  static BookParsedData parseEpubBytesForTest(List<int> bytes, String fallbackTitle) {
    return _parseEpubFromBytes(bytes, fallbackTitle);
  }

  static Future<BookParsedData> parseEpub(String filePath) async {
    return Isolate.run(() {
      final bytes = File(filePath).readAsBytesSync();
      final fallbackTitle = p.basenameWithoutExtension(filePath);
      return _parseEpubFromBytes(bytes, fallbackTitle);
    });
  }

  static BookParsedData _parseEpubFromBytes(List<int> bytes, String fallbackTitle) {
    final archive = ZipDecoder().decodeBytes(bytes);

    String title = fallbackTitle;
    String author = 'Неизвестный автор';
    final chapters = <BookChapter>[];

    final filesByNormPath = <String, ArchiveFile>{};
    final filesByLowerPath = <String, ArchiveFile>{};
    for (final f in archive.files) {
      if (!f.isFile) continue;
      final norm = p.posix.normalize(f.name.replaceAll(r'\', '/'));
      filesByNormPath[norm] = f;
      filesByLowerPath[norm.toLowerCase()] = f;
    }

    ArchiveFile? findInArchive(String rawPath) {
      final norm = p.posix.normalize(rawPath.replaceAll(r'\', '/'));
      return filesByNormPath[norm] ?? filesByLowerPath[norm.toLowerCase()];
    }

    final containerFile = findInArchive('META-INF/container.xml');
    String? opfPath;
    if (containerFile != null) {
      try {
        final xmlDoc = XmlDocument.parse(utf8.decode(containerFile.content as List<int>, allowMalformed: true));
        final rootfile = xmlDoc.findAllElements('rootfile').firstOrNull;
        opfPath = rootfile?.getAttribute('full-path');
      } catch (_) {}
    }

    opfPath ??= 'content.opf';
    final opfFile = findInArchive(opfPath) ?? archive.files.firstWhere(
      (f) => f.isFile && f.name.toLowerCase().endsWith('.opf'),
      orElse: () => archive.files.first,
    );

    String opfDir = p.posix.dirname(opfFile.name.replaceAll(r'\', '/'));
    if (opfDir == '.') opfDir = '';

    final opfXml = XmlDocument.parse(utf8.decode(opfFile.content as List<int>, allowMalformed: true));
    final titleElem = opfXml.findAllElements('dc:title').firstOrNull ?? opfXml.findAllElements('title').firstOrNull;
    if (titleElem != null && titleElem.innerText.trim().isNotEmpty) {
      title = titleElem.innerText.trim();
    }

    final creatorElem = opfXml.findAllElements('dc:creator').firstOrNull ?? opfXml.findAllElements('creator').firstOrNull;
    if (creatorElem != null && creatorElem.innerText.trim().isNotEmpty) {
      author = creatorElem.innerText.trim();
    }

    final manifestItems = <String, String>{};
    for (final item in opfXml.findAllElements('item')) {
      final id = item.getAttribute('id');
      final href = item.getAttribute('href');
      if (id != null && href != null) {
        manifestItems[id] = href;
      }
    }

    final tocTitles = <String, String>{};
    final ncxItem = manifestItems.entries.firstWhere(
      (e) => e.value.toLowerCase().endsWith('.ncx'),
      orElse: () => const MapEntry('', ''),
    );
    if (ncxItem.value.isNotEmpty) {
      final ncxFullPath = _normalizeEpubArchivePath(opfDir, ncxItem.value);
      final ncxDir = p.posix.dirname(ncxFullPath) == '.' ? '' : p.posix.dirname(ncxFullPath);
      final ncxFile = findInArchive(ncxFullPath);
      if (ncxFile != null) {
        try {
          final ncxXml = XmlDocument.parse(utf8.decode(ncxFile.content as List<int>, allowMalformed: true));
          for (final navPoint in ncxXml.findAllElements('navPoint')) {
            final label = navPoint.findAllElements('text').firstOrNull?.innerText.trim();
            final src = navPoint.findAllElements('content').firstOrNull?.getAttribute('src');
            if (label != null && src != null && label.isNotEmpty) {
              final targetPath = _normalizeEpubArchivePath(ncxDir, src);
              tocTitles.putIfAbsent(targetPath, () => label);
            }
          }
        } catch (_) {}
      }
    }

    for (final itemref in opfXml.findAllElements('itemref')) {
      final idref = itemref.getAttribute('idref');
      if (idref != null && manifestItems.containsKey(idref)) {
        final href = manifestItems[idref]!;
        final fullPath = _normalizeEpubArchivePath(opfDir, href);
        final contentFile = findInArchive(fullPath);
        if (contentFile != null) {
          final htmlContent = utf8.decode(contentFile.content as List<int>, allowMalformed: true);
          final cleanText = _extractTextFromHtml(htmlContent);

          if (cleanText.trim().isNotEmpty) {
            String detectedTitle = tocTitles[fullPath] ?? '';
            if (detectedTitle.isEmpty) {
              final hMatch = RegExp(r'<h[1-3][^>]*>([\s\S]*?)</h[1-3]>', caseSensitive: false).firstMatch(htmlContent);
              if (hMatch != null) {
                detectedTitle = _extractTextFromHtml(hMatch.group(1) ?? '');
              }
              if (detectedTitle.trim().isEmpty) {
                final firstLine = cleanText.split('\n').firstWhere((l) => l.trim().isNotEmpty, orElse: () => '');
                if (firstLine.length < 60 && !firstLine.contains('.')) {
                  detectedTitle = firstLine.trim();
                }
              }
            }

            final finalTitle = detectedTitle.isNotEmpty ? detectedTitle : 'Раздел ${chapters.length + 1}';
            for (final piece in _splitOversizedTextChunk(finalTitle, cleanText)) {
              chapters.add(BookChapter(
                index: chapters.length,
                title: piece.$1,
                content: piece.$2,
              ));
            }
          }
        }
      }
    }

    if (chapters.isEmpty) {
      chapters.add(BookChapter(
        index: 0,
        title: 'Начало книги',
        content: 'Не удалось извлечь главы из данного EPUB файла.',
      ));
    }

    final footnotes = <String, String>{};
    void registerFootnote(String? rawId, String rawHtmlBody) {
      final id = rawId?.trim();
      if (id == null || id.isEmpty) return;
      final txt = _extractTextFromHtml(rawHtmlBody);
      if (txt.isEmpty || txt.length >= 3000) return;
      footnotes[id] = txt;
      footnotes['#$id'] = txt;
      final numMatch = RegExp(r'^\D*(\d+)\D*$').firstMatch(id);
      if (numMatch != null) {
        footnotes[numMatch.group(1)!] = txt;
        footnotes['[${numMatch.group(1)!}]'] = txt;
      }
    }

    final asideRegex = RegExp(r"""<aside[^>]*id=['"]([^'"]+)['"][^>]*>([\s\S]*?)</aside>""", caseSensitive: false);
    final noteClassRegex = RegExp(
      r"""<([a-z0-9]+)[^>]*id=['"]([^'"]+)['"][^>]*(?:class|epub:type)=['"][^'"]*(?:footnote|endnote|rearnote|annotation|note\b)[^'"]*['"][^>]*>([\s\S]*?)</\1>""",
      caseSensitive: false,
    );
    final noteClassRevRegex = RegExp(
      r"""<([a-z0-9]+)[^>]*(?:class|epub:type)=['"][^'"]*(?:footnote|endnote|rearnote|annotation|note\b)[^'"]*['"][^>]*id=['"]([^'"]+)['"][^>]*>([\s\S]*?)</\1>""",
      caseSensitive: false,
    );
    final genericIdElemRegex = RegExp(
      r"""<([a-z0-9]+)[^>]*id=['"]([^'"]+)['"][^>]*>([\s\S]*?)</\1>""",
      caseSensitive: false,
    );

    for (final file in archive.files) {
      if (!file.isFile) continue;
      final name = file.name.toLowerCase();
      if (name.endsWith('.xhtml') || name.endsWith('.html') || name.endsWith('.htm')) {
        try {
          final html = utf8.decode(file.content as List<int>, allowMalformed: true);
          for (final m in asideRegex.allMatches(html)) {
            registerFootnote(m.group(1), m.group(2) ?? '');
          }
          for (final m in noteClassRegex.allMatches(html)) {
            registerFootnote(m.group(2), m.group(3) ?? '');
          }
          for (final m in noteClassRevRegex.allMatches(html)) {
            registerFootnote(m.group(2), m.group(3) ?? '');
          }
          if (name.contains('note') || name.contains('comment') || name.contains('fn')) {
            for (final m in genericIdElemRegex.allMatches(html)) {
              registerFootnote(m.group(2), m.group(3) ?? '');
            }
          }
        } catch (_) {}
      }
    }

    return BookParsedData(
      title: title,
      author: author,
      chapters: chapters,
      footnotes: footnotes,
    );
  }

  static String _cleanFb2Xml(String rawXml) {
    var text = rawXml;
    text = text.replaceAll('&nbsp;', '&#160;');
    text = text.replaceAll('&mdash;', '&#8212;');
    text = text.replaceAll('&ndash;', '&#8211;');
    text = text.replaceAll('&laquo;', '&#171;');
    text = text.replaceAll('&raquo;', '&#187;');
    text = text.replaceAll('&hellip;', '&#8230;');
    text = text.replaceAll('&ensp;', '&#8194;');
    text = text.replaceAll('&emsp;', '&#8195;');
    text = text.replaceAll('&thinsp;', '&#8201;');
    text = text.replaceAll('&copy;', '&#169;');
    text = text.replaceAll('&reg;', '&#174;');
    text = text.replaceAll('&deg;', '&#176;');
    text = text.replaceAll('&plusmn;', '&#177;');

    // Fix unescaped ampersands that aren't valid XML entities
    text = text.replaceAll(RegExp(r'&(?!(?:amp|lt|gt|quot|apos|#\d+|#x[0-9a-fA-F]+);)'), '&amp;');
    return text;
  }

  static String _stripBinaryTags(String xml) {
    return xml.replaceAll(RegExp(r'<binary[^>]*>[\s\S]*?</binary>', caseSensitive: false), '');
  }

  static BookParsedData _parseFb2RegexFallback(String rawXml, String fallbackTitle) {
    String title = fallbackTitle;
    String author = 'Неизвестный автор';

    final titleMatch = RegExp(r'<book-title>([\s\S]*?)</book-title>', caseSensitive: false).firstMatch(rawXml);
    if (titleMatch != null) {
      final t = sanitizeReadingText(titleMatch.group(1)!);
      if (t.isNotEmpty) title = t;
    }

    final authorMatch = RegExp(r'<author>([\s\S]*?)</author>', caseSensitive: false).firstMatch(rawXml);
    if (authorMatch != null) {
      final aBlock = authorMatch.group(1)!;
      final fn = RegExp(r'<first-name>([\s\S]*?)</first-name>', caseSensitive: false).firstMatch(aBlock)?.group(1) ?? '';
      final ln = RegExp(r'<last-name>([\s\S]*?)</last-name>', caseSensitive: false).firstMatch(aBlock)?.group(1) ?? '';
      final full = '${sanitizeReadingText(fn)} ${sanitizeReadingText(ln)}'.trim();
      if (full.isNotEmpty) author = full;
    }

    final footnotes = <String, String>{};
    final notesBodyRegex = RegExp(r"""<body[^>]*name=['"][^'"]*(?:note|comment)[^'"]*['"][^>]*>([\s\S]*?)</body>""", caseSensitive: false);
    for (final nbMatch in notesBodyRegex.allMatches(rawXml)) {
      final nbText = nbMatch.group(1)!;
      final secMatches = RegExp(r"""<section[^>]*id=['"]([^'"]+)['"][^>]*>([\s\S]*?)</section>""", caseSensitive: false).allMatches(nbText);
      for (final sm in secMatches) {
        final id = sm.group(1)!.trim();
        final rawSec = sm.group(2)!;
        final tMatch = RegExp(r'<title[^>]*>([\s\S]*?)</title>', caseSensitive: false).firstMatch(rawSec);
        final noteTitle = tMatch != null ? sanitizeReadingText(tMatch.group(1)!.replaceAll(RegExp(r'<[^>]+>'), ' ')) : '';
        final pMatches = RegExp(r'<p[^>]*>([\s\S]*?)</p>', caseSensitive: false).allMatches(rawSec);
        final ps = pMatches
            .map((m) => sanitizeReadingText(m.group(1)!.replaceAll(RegExp(r'<[^>]+>'), ' ')))
            .where((s) => s.isNotEmpty)
            .join('\n\n');
        if (ps.isNotEmpty) {
          footnotes[id] = ps;
          footnotes['#$id'] = ps;
          if (noteTitle.isNotEmpty) {
            footnotes[noteTitle] = ps;
            footnotes['[$noteTitle]'] = ps;
          }
        }
      }
    }

    // Remove notes bodies, then collect ALL remaining <body> blocks (supports multi-volume FB2s with multiple <body>)
    final xmlWithoutNotes = rawXml.replaceAll(notesBodyRegex, '');
    final bodyMatches = RegExp(r'<body[^>]*>([\s\S]*?)</body>', caseSensitive: false).allMatches(xmlWithoutNotes).toList();
    final combinedBodyText = bodyMatches.isNotEmpty
        ? bodyMatches.map((m) => m.group(1)!).join('\n')
        : xmlWithoutNotes;

    final chapters = <BookChapter>[];
    // Split along `<section...>` boundaries so nested `<section>` wrappers (e.g. Volume -> Chapters)
    // never duplicate paragraphs or break non-greedy regexes.
    final rawSegments = combinedBodyText.split(RegExp(r'<section\b[^>]*>', caseSensitive: false));
    String pendingVolumePrefix = '';

    for (int sIdx = 1; sIdx < rawSegments.length; sIdx++) {
      var seg = rawSegments[sIdx];
      // Strip closing </section> tags at the end of leaf blocks
      seg = seg.replaceAll(RegExp(r'</section>', caseSensitive: false), '');

      String segTitle = '';
      final tMatch = RegExp(r'<title[^>]*>([\s\S]*?)</title>', caseSensitive: false).firstMatch(seg);
      if (tMatch != null) {
        segTitle = sanitizeReadingText(tMatch.group(1)!.replaceAll(RegExp(r'<[^>]+>'), ' ')).replaceAll('\n', ' — ');
        seg = seg.replaceRange(tMatch.start, tMatch.end, '');
      }

      final pMatches = RegExp(r'<(?:p|subtitle)[^>]*>([\s\S]*?)</(?:p|subtitle)>', caseSensitive: false).allMatches(seg);
      final paragraphs = <String>[];
      for (final pm in pMatches) {
        final pClean = sanitizeReadingText(_preserveFb2InlineNoteLinks(pm.group(1)!).replaceAll(RegExp(r'<[^>]+>'), ' '));
        if (pClean.isNotEmpty) paragraphs.add(pClean);
      }

      if (paragraphs.isEmpty) {
        // Pure wrapper section (e.g. "Том 1") before nested child chapters
        if (segTitle.isNotEmpty) {
          pendingVolumePrefix = segTitle;
        }
        continue;
      }

      String effectiveTitle = segTitle.isNotEmpty ? segTitle : 'Глава ${chapters.length + 1}';
      if (pendingVolumePrefix.isNotEmpty && !effectiveTitle.toLowerCase().contains(pendingVolumePrefix.toLowerCase())) {
        effectiveTitle = '$pendingVolumePrefix • $effectiveTitle';
        pendingVolumePrefix = '';
      }

      final chapterText = paragraphs.join('\n\n');
      for (final piece in _splitOversizedTextChunk(effectiveTitle, chapterText)) {
        chapters.add(BookChapter(index: chapters.length, title: piece.$1, content: piece.$2));
      }
    }

    if (chapters.isEmpty) {
      final pMatches = RegExp(r'<(?:p|subtitle)[^>]*>([\s\S]*?)</(?:p|subtitle)>', caseSensitive: false).allMatches(combinedBodyText);
      final allPs = <String>[];
      for (final pm in pMatches) {
        final pClean = sanitizeReadingText(_preserveFb2InlineNoteLinks(pm.group(1)!).replaceAll(RegExp(r'<[^>]+>'), ' '));
        if (pClean.isNotEmpty) allPs.add(pClean);
      }
      final fullText = allPs.join('\n\n');
      if (fullText.isNotEmpty) {
        for (final piece in _splitOversizedTextChunk(title, fullText)) {
          chapters.add(BookChapter(index: chapters.length, title: piece.$1, content: piece.$2));
        }
      } else {
        chapters.add(BookChapter(
          index: 0,
          title: 'Начало книги',
          content: 'Пустой документ FB2',
        ));
      }
    }

    return BookParsedData(title: title, author: author, chapters: chapters, footnotes: footnotes);
  }

  static String _preserveFb2InlineNoteLinks(String rawFragment) {
    return rawFragment.replaceAllMapped(
      RegExp(r"""<a\b[^>]*(?:type=['"]note['"]|href=['"]#[^'"]+['"])[^>]*>([\s\S]*?)</a>""", caseSensitive: false),
      (m) {
        final inner = m.group(1)?.replaceAll(RegExp(r'<[^>]+>'), '').trim() ?? '';
        if (inner.isEmpty) return '';
        if (inner.startsWith('[') && inner.endsWith(']')) return ' $inner ';
        if (inner.length <= 12) return ' [$inner] ';
        return inner;
      },
    );
  }

  static String _extractFb2NodeText(XmlNode node) {
    if (node is XmlText || node is XmlCDATA) {
      return node.value ?? '';
    }
    if (node is XmlElement) {
      final local = node.name.local.toLowerCase();
      if (local == 'a') {
        final typeAttr = node.getAttribute('type')?.toLowerCase() ?? '';
        final hrefAttr = node.attributes
                .firstWhere(
                  (a) => a.name.local.toLowerCase() == 'href',
                  orElse: () => XmlAttribute(XmlName('href'), ''),
                )
                .value
                .trim();
        final inner = node.innerText.trim();
        if (inner.isEmpty) return '';
        final looksLikeNote = typeAttr == 'note' ||
            (hrefAttr.startsWith('#') && RegExp(r'^\[?(?:\*+|\d+|[a-zA-Z0-9_\-]{1,8})\]?$').hasMatch(inner));
        if (looksLikeNote) {
          return inner.startsWith('[') && inner.endsWith(']') ? ' $inner ' : ' [$inner] ';
        }
      }
      final buf = StringBuffer();
      for (final child in node.children) {
        buf.write(_extractFb2NodeText(child));
      }
      return buf.toString();
    }
    return '';
  }

  static String _extractFb2Title(XmlElement? titleElem) {
    if (titleElem == null) return '';
    final parts = <String>[];
    for (final pElem in titleElem.findElements('p')) {
      final t = sanitizeReadingText(pElem.innerText);
      if (t.isNotEmpty) parts.add(t);
    }
    if (parts.isNotEmpty) {
      return parts.join(' — ');
    }
    return sanitizeReadingText(titleElem.innerText).replaceAll('\n', ' — ');
  }

  static void _collectDirectFb2Blocks(XmlElement container, List<String> outParagraphs) {
    for (final child in container.children.whereType<XmlElement>()) {
      final tag = child.name.local.toLowerCase();
      if (tag == 'section' || tag == 'title' || tag == 'image' || tag == 'binary') {
        continue;
      }
      if (tag == 'p' || tag == 'v' || tag == 'subtitle' || tag == 'text-author') {
        final txt = sanitizeReadingText(_extractFb2NodeText(child));
        if (txt.isNotEmpty) outParagraphs.add(txt);
      } else if (tag == 'epigraph' || tag == 'poem' || tag == 'stanza' || tag == 'cite' || tag == 'annotation') {
        _collectDirectFb2Blocks(child, outParagraphs);
      }
    }
  }

  static Future<BookParsedData> parseFb2(String filePath) async {
    return Isolate.run(() async {
      final bytes = await _loadFb2Bytes(filePath);
      final rawContent = _decodeFb2Bytes(bytes);
      return parseFb2ContentForTest(rawContent, p.basenameWithoutExtension(filePath));
    });
  }

  static BookParsedData parseFb2ContentForTest(String rawContent, String fallbackTitle) {
    final cleanContent = _cleanFb2Xml(rawContent);
    final strippedContent = _stripBinaryTags(cleanContent);

    try {
      final xml = XmlDocument.parse(strippedContent);

      String title = fallbackTitle;
      String author = 'Неизвестный автор';

      final titleInfo = xml.findAllElements('title-info').firstOrNull;
      if (titleInfo != null) {
        final bookTitle = titleInfo.findAllElements('book-title').firstOrNull;
        if (bookTitle != null && bookTitle.innerText.trim().isNotEmpty) {
          title = bookTitle.innerText.trim();
        }

        final authorElem = titleInfo.findAllElements('author').firstOrNull;
        if (authorElem != null) {
          final first = authorElem.findAllElements('first-name').firstOrNull?.innerText ?? '';
          final last = authorElem.findAllElements('last-name').firstOrNull?.innerText ?? '';
          final full = '$first $last'.trim();
          if (full.isNotEmpty) author = full;
        }
      }

      final footnotes = <String, String>{};
      final bodies = xml.findAllElements('body').toList();
      final mainBodies = <XmlElement>[];
      final notesBodies = <XmlElement>[];

      for (final body in bodies) {
        final name = body.getAttribute('name')?.toLowerCase() ?? '';
        final isExplicitNotes = name.contains('note') || name.contains('comment');
        if (isExplicitNotes) {
          notesBodies.add(body);
          continue;
        }

        // Heuristic: only treat a secondary unnamed body as notes if ALL its sections look like short footnote IDs
        if (mainBodies.isNotEmpty) {
          final bodySections = body.findElements('section').toList();
          final allLookLikeNotes = bodySections.isNotEmpty &&
              bodySections.every((s) {
                final id = s.getAttribute('id')?.toLowerCase() ?? '';
                return id.startsWith('n_') || id.startsWith('note') || id.startsWith('fn') || id.startsWith('comment');
              });
          if (allLookLikeNotes) {
            notesBodies.add(body);
            continue;
          }
        }

        mainBodies.add(body);
      }

      for (final nBody in notesBodies) {
        for (final sec in nBody.findAllElements('section')) {
          final id = sec.getAttribute('id')?.trim() ?? '';
          final titleElem = sec.findElements('title').firstOrNull;
          final secTitle = titleElem?.innerText.trim() ?? '';

          final paragraphs = <String>[];
          for (final pElem in sec.findAllElements('p')) {
            if (titleElem != null && titleElem.descendants.contains(pElem)) continue;
            final pText = sanitizeReadingText(pElem.innerText);
            if (pText.isNotEmpty) {
              paragraphs.add(pText);
            }
          }

          final noteText = paragraphs.join('\n\n');
          if (noteText.isNotEmpty) {
            if (id.isNotEmpty) {
              footnotes[id] = noteText;
              footnotes['#$id'] = noteText;
              final numMatch = RegExp(r'^\D*(\d+)\D*$').firstMatch(id);
              if (numMatch != null) {
                footnotes.putIfAbsent(numMatch.group(1)!, () => noteText);
                footnotes.putIfAbsent('[${numMatch.group(1)!}]', () => noteText);
              }
            }
            if (secTitle.isNotEmpty) {
              footnotes[secTitle] = noteText;
              footnotes['[$secTitle]'] = noteText;
            }
          }
        }
      }

      final chapters = <BookChapter>[];

      void appendChapterChunks(String rawTitle, List<String> paragraphs) {
        final joined = sanitizeReadingText(paragraphs.join('\n\n'));
        if (joined.isEmpty) return;
        final safeTitle = rawTitle.trim().isNotEmpty ? rawTitle.trim() : 'Глава ${chapters.length + 1}';
        for (final piece in _splitOversizedTextChunk(safeTitle, joined)) {
          chapters.add(BookChapter(
            index: chapters.length,
            title: piece.$1,
            content: piece.$2,
          ));
        }
      }

      void walkSection(XmlElement sec, String parentBreadcrumb) {
        final id = sec.getAttribute('id')?.trim() ?? '';
        if (id.isNotEmpty && footnotes.containsKey(id)) return;

        final ownTitle = _extractFb2Title(sec.findElements('title').firstOrNull);
        String combinedTitle = ownTitle;
        if (parentBreadcrumb.isNotEmpty && ownTitle.isNotEmpty) {
          if (!ownTitle.toLowerCase().contains(parentBreadcrumb.toLowerCase())) {
            combinedTitle = '$parentBreadcrumb • $ownTitle';
          }
        } else if (parentBreadcrumb.isNotEmpty && ownTitle.isEmpty) {
          combinedTitle = parentBreadcrumb;
        }

        final childSections = sec
            .findElements('section')
            .where((child) {
              final cid = child.getAttribute('id')?.trim() ?? '';
              return cid.isEmpty || !footnotes.containsKey(cid);
            })
            .toList();

        final directParagraphs = <String>[];
        _collectDirectFb2Blocks(sec, directParagraphs);

        if (childSections.isNotEmpty) {
          // If the volume/part wrapper has its own intro/epigraph paragraphs, emit ONLY those direct paragraphs
          if (directParagraphs.isNotEmpty) {
            appendChapterChunks(
              combinedTitle.isNotEmpty ? combinedTitle : 'Раздел ${chapters.length + 1}',
              directParagraphs,
            );
          }
          final nextBreadcrumb = ownTitle.isNotEmpty ? ownTitle : parentBreadcrumb;
          for (final childSec in childSections) {
            walkSection(childSec, nextBreadcrumb);
          }
        } else {
          appendChapterChunks(
            combinedTitle.isNotEmpty ? combinedTitle : 'Глава ${chapters.length + 1}',
            directParagraphs,
          );
        }
      }

      if (mainBodies.isNotEmpty) {
        for (int bIdx = 0; bIdx < mainBodies.length; bIdx++) {
          final body = mainBodies[bIdx];
          final bodyTitle = _extractFb2Title(body.findElements('title').firstOrNull);
          final topSections = body.findElements('section').toList();

          final directBodyParagraphs = <String>[];
          _collectDirectFb2Blocks(body, directBodyParagraphs);
          if (directBodyParagraphs.isNotEmpty) {
            final introTitle = bodyTitle.isNotEmpty
                ? bodyTitle
                : (mainBodies.length > 1 ? 'Том ${bIdx + 1}' : title);
            appendChapterChunks(introTitle, directBodyParagraphs);
          }

          for (final sec in topSections) {
            walkSection(sec, bodyTitle);
          }
        }
      } else {
        for (final sec in xml.findElements('section')) {
          walkSection(sec, '');
        }
      }

      if (chapters.isEmpty) {
        final fallbackBody = mainBodies.isNotEmpty ? mainBodies.first.innerText : (xml.findAllElements('body').firstOrNull?.innerText ?? '');
        final content = sanitizeReadingText(fallbackBody);
        if (content.isNotEmpty) {
          for (final piece in _splitOversizedTextChunk(title, content)) {
            chapters.add(BookChapter(
              index: chapters.length,
              title: piece.$1,
              content: piece.$2,
            ));
          }
        } else {
          chapters.add(BookChapter(
            index: 0,
            title: 'Начало книги',
            content: 'Пустой документ FB2',
          ));
        }
      }

      return BookParsedData(
        title: title,
        author: author,
        chapters: chapters,
        footnotes: footnotes,
      );
    } catch (e) {
      debugPrint('XmlDocument.parse failed for FB2: $e. Falling back to regex parser.');
      return _parseFb2RegexFallback(cleanContent, fallbackTitle);
    }
  }

  static String _decodeHtmlEntities(String text) {
    return text
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&#160;', ' ')
        .replaceAll('&#xA0;', ' ')
        .replaceAll('&#xa0;', ' ')
        .replaceAll('&ensp;', ' ')
        .replaceAll('&emsp;', ' ')
        .replaceAll('&thinsp;', ' ')
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'")
        .replaceAll('&#39;', "'")
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&laquo;', '«')
        .replaceAll('&raquo;', '»')
        .replaceAll('&ldquo;', '“')
        .replaceAll('&rdquo;', '”')
        .replaceAll('&lsquo;', '‘')
        .replaceAll('&rsquo;', '’')
        .replaceAll('&mdash;', '—')
        .replaceAll('&ndash;', '–')
        .replaceAll('&hellip;', '…')
        .replaceAll('&#8230;', '…');
  }

  /// Sanitizes text by stripping whitespace-only lines and collapsing any excessive
  /// newlines into at most a single empty line between paragraphs (\n\n).
  static String sanitizeReadingText(String text) {
    if (text.isEmpty) return '';

    // 1. Normalize line endings
    var s = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');

    // 2. Decode HTML entities
    s = _decodeHtmlEntities(s);

    // 3. Process line-by-line: trim every line to eliminate hidden whitespace/indentation
    final lines = s.split('\n');
    final cleanedLines = <String>[];
    for (final line in lines) {
      cleanedLines.add(line.trim());
    }
    s = cleanedLines.join('\n');

    // 4. Collapse any run of 3 or more newlines into exactly 2 newlines (\n\n)
    s = s.replaceAll(RegExp(r'\n{3,}'), '\n\n');

    // 5. Collapse duplicate spaces within lines
    s = s.replaceAll(RegExp(r'[ \t]{2,}'), ' ');

    return s.trim();
  }

  static String _extractTextFromHtml(String html) {
    if (html.isEmpty) return '';

    // 1. Strip styles, scripts, head, and comments
    var text = html.replaceAll(RegExp(r'<style[^>]*>[\s\S]*?</style>', caseSensitive: false), '');
    text = text.replaceAll(RegExp(r'<script[^>]*>[\s\S]*?</script>', caseSensitive: false), '');
    text = text.replaceAll(RegExp(r'<head[^>]*>[\s\S]*?</head>', caseSensitive: false), '');
    text = text.replaceAll(RegExp(r'<!--[\s\S]*?-->'), '');

    // Convert footnote links <a href="#...">1</a> to recognizable [1]
    text = text.replaceAllMapped(
      RegExp(r"""<a[^>]*href=['"](?:[^'"]*#)?([^'"#]+)['"][^>]*>(.*?)</a>""", caseSensitive: false),
      (match) {
        final inner = match.group(2)?.trim() ?? '';
        final cleanInner = inner.replaceAll(RegExp(r'<[^>]+>'), '').trim();
        if (cleanInner.isEmpty) return '';
        if (RegExp(r'^\d+$|^\*+$|^\[\d+\]$|^\[\*+\]$').hasMatch(cleanInner)) {
          if (!cleanInner.startsWith('[')) {
            return ' [$cleanInner] ';
          }
          return ' $cleanInner ';
        }
        return cleanInner;
      },
    );

    // 2. Line break tags -> single newline
    text = text.replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n');

    // 3. Block boundaries: closing tags -> \n\n, opening tags -> \n
    const blockTags = 'p|div|h1|h2|h3|h4|h5|h6|li|blockquote|section|article|header|footer|aside|table|tr';
    text = text.replaceAll(RegExp('</($blockTags)>', caseSensitive: false), '\n\n');
    text = text.replaceAll(RegExp('<($blockTags)[^>]*>', caseSensitive: false), '\n');

    // 4. Strip all remaining HTML tags
    text = text.replaceAll(RegExp(r'<[^>]+>'), '');

    // 5. Sanitize and collapse all excessive gaps
    return sanitizeReadingText(text);
  }
}
