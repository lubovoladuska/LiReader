import 'dart:async';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import '../models/book_item.dart';
import '../models/reader_theme_settings.dart';
import '../providers/library_provider.dart';
import '../providers/reader_provider.dart';
import '../services/reader_hardware_service.dart';
import '../services/tts_service.dart';
import '../theme/app_theme.dart';
import '../widgets/reader/book_notes_sidebar.dart';
import '../widgets/reader/book_search_sheet.dart';
import '../widgets/reader/chapter_content_view.dart';
import '../widgets/reader/chapter_picker_dialog.dart';
import '../widgets/reader/pdf_reader_view.dart';
import '../widgets/reader/reader_theme_settings_sheet.dart';
import '../widgets/reader/sleep_timer_dialog.dart';
import '../widgets/reader/tts_mini_player.dart';
import '../widgets/reader/comic_viewer.dart';
import 'wallpaper_customization_screen.dart';
import '../services/ambient_sound_service.dart';
import '../widgets/reader/ambient_sound_sheet.dart';

class ReaderScreen extends StatefulWidget {
  final BookItem book;

  const ReaderScreen({super.key, required this.book});

  @override
  State<ReaderScreen> createState() => _ReaderScreenState();
}

class _ReaderScreenState extends State<ReaderScreen> with WidgetsBindingObserver {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final GlobalKey<ComicViewerState> _comicViewerKey = GlobalKey<ComicViewerState>();
  final GlobalKey<PdfReaderViewState> _pdfViewerKey = GlobalKey<PdfReaderViewState>();
  final FocusNode _keyboardFocusNode = FocusNode(debugLabel: 'ReaderKeyboardFocus');
  late PageController _pageController;
  late ReaderProvider _readerProvider;
  Timer? _clockTimer;
  Timer? _brightnessHudTimer;
  final ValueNotifier<String> _currentTimeNotifier = ValueNotifier<String>('');
  final ValueNotifier<double?> _brightnessHudNotifier = ValueNotifier<double?>(null);
  bool? _lastSystemUiMenuVisible;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _pageController = PageController(initialPage: widget.book.currentChapterOrPage);
    _readerProvider = ReaderProvider(
      book: widget.book,
      onProgressSynced: (chapterIndex, scrollProgress, {totalChaptersOrPages}) {
        if (!mounted) return;
        context.read<LibraryProvider>().syncProgressInMemory(
              widget.book.id,
              chapterIndex,
              scrollProgress,
              totalChaptersOrPages: totalChaptersOrPages,
            );
      },
    );
    _updateTime();
    _clockTimer = Timer.periodic(const Duration(seconds: 30), (_) => _updateTime());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      _readerProvider.flushPendingState();
    }
  }

  void _updateTime() {
    final now = DateTime.now();
    final hour = now.hour.toString().padLeft(2, '0');
    final minute = now.minute.toString().padLeft(2, '0');
    final newTime = '$hour:$minute';
    if (_currentTimeNotifier.value != newTime) {
      _currentTimeNotifier.value = newTime;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _clockTimer?.cancel();
    _brightnessHudTimer?.cancel();
    _currentTimeNotifier.dispose();
    _brightnessHudNotifier.dispose();
    _keyboardFocusNode.dispose();
    _readerProvider.dispose();
    AmbientSoundService.instance.stop();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    _pageController.dispose();
    super.dispose();
  }

  KeyEventResult _handleKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    // Never hijack typing inside TextFields (e.g. search bar, note dialog, go-to-page input)
    final primaryContext = FocusManager.instance.primaryFocus?.context;
    if (primaryContext != null && primaryContext.findAncestorWidgetOfExactType<EditableText>() != null) {
      return KeyEventResult.ignored;
    }

    final key = event.logicalKey;
    final isShift = HardwareKeyboard.instance.isShiftPressed;

    if (key == LogicalKeyboardKey.space) {
      if (isShift) {
        _readerProvider.stepBackward();
      } else {
        _readerProvider.stepForward();
      }
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.pageDown ||
        key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.arrowRight) {
      _readerProvider.stepForward();
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.pageUp ||
        key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowLeft) {
      _readerProvider.stepBackward();
      return KeyEventResult.handled;
    } else if (key == LogicalKeyboardKey.escape && event is KeyDownEvent) {
      if (_readerProvider.searchResults.isNotEmpty) {
        _readerProvider.clearSearch();
      } else {
        _readerProvider.toggleMenu();
      }
      return KeyEventResult.handled;
    }

    return KeyEventResult.ignored;
  }

  void _onLeftEdgeBrightnessDragUpdate(DragUpdateDetails details, ReaderProvider reader) {
    final dy = details.primaryDelta ?? 0.0;
    if (dy == 0.0) return;
    final current = reader.themeSettings.hasCustomBrightness ? reader.themeSettings.readerBrightness : 0.65;
    final updated = (current - dy / 280.0).clamp(0.05, 1.0);
    reader.setReaderBrightness(updated);
    _brightnessHudNotifier.value = updated;
    _brightnessHudTimer?.cancel();
    _brightnessHudTimer = Timer(const Duration(milliseconds: 950), () {
      if (mounted) _brightnessHudNotifier.value = null;
    });
  }

  void _updateSystemUI(bool isMenuVisible) {
    if (_lastSystemUiMenuVisible == isMenuVisible) return;
    _lastSystemUiMenuVisible = isMenuVisible;
    if (isMenuVisible) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    } else {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    }
  }

  void _onPageChanged(int index, ReaderProvider reader) {
    if (reader.currentChapterIndex != index) {
      final wasPlaying = TtsService.instance.isPlaying;
      reader.setChapter(index);
      if (wasPlaying) {
        reader.startTts(startParagraph: 0);
      }
    }
  }

  void _showThemeSettings(BuildContext context, ReaderProvider reader) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black.withValues(alpha: 0.2),
      builder: (ctx) => ReaderThemeSettingsSheet(reader: reader),
    );
  }

  void _showSearchSheet(BuildContext context, ReaderProvider reader) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => BookSearchSheet(
        reader: reader,
        onJumpToChapter: (chapterIndex) {
          if (widget.book.format != BookFormat.pdf) {
            _pageController.jumpToPage(chapterIndex);
          }
        },
      ),
    );
  }

  void _showSleepTimerDialog(BuildContext context, ReaderProvider reader) {
    showDialog(
      context: context,
      builder: (ctx) => SleepTimerDialog(
        reader: reader,
        onTimerFinished: () {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('🌙 Время сна! Прогресс чтения сохранен.'),
                behavior: SnackBarBehavior.floating,
              ),
            );
            Navigator.of(context).maybePop();
          }
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider.value(
      value: _readerProvider,
      child: Consumer<ReaderProvider>(
        builder: (context, reader, _) {
          if (reader.isLoading) {
            return Scaffold(
              backgroundColor: reader.themeSettings.activeBackground,
              body: const Center(
                child: CircularProgressIndicator(),
              ),
            );
          }

          final chapters = reader.parsedData?.chapters ?? [];
          if (reader.hasError || (widget.book.format != BookFormat.pdf && chapters.isEmpty)) {
            return Scaffold(
              appBar: AppBar(
                leading: IconButton(
                  icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20),
                  onPressed: () => Navigator.pop(context),
                ),
                title: Text(widget.book.title, overflow: TextOverflow.ellipsis),
              ),
              body: Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 28),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        padding: const EdgeInsets.all(20),
                        decoration: BoxDecoration(
                          color: Colors.orangeAccent.withValues(alpha: 0.15),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(Icons.file_open_rounded, size: 48, color: Colors.deepOrangeAccent),
                      ),
                      const SizedBox(height: 20),
                      const Text(
                        'Файл книги не найден',
                        style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 10),
                      Text(
                        'Файл «${p.basename(widget.book.filePath)}» был перемещён или находился во временной папке кэша.',
                        style: const TextStyle(fontSize: 14, color: Colors.grey, height: 1.4),
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 24),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                        ),
                        icon: const Icon(Icons.folder_open_rounded),
                        label: const Text('Указать файл книги на телефоне', style: TextStyle(fontSize: 15)),
                        onPressed: () async {
                          final result = await FilePicker.platform.pickFiles(
                            type: FileType.custom,
                            allowedExtensions: ['epub', 'fb2', 'txt', 'md', 'pdf', 'cbz', 'cbr'],
                            allowMultiple: false,
                          );
                          if (result != null && result.files.isNotEmpty && result.files.single.path != null) {
                            final newPath = result.files.single.path!;
                            if (context.mounted) {
                              final success = await context.read<LibraryProvider>().relinkBook(widget.book.id, newPath);
                              if (success && context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text('Файл книги успешно привязан!'),
                                    backgroundColor: Colors.green,
                                  ),
                                );
                                Navigator.pop(context);
                              }
                            }
                          }
                        },
                      ),
                    ],
                  ),
                ),
              ),
            );
          }

          final isComic = widget.book.format == BookFormat.cbz;
          final isPdf = widget.book.format == BookFormat.pdf;
          final totalNavUnits = isPdf ? reader.pdfTotalPages : chapters.length;
          final currentChapterTitle = isPdf
              ? 'Стр. ${reader.currentChapterIndex + 1} из ${reader.pdfTotalPages}'
              : (isComic
                  ? (chapters.isNotEmpty && reader.currentChapterIndex < chapters.length
                      ? 'Стр. ${reader.currentChapterIndex + 1} из ${chapters.length}'
                      : 'Комикс')
                  : (chapters.isNotEmpty && reader.currentChapterIndex < chapters.length
                      ? chapters[reader.currentChapterIndex].title
                      : 'Чтение'));

          _updateSystemUI(reader.isMenuVisible);
          final isDesktop = MediaQuery.of(context).size.width > 700;

          if (!isComic &&
              !isPdf &&
              _pageController.hasClients &&
              _pageController.positions.isNotEmpty &&
              _pageController.page?.round() != reader.currentChapterIndex) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (_pageController.hasClients &&
                  _pageController.positions.isNotEmpty &&
                  _pageController.page?.round() != reader.currentChapterIndex) {
                _pageController.jumpToPage(reader.currentChapterIndex);
              }
            });
          }

          final isAndroidPlatform = !kIsWeb && Platform.isAndroid;
          final softwareDimAlpha = ReaderHardwareService.computeSoftwareDimOverlay(
            reader.themeSettings.readerBrightness,
            isAndroid: isAndroidPlatform,
          );
          final warmAlpha = (reader.themeSettings.warmLightIntensity * 0.42).clamp(0.0, 0.35);

          return Focus(
            focusNode: _keyboardFocusNode,
            autofocus: true,
            onKeyEvent: _handleKeyEvent,
            child: Scaffold(
              backgroundColor: reader.themeSettings.activeBackground,
              key: _scaffoldKey,
              endDrawer: BookNotesSidebar(
                onBeforeChapterJump: () => reader.pushReturnPosition(),
                onSelectBookmark: (b) {
                  reader.jumpToBookmark(b);
                  if (isPdf) {
                    _pdfViewerKey.currentState?.jumpToPage(b.chapterIndex);
                  } else if (isComic) {
                    _comicViewerKey.currentState?.jumpToPage(b.chapterIndex);
                  } else {
                    _pageController.jumpToPage(b.chapterIndex);
                  }
                },
                onSelectChapter: (idx) {
                  if (isPdf) {
                    _pdfViewerKey.currentState?.jumpToPage(idx);
                  } else if (isComic) {
                    _comicViewerKey.currentState?.jumpToPage(idx);
                  } else {
                    _pageController.jumpToPage(idx);
                  }
                },
              ),
              body: Stack(
                children: [
                  // Base content: PDF Pro, Comic (CBZ), or Chapters PageView
                  if (isPdf)
                    Positioned.fill(
                      child: PdfReaderView(
                        key: _pdfViewerKey,
                        book: widget.book,
                        onToggleMenu: () => reader.toggleMenu(),
                      ),
                    )
                  else if (isComic)
                    Positioned.fill(
                      child: ComicViewer(
                        key: _comicViewerKey,
                        book: widget.book,
                        pages: chapters,
                        initialPage: reader.currentChapterIndex,
                        onToggleMenu: () => reader.toggleMenu(),
                        isMenuVisible: reader.isMenuVisible,
                      ),
                    )
                  else
                    Positioned.fill(
                      child: PageView.builder(
                        controller: _pageController,
                        physics: const NeverScrollableScrollPhysics(),
                        itemCount: chapters.length,
                        onPageChanged: (idx) => _onPageChanged(idx, reader),
                        itemBuilder: (ctx, idx) {
                          final chap = chapters[idx];
                          return ChapterContentView(
                            title: chap.title,
                            content: chap.content,
                            chapterIndex: idx,
                            onPreviousChapter: idx > 0
                                ? () {
                                    _pageController.previousPage(
                                      duration: const Duration(milliseconds: 300),
                                      curve: Curves.easeInOut,
                                    );
                                  }
                                : null,
                            onNextChapter: idx < chapters.length - 1
                                ? () {
                                    _pageController.nextPage(
                                      duration: const Duration(milliseconds: 300),
                                      curve: Curves.easeInOut,
                                    );
                                  }
                                : null,
                          );
                        },
                      ),
                    ),

                  // Eye-Care Warm Blue-Light Filter & Night Software Dimming Overlay
                  if (warmAlpha > 0.005 || softwareDimAlpha > 0.005)
                    Positioned.fill(
                      child: IgnorePointer(
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            if (warmAlpha > 0.005)
                              ColoredBox(
                                color: const Color(0xFFFF8A24).withValues(alpha: warmAlpha),
                              ),
                            if (softwareDimAlpha > 0.005)
                              ColoredBox(
                                color: Colors.black.withValues(alpha: softwareDimAlpha),
                              ),
                          ],
                        ),
                      ),
                    ),

                  // Left-Edge Vertical Swipe Gesture Zone for Instant Brightness Control
                  if (reader.themeSettings.leftEdgeBrightnessGesture)
                    Positioned(
                      left: 0,
                      top: 72,
                      bottom: 92,
                      width: 26,
                      child: GestureDetector(
                        behavior: HitTestBehavior.translucent,
                        onVerticalDragUpdate: (d) => _onLeftEdgeBrightnessDragUpdate(d, reader),
                      ),
                    ),

                  // Floating Brightness HUD Indicator
                  ValueListenableBuilder<double?>(
                    valueListenable: _brightnessHudNotifier,
                    builder: (context, hudBrightness, _) {
                      if (hudBrightness == null) return const SizedBox.shrink();
                      return Positioned.fill(
                        child: IgnorePointer(
                          child: Center(
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.78),
                                borderRadius: BorderRadius.circular(20),
                                boxShadow: const [
                                  BoxShadow(color: Colors.black38, blurRadius: 12, offset: Offset(0, 4)),
                                ],
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    hudBrightness > 0.5 ? Icons.wb_sunny_rounded : Icons.brightness_low_rounded,
                                    color: Colors.amberAccent,
                                    size: 20,
                                  ),
                                  const SizedBox(width: 10),
                                  Text(
                                    'Яркость: ${(hudBrightness * 100).round()}%',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),

                // Smooth Animated Top App Bar Overlay
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: AnimatedSlide(
                    duration: const Duration(milliseconds: 280),
                    curve: Curves.easeInOutCubic,
                    offset: reader.isMenuVisible ? Offset.zero : const Offset(0, -1.05),
                    child: AnimatedOpacity(
                      duration: const Duration(milliseconds: 230),
                      curve: Curves.easeInOut,
                      opacity: reader.isMenuVisible ? 1.0 : 0.0,
                      child: IgnorePointer(
                        ignoring: !reader.isMenuVisible,
                        child: Material(
                          elevation: 4,
                          color: Theme.of(context).appBarTheme.backgroundColor ??
                              Theme.of(context).colorScheme.surface,
                          child: SafeArea(
                            bottom: false,
                            child: SizedBox(
                              height: kToolbarHeight,
                              child: Row(
                                children: [
                                  IconButton(
                                    icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20),
                                    onPressed: () => Navigator.pop(context),
                                  ),
                                  Expanded(
                                    child: InkWell(
                                      onTap: () async {
                                        if (isComic) {
                                          _comicViewerKey.currentState?.showThumbnailsSheet(context);
                                        } else if (isPdf) {
                                          reader.pushReturnPosition();
                                          _pdfViewerKey.currentState?.showOutlineOrGoToPageDialog(context);
                                        } else {
                                          final selected = await showDialog<int>(
                                            context: context,
                                            builder: (ctx) => ChangeNotifierProvider.value(
                                              value: reader,
                                              child: const ChapterPickerDialog(),
                                            ),
                                          );
                                          if (selected != null && selected != reader.currentChapterIndex) {
                                            reader.pushReturnPosition();
                                            _pageController.jumpToPage(selected);
                                          }
                                        }
                                      },
                                      borderRadius: BorderRadius.circular(10),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                                        decoration: BoxDecoration(
                                          color: Theme.of(context).cardColor.withValues(alpha: 0.6),
                                          borderRadius: BorderRadius.circular(10),
                                          border: Border.all(
                                            color: AppTheme.primaryPinkDark.withValues(alpha: 0.25),
                                            width: 1,
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Flexible(
                                              child: Text(
                                                currentChapterTitle,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600),
                                              ),
                                            ),
                                            const SizedBox(width: 4),
                                            const Icon(Icons.keyboard_arrow_down_rounded, size: 20),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                  // 1-Tap Bookmark Ribbon (Text, PDF, and Comic)
                                  Builder(
                                    builder: (btnCtx) {
                                      final isBookmarked = reader.activeBookmarkAtCurrentSpot != null;
                                      return IconButton(
                                        icon: Icon(
                                          isBookmarked ? Icons.bookmark_rounded : Icons.bookmark_border_rounded,
                                          color: isBookmarked ? AppTheme.primaryPinkDark : null,
                                        ),
                                        tooltip: isBookmarked ? 'Убрать закладку' : 'Поставить закладку',
                                        onPressed: () async {
                                          final added = await reader.toggleCurrentBookmark();
                                          if (btnCtx.mounted) {
                                            ScaffoldMessenger.of(btnCtx).showSnackBar(
                                              SnackBar(
                                                content: Text(added ? 'Закладка сохранена' : 'Закладка удалена'),
                                                duration: const Duration(milliseconds: 900),
                                                behavior: SnackBarBehavior.floating,
                                              ),
                                            );
                                          }
                                        },
                                      );
                                    },
                                  ),
                                  // Comic specific buttons OR PDF / standard book buttons
                                  if (isComic) ...[
                                    IconButton(
                                      icon: const Icon(Icons.grid_view_rounded),
                                      tooltip: 'Сетка страниц',
                                      onPressed: () => _comicViewerKey.currentState?.showThumbnailsSheet(context),
                                    ),
                                    IconButton(
                                      icon: const Icon(Icons.tune_rounded),
                                      tooltip: 'Режим чтения и фон',
                                      onPressed: () => _comicViewerKey.currentState?.showComicSettingsDialog(context),
                                    ),
                                  ] else ...[
                                    if (!isPdf)
                                      // Quotes / Highlights button with badge
                                      Stack(
                                        alignment: Alignment.center,
                                        children: [
                                          IconButton(
                                            icon: const Icon(Icons.format_quote_rounded),
                                            tooltip: 'Цитаты и заметки (${reader.highlights.length})',
                                            color: reader.highlights.isNotEmpty ? AppTheme.primaryPinkDark : null,
                                            onPressed: () => _scaffoldKey.currentState?.openEndDrawer(),
                                          ),
                                          if (reader.highlights.isNotEmpty)
                                            Positioned(
                                              top: 8,
                                              right: 8,
                                              child: Container(
                                                padding: const EdgeInsets.all(3),
                                                decoration: const BoxDecoration(
                                                  color: AppTheme.primaryPinkDark,
                                                  shape: BoxShape.circle,
                                                ),
                                                constraints: const BoxConstraints(minWidth: 14, minHeight: 14),
                                                child: Text(
                                                  '${reader.highlights.length}',
                                                  style: const TextStyle(color: Colors.white, fontSize: 8.5, fontWeight: FontWeight.bold),
                                                  textAlign: TextAlign.center,
                                                ),
                                              ),
                                            ),
                                        ],
                                      ),
                                    if (isPdf)
                                      IconButton(
                                        icon: const Icon(Icons.list_alt_rounded),
                                        tooltip: 'Оглавление PDF / К странице',
                                        onPressed: () => _pdfViewerKey.currentState?.showOutlineOrGoToPageDialog(context),
                                      ),
                                    // Ambient Soundscape button
                                    ValueListenableBuilder<bool>(
                                      valueListenable: AmbientSoundService.instance.isPlayingNotifier,
                                      builder: (context, isPlaying, _) {
                                        return IconButton(
                                          icon: Icon(
                                            isPlaying ? Icons.graphic_eq_rounded : Icons.spatial_audio_off_rounded,
                                            color: isPlaying ? AppTheme.primaryPinkDark : null,
                                          ),
                                          tooltip: isPlaying ? 'Звуки уюта (играет)' : 'Звуки уюта (эмбиент)',
                                          onPressed: () => AmbientSoundSheet.show(context),
                                        );
                                      },
                                    ),
                                    // Theme, Eye Comfort & PDF Color Filter Settings
                                    IconButton(
                                      icon: const Icon(Icons.tune_rounded),
                                      tooltip: isPdf ? 'Защита глаз и режим PDF' : 'Оформление текста и защита глаз',
                                      onPressed: () => _showThemeSettings(context, reader),
                                    ),
                                  ],
                                  // More options menu (Wallpaper, Search, Sleep timer)
                                  PopupMenuButton<String>(
                                    icon: const Icon(Icons.more_vert_rounded),
                                    tooltip: 'Ещё настройки',
                                    onSelected: (val) async {
                                      switch (val) {
                                        case 'toc':
                                          if (isPdf) {
                                            reader.pushReturnPosition();
                                            _pdfViewerKey.currentState?.showOutlineOrGoToPageDialog(context);
                                          } else {
                                            final selected = await showDialog<int>(
                                              context: context,
                                              builder: (ctx) => ChangeNotifierProvider.value(
                                                value: reader,
                                                child: const ChapterPickerDialog(),
                                              ),
                                            );
                                            if (selected != null && selected != reader.currentChapterIndex) {
                                              reader.pushReturnPosition();
                                              _pageController.jumpToPage(selected);
                                            }
                                          }
                                          break;
                                        case 'wallpaper':
                                          WallpaperCustomizationScreen.show(context, reader);
                                          break;
                                        case 'search':
                                          _showSearchSheet(context, reader);
                                          break;
                                        case 'ambient':
                                          AmbientSoundSheet.show(context);
                                          break;
                                        case 'tts':
                                          reader.startTts();
                                          break;
                                        case 'sleep':
                                          _showSleepTimerDialog(context, reader);
                                          break;
                                      }
                                    },
                                    itemBuilder: (ctx) => [
                                      const PopupMenuItem(
                                        value: 'ambient',
                                        child: Row(
                                          children: [
                                            Icon(Icons.graphic_eq_rounded, size: 20, color: AppTheme.primaryPinkDark),
                                            SizedBox(width: 12),
                                            Text('Звуки уюта (Эмбиент)'),
                                          ],
                                        ),
                                      ),
                                      if (!isPdf && !isComic)
                                        const PopupMenuItem(
                                          value: 'tts',
                                          child: Row(
                                            children: [
                                              Icon(Icons.headphones_rounded, size: 20, color: AppTheme.primaryPinkDark),
                                              SizedBox(width: 12),
                                              Text('Озвучка книги (TTS)'),
                                            ],
                                          ),
                                        ),
                                      if (!isComic)
                                        PopupMenuItem(
                                          value: 'toc',
                                          child: Row(
                                            children: [
                                              const Icon(Icons.list_alt_rounded, size: 20, color: AppTheme.primaryPinkDark),
                                              const SizedBox(width: 12),
                                              Text(isPdf ? 'Оглавление PDF / К странице' : 'Оглавление / Список глав'),
                                            ],
                                          ),
                                        ),
                                      if (widget.book.format != BookFormat.pdf && !isComic)
                                        const PopupMenuItem(
                                          value: 'search',
                                          child: Row(
                                            children: [
                                              Icon(Icons.search_rounded, size: 20),
                                              SizedBox(width: 12),
                                              Text('Поиск по тексту'),
                                            ],
                                          ),
                                        ),
                                      if (widget.book.format != BookFormat.pdf && !isComic)
                                        const PopupMenuItem(
                                          value: 'wallpaper',
                                          child: Row(
                                            children: [
                                              Icon(Icons.wallpaper_rounded, size: 20),
                                              SizedBox(width: 12),
                                              Text('Фон и обои'),
                                            ],
                                          ),
                                        ),
                                      PopupMenuItem(
                                        value: 'sleep',
                                        child: Row(
                                          children: [
                                            Icon(
                                              reader.isSleepTimerActive ? Icons.bedtime_rounded : Icons.bedtime_outlined,
                                              size: 20,
                                              color: reader.isSleepTimerActive ? AppTheme.primaryPinkDark : null,
                                            ),
                                            const SizedBox(width: 12),
                                            Text(reader.isSleepTimerActive
                                                ? 'Таймер сна (${reader.sleepTimerRemainingSeconds ~/ 60} мин)'
                                                : 'Таймер сна'),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(width: 4),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),


                      // Floating Search Navigation Bar
                      if (reader.searchResults.isNotEmpty)
                        Positioned(
                          top: reader.isMenuVisible ? 12 : 8,
                          left: 16,
                          right: 16,
                          child: SafeArea(
                            child: Material(
                              elevation: 6,
                              borderRadius: BorderRadius.circular(14),
                              color: Theme.of(context).cardColor,
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border.all(
                                    color: AppTheme.primaryPinkDark.withValues(alpha: 0.35),
                                    width: 1.2,
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    const Icon(Icons.search_rounded, size: 18, color: AppTheme.primaryPinkDark),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        '«${reader.searchQuery}» (${reader.currentSearchIndex + 1} из ${reader.searchResults.length})',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                                      ),
                                    ),
                                    IconButton(
                                      icon: const Icon(Icons.keyboard_arrow_up_rounded, size: 22),
                                      padding: EdgeInsets.zero,
                                      constraints: const BoxConstraints(),
                                      tooltip: 'Предыдущее совпадение',
                                      onPressed: () {
                                        reader.prevSearchResult();
                                        if (reader.currentSearchResult != null && widget.book.format != BookFormat.pdf) {
                                          _pageController.jumpToPage(reader.currentSearchResult!.chapterIndex);
                                        }
                                      },
                                    ),
                                    const SizedBox(width: 8),
                                    IconButton(
                                      icon: const Icon(Icons.keyboard_arrow_down_rounded, size: 22),
                                      padding: EdgeInsets.zero,
                                      constraints: const BoxConstraints(),
                                      tooltip: 'Следующее совпадение',
                                      onPressed: () {
                                        reader.nextSearchResult();
                                        if (reader.currentSearchResult != null && widget.book.format != BookFormat.pdf) {
                                          _pageController.jumpToPage(reader.currentSearchResult!.chapterIndex);
                                        }
                                      },
                                    ),
                                    const SizedBox(width: 8),
                                    IconButton(
                                      icon: const Icon(Icons.close_rounded, size: 18),
                                      padding: EdgeInsets.zero,
                                      constraints: const BoxConstraints(),
                                      tooltip: 'Закрыть поиск',
                                      onPressed: () => reader.clearSearch(),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),



                      // Floating navigation controls for Desktop / Mouse
                      if (isDesktop && reader.isMenuVisible && chapters.length > 1) ...[
                        if (reader.currentChapterIndex > 0)

                          Positioned(
                            left: 12,
                            top: 0,
                            bottom: 0,
                            child: Center(
                              child: FloatingActionButton.small(
                                heroTag: 'prevChapter',
                                elevation: 2,
                                backgroundColor: Theme.of(context).cardColor,
                                child: const Icon(Icons.chevron_left_rounded, size: 28),
                                onPressed: () {
                                  _pageController.previousPage(
                                    duration: const Duration(milliseconds: 250),
                                    curve: Curves.easeInOut,
                                  );
                                },
                              ),
                            ),
                          ),
                        if (reader.currentChapterIndex < chapters.length - 1)
                          Positioned(
                            right: 12,
                            top: 0,
                            bottom: 0,
                            child: Center(
                              child: FloatingActionButton.small(
                                heroTag: 'nextChapter',
                                elevation: 2,
                                backgroundColor: Theme.of(context).cardColor,
                                child: const Icon(Icons.chevron_right_rounded, size: 28),
                                onPressed: () {
                                  _pageController.nextPage(
                                    duration: const Duration(milliseconds: 250),
                                    curve: Curves.easeInOut,
                                  );
                                },
                              ),
                            ),
                          ),
                      ],

                      // Interactive Chapter / Page Navigation Bar at Bottom (supports Text, Comic, and PDF!)
                      if (totalNavUnits > 1)
                        Positioned(
                          left: 14,
                          right: 14,
                          bottom: 34,
                          child: AnimatedSlide(
                            duration: const Duration(milliseconds: 280),
                            curve: Curves.easeInOutCubic,
                            offset: reader.isMenuVisible ? Offset.zero : const Offset(0, 1.4),
                            child: AnimatedOpacity(
                              duration: const Duration(milliseconds: 230),
                              curve: Curves.easeInOut,
                              opacity: reader.isMenuVisible ? 1.0 : 0.0,
                              child: IgnorePointer(
                                ignoring: !reader.isMenuVisible,
                                child: SafeArea(
                                  top: false,
                                  child: Material(
                                    elevation: 10,
                                    borderRadius: BorderRadius.circular(18),
                                    color: Theme.of(context).cardColor.withValues(alpha: 0.96),
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                      decoration: BoxDecoration(
                                        borderRadius: BorderRadius.circular(18),
                                        border: Border.all(
                                          color: AppTheme.primaryPinkDark.withValues(alpha: 0.25),
                                          width: 1.2,
                                        ),
                                        boxShadow: [
                                          BoxShadow(
                                            color: Colors.black.withValues(alpha: 0.2),
                                            blurRadius: 16,
                                            offset: const Offset(0, 4),
                                          ),
                                        ],
                                      ),
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Row(
                                            children: [
                                              // Previous chapter/page button
                                              IconButton(
                                                icon: const Icon(Icons.skip_previous_rounded, size: 26),
                                                tooltip: (isComic || isPdf) ? 'Предыдущая страница' : 'Предыдущая глава',
                                                color: reader.currentChapterIndex > 0
                                                    ? AppTheme.primaryPinkDark
                                                    : Colors.grey.withValues(alpha: 0.35),
                                                onPressed: reader.currentChapterIndex > 0
                                                    ? () {
                                                        if (isComic) {
                                                          _comicViewerKey.currentState?.previousPage();
                                                        } else if (isPdf) {
                                                          _pdfViewerKey.currentState?.previousPage();
                                                        } else {
                                                          _pageController.jumpToPage(reader.currentChapterIndex - 1);
                                                        }
                                                      }
                                                    : null,
                                              ),
                                              // Central clickable Chapter/Page indicator
                                              Expanded(
                                                child: InkWell(
                                                  borderRadius: BorderRadius.circular(10),
                                                  onTap: () async {
                                                    if (isComic) {
                                                      _comicViewerKey.currentState?.showThumbnailsSheet(context);
                                                    } else if (isPdf) {
                                                      reader.pushReturnPosition();
                                                      _pdfViewerKey.currentState?.showOutlineOrGoToPageDialog(context);
                                                    } else {
                                                      final selected = await showDialog<int>(
                                                        context: context,
                                                        builder: (ctx) => ChangeNotifierProvider.value(
                                                          value: reader,
                                                          child: const ChapterPickerDialog(),
                                                        ),
                                                      );
                                                      if (selected != null && selected != reader.currentChapterIndex) {
                                                        reader.pushReturnPosition();
                                                        _pageController.jumpToPage(selected);
                                                      }
                                                    }
                                                  },
                                                  child: Padding(
                                                    padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 6),
                                                    child: Column(
                                                      mainAxisSize: MainAxisSize.min,
                                                      children: [
                                                        Row(
                                                          mainAxisAlignment: MainAxisAlignment.center,
                                                          mainAxisSize: MainAxisSize.min,
                                                          children: [
                                                            Text(
                                                              (isComic || isPdf)
                                                                  ? 'Страница ${reader.currentChapterIndex + 1} из $totalNavUnits'
                                                                  : 'Глава ${reader.currentChapterIndex + 1} из $totalNavUnits',
                                                              style: const TextStyle(
                                                                fontSize: 13,
                                                                fontWeight: FontWeight.bold,
                                                                color: AppTheme.primaryPinkDark,
                                                              ),
                                                            ),
                                                            const SizedBox(width: 4),
                                                            Icon(
                                                              isComic ? Icons.grid_view_rounded : Icons.format_list_bulleted_rounded,
                                                              size: 14,
                                                              color: AppTheme.primaryPinkDark,
                                                            ),
                                                          ],
                                                        ),
                                                        const SizedBox(height: 2),
                                                        Text(
                                                          isComic
                                                              ? (_comicViewerKey.currentState?.readingMode.label ?? 'Комикс')
                                                              : (isPdf
                                                                  ? 'PDF • ${reader.themeSettings.pdfColorMode.label}'
                                                                  : currentChapterTitle),
                                                          maxLines: 1,
                                                          overflow: TextOverflow.ellipsis,
                                                          textAlign: TextAlign.center,
                                                          style: TextStyle(
                                                            fontSize: 11,
                                                            color: Theme.of(context).textTheme.bodySmall?.color?.withValues(alpha: 0.8),
                                                          ),
                                                        ),
                                                      ],
                                                    ),
                                                  ),
                                                ),
                                              ),
                                              // Next chapter/page button
                                              IconButton(
                                                icon: const Icon(Icons.skip_next_rounded, size: 26),
                                                tooltip: (isComic || isPdf) ? 'Следующая страница' : 'Следующая глава',
                                                color: reader.currentChapterIndex < totalNavUnits - 1
                                                    ? AppTheme.primaryPinkDark
                                                    : Colors.grey.withValues(alpha: 0.35),
                                                onPressed: reader.currentChapterIndex < totalNavUnits - 1
                                                    ? () {
                                                        if (isComic) {
                                                          _comicViewerKey.currentState?.nextPage();
                                                        } else if (isPdf) {
                                                          _pdfViewerKey.currentState?.nextPage();
                                                        } else {
                                                          _pageController.jumpToPage(reader.currentChapterIndex + 1);
                                                        }
                                                      }
                                                    : null,
                                              ),
                                            ],
                                          ),
                                          // Smooth Slider
                                          SliderTheme(
                                            data: SliderTheme.of(context).copyWith(
                                              activeTrackColor: AppTheme.primaryPinkDark,
                                              inactiveTrackColor: AppTheme.primaryPinkDark.withValues(alpha: 0.18),
                                              thumbColor: AppTheme.primaryPinkDark,
                                              overlayColor: AppTheme.primaryPinkDark.withValues(alpha: 0.2),
                                              trackHeight: 3.5,
                                              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                                            ),
                                            child: Slider(
                                              value: reader.currentChapterIndex.toDouble().clamp(0.0, (totalNavUnits - 1).toDouble()),
                                              min: 0.0,
                                              max: (totalNavUnits - 1).toDouble(),
                                              divisions: totalNavUnits > 1 ? (totalNavUnits - 1).clamp(1, 500) : 1,
                                              label: (isComic || isPdf)
                                                  ? 'Стр. ${reader.currentChapterIndex + 1}'
                                                  : 'Глава ${reader.currentChapterIndex + 1}',
                                              onChanged: (val) {
                                                if (isComic) {
                                                  _comicViewerKey.currentState?.jumpToPage(val.toInt());
                                                } else if (isPdf) {
                                                  _pdfViewerKey.currentState?.jumpToPage(val.toInt());
                                                } else {
                                                  _pageController.jumpToPage(val.toInt());
                                                }
                                              },
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),

                      // Floating «Вернуться к месту чтения» Pill after jumps (TOC, Search, Bookmarks, Notes)
                      if (reader.canJumpBack && reader.lastReturnPosition != null)
                        AnimatedPositioned(
                          duration: const Duration(milliseconds: 220),
                          curve: Curves.easeOutCubic,
                          left: 16,
                          bottom: (totalNavUnits > 1 && reader.isMenuVisible) ? 148 : 34,
                          child: Material(
                            elevation: 6,
                            borderRadius: BorderRadius.circular(24),
                            color: Theme.of(context).cardColor.withValues(alpha: 0.96),
                            child: Container(
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(24),
                                border: Border.all(
                                  color: AppTheme.primaryPinkDark.withValues(alpha: 0.4),
                                  width: 1.2,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  InkWell(
                                    borderRadius: const BorderRadius.horizontal(left: Radius.circular(24)),
                                    onTap: () {
                                      final snap = reader.popAndJumpBack();
                                      if (snap == null) return;
                                      if (isPdf) {
                                        _pdfViewerKey.currentState?.jumpToPage(snap.chapterIndex);
                                      } else if (isComic) {
                                        _comicViewerKey.currentState?.jumpToPage(snap.chapterIndex);
                                      } else {
                                        _pageController.jumpToPage(snap.chapterIndex);
                                      }
                                    },
                                    child: Padding(
                                      padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          const Icon(Icons.undo_rounded, size: 16, color: AppTheme.primaryPinkDark),
                                          const SizedBox(width: 6),
                                          Text(
                                            'Вернуться: ${reader.lastReturnPosition!.label}',
                                            style: const TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w700,
                                              color: AppTheme.primaryPinkDark,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                  InkWell(
                                    borderRadius: const BorderRadius.horizontal(right: Radius.circular(24)),
                                    onTap: () => reader.dismissJumpBack(),
                                    child: Padding(
                                      padding: const EdgeInsets.fromLTRB(4, 8, 10, 8),
                                      child: Icon(
                                        Icons.close_rounded,
                                        size: 15,
                                        color: Theme.of(context).textTheme.bodySmall?.color?.withValues(alpha: 0.6),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),

                      // Floating TTS Mini Player
                      if (!isPdf && !isComic)
                        AnimatedPositioned(
                          duration: const Duration(milliseconds: 250),
                          curve: Curves.easeInOutCubic,
                          left: 0,
                          right: 0,
                          bottom: (chapters.length > 1 && reader.isMenuVisible)
                              ? 142
                              : 28,
                          child: TtsMiniPlayer(
                            totalParagraphs: reader.getChapterParagraphs(reader.currentChapterIndex).length,
                            onClose: () => reader.stopTts(),
                          ),
                        ),

                      // Subtle Reading Status Bar at bottom (updates via ValueListenable without rebuilding screen)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: IgnorePointer(
                          child: SafeArea(
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
                              child: ValueListenableBuilder<double>(
                                valueListenable: reader.scrollProgressNotifier,
                                builder: (context, liveScrollProgress, _) {
                                  final statusColor = isPdf
                                      ? (reader.themeSettings.pdfColorMode == PdfColorMode.night
                                          ? Colors.white54
                                          : Colors.white70)
                                      : reader.themeSettings.activeText.withValues(alpha: 0.45);
                                  final statusStyle = TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: statusColor,
                                    letterSpacing: 0.2,
                                  );
                                  return Row(
                                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                    children: [
                                      ValueListenableBuilder<(int, int)?>(
                                        valueListenable: reader.pagedInfoNotifier,
                                        builder: (context, pagedInfo, _) {
                                          final String leftLabel;
                                          if (isComic || isPdf) {
                                            final safeTot = totalNavUnits > 0 ? totalNavUnits : 1;
                                            leftLabel =
                                                'Стр. ${reader.currentChapterIndex + 1} из $safeTot • ${((reader.currentChapterIndex + 1) / safeTot * 100).toInt()}%';
                                          } else if (pagedInfo != null && chapters.isNotEmpty) {
                                            leftLabel =
                                                'Стр. ${pagedInfo.$1} из ${pagedInfo.$2} • Гл. ${reader.currentChapterIndex + 1}/${chapters.length}';
                                          } else if (chapters.isNotEmpty) {
                                            leftLabel =
                                                'Гл. ${reader.currentChapterIndex + 1} из ${chapters.length} • ${(liveScrollProgress * 100).toInt()}%';
                                          } else {
                                            leftLabel = '${(liveScrollProgress * 100).toInt()}%';
                                          }
                                          return Text(leftLabel, style: statusStyle);
                                        },
                                      ),
                                      Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          if (totalNavUnits > 0) ...[
                                            Text(
                                              'Книга: ${(((reader.currentChapterIndex + ((isComic || isPdf) ? 1.0 : liveScrollProgress)) / totalNavUnits) * 100).clamp(0, 100).toInt()}%',
                                              style: statusStyle,
                                            ),
                                            const SizedBox(width: 10),
                                          ],
                                          ValueListenableBuilder<String>(
                                            valueListenable: _currentTimeNotifier,
                                            builder: (context, timeStr, _) {
                                              if (timeStr.isEmpty) return const SizedBox.shrink();
                                              return Text(timeStr, style: statusStyle);
                                            },
                                          ),
                                        ],
                                      ),
                                    ],
                                  );
                                },
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );

        },
      ),
    );
  }
}
