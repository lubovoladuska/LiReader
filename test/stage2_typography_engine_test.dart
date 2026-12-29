import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:lireader/models/book_item.dart';
import 'package:lireader/models/reader_theme_settings.dart';
import 'package:lireader/providers/reader_provider.dart';
import 'package:lireader/services/custom_font_service.dart';
import 'package:lireader/services/hyphenation_service.dart';
import 'package:lireader/widgets/reader/chapter_content_view.dart';

void main() {
  group('Stage 2 — Russian & English Hyphenation Engine', () {
    test('Does not split single-vowel Russian words or short words', () {
      expect(HyphenationService.hyphenateText('взгляд'), 'взгляд');
      expect(HyphenationService.hyphenateText('страх'), 'страх');
      expect(HyphenationService.hyphenateText('дом'), 'дом');
    });

    test('Splits Russian multi-syllable words cleanly and keeps ь/ъ/й attached', () {
      expect(HyphenationService.hyphenateText('молоко'), 'мо\u00ADло\u00ADко');
      expect(HyphenationService.hyphenateText('пальто'), 'паль\u00ADто');
      expect(HyphenationService.hyphenateText('подъезд'), 'подъ\u00ADезд');
      expect(HyphenationService.hyphenateText('тайна'), 'тай\u00ADна');
      expect(HyphenationService.hyphenateText('письмо'), 'пись\u00ADмо');

      const sentence = 'Удивительное путешествие в воображаемые книжные миры.';
      final hyphenated = HyphenationService.hyphenateText(sentence);
      expect(hyphenated.contains(HyphenationService.softHyphen), isTrue);
      expect(HyphenationService.stripSoftHyphens(hyphenated), sentence);
    });

    test('Splits English words between consonants while preserving digraphs', () {
      final res = HyphenationService.hyphenateText('adventure');
      expect(res, 'ad\u00ADven\u00ADture');
      expect(HyphenationService.stripSoftHyphens(res), 'adventure');
    });
  });

  group('Stage 2 — ReaderThemeSettings Migration & Fonts', () {
    test('Vertical scroll is default and legacy font names migrate cleanly', () {
      const defaults = ReaderThemeSettings();
      expect(defaults.layoutMode, ReaderLayoutMode.scroll);
      expect(defaults.fontFamily, ReaderFontFamily.literata);
      expect(defaults.effectiveFontFamily, 'Literata');
      expect(defaults.enableHyphenation, isTrue);
      expect(defaults.firstLineIndent, 20.0);

      final migratedSerif = ReaderThemeSettings.fromMap({'fontFamily': 'serif'});
      expect(migratedSerif.fontFamily, ReaderFontFamily.literata);

      final migratedSans = ReaderThemeSettings.fromMap({'fontFamily': 'sansSerif'});
      expect(migratedSans.fontFamily, ReaderFontFamily.inter);

      final migratedMono = ReaderThemeSettings.fromMap({'fontFamily': 'monospace'});
      expect(migratedMono.fontFamily, ReaderFontFamily.jetBrainsMono);
    });

    test('Round-trip serialization preserves layoutMode, customFontFamily, and typography', () {
      const custom = ReaderThemeSettings(
        fontFamily: ReaderFontFamily.ptSerif,
        customFontFamily: 'UserFont_Bookerly',
        layoutMode: ReaderLayoutMode.paged,
        fontSize: 21.0,
        lineHeight: 1.75,
        paragraphSpacing: 18.0,
        firstLineIndent: 28.0,
        enableHyphenation: false,
      );

      expect(custom.effectiveFontFamily, 'UserFont_Bookerly');
      final restored = ReaderThemeSettings.fromMap(custom.toMap());
      expect(restored.layoutMode, ReaderLayoutMode.paged);
      expect(restored.effectiveFontFamily, 'UserFont_Bookerly');
      expect(restored.paragraphSpacing, 18.0);
      expect(restored.firstLineIndent, 28.0);
      expect(restored.enableHyphenation, isFalse);

      final cleared = restored.copyWith(clearCustomFont: true);
      expect(cleared.hasCustomFont, isFalse);
      expect(cleared.effectiveFontFamily, 'PT Serif');
    });

    test('CustomFontService validates TTF and OTF magic bytes', () {
      final validTtf = Uint8List.fromList([0x00, 0x01, 0x00, 0x00, 0, 0, 0, 0, 0, 0, 0, 0]);
      final validOtf = Uint8List.fromList([0x4F, 0x54, 0x54, 0x4F, 0, 0, 0, 0, 0, 0, 0, 0]);
      final invalidPng = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0, 0, 0, 0, 0, 0, 0, 0]);

      expect(CustomFontService.isValidFontBytes(validTtf), isTrue);
      expect(CustomFontService.isValidFontBytes(validOtf), isTrue);
      expect(CustomFontService.isValidFontBytes(invalidPng), isFalse);
    });
  });

  group('Stage 2 — Virtualized Scroll & Paged Mode Widget Rendering', () {
    testWidgets('ChapterContentView renders virtualized scroll by default and switches to paged mode', (tester) async {
      final book = BookItem(
        id: 'stage2-book',
        title: 'Тест вёрстки',
        author: 'Автор',
        filePath: '/nonexistent/test.txt',
        format: BookFormat.txt,
        totalChaptersOrPages: 1,
        currentChapterOrPage: 0,
        scrollProgress: 0.0,
        addedAt: DateTime.now(),
        lastReadAt: DateTime.now(),
      );

      final provider = ReaderProvider(book: book, skipAsyncInitForTest: true);
      addTearDown(provider.dispose);

      final sampleChapter = List.generate(
        18,
        (i) => 'Абзац номер ${i + 1}. Длинный художественный текст для проверки быстрой виртуализированной вёрстки и постраничного разбиения книги.',
      ).join('\n\n');

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChangeNotifierProvider<ReaderProvider>.value(
              value: provider,
              child: ChapterContentView(
                chapterIndex: 0,
                title: 'Глава 1',
                content: sampleChapter,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // Default mode is vertical ListView scroll
      expect(provider.themeSettings.layoutMode, ReaderLayoutMode.scroll);
      expect(find.byType(ListView), findsOneWidget);

      // Switch to Paged Mode
      provider.setLayoutMode(ReaderLayoutMode.paged);
      await tester.pump();
      await tester.pump();

      expect(provider.themeSettings.layoutMode, ReaderLayoutMode.paged);
      expect(find.byType(PageView), findsOneWidget);
      expect(provider.pagedInfoNotifier.value, isNotNull);
      expect(provider.pagedInfoNotifier.value!.$1, 1);
      expect(provider.pagedInfoNotifier.value!.$2, greaterThanOrEqualTo(1));
    });
  });
}
