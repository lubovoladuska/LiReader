import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:lireader/services/backup_service.dart';
import 'package:lireader/services/database_helper.dart';
import 'package:lireader/services/webdav_sync_service.dart';

void main() {
  group('Stage 5 — Full ZIP Backup Round-Trip', () {
    test('Encodes and decodes backup.json plus cover files accurately', () {
      final payload = {
        'version': 3,
        'appName': 'LiReader',
        'books': [
          {
            'id': 'b1',
            'title': 'Солярис',
            'author': 'Станислав Лем',
            'coverFileName': 'b1_cover.jpg',
          },
        ],
        'vocabulary': [
          {'id': 'v1', 'word': 'ocean', 'translation': 'океан'},
        ],
        'bookmarks': [
          {'id': 'bm1', 'bookId': 'b1', 'chapterIndex': 3, 'scrollProgress': 0.5},
        ],
      };
      final fakeCoverBytes = <int>[0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46];

      final zipBytes = BackupService.encodeZipBackupBytes(
        payload: payload,
        coverFiles: {'b1_cover.jpg': fakeCoverBytes},
      );
      expect(zipBytes, isNotEmpty);

      final decoded = BackupService.decodeZipBackupBytes(zipBytes);
      expect(decoded.payload['version'], 3);
      expect((decoded.payload['books'] as List).length, 1);
      expect((decoded.payload['vocabulary'] as List).length, 1);
      expect((decoded.payload['bookmarks'] as List).length, 1);
      expect(decoded.coverFiles['b1_cover.jpg'], fakeCoverBytes);
    });
  });

  group('Stage 5 — WebDAV Config & Merge Conflict Resolution', () {
    test('WebDavConfig builds valid Basic Auth header, URLs, and round-trips JSON', () {
      const cfg = WebDavConfig(
        url: 'https://webdav.yandex.ru/',
        username: 'reader@yandex.ru',
        password: 'app_password_123',
        remoteFolder: '/LiReader/',
        syncBookFiles: true,
      );

      expect(cfg.isValid, isTrue);
      final expectedToken = base64Encode(utf8.encode('reader@yandex.ru:app_password_123'));
      expect(cfg.basicAuthHeader, 'Basic $expectedToken');
      expect(cfg.buildRemoteUrl('sync_state.json'), 'https://webdav.yandex.ru/LiReader/sync_state.json');

      final restored = WebDavConfig.fromMap(cfg.toMap());
      expect(restored.url, cfg.url);
      expect(restored.username, cfg.username);
      expect(restored.password, cfg.password);
      expect(restored.syncBookFiles, isTrue);
    });

    test('mergeSyncStates keeps newer progress, preserves local filePath, and unions notes/stats', () {
      final local = {
        'books': [
          {
            'id': 'book-1',
            'title': 'Дюна',
            'author': 'Фрэнк Герберт',
            'format': 'epub',
            'filePath': '/local/android/dune.epub',
            'coverPath': '/local/android/dune.jpg',
            'currentChapterOrPage': 3,
            'scrollProgress': 0.2,
            'lastReadAt': '2026-12-28T10:00:00.000Z',
            'isFavorite': 1,
          },
        ],
        'shelves': [
          {'id': 's1', 'name': 'Фантастика', 'createdAt': '2026-12-01T00:00:00.000Z'},
        ],
        'highlights': [
          {'id': 'h1', 'bookId': 'book-1', 'selectedText': 'Local quote', 'createdAt': '2026-12-20T00:00:00.000Z'},
        ],
        'bookmarks': [
          {'id': 'bm1', 'bookId': 'book-1', 'chapterIndex': 2, 'scrollProgress': 0.3, 'createdAt': '2026-12-21T00:00:00.000Z'},
        ],
        'vocabulary': [
          {'id': 'v1', 'word': 'Arrakis', 'translation': 'Арракис', 'addedAt': '2026-12-20T00:00:00.000Z'},
        ],
        'completed_chapters': [
          {'bookId': 'book-1', 'chapterIndex': 0, 'wordsCount': 1200, 'completedAt': 100},
        ],
        'reading_sessions': [
          {'bookId': 'book-1', 'timestamp': 1000, 'durationSeconds': 300},
        ],
      };

      final remote = {
        'books': [
          {
            'id': 'book-1',
            'title': 'Дюна',
            'author': 'Фрэнк Герберт',
            'format': 'epub',
            'filePath': 'C:/Windows/dune.epub',
            'coverPath': 'C:/Windows/dune.jpg',
            'currentChapterOrPage': 9,
            'scrollProgress': 0.75,
            'lastReadAt': '2026-12-30T03:00:00.000Z', // newer!
            'isFavorite': 0,
          },
        ],
        'shelves': [
          {'id': 's1', 'name': 'Фантастика', 'createdAt': '2026-12-01T00:00:00.000Z'},
          {'id': 's2', 'name': 'Классика', 'createdAt': '2026-12-10T00:00:00.000Z'},
        ],
        'highlights': [
          {'id': 'h2', 'bookId': 'book-1', 'selectedText': 'Desktop quote', 'createdAt': '2026-12-29T00:00:00.000Z'},
        ],
        'bookmarks': [
          {'id': 'bm2', 'bookId': 'book-1', 'chapterIndex': 9, 'scrollProgress': 0.75, 'createdAt': '2026-12-30T00:00:00.000Z'},
        ],
        'vocabulary': [
          {'id': 'v2', 'word': 'Kwisatz', 'translation': 'Квисац', 'addedAt': '2026-12-29T00:00:00.000Z'},
        ],
        'completed_chapters': [
          {'bookId': 'book-1', 'chapterIndex': 0, 'wordsCount': 1200, 'completedAt': 100}, // duplicate
          {'bookId': 'book-1', 'chapterIndex': 1, 'wordsCount': 1500, 'completedAt': 200},
        ],
        'reading_sessions': [
          {'bookId': 'book-1', 'timestamp': 1000, 'durationSeconds': 300}, // duplicate
          {'bookId': 'book-1', 'timestamp': 2000, 'durationSeconds': 600},
        ],
      };

      final merged = WebDavSyncService.mergeSyncStates(local, remote);
      final books = (merged['books'] as List).cast<Map<String, dynamic>>();
      expect(books.length, 1);
      expect(books.first['currentChapterOrPage'], 9);
      expect(books.first['scrollProgress'], closeTo(0.75, 0.001));
      expect(books.first['isFavorite'], 1); // OR-merged
      expect(books.first['filePath'], '/local/android/dune.epub'); // local preserved!
      expect(books.first['coverPath'], '/local/android/dune.jpg'); // local preserved!

      expect((merged['shelves'] as List).length, 2);
      expect((merged['highlights'] as List).length, 2);
      expect((merged['bookmarks'] as List).length, 2);
      expect((merged['vocabulary'] as List).length, 2);
      expect((merged['completed_chapters'] as List).length, 2);
      expect((merged['reading_sessions'] as List).length, 2);
    });
  });

  group('Stage 5 — Daily Reading Goal DB Aggregation', () {
    test('getTodayReadingSeconds sums only today reading sessions', () async {
      final db = await DatabaseHelper.openTestDatabase();
      DatabaseHelper.setTestDatabase(db);
      addTearDown(() async {
        DatabaseHelper.setTestDatabase(null);
        await db.close();
      });

      expect(await DatabaseHelper.instance.getTodayReadingSeconds(), 0);

      await DatabaseHelper.instance.recordReadingSession(
        bookId: 'goal-book',
        bookTitle: 'Тест',
        durationSeconds: 420,
        wordsRead: 900,
        pagesRead: 2,
      );
      await DatabaseHelper.instance.recordReadingSession(
        bookId: 'goal-book',
        bookTitle: 'Тест',
        durationSeconds: 180,
        wordsRead: 400,
        pagesRead: 1,
      );

      expect(await DatabaseHelper.instance.getTodayReadingSeconds(), 600);
    });
  });
}
