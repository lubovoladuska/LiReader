import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:lireader/models/book_item.dart';
import 'package:lireader/models/reader_theme_settings.dart';
import 'package:lireader/providers/reader_provider.dart';
import 'package:lireader/services/reader_hardware_service.dart';
import 'package:lireader/widgets/reader/chapter_content_view.dart';

void main() {
  group('Stage 3 — Eye Comfort, Brightness & PDF Settings', () {
    test('Default settings enable wakelock, volume paging, and left-edge brightness gesture', () {
      const defaults = ReaderThemeSettings();
      expect(defaults.keepScreenOn, isTrue);
      expect(defaults.volumeKeyPaging, isTrue);
      expect(defaults.leftEdgeBrightnessGesture, isTrue);
      expect(defaults.hasCustomBrightness, isFalse);
      expect(defaults.warmLightIntensity, 0.0);
      expect(defaults.pdfColorMode, PdfColorMode.normal);
    });

    test('Round-trip serialization preserves Stage 3 eye comfort and PDF color mode', () {
      const custom = ReaderThemeSettings(
        keepScreenOn: false,
        volumeKeyPaging: false,
        leftEdgeBrightnessGesture: true,
        readerBrightness: 0.42,
        warmLightIntensity: 0.35,
        pdfColorMode: PdfColorMode.night,
      );

      expect(custom.hasCustomBrightness, isTrue);
      final restored = ReaderThemeSettings.fromMap(custom.toMap());
      expect(restored.keepScreenOn, isFalse);
      expect(restored.volumeKeyPaging, isFalse);
      expect(restored.leftEdgeBrightnessGesture, isTrue);
      expect(restored.readerBrightness, 0.42);
      expect(restored.warmLightIntensity, 0.35);
      expect(restored.pdfColorMode, PdfColorMode.night);
    });

    test('Software dim overlay curve adapts cleanly for Android vs Desktop', () {
      // System brightness (-1.0) adds 0 overlay everywhere
      expect(ReaderHardwareService.computeSoftwareDimOverlay(-1.0, isAndroid: true), 0.0);
      expect(ReaderHardwareService.computeSoftwareDimOverlay(-1.0, isAndroid: false), 0.0);

      // Android uses hardware window backlight above 18% and adds extra OLED dim below 18%
      expect(ReaderHardwareService.computeSoftwareDimOverlay(0.50, isAndroid: true), 0.0);
      expect(ReaderHardwareService.computeSoftwareDimOverlay(0.06, isAndroid: true), greaterThan(0.20));

      // Desktop uses smooth software dimming across the full 0.05..1.0 range
      expect(ReaderHardwareService.computeSoftwareDimOverlay(1.0, isAndroid: false), 0.0);
      expect(ReaderHardwareService.computeSoftwareDimOverlay(0.50, isAndroid: false), closeTo(0.40, 0.02));
    });
  });

  group('Stage 3 — Hardware Key Step Navigation & PDF Progress', () {
    test('ReaderProvider tracks PDF page progress and stepForward/stepBackward events', () {
      final pdfBook = BookItem(
        id: 'pdf-1',
        title: 'Техническая книга',
        author: 'Автор',
        filePath: '/tmp/sample.pdf',
        format: BookFormat.pdf,
        totalChaptersOrPages: 1,
        currentChapterOrPage: 0,
        scrollProgress: 0.0,
        addedAt: DateTime.now(),
        lastReadAt: DateTime.now(),
      );

      final provider = ReaderProvider(book: pdfBook, skipAsyncInitForTest: true);
      addTearDown(provider.dispose);

      provider.updatePdfProgress(24, 100);
      expect(provider.currentChapterIndex, 24);
      expect(provider.pdfTotalPages, 100);
      expect(provider.pagedInfoNotifier.value, (25, 100));
      expect(provider.scrollProgressNotifier.value, closeTo(24 / 99, 0.001));

      provider.stepForward();
      expect(provider.stepNavigationNotifier.value?.$1, 1);

      provider.stepBackward();
      expect(provider.stepNavigationNotifier.value?.$1, -1);
    });

    testWidgets('ChapterContentView scrolls down and up on stepForward / stepBackward (Volume & Space keys)', (tester) async {
      final book = BookItem(
        id: 'step-scroll-book',
        title: 'Книга',
        author: 'Автор',
        filePath: '/tmp/book.txt',
        format: BookFormat.txt,
        totalChaptersOrPages: 1,
        currentChapterOrPage: 0,
        scrollProgress: 0.0,
        addedAt: DateTime.now(),
        lastReadAt: DateTime.now(),
      );

      final provider = ReaderProvider(book: book, skipAsyncInitForTest: true);
      addTearDown(provider.dispose);

      final longChapter = List.generate(
        40,
        (i) => 'Абзац ${i + 1}. Достаточно длинный текст для создания многоэкранной прокрутки при нажатии клавиш громкости или пробела на компьютере.',
      ).join('\n\n');

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChangeNotifierProvider<ReaderProvider>.value(
              value: provider,
              child: ChapterContentView(
                chapterIndex: 0,
                title: 'Глава 1',
                content: longChapter,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final scrollableFinder = find.byType(Scrollable);
      final scrollableState = tester.state<ScrollableState>(scrollableFinder);
      expect(scrollableState.position.pixels, 0.0);

      provider.stepForward();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 260));
      final afterForward = scrollableState.position.pixels;
      expect(afterForward, greaterThan(100.0));

      provider.stepBackward();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 260));
      expect(scrollableState.position.pixels, lessThan(afterForward));
    });
  });
}
