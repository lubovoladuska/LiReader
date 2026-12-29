import 'dart:convert';
import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lireader/models/book_item.dart';
import 'package:lireader/models/vocabulary_item.dart';
import 'package:lireader/services/book_parser_service.dart';
import 'package:lireader/services/database_helper.dart';

List<int> _encodeCp1251ForTest(String text) {
  final bytes = <int>[];
  for (final code in text.runes) {
    if (code < 0x80) {
      bytes.add(code);
    } else if (code >= 0x0410 && code <= 0x044F) {
      bytes.add(0xC0 + (code - 0x0410));
    } else if (code == 0x0401) {
      bytes.add(0xA8);
    } else if (code == 0x0451) {
      bytes.add(0xB8);
    } else {
      bytes.add(0x3F);
    }
  }
  return bytes;
}

void main() {
  group('Stage 1 — FB2 Multi-Volume & Omnibus Parsing', () {
    test('Nested <section> volumes (Том -> Глава) do not merge or duplicate paragraphs', () {
      const fb2Omnibus = '''<?xml version="1.0" encoding="utf-8"?>
<FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0">
  <description>
    <title-info>
      <book-title>Полное собрание томов</book-title>
      <author><first-name>Иван</first-name><last-name>Авторов</last-name></author>
    </title-info>
  </description>
  <body>
    <section>
      <title><p>Том 1. Начало</p></title>
      <section>
        <title><p>Глава 1</p></title>
        <p>Первый абзац первой главы первого тома.</p>
      </section>
      <section>
        <title><p>Глава 2</p></title>
        <p>Текст второй главы первого тома.</p>
      </section>
    </section>
    <section>
      <title><p>Том 2. Продолжение</p></title>
      <section>
        <title><p>Глава 1</p></title>
        <p>Открытие второго тома.</p>
      </section>
    </section>
  </body>
</FictionBook>''';

      final parsed = BookParserService.parseFb2ContentForTest(fb2Omnibus, 'Сборник');
      expect(parsed.chapters.length, 3);
      expect(parsed.chapters[0].title, 'Том 1. Начало • Глава 1');
      expect(parsed.chapters[0].content, 'Первый абзац первой главы первого тома.');
      expect(parsed.chapters[1].title, 'Том 1. Начало • Глава 2');
      expect(parsed.chapters[1].content, 'Текст второй главы первого тома.');
      expect(parsed.chapters[2].title, 'Том 2. Продолжение • Глава 1');
      expect(parsed.chapters[2].content, 'Открытие второго тома.');
    });

    test('Multiple <body> volumes and inline <a type="note">1</a> links are preserved', () {
      const multiBodyFb2 = '''<?xml version="1.0" encoding="utf-8"?>
<FictionBook xmlns="http://www.gribuser.ru/xml/fictionbook/2.0" xmlns:l="http://www.w3.org/1999/xlink">
  <description>
    <title-info>
      <book-title>Двухтомник</book-title>
    </title-info>
  </description>
  <body>
    <title><p>Книга первая</p></title>
    <section>
      <title><p>Глава 1</p></title>
      <p>Текст со сноской<a l:href="#n_1" type="note">1</a> внутри строки.</p>
    </section>
  </body>
  <body>
    <title><p>Книга вторая</p></title>
    <section>
      <title><p>Глава 1</p></title>
      <p>Текст второго тома в отдельном body.</p>
    </section>
  </body>
  <body name="notes">
    <section id="n_1">
      <title><p>1</p></title>
      <p>Текст примечания из второго блока.</p>
    </section>
  </body>
</FictionBook>''';

      final parsed = BookParserService.parseFb2ContentForTest(multiBodyFb2, 'Двухтомник');
      expect(parsed.chapters.length, 2);
      expect(parsed.chapters[0].title, 'Книга первая • Глава 1');
      expect(parsed.chapters[0].content, contains('[1]'));
      expect(parsed.chapters[1].title, 'Книга вторая • Глава 1');
      expect(parsed.footnotes['[1]'], 'Текст примечания из второго блока.');
    });
  });

  group('Stage 1 — EPUB Footnotes & Relative Paths', () {
    test('Extracts class="footnote" notes and resolves %20 / ../ paths in NCX', () {
      final archive = Archive();

      void addStrFile(String path, String content) {
        final bytes = utf8.encode(content);
        archive.addFile(ArchiveFile(path, bytes.length, bytes));
      }

      addStrFile('META-INF/container.xml', '''<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>''');

      addStrFile('OEBPS/content.opf', '''<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Тестовый EPUB</dc:title>
    <dc:creator>Тест Автор</dc:creator>
  </metadata>
  <manifest>
    <item id="ncx" href="toc/toc.ncx" media-type="application/x-dtbncx+xml"/>
    <item id="ch1" href="Text/Chapter%201.xhtml" media-type="application/xhtml+xml"/>
    <item id="notes" href="Text/footnotes.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine toc="ncx">
    <itemref idref="ch1"/>
  </spine>
</package>''');

      addStrFile('OEBPS/toc/toc.ncx', '''<?xml version="1.0" encoding="utf-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
  <navMap>
    <navPoint id="nav1" playOrder="1">
      <navLabel><text>Первая глава из NCX</text></navLabel>
      <content src="../Text/Chapter%201.xhtml#top"/>
    </navPoint>
  </navMap>
</ncx>''');

      addStrFile('OEBPS/Text/Chapter 1.xhtml', '''<?xml version="1.0" encoding="utf-8"?>
<html><body>
  <p>Абзац текста со ссылкой на сноску <a href="footnotes.xhtml#fn_1">1</a>.</p>
</body></html>''');

      addStrFile('OEBPS/Text/footnotes.xhtml', '''<?xml version="1.0" encoding="utf-8"?>
<html><body>
  <div id="fn_1" class="footnote"><p>Сноска из div class=footnote работает!</p></div>
</body></html>''');

      final zipBytes = ZipEncoder().encode(archive)!;
      final parsed = BookParserService.parseEpubBytesForTest(zipBytes, 'fallback');

      expect(parsed.title, 'Тестовый EPUB');
      expect(parsed.chapters.length, 1);
      expect(parsed.chapters.first.title, 'Первая глава из NCX');
      expect(parsed.chapters.first.content, contains('[1]'));
      expect(parsed.footnotes['fn_1'], 'Сноска из div class=footnote работает!');
      expect(parsed.footnotes['[1]'], 'Сноска из div class=footnote работает!');
    });
  });

  group('Stage 1 — CP1251 TXT & Oversized Chunk Splitting', () {
    test('Decodes CP1251 Russian TXT and splits chapters cleanly', () {
      const text = 'Том 1\nПривет из кодировки Windows 1251!\n\nГлава 2\nПродолжение книги на русском языке.';
      final cp1251Bytes = _encodeCp1251ForTest(text);

      final parsed = BookParserService.parseTxtBytesForTest(cp1251Bytes, 'Русская книга');
      expect(parsed.chapters.length, 2);
      expect(parsed.chapters[0].title, 'Том 1');
      expect(parsed.chapters[0].content, contains('Привет из кодировки'));
      expect(parsed.chapters[1].title, 'Глава 2');
      expect(parsed.chapters[1].content, contains('Продолжение книги'));
    });

    test('Splits monolithic >45k chars TXT without headings into readable parts', () {
      final bigParagraph = 'Это длинный абзац книги для проверки автоматической нарезки. ' * 25;
      final hugeText = List.filled(45, bigParagraph).join('\n\n');
      expect(hugeText.length, greaterThan(45000));

      final parsed = BookParserService.parseTxtBytesForTest(utf8.encode(hugeText), 'Омнибус');
      expect(parsed.chapters.length, greaterThan(1));
      expect(parsed.chapters.first.title, contains('(ч. 1)'));
    });
  });

  group('Stage 1 — SQLite Database v7 Integrity & Cleanup', () {
    test('Foreign keys, case-insensitive vocabulary, and safe book deletion preserving history', () async {
      final db = await DatabaseHelper.openTestDatabase();
      DatabaseHelper.setTestDatabase(db);
      addTearDown(() async {
        DatabaseHelper.setTestDatabase(null);
        await db.close();
      });

      final fkRes = await db.rawQuery('PRAGMA foreign_keys');
      expect(fkRes.first.values.first, 1);

      final book = BookItem(
        id: 'book-1',
        title: 'Тестовая книга',
        author: 'Автор',
        filePath: '/tmp/test.fb2',
        format: BookFormat.fb2,
        totalChaptersOrPages: 10,
        currentChapterOrPage: 2,
        scrollProgress: 0.45,
        addedAt: DateTime.now(),
        lastReadAt: DateTime.now(),
      );

      await DatabaseHelper.instance.insertBook(book);
      await DatabaseHelper.instance.insertHighlight(BookHighlight(
        id: 'hl-1',
        bookId: book.id,
        chapterIndex: 0,
        selectedText: 'Цитата',
        colorValue: 0xFFFFEB3B,
        createdAt: DateTime.now(),
      ));
      await DatabaseHelper.instance.markChapterCompleted(
        bookId: book.id,
        chapterIndex: 0,
        wordsCount: 500,
      );
      await DatabaseHelper.instance.insertVocabularyItem(VocabularyItem(
        id: 'voc-1',
        word: 'Serendipity',
        translation: 'Счастливая случайность',
        sourceLang: 'en',
        targetLang: 'ru',
        bookId: book.id,
        bookTitle: book.title,
        addedAt: DateTime.now(),
      ));
      await DatabaseHelper.instance.recordReadingSession(
        bookId: book.id,
        bookTitle: book.title,
        durationSeconds: 120,
        wordsRead: 500,
        pagesRead: 1,
      );

      // Case-insensitive indexed lookup
      expect(await DatabaseHelper.instance.isWordSaved('serendipity', bookId: book.id), isTrue);

      // Delete book: highlights & completed_chapters cleaned, vocabulary & reading_sessions preserved!
      await DatabaseHelper.instance.deleteBook(book.id);

      expect(await DatabaseHelper.instance.getHighlightsForBook(book.id), isEmpty);
      expect(await DatabaseHelper.instance.getCompletedChapterIndices(book.id), isEmpty);

      final savedWords = await DatabaseHelper.instance.getVocabularyItems();
      expect(savedWords.length, 1);
      expect(savedWords.first.bookId, isNull);
      expect(savedWords.first.bookTitle, 'Тестовая книга');

      final stats = await DatabaseHelper.instance.getReadingStats(period: 'all');
      expect(stats.totalDurationSeconds, 120);
      expect(stats.currentStreakDays, greaterThanOrEqualTo(1));
    });
  });
}
