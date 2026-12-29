import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';
import '../models/book_item.dart';
import '../models/reader_theme_settings.dart';
import '../models/search_result.dart';
import '../models/vocabulary_item.dart';
import '../services/book_parser_service.dart';
import '../services/custom_font_service.dart';
import '../services/database_helper.dart';
import '../services/reader_hardware_service.dart';
import '../services/tts_service.dart';

typedef ReaderProgressSyncCallback = void Function(
  int chapterIndex,
  double scrollProgress, {
  int? totalChaptersOrPages,
});

class ReadingPositionSnapshot {
  final int chapterIndex;
  final double scrollProgress;
  final String label;

  const ReadingPositionSnapshot({
    required this.chapterIndex,
    required this.scrollProgress,
    required this.label,
  });
}

class ReaderProvider extends ChangeNotifier {
  final BookItem book;
  final ReaderProgressSyncCallback? onProgressSynced;
  final DatabaseHelper _dbHelper = DatabaseHelper.instance;
  static const _uuid = Uuid();

  bool _isDisposed = false;
  bool _isLoading = true;
  BookParsedData? _parsedData;
  int _currentChapterIndex = 0;
  double _chapterScrollProgress = 0.0;
  bool _isMenuVisible = true;
  List<BookHighlight> _highlights = [];
  List<BookBookmark> _bookmarks = [];
  List<VocabularyItem> _vocabulary = [];
  ReaderThemeSettings _themeSettings = const ReaderThemeSettings();

  /// Stack of positions before jumps (TOC, Search, Bookmarks, Notes) for the floating «Вернуться» pill.
  final List<ReadingPositionSnapshot> _jumpBackStack = [];

  /// Lightweight notifier for bottom status bar % updates without rebuilding the chapter tree.
  final ValueNotifier<double> scrollProgressNotifier = ValueNotifier<double>(0.0);

  /// Emits `(currentPage1Based, totalPagesInChapter)` when in `ReaderLayoutMode.paged`, or `null` in scroll mode.
  final ValueNotifier<(int, int)?> pagedInfoNotifier = ValueNotifier<(int, int)?>(null);

  /// Emits incrementing search jump requests (`(chapterIndex, charOffset, token)`) so ChapterContentView scrolls to match.
  final ValueNotifier<(int, int, int)?> searchJumpNotifier = ValueNotifier<(int, int, int)?>(null);
  int _searchJumpToken = 0;

  /// Emits `(chapterIndex, scrollProgress, token)` to restore a bookmark or return position.
  final ValueNotifier<(int, double, int)?> positionRestoreNotifier = ValueNotifier<(int, double, int)?>(null);
  int _positionRestoreToken = 0;

  /// Emits `(direction, token)` where direction is `+1` (forward) or `-1` (backward) from volume keys or desktop keyboard.
  final ValueNotifier<(int, int)?> stepNavigationNotifier = ValueNotifier<(int, int)?>(null);
  int _stepNavToken = 0;

  int _pdfTotalPages = 0;
  int get pdfTotalPages => _pdfTotalPages > 0 ? _pdfTotalPages : book.totalChaptersOrPages;

  /// Remembers scroll progress (fractional 0.0..1.0, or legacy pixel > 1.0 on initial load) per chapter during session.
  final Map<int, double> _chapterSavedProgress = {};
  final Map<int, List<String>> _paragraphsCache = {};
  final Map<int, int> _wordCountCache = {};

  Timer? _progressDebounceTimer;
  bool _hasUnsavedProgress = false;

  // --- Reading Session Tracking & Accuracy ---
  DateTime _sessionStartTime = DateTime.now();
  DateTime _lastUserActivityTime = DateTime.now();
  int _sessionWordsRead = 0;
  int _sessionPagesRead = 0;
  Set<int> _completedChapterIndices = {};
  final Set<int> _markingChaptersInFlight = {};
  Timer? _sessionAutoFlushTimer;

  // --- In-Book Search ---
  String _searchQuery = '';
  bool _isSearching = false;
  List<SearchResultItem> _searchResults = [];
  int _currentSearchIndex = 0;

  // --- Sleep Timer ---
  Timer? _sleepTimer;
  int _sleepTimerRemainingSeconds = 0;
  VoidCallback? _onSleepTimerExpired;

  ReaderProvider({
    required this.book,
    this.onProgressSynced,
    @visibleForTesting bool skipAsyncInitForTest = false,
  }) {
    _currentChapterIndex = book.currentChapterOrPage;
    if (book.scrollProgress > 0) {
      _chapterSavedProgress[_currentChapterIndex] = book.scrollProgress;
      if (book.scrollProgress <= 1.0) {
        _chapterScrollProgress = book.scrollProgress;
        scrollProgressNotifier.value = book.scrollProgress;
      }
    }
    _sessionStartTime = DateTime.now();
    if (skipAsyncInitForTest) {
      _isLoading = false;
    } else {
      _sessionAutoFlushTimer = Timer.periodic(const Duration(seconds: 45), (_) => _flushReadingSession());
      _init();
    }
  }

  void _safeNotifyListeners() {
    if (!_isDisposed) {
      notifyListeners();
    }
  }

  /// Flushes debounced scroll progress and active reading session immediately (on pause / exit).
  void flushPendingState() {
    _progressDebounceTimer?.cancel();
    _progressDebounceTimer = null;
    if (_hasUnsavedProgress) {
      _persistProgressNow();
    }
    _flushReadingSession();
  }

  @override
  void dispose() {
    _isDisposed = true;
    TtsService.instance.stop();
    _sessionAutoFlushTimer?.cancel();
    _sleepTimer?.cancel();
    if (_sessionAutoFlushTimer != null) {
      ReaderHardwareService.instance.setKeepScreenOn(false);
      ReaderHardwareService.instance.setWindowBrightness(null);
      ReaderHardwareService.instance.configureVolumeKeyPaging(enable: false);
    }
    flushPendingState();
    scrollProgressNotifier.dispose();
    pagedInfoNotifier.dispose();
    searchJumpNotifier.dispose();
    positionRestoreNotifier.dispose();
    stepNavigationNotifier.dispose();
    super.dispose();
  }

  bool _hasError = false;
  String? _errorMessage;

  bool get isLoading => _isLoading;
  bool get hasError => _hasError || (_parsedData == null && !_isLoading);
  String? get errorMessage => _errorMessage;
  BookParsedData? get parsedData => _parsedData;
  int get currentChapterIndex => _currentChapterIndex;
  double get chapterScrollProgress => _chapterScrollProgress;
  bool get isMenuVisible => _isMenuVisible;

  List<BookHighlight> get highlights => _highlights;
  List<BookBookmark> get bookmarks => _bookmarks;
  List<VocabularyItem> get vocabulary => _vocabulary;
  ReaderThemeSettings get themeSettings => _themeSettings;

  bool get canJumpBack => _jumpBackStack.isNotEmpty;
  ReadingPositionSnapshot? get lastReturnPosition => _jumpBackStack.isNotEmpty ? _jumpBackStack.last : null;

  String get currentChapterTitle {
    if (book.format == BookFormat.pdf) {
      return 'Стр. ${_currentChapterIndex + 1} из $pdfTotalPages';
    }
    final chapters = _parsedData?.chapters;
    if (chapters == null || chapters.isEmpty || _currentChapterIndex >= chapters.length) {
      return 'Глава ${_currentChapterIndex + 1}';
    }
    return book.format == BookFormat.cbz
        ? 'Стр. ${_currentChapterIndex + 1} из ${chapters.length}'
        : chapters[_currentChapterIndex].title;
  }

  // Backwards compatibility shortcuts
  double get fontSize => _themeSettings.fontSize;
  double get lineHeight => _themeSettings.lineHeight;

  int get totalChapters => _parsedData?.chapters.length ?? 1;

  // Search Getters
  String get searchQuery => _searchQuery;
  bool get isSearching => _isSearching;
  List<SearchResultItem> get searchResults => _searchResults;
  int get currentSearchIndex => _currentSearchIndex;
  SearchResultItem? get currentSearchResult =>
      _searchResults.isNotEmpty && _currentSearchIndex < _searchResults.length
          ? _searchResults[_currentSearchIndex]
          : null;

  String? getFootnote(String marker) {
    if (_parsedData == null || _parsedData!.footnotes.isEmpty) return null;
    final trimmed = marker.trim();
    if (_parsedData!.footnotes.containsKey(trimmed)) {
      return _parsedData!.footnotes[trimmed];
    }
    final stripped = trimmed.replaceAll(RegExp(r'[\[\]\^#*]'), '').trim();
    if (_parsedData!.footnotes.containsKey(stripped)) {
      return _parsedData!.footnotes[stripped];
    }
    if (_parsedData!.footnotes.containsKey('#')) {
      return _parsedData!.footnotes['#'];
    }
    if (_parsedData!.footnotes.containsKey('n_')) {
      return _parsedData!.footnotes['n_'];
    }
    if (_parsedData!.footnotes.containsKey('note_')) {
      return _parsedData!.footnotes['note_'];
    }
    if (_parsedData!.footnotes.containsKey('fn_')) {
      return _parsedData!.footnotes['fn_'];
    }
    return null;
  }

  // Sleep Timer Getters
  bool get isSleepTimerActive => _sleepTimer != null && _sleepTimer!.isActive;
  int get sleepTimerRemainingSeconds => _sleepTimerRemainingSeconds;

  Future<void> reload() async {
    await _init();
  }

  Future<void> _init() async {
    _isLoading = true;
    _hasError = false;
    _errorMessage = null;
    _paragraphsCache.clear();
    _wordCountCache.clear();
    _safeNotifyListeners();
    try {
      // 1. Immediately load custom fonts & persisted theme settings so UI & background are ready
      await CustomFontService.instance.ensureInitialized();
      final settingsJson = await _dbHelper.getSetting('reader_theme_settings');
      if (_isDisposed) return;
      if (settingsJson != null) {
        try {
          final map = json.decode(settingsJson) as Map<String, dynamic>;
          var settings = ReaderThemeSettings.fromMap(map);
          if (settings.hasCustomFont) {
            final exists = CustomFontService.instance.fonts.any((f) => f.familyName == settings.customFontFamily);
            if (!exists) {
              settings = settings.copyWith(clearCustomFont: true);
            }
          }
          if (settings.backgroundImagePath != null && !settings.isAssetBackground) {
            final bgFile = File(settings.backgroundImagePath!);
            if (!bgFile.existsSync()) {
              try {
                final appDocsDir = await getApplicationDocumentsDirectory();
                final wallpapersDir = Directory(p.join(appDocsDir.path, 'LiReader', 'wallpapers'));
                if (wallpapersDir.existsSync()) {
                  final files = wallpapersDir.listSync().whereType<File>().toList();
                  if (files.isNotEmpty && files.first.existsSync()) {
                    settings = settings.copyWith(backgroundImagePath: files.first.path);
                  } else {
                    settings = settings.copyWith(clearBackgroundImage: true);
                  }
                } else {
                  settings = settings.copyWith(clearBackgroundImage: true);
                }
              } catch (_) {
                settings = settings.copyWith(clearBackgroundImage: true);
              }
            }
          }
          _themeSettings = settings;
        } catch (_) {}
      }

      // 2. Load book contents and annotations in parallel for maximum speed
      final results = await Future.wait([
        BookParserService.parseBook(book),
        _dbHelper.getHighlightsForBook(book.id),
        _dbHelper.getBookmarksForBook(book.id),
        _dbHelper.getVocabularyItems(bookId: book.id),
        _dbHelper.getCompletedChapterIndices(book.id),
      ]);
      if (_isDisposed) return;

      _parsedData = results[0] as BookParsedData;
      _highlights = results[1] as List<BookHighlight>;
      _bookmarks = results[2] as List<BookBookmark>;
      _vocabulary = results[3] as List<VocabularyItem>;
      _completedChapterIndices = results[4] as Set<int>;

      // Clamp chapter index (except PDF where total pages is discovered when PdfViewer opens)
      if (book.format != BookFormat.pdf && _currentChapterIndex >= totalChapters) {
        _currentChapterIndex = 0;
      }

      _applyHardwarePreferences();

      // Auto-heal totalChaptersOrPages in DB & memory if updated parser discovered real chapter structure
      if (book.format != BookFormat.pdf &&
          _parsedData != null &&
          _parsedData!.chapters.isNotEmpty &&
          _parsedData!.chapters.length != book.totalChaptersOrPages) {
        final realTotal = _parsedData!.chapters.length;
        await _dbHelper.updateBookDetails(book.id, totalChaptersOrPages: realTotal);
        onProgressSynced?.call(
          _currentChapterIndex,
          _chapterScrollProgress,
          totalChaptersOrPages: realTotal,
        );
      }
    } catch (e) {
      debugPrint('Error initializing reader: $e');
      _hasError = true;
      _errorMessage = e.toString();
    } finally {
      _isLoading = false;
      _safeNotifyListeners();
    }
  }

  void _persistSettings() {
    if (_sessionAutoFlushTimer == null) return; // Skip DB writes in pure widget tests
    try {
      final jsonStr = json.encode(_themeSettings.toMap());
      _dbHelper.saveSetting('reader_theme_settings', jsonStr);
    } catch (_) {}
  }

  void toggleMenu() {
    _isMenuVisible = !_isMenuVisible;
    _safeNotifyListeners();
  }

  void setMenuVisible(bool visible) {
    if (_isMenuVisible != visible) {
      _isMenuVisible = visible;
      _safeNotifyListeners();
    }
  }

  void registerUserActivity() {
    _lastUserActivityTime = DateTime.now();
  }

  double getSavedChapterProgress(int chapterIndex) {
    return _chapterSavedProgress[chapterIndex] ?? 0.0;
  }

  int _getChapterWordCount(int chapterIndex) {
    if (_parsedData == null || chapterIndex < 0 || chapterIndex >= _parsedData!.chapters.length) {
      return 0;
    }
    return _wordCountCache.putIfAbsent(chapterIndex, () {
      final content = _parsedData!.chapters[chapterIndex].content;
      return RegExp(r'\S+').allMatches(content).length;
    });
  }

  Future<void> _checkAndMarkChapterCompleted(int chapterIndex) async {
    if (_completedChapterIndices.contains(chapterIndex) || _markingChaptersInFlight.contains(chapterIndex)) {
      return;
    }
    if (_parsedData == null || chapterIndex < 0 || chapterIndex >= _parsedData!.chapters.length) return;

    _markingChaptersInFlight.add(chapterIndex);
    try {
      final words = _getChapterWordCount(chapterIndex);
      final success = await _dbHelper.markChapterCompleted(
        bookId: book.id,
        chapterIndex: chapterIndex,
        wordsCount: words,
      );
      if (success) {
        _completedChapterIndices.add(chapterIndex);
        _sessionWordsRead += words;
        _sessionPagesRead++;
      } else {
        // Already existed in DB
        _completedChapterIndices.add(chapterIndex);
      }
    } finally {
      _markingChaptersInFlight.remove(chapterIndex);
    }
  }

  void _persistProgressNow() {
    _hasUnsavedProgress = false;
    if (_sessionAutoFlushTimer == null) return;
    _dbHelper.updateBookProgress(book.id, _currentChapterIndex, _chapterScrollProgress);
    onProgressSynced?.call(
      _currentChapterIndex,
      _chapterScrollProgress,
      totalChaptersOrPages: _pdfTotalPages > 0 ? _pdfTotalPages : null,
    );
  }

  void setChapter(int index, {bool resetChapterProgress = false}) {
    registerUserActivity();
    if (index >= 0 && index < totalChapters) {
      if (_hasUnsavedProgress) {
        _progressDebounceTimer?.cancel();
        _persistProgressNow();
      }
      if (index > _currentChapterIndex && _chapterScrollProgress >= 0.50) {
        _checkAndMarkChapterCompleted(_currentChapterIndex);
      }
      _currentChapterIndex = index;
      if (resetChapterProgress) {
        _chapterSavedProgress[index] = 0.0;
      }
      final saved = _chapterSavedProgress[index] ?? 0.0;
      _chapterScrollProgress = saved <= 1.0 ? saved : 0.0;
      scrollProgressNotifier.value = _chapterScrollProgress;
      _dbHelper.updateBookProgress(book.id, index, _chapterScrollProgress);
      onProgressSynced?.call(index, _chapterScrollProgress);
      _safeNotifyListeners();
    }
  }

  /// Updates scroll progress smoothly without triggering full widget tree rebuilds or per-frame SQLite writes.
  void saveScrollProgress(double offset, {double fractional = 0.0}) {
    registerUserActivity();
    final clamped = fractional.clamp(0.0, 1.0);
    _chapterScrollProgress = clamped;
    _chapterSavedProgress[_currentChapterIndex] = clamped;
    if ((scrollProgressNotifier.value - clamped).abs() >= 0.002) {
      scrollProgressNotifier.value = clamped;
    }
    if (_chapterScrollProgress >= 0.92) {
      _checkAndMarkChapterCompleted(_currentChapterIndex);
    }

    if (_sessionAutoFlushTimer == null) return;
    _hasUnsavedProgress = true;
    _progressDebounceTimer?.cancel();
    _progressDebounceTimer = Timer(const Duration(milliseconds: 600), () {
      if (!_isDisposed && _hasUnsavedProgress) {
        _persistProgressNow();
      }
    });
  }

  // --- Reading Session Tracking & Idle Detection ---

  void _flushReadingSession() {
    if (_sessionAutoFlushTimer == null) return;
    final now = DateTime.now();
    final idleSeconds = now.difference(_lastUserActivityTime).inSeconds;
    final totalElapsed = now.difference(_sessionStartTime).inSeconds;

    // Discard inactivity periods exceeding 90 seconds (screen left open on table)
    int activeDuration = totalElapsed;
    if (idleSeconds > 90) {
      activeDuration = (totalElapsed - (idleSeconds - 90)).clamp(0, 86400);
    }

    if (activeDuration >= 5 || _sessionWordsRead > 0 || _sessionPagesRead > 0) {
      _dbHelper.recordReadingSession(
        bookId: book.id,
        bookTitle: book.title,
        durationSeconds: activeDuration,
        wordsRead: _sessionWordsRead,
        pagesRead: _sessionPagesRead,
      );
    }
    _sessionStartTime = DateTime.now();
    _sessionWordsRead = 0;
    _sessionPagesRead = 0;
  }

  // --- In-Book Search ---

  Future<void> searchInBook(String query) async {
    _searchQuery = query.trim();
    if (_searchQuery.isEmpty || _parsedData == null) {
      _searchResults = [];
      _currentSearchIndex = 0;
      _isSearching = false;
      _safeNotifyListeners();
      return;
    }

    _isSearching = true;
    _safeNotifyListeners();

    final chaptersSnapshot = _parsedData!.chapters;
    final querySnapshot = _searchQuery;

    final results = await Isolate.run(() {
      final found = <SearchResultItem>[];
      final lowerQuery = querySnapshot.toLowerCase();

      for (int chIdx = 0; chIdx < chaptersSnapshot.length; chIdx++) {
        final ch = chaptersSnapshot[chIdx];
        final text = ch.content;
        final lowerText = text.toLowerCase();
        int startIndex = 0;

        while (startIndex < lowerText.length) {
          final matchIdx = lowerText.indexOf(lowerQuery, startIndex);
          if (matchIdx == -1) break;

          final beforeStart = (matchIdx - 35).clamp(0, text.length);
          final afterEnd = (matchIdx + lowerQuery.length + 35).clamp(0, text.length);

          final snippetBefore = (beforeStart > 0 ? '...' : '') +
              text.substring(beforeStart, matchIdx).replaceAll('\n', ' ');
          final matchedText = text.substring(matchIdx, matchIdx + lowerQuery.length);
          final snippetAfter = text.substring(matchIdx + lowerQuery.length, afterEnd).replaceAll('\n', ' ') +
              (afterEnd < text.length ? '...' : '');

          found.add(SearchResultItem(
            chapterIndex: chIdx,
            chapterTitle: ch.title.isNotEmpty ? ch.title : 'Глава ${chIdx + 1}',
            matchCharOffset: matchIdx,
            snippetBefore: snippetBefore,
            matchedText: matchedText,
            snippetAfter: snippetAfter,
          ));

          startIndex = matchIdx + lowerQuery.length;
          if (found.length >= 200) break;
        }
        if (found.length >= 200) break;
      }
      return found;
    });

    if (_isDisposed) return;

    _searchResults = results;
    _currentSearchIndex = 0;
    _isSearching = false;

    if (results.isNotEmpty) {
      goToSearchResult(0);
    }
    _safeNotifyListeners();
  }

  void nextSearchResult() {
    if (_searchResults.isEmpty) return;
    _currentSearchIndex = (_currentSearchIndex + 1) % _searchResults.length;
    goToSearchResult(_currentSearchIndex);
  }

  void prevSearchResult() {
    if (_searchResults.isEmpty) return;
    _currentSearchIndex = (_currentSearchIndex - 1 + _searchResults.length) % _searchResults.length;
    goToSearchResult(_currentSearchIndex);
  }

  void goToSearchResult(int index) {
    if (index >= 0 && index < _searchResults.length) {
      final isFirstJump = _searchJumpToken == 0 || searchJumpNotifier.value == null;
      _currentSearchIndex = index;
      final target = _searchResults[index];
      if (isFirstJump || target.chapterIndex != _currentChapterIndex) {
        pushReturnPosition();
      }
      if (target.chapterIndex != _currentChapterIndex) {
        setChapter(target.chapterIndex);
      }
      _searchJumpToken++;
      searchJumpNotifier.value = (target.chapterIndex, target.matchCharOffset, _searchJumpToken);
      _safeNotifyListeners();
    }
  }

  void clearSearch() {
    _searchQuery = '';
    _searchResults = [];
    _currentSearchIndex = 0;
    _isSearching = false;
    searchJumpNotifier.value = null;
    _safeNotifyListeners();
  }

  // --- Sleep Timer ---

  void startSleepTimer(int minutes, {VoidCallback? onExpire}) {
    cancelSleepTimer();
    _sleepTimerRemainingSeconds = minutes * 60;
    _onSleepTimerExpired = onExpire;
    _safeNotifyListeners();

    _sleepTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (_isDisposed) {
        timer.cancel();
        return;
      }
      if (_sleepTimerRemainingSeconds <= 1) {
        timer.cancel();
        _sleepTimerRemainingSeconds = 0;
        _safeNotifyListeners();
        _onSleepTimerExpired?.call();
      } else {
        _sleepTimerRemainingSeconds--;
        if (_sleepTimerRemainingSeconds % 15 == 0) {
          _safeNotifyListeners();
        }
      }
    });
  }

  void cancelSleepTimer() {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _sleepTimerRemainingSeconds = 0;
    _safeNotifyListeners();
  }

  // --- Theme & Typography Settings ---

  void updateThemeSettings(ReaderThemeSettings newSettings) {
    _themeSettings = newSettings;
    _persistSettings();
    notifyListeners();
  }

  void _applyHardwarePreferences() {
    if (_sessionAutoFlushTimer == null || _isDisposed) return;
    ReaderHardwareService.instance.setKeepScreenOn(_themeSettings.keepScreenOn);
    ReaderHardwareService.instance.setWindowBrightness(
      _themeSettings.hasCustomBrightness ? _themeSettings.readerBrightness : null,
    );
    ReaderHardwareService.instance.configureVolumeKeyPaging(
      enable: _themeSettings.volumeKeyPaging,
      onVolumeDown: stepForward,
      onVolumeUp: stepBackward,
    );
  }

  /// Steps one screen/page forward (triggered by Volume Down or Space/PageDown/ArrowRight/ArrowDown).
  void stepForward() {
    registerUserActivity();
    _stepNavToken++;
    stepNavigationNotifier.value = (1, _stepNavToken);
  }

  /// Steps one screen/page backward (triggered by Volume Up or PageUp/ArrowLeft/ArrowUp).
  void stepBackward() {
    registerUserActivity();
    _stepNavToken++;
    stepNavigationNotifier.value = (-1, _stepNavToken);
  }

  /// Persists and syncs PDF page progress (`pageIndex0Based` out of `totalPages`).
  void updatePdfProgress(int pageIndex0Based, int totalPages) {
    registerUserActivity();
    final safeTotal = totalPages > 0 ? totalPages : 1;
    final safePage = pageIndex0Based.clamp(0, safeTotal - 1);
    final totalChanged = _pdfTotalPages != safeTotal;
    final pageChanged = _currentChapterIndex != safePage;

    _pdfTotalPages = safeTotal;
    _currentChapterIndex = safePage;
    final frac = safeTotal > 1 ? (safePage / (safeTotal - 1)).clamp(0.0, 1.0) : 1.0;
    _chapterScrollProgress = frac;
    scrollProgressNotifier.value = frac;
    pagedInfoNotifier.value = (safePage + 1, safeTotal);

    if (pageChanged) {
      _sessionPagesRead++;
    }

    if (_sessionAutoFlushTimer != null) {
      if (totalChanged && safeTotal != book.totalChaptersOrPages) {
        _dbHelper.updateBookDetails(book.id, totalChaptersOrPages: safeTotal);
      }

      _hasUnsavedProgress = true;
      _progressDebounceTimer?.cancel();
      _progressDebounceTimer = Timer(const Duration(milliseconds: 500), () {
        if (!_isDisposed && _hasUnsavedProgress) {
          _hasUnsavedProgress = false;
          _dbHelper.updateBookProgress(book.id, _currentChapterIndex, _chapterScrollProgress);
          onProgressSynced?.call(
            _currentChapterIndex,
            _chapterScrollProgress,
            totalChaptersOrPages: safeTotal,
          );
        }
      });
    }

    if (totalChanged || pageChanged) {
      _safeNotifyListeners();
    }
  }

  void setKeepScreenOn(bool enable) {
    _themeSettings = _themeSettings.copyWith(keepScreenOn: enable);
    _persistSettings();
    ReaderHardwareService.instance.setKeepScreenOn(enable);
    _safeNotifyListeners();
  }

  void setVolumeKeyPaging(bool enable) {
    _themeSettings = _themeSettings.copyWith(volumeKeyPaging: enable);
    _persistSettings();
    ReaderHardwareService.instance.configureVolumeKeyPaging(
      enable: enable,
      onVolumeDown: stepForward,
      onVolumeUp: stepBackward,
    );
    _safeNotifyListeners();
  }

  void setLeftEdgeBrightnessGesture(bool enable) {
    _themeSettings = _themeSettings.copyWith(leftEdgeBrightnessGesture: enable);
    _persistSettings();
    _safeNotifyListeners();
  }

  void setReaderBrightness(double brightness) {
    final clamped = brightness.clamp(0.05, 1.0);
    _themeSettings = _themeSettings.copyWith(readerBrightness: clamped);
    _persistSettings();
    ReaderHardwareService.instance.setWindowBrightness(clamped);
    _safeNotifyListeners();
  }

  void resetReaderBrightnessToSystem() {
    _themeSettings = _themeSettings.copyWith(readerBrightness: -1.0);
    _persistSettings();
    ReaderHardwareService.instance.setWindowBrightness(null);
    _safeNotifyListeners();
  }

  void setWarmLightIntensity(double intensity) {
    _themeSettings = _themeSettings.copyWith(warmLightIntensity: intensity.clamp(0.0, 0.65));
    _persistSettings();
    _safeNotifyListeners();
  }

  void setPdfColorMode(PdfColorMode mode) {
    _themeSettings = _themeSettings.copyWith(pdfColorMode: mode);
    _persistSettings();
    _safeNotifyListeners();
  }

  void resetThemeToDefaults() {
    _themeSettings = const ReaderThemeSettings();
    _persistSettings();
    _applyHardwarePreferences();
    _safeNotifyListeners();
  }

  void setFontSize(double size) {
    _themeSettings = _themeSettings.copyWith(fontSize: size.clamp(12.0, 36.0));
    _persistSettings();
    notifyListeners();
  }

  void setLineHeight(double height) {
    _themeSettings = _themeSettings.copyWith(lineHeight: height.clamp(1.2, 2.6));
    _persistSettings();
    notifyListeners();
  }

  void setLetterSpacing(double spacing) {
    _themeSettings = _themeSettings.copyWith(letterSpacing: spacing.clamp(-0.5, 3.0));
    _persistSettings();
    notifyListeners();
  }

  void setParagraphSpacing(double spacing) {
    _themeSettings = _themeSettings.copyWith(paragraphSpacing: spacing.clamp(4.0, 36.0));
    _persistSettings();
    _safeNotifyListeners();
  }

  void setFirstLineIndent(double indent) {
    _themeSettings = _themeSettings.copyWith(firstLineIndent: indent.clamp(0.0, 40.0));
    _persistSettings();
    _safeNotifyListeners();
  }

  void setEnableHyphenation(bool enabled) {
    _themeSettings = _themeSettings.copyWith(enableHyphenation: enabled);
    _persistSettings();
    _safeNotifyListeners();
  }

  void setLayoutMode(ReaderLayoutMode mode) {
    if (_themeSettings.layoutMode == mode) return;
    if (mode == ReaderLayoutMode.scroll) {
      pagedInfoNotifier.value = null;
    }
    _themeSettings = _themeSettings.copyWith(layoutMode: mode);
    _persistSettings();
    _safeNotifyListeners();
  }

  void setFontFamily(ReaderFontFamily family) {
    _themeSettings = _themeSettings.copyWith(
      fontFamily: family,
      clearCustomFont: true,
    );
    _persistSettings();
    _safeNotifyListeners();
  }

  void setCustomFontFamily(String familyName) {
    _themeSettings = _themeSettings.copyWith(customFontFamily: familyName);
    _persistSettings();
    _safeNotifyListeners();
  }

  Future<CustomReaderFont?> importAndSelectCustomFont() async {
    final imported = await CustomFontService.instance.pickAndImportFont();
    if (imported != null && !_isDisposed) {
      _themeSettings = _themeSettings.copyWith(customFontFamily: imported.familyName);
      _persistSettings();
      _safeNotifyListeners();
    }
    return imported;
  }

  Future<void> removeCustomFont(String familyName) async {
    await CustomFontService.instance.removeCustomFont(familyName);
    if (_isDisposed) return;
    if (_themeSettings.customFontFamily == familyName) {
      _themeSettings = _themeSettings.copyWith(clearCustomFont: true);
      _persistSettings();
    }
    _safeNotifyListeners();
  }

  void setTextAlign(TextAlign align) {
    _themeSettings = _themeSettings.copyWith(textAlign: align);
    _persistSettings();
    notifyListeners();
  }

  void setHorizontalPadding(double padding) {
    _themeSettings = _themeSettings.copyWith(horizontalPadding: padding.clamp(12.0, 80.0));
    _persistSettings();
    notifyListeners();
  }

  void setColorPreset(ReaderColorPreset preset) {
    _themeSettings = _themeSettings.copyWith(
      colorPreset: preset,
      isCustomColors: false,
    );
    _persistSettings();
    notifyListeners();
  }

  void setCustomColors({Color? background, Color? text}) {
    _themeSettings = _themeSettings.copyWith(
      customBackgroundColor: background ?? _themeSettings.customBackgroundColor,
      customTextColor: text ?? _themeSettings.customTextColor,
      isCustomColors: true,
    );
    _persistSettings();
    notifyListeners();
  }

  // --- Background Image Customization ---

  Future<bool> pickCustomBackgroundImage() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.image,
        allowMultiple: false,
      );
      if (result != null && result.files.isNotEmpty && result.files.single.path != null) {
        final sourcePath = result.files.single.path!;
        final sourceFile = File(sourcePath);
        if (!await sourceFile.exists()) return false;

        // Persist wallpaper into app documents so it survives cache cleanup
        final appDocsDir = await getApplicationDocumentsDirectory();
        final wallpapersDir = Directory(p.join(appDocsDir.path, 'LiReader', 'wallpapers'));
        if (!await wallpapersDir.exists()) {
          await wallpapersDir.create(recursive: true);
        }

        // Clean previous wallpaper files
        try {
          final existing = wallpapersDir.listSync().whereType<File>();
          for (final f in existing) {
            try {
              await f.delete();
            } catch (_) {}
          }
        } catch (_) {}

        final ext = p.extension(sourcePath).toLowerCase();
        final safeExt = ext.isNotEmpty ? ext : '.jpg';
        final permanentPath = p.join(wallpapersDir.path, 'custom_wallpaper$safeExt');
        final permanentFile = File(permanentPath);

        await sourceFile.copy(permanentFile.path);
        if (_isDisposed) return false;

        // Start at 0 degrees so the image orientation matches gallery preview
        _themeSettings = _themeSettings.copyWith(
          backgroundImagePath: permanentFile.path,
          isAssetBackground: false,
          backgroundRotation: 0,
        );
        _persistSettings();
        _safeNotifyListeners();
        return true;
      }
    } catch (e) {
      debugPrint('Error picking background image: $e');
    }
    return false;
  }

  void setBackgroundAsset(String assetPath) {
    _themeSettings = _themeSettings.copyWith(
      backgroundImagePath: assetPath,
      isAssetBackground: true,
      backgroundRotation: 0,
    );
    _persistSettings();
    notifyListeners();
  }

  void rotateBackground() {
    final nextRotation = (_themeSettings.backgroundRotation + 90) % 360;
    _themeSettings = _themeSettings.copyWith(backgroundRotation: nextRotation);
    _persistSettings();
    notifyListeners();
  }

  void rotateBackgroundCounterClockwise() {
    final nextRotation = (_themeSettings.backgroundRotation - 90 + 360) % 360;
    _themeSettings = _themeSettings.copyWith(backgroundRotation: nextRotation);
    _persistSettings();
    notifyListeners();
  }

  void resetBackgroundRotation() {
    _themeSettings = _themeSettings.copyWith(backgroundRotation: 0);
    _persistSettings();
    notifyListeners();
  }

  void setBackgroundRotation(int degrees) {
    _themeSettings = _themeSettings.copyWith(backgroundRotation: degrees % 360);
    _persistSettings();
    notifyListeners();
  }

  void setBackgroundFit(ReaderBackgroundFit fit) {
    _themeSettings = _themeSettings.copyWith(backgroundFit: fit);
    _persistSettings();
    notifyListeners();
  }

  void setBackgroundDimming(double dimming) {
    _themeSettings = _themeSettings.copyWith(backgroundDimming: dimming.clamp(0.0, 0.95));
    _persistSettings();
    notifyListeners();
  }

  void setBackgroundBlur(double blur) {
    _themeSettings = _themeSettings.copyWith(backgroundBlur: blur.clamp(0.0, 20.0));
    _persistSettings();
    notifyListeners();
  }

  void clearBackgroundImage() {
    _themeSettings = _themeSettings.copyWith(
      clearBackgroundImage: true,
      backgroundRotation: 0,
    );
    _persistSettings();
    notifyListeners();
  }

  // --- Highlights ---

  Future<void> addHighlight({
    required String selectedText,
    required int colorValue,
    String? note,
  }) async {
    final highlight = BookHighlight(
      id: _uuid.v4(),
      bookId: book.id,
      chapterIndex: _currentChapterIndex,
      selectedText: selectedText,
      colorValue: colorValue,
      note: note,
      createdAt: DateTime.now(),
    );

    await _dbHelper.insertHighlight(highlight);
    if (_isDisposed) return;
    _highlights.insert(0, highlight);
    _safeNotifyListeners();
  }

  Future<void> deleteHighlight(String id) async {
    await _dbHelper.deleteHighlight(id);
    if (_isDisposed) return;
    _highlights.removeWhere((h) => h.id == id);
    _safeNotifyListeners();
  }

  // --- Bookmarks (1-Tap Ribbon) & Jump-Back Navigation Stack ---

  BookBookmark? get activeBookmarkAtCurrentSpot {
    final isPagedDoc = book.format == BookFormat.pdf || book.format == BookFormat.cbz;
    for (final b in _bookmarks) {
      if (b.chapterIndex != _currentChapterIndex) continue;
      if (isPagedDoc || (b.scrollProgress - _chapterScrollProgress).abs() <= 0.04) {
        return b;
      }
    }
    return null;
  }

  String? _buildCurrentExcerpt() {
    if (book.format == BookFormat.pdf || book.format == BookFormat.cbz) return null;
    final paragraphs = getChapterParagraphs(_currentChapterIndex);
    if (paragraphs.isEmpty) return null;
    final idx = ((paragraphs.length - 1) * _chapterScrollProgress).round().clamp(0, paragraphs.length - 1);
    final raw = paragraphs[idx].trim().replaceAll(RegExp(r'\s+'), ' ');
    if (raw.isEmpty) return null;
    return raw.length > 90 ? '${raw.substring(0, 90)}…' : raw;
  }

  Future<bool> toggleCurrentBookmark() async {
    final existing = activeBookmarkAtCurrentSpot;
    if (existing != null) {
      await deleteBookmark(existing.id);
      return false;
    }
    final bookmark = BookBookmark(
      id: _uuid.v4(),
      bookId: book.id,
      chapterIndex: _currentChapterIndex,
      scrollProgress: _chapterScrollProgress.clamp(0.0, 1.0),
      chapterTitle: currentChapterTitle,
      excerpt: _buildCurrentExcerpt(),
      createdAt: DateTime.now(),
    );
    if (_sessionAutoFlushTimer != null) {
      await _dbHelper.insertBookmark(bookmark);
    }
    if (_isDisposed) return true;
    _bookmarks.insert(0, bookmark);
    _safeNotifyListeners();
    return true;
  }

  Future<void> deleteBookmark(String id) async {
    if (_sessionAutoFlushTimer != null) {
      await _dbHelper.deleteBookmark(id);
    }
    if (_isDisposed) return;
    _bookmarks.removeWhere((b) => b.id == id);
    _safeNotifyListeners();
  }

  void pushReturnPosition() {
    final isPagedDoc = book.format == BookFormat.pdf || book.format == BookFormat.cbz;
    final label = isPagedDoc
        ? 'Стр. ${_currentChapterIndex + 1}'
        : 'Гл. ${_currentChapterIndex + 1} (${(_chapterScrollProgress * 100).round()}%)';

    if (_jumpBackStack.isNotEmpty) {
      final top = _jumpBackStack.last;
      if (top.chapterIndex == _currentChapterIndex &&
          (top.scrollProgress - _chapterScrollProgress).abs() < 0.04) {
        return;
      }
    }
    if (_jumpBackStack.length >= 10) {
      _jumpBackStack.removeAt(0);
    }
    _jumpBackStack.add(ReadingPositionSnapshot(
      chapterIndex: _currentChapterIndex,
      scrollProgress: _chapterScrollProgress,
      label: label,
    ));
    _safeNotifyListeners();
  }

  void dismissJumpBack() {
    if (_jumpBackStack.isEmpty) return;
    _jumpBackStack.clear();
    _safeNotifyListeners();
  }

  ReadingPositionSnapshot? popAndJumpBack() {
    if (_jumpBackStack.isEmpty) return null;
    final snap = _jumpBackStack.removeLast();
    _chapterSavedProgress[snap.chapterIndex] = snap.scrollProgress;
    if (book.format != BookFormat.pdf) {
      setChapter(snap.chapterIndex);
    } else {
      _currentChapterIndex = snap.chapterIndex;
      _chapterScrollProgress = snap.scrollProgress;
      scrollProgressNotifier.value = snap.scrollProgress;
    }
    _positionRestoreToken++;
    positionRestoreNotifier.value = (snap.chapterIndex, snap.scrollProgress, _positionRestoreToken);
    _safeNotifyListeners();
    return snap;
  }

  void jumpToBookmark(BookBookmark bookmark) {
    pushReturnPosition();
    _chapterSavedProgress[bookmark.chapterIndex] = bookmark.scrollProgress;
    if (book.format != BookFormat.pdf) {
      setChapter(bookmark.chapterIndex);
    } else {
      _currentChapterIndex = bookmark.chapterIndex;
      _chapterScrollProgress = bookmark.scrollProgress;
      scrollProgressNotifier.value = bookmark.scrollProgress;
    }
    _positionRestoreToken++;
    positionRestoreNotifier.value = (bookmark.chapterIndex, bookmark.scrollProgress, _positionRestoreToken);
    _safeNotifyListeners();
  }

  // --- Vocabulary / Dictionary ---

  Future<void> saveVocabularyWord({
    required String word,
    required String translation,
    String? phonetic,
    String? definition,
    String sourceLang = 'auto',
    String targetLang = 'ru',
    String? contextSnippet,
  }) async {
    final item = VocabularyItem(
      id: _uuid.v4(),
      word: word.trim(),
      translation: translation.trim(),
      phonetic: phonetic,
      definition: definition,
      sourceLang: sourceLang,
      targetLang: targetLang,
      contextSnippet: contextSnippet,
      bookId: book.id,
      bookTitle: book.title,
      addedAt: DateTime.now(),
    );

    await _dbHelper.insertVocabularyItem(item);
    if (_isDisposed) return;
    _vocabulary.removeWhere((v) => v.word.toLowerCase() == word.trim().toLowerCase());
    _vocabulary.insert(0, item);
    _safeNotifyListeners();
  }

  Future<void> removeVocabularyWord(String id) async {
    await _dbHelper.deleteVocabularyItem(id);
    if (_isDisposed) return;
    _vocabulary.removeWhere((v) => v.id == id);
    _safeNotifyListeners();
  }

  bool isWordInVocabulary(String word) {
    final clean = word.trim().toLowerCase();
    return _vocabulary.any((v) => v.word.toLowerCase() == clean);
  }

  // --- TTS (Text-to-Speech) Audio Reading ---

  List<String> getChapterParagraphs(int chapterIndex) {
    if (_parsedData == null || chapterIndex < 0 || chapterIndex >= _parsedData!.chapters.length) {
      return const [];
    }
    return _paragraphsCache.putIfAbsent(chapterIndex, () {
      final content = _parsedData!.chapters[chapterIndex].content;
      final paragraphs = content
          .split(RegExp(r'\n{2,}'))
          .map((p) => p.trim())
          .where((p) => p.isNotEmpty)
          .toList();
      if (paragraphs.isNotEmpty) return paragraphs;

      return content
          .split('\n')
          .map((p) => p.trim())
          .where((p) => p.isNotEmpty)
          .toList();
    });
  }

  void startTts({int? startParagraph}) {
    final paragraphs = getChapterParagraphs(_currentChapterIndex);
    if (paragraphs.isEmpty) return;

    final resolvedStart = startParagraph ??
        ((paragraphs.length - 1) * _chapterScrollProgress).round().clamp(0, paragraphs.length - 1);

    TtsService.instance.playChapter(
      paragraphs,
      startIndex: resolvedStart,
      bookTitle: book.title,
      chapterTitle: currentChapterTitle,
      onChapterFinished: () {
        if (!_isDisposed && _currentChapterIndex + 1 < totalChapters) {
          setChapter(_currentChapterIndex + 1, resetChapterProgress: true);
          startTts(startParagraph: 0);
        }
      },
    );
    _safeNotifyListeners();
  }

  void stopTts() {
    TtsService.instance.stop();
    _safeNotifyListeners();
  }
}
