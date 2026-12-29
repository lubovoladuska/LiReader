import 'package:flutter_test/flutter_test.dart';
import 'package:lireader/models/book_item.dart';
import 'package:lireader/models/vocabulary_item.dart';
import 'package:lireader/providers/reader_provider.dart';
import 'package:lireader/services/database_helper.dart';
import 'package:lireader/services/notes_export_service.dart';
import 'package:lireader/services/tts_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Stage 4 — SQLite v8 Bookmarks CRUD & Cascade Delete', () {
    test('Inserts, fetches, deletes bookmarks and cascades when book is removed', () async {
      final db = await DatabaseHelper.openTestDatabase();
      DatabaseHelper.setTestDatabase(db);
      addTearDown(() async {
        DatabaseHelper.setTestDatabase(null);
        await db.close();
      });

      final book = BookItem(
        id: 'bm-book-1',
        title: 'Мастер и Маргарита',
        author: 'Михаил Булгаков',
        filePath: '/tmp/master.fb2',
        format: BookFormat.fb2,
        totalChaptersOrPages: 32,
        currentChapterOrPage: 4,
        scrollProgress: 0.35,
        addedAt: DateTime.now(),
        lastReadAt: DateTime.now(),
      );
      await DatabaseHelper.instance.insertBook(book);

      final bm = BookBookmark(
        id: 'bm-1',
        bookId: book.id,
        chapterIndex: 4,
        scrollProgress: 0.35,
        chapterTitle: 'Глава 5. Было дело в Грибоедове',
        excerpt: 'Старинный двухэтажный дом кремового цвета помещался на бульварном кольце…',
        createdAt: DateTime.now(),
      );
      await DatabaseHelper.instance.insertBookmark(bm);

      final fetched = await DatabaseHelper.instance.getBookmarksForBook(book.id);
      expect(fetched.length, 1);
      expect(fetched.first.chapterIndex, 4);
      expect(fetched.first.scrollProgress, closeTo(0.35, 0.001));
      expect(fetched.first.chapterTitle, 'Глава 5. Было дело в Грибоедове');

      await DatabaseHelper.instance.deleteBook(book.id);
      expect(await DatabaseHelper.instance.getBookmarksForBook(book.id), isEmpty);
    });
  });

  group('Stage 4 — Bookmark Toggle & Jump-Back Navigation Stack', () {
    test('toggleCurrentBookmark and push/pop/deduplicate/dismiss jump-back stack work cleanly', () async {
      final book = BookItem(
        id: 'jb-book-1',
        title: 'Тестовая книга',
        author: 'Автор',
        filePath: '/tmp/jb.txt',
        format: BookFormat.txt,
        totalChaptersOrPages: 5,
        currentChapterOrPage: 1,
        scrollProgress: 0.40,
        addedAt: DateTime.now(),
        lastReadAt: DateTime.now(),
      );

      final provider = ReaderProvider(book: book, skipAsyncInitForTest: true);
      addTearDown(provider.dispose);

      // Bookmark toggle on & off
      expect(provider.activeBookmarkAtCurrentSpot, isNull);
      final added = await provider.toggleCurrentBookmark();
      expect(added, isTrue);
      expect(provider.bookmarks.length, 1);
      expect(provider.activeBookmarkAtCurrentSpot, isNotNull);

      final removed = await provider.toggleCurrentBookmark();
      expect(removed, isFalse);
      expect(provider.bookmarks, isEmpty);

      // Jump-back stack push & deduplication
      expect(provider.canJumpBack, isFalse);
      provider.pushReturnPosition();
      expect(provider.canJumpBack, isTrue);
      expect(provider.lastReturnPosition!.chapterIndex, 1);
      expect(provider.lastReturnPosition!.label, 'Гл. 2 (40%)');

      // Duplicate push at same spot is ignored
      provider.pushReturnPosition();
      final popped = provider.popAndJumpBack();
      expect(popped, isNotNull);
      expect(popped!.chapterIndex, 1);
      expect(provider.positionRestoreNotifier.value?.$1, 1);
      expect(provider.canJumpBack, isFalse);

      // Dismiss clears stack
      provider.pushReturnPosition();
      expect(provider.canJumpBack, isTrue);
      provider.dismissJumpBack();
      expect(provider.canJumpBack, isFalse);
    });
  });

  group('Stage 4 — Notes & Vocabulary Export Formatting', () {
    test('formatAsMarkdown and formatAsPlainText include bookmarks, highlights, and vocabulary', () {
      final book = BookItem(
        id: 'exp-1',
        title: 'Дюна',
        author: 'Фрэнк Герберт',
        filePath: '/tmp/dune.epub',
        format: BookFormat.epub,
        totalChaptersOrPages: 20,
        addedAt: DateTime(2026, 12, 1),
        lastReadAt: DateTime(2026, 12, 29),
      );
      final bookmarks = [
        BookBookmark(
          id: 'b1',
          bookId: book.id,
          chapterIndex: 2,
          scrollProgress: 0.5,
          chapterTitle: 'Глава 3',
          excerpt: 'Страх — убийца разума.',
          createdAt: DateTime(2026, 12, 20),
        ),
      ];
      final highlights = [
        BookHighlight(
          id: 'h1',
          bookId: book.id,
          chapterIndex: 2,
          selectedText: 'Я не должен бояться.',
          colorValue: 0xFFFFEE8C,
          note: 'Главная мантра книги',
          createdAt: DateTime(2026, 12, 21),
        ),
      ];
      final vocabulary = [
        VocabularyItem(
          id: 'v1',
          word: 'Bene Gesserit',
          translation: 'Орден Бене Гессерит',
          definition: 'Древний женский орден',
          sourceLang: 'en',
          targetLang: 'ru',
          addedAt: DateTime(2026, 12, 22),
        ),
      ];

      final md = NotesExportService.formatAsMarkdown(
        book: book,
        highlights: highlights,
        bookmarks: bookmarks,
        vocabulary: vocabulary,
        exportedAt: DateTime(2026, 12, 30),
      );
      expect(md, contains('# Дюна'));
      expect(md, contains('**Автор:** Фрэнк Герберт'));
      expect(md, contains('30.12.2026'));
      expect(md, contains('## 🔖 Закладки (1)'));
      expect(md, contains('Глава 3'));
      expect(md, contains('## ✍️ Цитаты и заметки (1)'));
      expect(md, contains('> Я не должен бояться.'));
      expect(md, contains('**Заметка:** Главная мантра книги'));
      expect(md, contains('## 📖 Словарь книги (1)'));
      expect(md, contains('**Bene Gesserit** — Орден Бене Гессерит'));

      final txt = NotesExportService.formatAsPlainText(
        book: book,
        highlights: highlights,
        bookmarks: bookmarks,
        vocabulary: vocabulary,
        exportedAt: DateTime(2026, 12, 30),
      );
      expect(txt, contains('ДЮНА'));
      expect(txt, contains('ЗАКЛАДКИ (1)'));
      expect(txt, contains('ЦИТАТЫ И ЗАМЕТКИ (1)'));
      expect(txt, contains('СЛОВАРЬ КНИГИ (1)'));
      expect(txt, contains('«Я не должен бояться.»'));
    });
  });

  group('Stage 4 — TTS 2.0 Voice Option, Clamping & Action Dispatch', () {
    test('TtsVoiceOption formats clean displayLabel and equality works', () {
      const v1 = TtsVoiceOption(name: 'ru-ru-x-ruf-local', locale: 'ru-RU');
      const v2 = TtsVoiceOption(name: 'ru-ru-x-ruf-local', locale: 'ru-RU');
      const v3 = TtsVoiceOption(name: 'en-us-x-sfg-network', locale: 'en-US');

      expect(v1, equals(v2));
      expect(v1.displayLabel, contains('RU •'));
      expect(v1.displayLabel, isNot(contains('-local')));
      expect(v3.displayLabel, contains('EN •'));
      expect(v3.displayLabel, isNot(contains('-network')));
    });

    test('Rate/pitch clamping and handleNotificationAction stop work cleanly', () async {
      final tts = TtsService.instance;
      await tts.setSpeechRate(5.0);
      expect(tts.currentRate, 2.5);
      await tts.setSpeechRate(0.1);
      expect(tts.currentRate, 0.5);

      await tts.setPitch(3.0);
      expect(tts.currentPitch, 1.5);
      await tts.setPitch(0.2);
      expect(tts.currentPitch, 0.75);

      await tts.handleNotificationAction('tts_stop');
      expect(tts.isStopped, isTrue);
      await tts.setSpeechRate(1.0);
      await tts.setPitch(1.0);
    });
  });
}
