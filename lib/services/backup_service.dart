import 'dart:convert';
import 'dart:io';
import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:sqflite/sqflite.dart';
import '../providers/library_provider.dart';
import 'database_helper.dart';

class BackupService {
  /// Encodes backup JSON payload + cover image bytes into a single ZIP archive.
  static List<int> encodeZipBackupBytes({
    required Map<String, dynamic> payload,
    required Map<String, List<int>> coverFiles,
  }) {
    final archive = Archive();
    final jsonBytes = utf8.encode(const JsonEncoder.withIndent('  ').convert(payload));
    archive.addFile(ArchiveFile('backup.json', jsonBytes.length, jsonBytes));

    for (final entry in coverFiles.entries) {
      final safeName = p.basename(entry.key);
      if (safeName.isEmpty) continue;
      final archivePath = 'covers/$safeName';
      archive.addFile(ArchiveFile(archivePath, entry.value.length, entry.value));
    }

    return ZipEncoder().encode(archive) ?? <int>[];
  }

  /// Decodes a ZIP backup archive into its JSON payload and extracted cover bytes.
  static ({Map<String, dynamic> payload, Map<String, List<int>> coverFiles}) decodeZipBackupBytes(
    List<int> zipBytes,
  ) {
    final archive = ZipDecoder().decodeBytes(zipBytes);
    Map<String, dynamic>? payload;
    final covers = <String, List<int>>{};

    for (final file in archive.files) {
      if (!file.isFile) continue;
      final norm = file.name.replaceAll(r'\', '/');
      if (norm == 'backup.json' || norm.endsWith('/backup.json')) {
        final text = utf8.decode(file.content as List<int>);
        payload = jsonDecode(text) as Map<String, dynamic>;
      } else if (norm.startsWith('covers/')) {
        final name = p.basename(norm);
        if (name.isNotEmpty) {
          covers[name] = List<int>.from(file.content as List<int>);
        }
      }
    }

    if (payload == null) {
      throw const FormatException('В архиве не найден файл backup.json');
    }

    return (payload: payload, coverFiles: covers);
  }

  static Future<Map<String, dynamic>> _collectDatabasePayload({int version = 3}) async {
    final db = await DatabaseHelper.instance.database;

    final books = await db.query('books');
    final shelves = await db.query('shelves');
    final highlights = await db.query('highlights');
    final bookmarks = await db.query('bookmarks');
    final settings = await db.query('settings');
    final readingSessions = await db.query('reading_sessions');
    final completedChapters = await db.query('completed_chapters');
    final vocabulary = await db.query('vocabulary');

    return {
      'version': version,
      'appName': 'LiReader',
      'exportedAt': DateTime.now().toIso8601String(),
      'booksCount': books.length,
      'sessionsCount': readingSessions.length,
      'bookmarksCount': bookmarks.length,
      'vocabularyCount': vocabulary.length,
      'books': books.map((m) => Map<String, dynamic>.from(m)).toList(),
      'shelves': shelves,
      'highlights': highlights,
      'bookmarks': bookmarks,
      'settings': settings,
      'reading_sessions': readingSessions,
      'completed_chapters': completedChapters,
      'vocabulary': vocabulary,
    };
  }

  static Future<String?> _writeBackupFile(String fileName, {String? textContent, List<int>? bytes}) async {
    final candidateDirs = <Directory>[];
    if (Platform.isAndroid) {
      candidateDirs.add(Directory('/storage/emulated/0/Download'));
    }
    final dlDir = await getDownloadsDirectory();
    if (dlDir != null) candidateDirs.add(dlDir);
    candidateDirs.add(await getApplicationDocumentsDirectory());

    for (final dir in candidateDirs) {
      try {
        if (await dir.exists()) {
          final file = File(p.join(dir.path, fileName));
          if (bytes != null) {
            await file.writeAsBytes(bytes);
          } else if (textContent != null) {
            await file.writeAsString(textContent);
          }
          return file.path;
        }
      } catch (e) {
        debugPrint('Backup write candidate failed (${dir.path}): $e');
      }
    }
    return null;
  }

  static String _timestamp() {
    final now = DateTime.now();
    return '${now.year}_${now.month.toString().padLeft(2, '0')}_${now.day.toString().padLeft(2, '0')}_${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}';
  }

  /// Exports a full ZIP backup including all DB tables (vocabulary, bookmarks, stats) and cover images.
  static Future<void> exportZipBackup(BuildContext context) async {
    try {
      final payload = await _collectDatabasePayload(version: 3);
      final coverFiles = <String, List<int>>{};

      final books = payload['books'] as List<Map<String, dynamic>>;
      for (final book in books) {
        final coverPath = book['coverPath'] as String?;
        if (coverPath != null && coverPath.isNotEmpty) {
          final f = File(coverPath);
          if (await f.exists()) {
            try {
              final bytes = await f.readAsBytes();
              final name = p.basename(coverPath);
              coverFiles[name] = bytes;
              book['coverFileName'] = name;
            } catch (_) {}
          }
        }
      }

      final zipBytes = encodeZipBackupBytes(payload: payload, coverFiles: coverFiles);
      final fileName = 'LiReader_FullBackup_${_timestamp()}.zip';
      final savedPath = await _writeBackupFile(fileName, bytes: zipBytes);

      if (context.mounted) {
        _showZipExportSuccessDialog(
          context,
          savedPath: savedPath,
          booksCount: books.length,
          coversCount: coverFiles.length,
          vocabularyCount: (payload['vocabularyCount'] as int?) ?? 0,
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ошибка создания ZIP-архива: $e'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    }
  }

  /// Exports all books, shelves, highlights, bookmarks, settings, vocabulary, and reading sessions to a JSON file.
  static Future<void> exportBackup(BuildContext context) async {
    try {
      final backupData = await _collectDatabasePayload(version: 2);
      final jsonString = const JsonEncoder.withIndent('  ').convert(backupData);
      final fileName = 'LiReader_Backup_${_timestamp()}.json';
      final savedPath = await _writeBackupFile(fileName, textContent: jsonString);

      if (context.mounted) {
        _showExportSuccessDialog(
          context,
          jsonString,
          savedPath,
          (backupData['booksCount'] as int?) ?? 0,
          (backupData['sessionsCount'] as int?) ?? 0,
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ошибка создания резервной копии: $e'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    }
  }

  /// Imports a full `.zip` archive (with covers) or a lightweight `.json` backup.
  static Future<void> importBackup(BuildContext context) async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['zip', 'json'],
        allowMultiple: false,
      );

      if (result == null || result.files.isEmpty || result.files.single.path == null) {
        return;
      }

      final file = File(result.files.single.path!);
      final ext = p.extension(file.path).toLowerCase();

      if (ext == '.zip') {
        final zipBytes = await file.readAsBytes();
        final decoded = decodeZipBackupBytes(zipBytes);
        final payload = decoded.payload;

        if (decoded.coverFiles.isNotEmpty) {
          final appDocsDir = await getApplicationDocumentsDirectory();
          final coversDir = Directory(p.join(appDocsDir.path, 'LiReader', 'covers'));
          if (!await coversDir.exists()) {
            await coversDir.create(recursive: true);
          }

          final restoredPaths = <String, String>{};
          for (final entry in decoded.coverFiles.entries) {
            final destPath = p.join(coversDir.path, entry.key);
            await File(destPath).writeAsBytes(entry.value);
            restoredPaths[entry.key] = destPath;
          }

          if (payload['books'] is List) {
            for (final item in payload['books']) {
              if (item is Map<String, dynamic>) {
                final coverName = item.remove('coverFileName') as String?;
                if (coverName != null && restoredPaths.containsKey(coverName)) {
                  item['coverPath'] = restoredPaths[coverName];
                }
              }
            }
          }
        }

        if (context.mounted) {
          await restoreFromMap(context, payload);
        }
      } else {
        final content = await file.readAsString();
        if (context.mounted) {
          await restoreFromJson(context, content);
        }
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Ошибка импорта: $e'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    }
  }

  /// Restores data directly from a JSON string.
  static Future<void> restoreFromJson(BuildContext context, String jsonString) async {
    try {
      final data = jsonDecode(jsonString) as Map<String, dynamic>;
      await restoreFromMap(context, data);
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Неверный формат резервной копии: $e'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    }
  }

  /// Restores all backup tables atomically from a decoded map.
  static Future<void> restoreFromMap(BuildContext context, Map<String, dynamic> data) async {
    try {
      final db = await DatabaseHelper.instance.database;

      int booksCount = 0;
      int shelvesCount = 0;
      int highlightsCount = 0;
      int bookmarksCount = 0;
      int sessionsCount = 0;
      int vocabularyCount = 0;

      await db.transaction((txn) async {
        final existingBookRows = await txn.query('books', columns: ['id']);
        final validBookIds = existingBookRows.map((r) => r['id'] as String).toSet();

        // 1. Shelves
        if (data['shelves'] is List) {
          for (final item in data['shelves']) {
            if (item is Map<String, dynamic>) {
              await txn.insert('shelves', item, conflictAlgorithm: ConflictAlgorithm.replace);
              shelvesCount++;
            }
          }
        }

        // 2. Books
        if (data['books'] is List) {
          for (final item in data['books']) {
            if (item is Map<String, dynamic>) {
              final clean = Map<String, dynamic>.from(item)..remove('coverFileName');
              await txn.insert('books', clean, conflictAlgorithm: ConflictAlgorithm.replace);
              final id = clean['id'] as String?;
              if (id != null) validBookIds.add(id);
              booksCount++;
            }
          }
        }

        // 3. Highlights (guarded against orphan foreign keys)
        if (data['highlights'] is List) {
          for (final item in data['highlights']) {
            if (item is Map<String, dynamic>) {
              final bId = item['bookId'] as String?;
              if (bId != null && validBookIds.contains(bId)) {
                await txn.insert('highlights', item, conflictAlgorithm: ConflictAlgorithm.replace);
                highlightsCount++;
              }
            }
          }
        }

        // 3.5 Bookmarks (guarded against orphan foreign keys)
        if (data['bookmarks'] is List) {
          for (final item in data['bookmarks']) {
            if (item is Map<String, dynamic>) {
              final bId = item['bookId'] as String?;
              if (bId != null && validBookIds.contains(bId)) {
                await txn.insert('bookmarks', item, conflictAlgorithm: ConflictAlgorithm.replace);
                bookmarksCount++;
              }
            }
          }
        }

        // 4. Reading Sessions
        if (data['reading_sessions'] is List) {
          for (final item in data['reading_sessions']) {
            if (item is Map<String, dynamic>) {
              await txn.insert('reading_sessions', item, conflictAlgorithm: ConflictAlgorithm.replace);
              sessionsCount++;
            }
          }
        }

        // 5. Completed Chapters
        if (data['completed_chapters'] is List) {
          for (final item in data['completed_chapters']) {
            if (item is Map<String, dynamic>) {
              await txn.insert('completed_chapters', item, conflictAlgorithm: ConflictAlgorithm.ignore);
            }
          }
        }

        // 6. Vocabulary
        if (data['vocabulary'] is List) {
          for (final item in data['vocabulary']) {
            if (item is Map<String, dynamic>) {
              await txn.insert('vocabulary', item, conflictAlgorithm: ConflictAlgorithm.replace);
              vocabularyCount++;
            }
          }
        }

        // 7. Settings
        if (data['settings'] is List) {
          for (final item in data['settings']) {
            if (item is Map<String, dynamic>) {
              await txn.insert('settings', item, conflictAlgorithm: ConflictAlgorithm.replace);
            }
          }
        }
      });

      if (context.mounted) {
        final library = context.read<LibraryProvider>();
        await library.loadLibrary();

        if (context.mounted) {
          showDialog(
            context: context,
            builder: (ctx) => AlertDialog(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
              title: const Row(
                children: [
                  Icon(Icons.check_circle_rounded, color: Colors.green),
                  SizedBox(width: 10),
                  Text('Данные восстановлены!'),
                ],
              ),
              content: Text(
                'Успешно импортировано:\n'
                '• Книг: $booksCount\n'
                '• Полок: $shelvesCount\n'
                '• Закладок: $bookmarksCount\n'
                '• Сессий статистики: $sessionsCount\n'
                '• Заметок: $highlightsCount\n'
                '• Слов словаря: $vocabularyCount',
                style: const TextStyle(height: 1.5),
              ),
              actions: [
                FilledButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Отлично'),
                ),
              ],
            ),
          );
        }
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Неверный формат резервной копии: $e'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    }
  }

  static void _showZipExportSuccessDialog(
    BuildContext context, {
    required String? savedPath,
    required int booksCount,
    required int coversCount,
    required int vocabularyCount,
  }) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        title: const Row(
          children: [
            Icon(Icons.folder_zip_rounded, color: Colors.green, size: 28),
            SizedBox(width: 10),
            Expanded(child: Text('Полный ZIP-архив готов!', style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold))),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Сохранено книг: $booksCount • обложек: $coversCount • слов: $vocabularyCount.',
              style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
            ),
            if (savedPath != null) ...[
              const SizedBox(height: 10),
              const Text('Файл сохранён по пути:', style: TextStyle(fontSize: 12, color: Colors.grey)),
              const SizedBox(height: 4),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.05),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: SelectableText(
                  savedPath,
                  style: const TextStyle(fontSize: 11, fontFamily: 'monospace'),
                ),
              ),
            ],
          ],
        ),
        actions: [
          if (savedPath != null)
            OutlinedButton.icon(
              icon: const Icon(Icons.share_rounded, size: 17),
              label: const Text('Поделиться (.zip)'),
              onPressed: () {
                Share.shareXFiles([XFile(savedPath)], subject: 'LiReader Full Backup');
              },
            ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Готово'),
          ),
        ],
      ),
    );
  }

  static void _showExportSuccessDialog(
    BuildContext context,
    String jsonString,
    String? savedPath,
    int booksCount,
    int sessionsCount,
  ) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        title: const Row(
          children: [
            Icon(Icons.cloud_done_rounded, color: Colors.green, size: 28),
            SizedBox(width: 10),
            Expanded(child: Text('Бэкап готов!', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold))),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Сохранено $booksCount книг и $sessionsCount сессий чтения.',
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 12),
            if (savedPath != null) ...[
              const Text('Файл сохранён по пути:', style: TextStyle(fontSize: 12, color: Colors.grey)),
              const SizedBox(height: 4),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.05),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: SelectableText(
                  savedPath,
                  style: const TextStyle(fontSize: 11, fontFamily: 'monospace'),
                ),
              ),
              const SizedBox(height: 12),
            ],
            const Text(
              'Вы также можете скопировать JSON-строку в буфер обмена и сохранить её в «Избранное» в Telegram.',
              style: TextStyle(fontSize: 12, color: Colors.grey),
            ),
          ],
        ),
        actions: [
          OutlinedButton.icon(
            icon: const Icon(Icons.copy_rounded, size: 18),
            label: const Text('Копировать JSON'),
            onPressed: () {
              Clipboard.setData(ClipboardData(text: jsonString));
              ScaffoldMessenger.of(ctx).showSnackBar(
                const SnackBar(
                  content: Text('JSON-копия скопирована в буфер обмена!'),
                  backgroundColor: Colors.green,
                ),
              );
            },
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Готово'),
          ),
        ],
      ),
    );
  }
}
