import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../../models/book_item.dart';
import '../../models/reader_theme_settings.dart';
import '../../providers/reader_provider.dart';
import '../../services/book_parser_service.dart';
import '../../services/hyphenation_service.dart';
import '../../services/tts_service.dart';
import '../../theme/app_theme.dart';
import 'highlight_context_menu.dart';
import 'quote_card_dialog.dart';
import 'smart_footnote_sheet.dart';
import 'translation_sheet.dart';

class ChapterContentView extends StatefulWidget {
  final int chapterIndex;
  final String title;
  final String content;
  final VoidCallback? onNextChapter;
  final VoidCallback? onPreviousChapter;

  const ChapterContentView({
    super.key,
    required this.chapterIndex,
    required this.title,
    required this.content,
    this.onNextChapter,
    this.onPreviousChapter,
  });

  @override
  State<ChapterContentView> createState() => _ChapterContentViewState();
}

class _ChapterParagraph {
  final int index;
  final String rawText;
  final int charStart;
  final int charEnd;

  const _ChapterParagraph({
    required this.index,
    required this.rawText,
    required this.charStart,
    required this.charEnd,
  });
}

class _PageSlice {
  final int paragraphIndex;
  final String rawText;
  final int charStart;
  final bool isContinuation;
  final bool isHeading;

  const _PageSlice({
    required this.paragraphIndex,
    required this.rawText,
    required this.charStart,
    this.isContinuation = false,
    this.isHeading = false,
  });
}

class _ComputedPage {
  final List<_PageSlice> slices;
  final int firstCharOffset;
  final int lastCharOffset;

  const _ComputedPage({
    required this.slices,
    required this.firstCharOffset,
    required this.lastCharOffset,
  });
}

class _ChapterContentViewState extends State<ChapterContentView> {
  final ScrollController _scrollController = ScrollController();
  PageController? _pagedController;
  final Map<int, List<TapGestureRecognizer>> _paragraphRecognizers = {};

  late final ReaderProvider _reader;

  String? _cachedRawContent;
  String _cachedSanitizedContent = '';
  List<_ChapterParagraph> _cachedParagraphs = const [];

  // Pagination cache
  String _lastPaginationKey = '';
  List<_ComputedPage> _cachedPages = const [];
  int _currentPagedIndex = 0;

  // Selection & tap state
  String _activeSelectedText = '';
  Offset? _pointerDownPos;
  DateTime _pointerDownTime = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastSpanActionTime = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastMenuToggleTime = DateTime.fromMillisecondsSinceEpoch(0);
  int _lastHandledSearchToken = -1;
  int _lastHandledStepNavToken = -1;
  int _lastHandledRestoreToken = -1;

  static final RegExp _footnoteRegex = RegExp(r'\[(?:\*+|\d+|[a-zA-Z0-9_\-]+)\]');

  String _getSanitizedContent() {
    if (_cachedRawContent != widget.content) {
      _cachedRawContent = widget.content;
      _cachedSanitizedContent = BookParserService.sanitizeReadingText(widget.content);
      _cachedParagraphs = _splitIntoParagraphs(_cachedSanitizedContent);
      _lastPaginationKey = '';
    }
    return _cachedSanitizedContent;
  }

  List<_ChapterParagraph> _getParagraphs() {
    _getSanitizedContent();
    return _cachedParagraphs;
  }

  static List<_ChapterParagraph> _splitIntoParagraphs(String sanitized) {
    if (sanitized.isEmpty) return const [];
    final result = <_ChapterParagraph>[];
    final sepRegex = RegExp(r'\n{2,}');
    int start = 0;
    int idx = 0;

    for (final m in sepRegex.allMatches(sanitized)) {
      if (m.start > start) {
        final raw = sanitized.substring(start, m.start).trim();
        if (raw.isNotEmpty) {
          final exactStart = sanitized.indexOf(raw, start);
          final resolvedStart = exactStart != -1 ? exactStart : start;
          result.add(_ChapterParagraph(
            index: idx++,
            rawText: raw,
            charStart: resolvedStart,
            charEnd: resolvedStart + raw.length,
          ));
        }
      }
      start = m.end;
    }

    if (start < sanitized.length) {
      final raw = sanitized.substring(start).trim();
      if (raw.isNotEmpty) {
        final exactStart = sanitized.indexOf(raw, start);
        final resolvedStart = exactStart != -1 ? exactStart : start;
        result.add(_ChapterParagraph(
          index: idx++,
          rawText: raw,
          charStart: resolvedStart,
          charEnd: resolvedStart + raw.length,
        ));
      }
    }

    if (result.isEmpty && sanitized.trim().isNotEmpty) {
      result.add(_ChapterParagraph(
        index: 0,
        rawText: sanitized.trim(),
        charStart: 0,
        charEnd: sanitized.trim().length,
      ));
    }
    return result;
  }

  TapGestureRecognizer _createRecognizerForBucket(int bucketKey, VoidCallback onTap) {
    final recognizer = TapGestureRecognizer()
      ..onTap = () {
        _lastSpanActionTime = DateTime.now();
        onTap();
      };
    _paragraphRecognizers.putIfAbsent(bucketKey, () => []).add(recognizer);
    return recognizer;
  }

  void _disposeBucketRecognizers(int bucketKey) {
    final list = _paragraphRecognizers.remove(bucketKey);
    if (list != null) {
      for (final r in list) {
        r.dispose();
      }
    }
  }

  void _disposeAllRecognizers() {
    for (final list in _paragraphRecognizers.values) {
      for (final r in list) {
        r.dispose();
      }
    }
    _paragraphRecognizers.clear();
  }

  @override
  void initState() {
    super.initState();
    _reader = context.read<ReaderProvider>();
    _scrollController.addListener(_onScroll);
    TtsService.instance.currentParagraphNotifier.addListener(_onTtsParagraphChanged);
    _reader.searchJumpNotifier.addListener(_onSearchJumpRequested);
    _reader.positionRestoreNotifier.addListener(_onPositionRestoreRequested);
    _reader.stepNavigationNotifier.addListener(_onStepNavigationRequested);

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _restoreInitialPosition();
    });
  }

  void _restoreInitialPosition() {
    final jump = _reader.searchJumpNotifier.value;
    if (jump != null && jump.$1 == widget.chapterIndex) {
      _lastHandledSearchToken = jump.$3;
      _jumpToCharOffset(jump.$2, animate: false);
      return;
    }

    final saved = _reader.getSavedChapterProgress(widget.chapterIndex);
    if (_reader.themeSettings.layoutMode == ReaderLayoutMode.scroll) {
      if (saved > 0 && _scrollController.hasClients) {
        final max = _scrollController.position.maxScrollExtent;
        if (max > 0) {
          final target = saved <= 1.0 ? (saved * max).clamp(0.0, max) : saved.clamp(0.0, max);
          _scrollController.jumpTo(target);
        }
      }
    }
  }

  void _onSearchJumpRequested() {
    if (!mounted) return;
    final jump = _reader.searchJumpNotifier.value;
    if (jump == null || jump.$1 != widget.chapterIndex || jump.$3 == _lastHandledSearchToken) {
      return;
    }
    _lastHandledSearchToken = jump.$3;
    _jumpToCharOffset(jump.$2, animate: true);
  }

  void _onPositionRestoreRequested() {
    if (!mounted) return;
    final req = _reader.positionRestoreNotifier.value;
    if (req == null || req.$1 != widget.chapterIndex || req.$3 == _lastHandledRestoreToken) {
      return;
    }
    _lastHandledRestoreToken = req.$3;
    final frac = req.$2.clamp(0.0, 1.0);

    if (_reader.themeSettings.layoutMode == ReaderLayoutMode.paged && _cachedPages.isNotEmpty) {
      final targetPage = ((_cachedPages.length - 1) * frac).round().clamp(0, _cachedPages.length - 1);
      _goToPagedIndex(targetPage, animate: true);
      return;
    }

    if (!_scrollController.hasClients) return;
    final max = _scrollController.position.maxScrollExtent;
    if (max <= 0) return;
    _scrollController.animateTo(
      (frac * max).clamp(0.0, max),
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOutCubic,
    );
  }

  void _jumpToCharOffset(int charOffset, {required bool animate}) {
    final sanitized = _getSanitizedContent();
    if (sanitized.isEmpty) return;

    if (_reader.themeSettings.layoutMode == ReaderLayoutMode.paged && _cachedPages.isNotEmpty) {
      int targetPage = 0;
      for (int i = 0; i < _cachedPages.length; i++) {
        if (charOffset >= _cachedPages[i].firstCharOffset && charOffset <= _cachedPages[i].lastCharOffset + 2) {
          targetPage = i;
          break;
        }
        if (_cachedPages[i].firstCharOffset <= charOffset) {
          targetPage = i;
        }
      }
      _goToPagedIndex(targetPage, animate: animate);
      return;
    }

    if (!_scrollController.hasClients) return;
    final max = _scrollController.position.maxScrollExtent;
    if (max <= 0) return;

    final frac = (charOffset / sanitized.length).clamp(0.0, 1.0);
    final viewport = _scrollController.position.viewportDimension;
    final rawTarget = (frac * (max + viewport * 0.5)) - viewport * 0.25;
    final target = rawTarget.clamp(0.0, max);

    if (animate) {
      _scrollController.animateTo(
        target,
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeOutCubic,
      );
    } else {
      _scrollController.jumpTo(target);
    }
  }

  void _onScroll() {
    if (_reader.themeSettings.layoutMode != ReaderLayoutMode.scroll) return;
    if (_scrollController.hasClients && _reader.currentChapterIndex == widget.chapterIndex) {
      final max = _scrollController.position.maxScrollExtent;
      final frac = max > 0 ? (_scrollController.offset / max).clamp(0.0, 1.0) : 1.0;
      _reader.saveScrollProgress(_scrollController.offset, fractional: frac);
    }
  }

  void _onTtsParagraphChanged() {
    if (!mounted || _reader.currentChapterIndex != widget.chapterIndex) return;

    final currentPIdx = TtsService.instance.currentParagraphIndex;
    if (currentPIdx < 0) return;

    final paragraphs = _getParagraphs();
    if (currentPIdx >= paragraphs.length) return;
    final targetChar = paragraphs[currentPIdx].charStart;
    _jumpToCharOffset(targetChar, animate: true);
  }

  void _onStepNavigationRequested() {
    if (!mounted || _reader.currentChapterIndex != widget.chapterIndex) return;
    final event = _reader.stepNavigationNotifier.value;
    if (event == null || event.$2 == _lastHandledStepNavToken) return;
    _lastHandledStepNavToken = event.$2;

    final dir = event.$1;
    if (_reader.themeSettings.layoutMode == ReaderLayoutMode.paged) {
      _goToPagedIndex(_currentPagedIndex + dir);
      return;
    }

    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    final max = pos.maxScrollExtent;
    final curr = _scrollController.offset;
    final step = (pos.viewportDimension * 0.85).clamp(120.0, 1400.0);

    if (dir > 0) {
      if (curr >= max - 6.0) {
        widget.onNextChapter?.call();
      } else {
        _scrollController.animateTo(
          (curr + step).clamp(0.0, max),
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        );
      }
    } else {
      if (curr <= 6.0) {
        widget.onPreviousChapter?.call();
      } else {
        _scrollController.animateTo(
          (curr - step).clamp(0.0, max),
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        );
      }
    }
  }

  @override
  void dispose() {
    _reader.stepNavigationNotifier.removeListener(_onStepNavigationRequested);
    _reader.positionRestoreNotifier.removeListener(_onPositionRestoreRequested);
    _reader.searchJumpNotifier.removeListener(_onSearchJumpRequested);
    TtsService.instance.currentParagraphNotifier.removeListener(_onTtsParagraphChanged);
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _pagedController?.dispose();
    _disposeAllRecognizers();
    super.dispose();
  }

  void _handleCenterMenuToggle() {
    _reader.registerUserActivity();
    final now = DateTime.now();
    if (now.difference(_lastSpanActionTime).inMilliseconds < 280) return;
    if (_activeSelectedText.trim().isNotEmpty) return;
    if (now.difference(_lastMenuToggleTime).inMilliseconds > 260) {
      _lastMenuToggleTime = now;
      _reader.toggleMenu();
    }
  }

  bool _shouldShowChapterHeader(String sanitizedContent) {
    final trimmedTitle = widget.title.trim().toLowerCase();
    if (trimmedTitle.isEmpty) return false;
    return !sanitizedContent.trimLeft().toLowerCase().startsWith(trimmedTitle);
  }

  bool _shouldIndentParagraph(String text, ReaderThemeSettings settings) {
    if (settings.firstLineIndent <= 0.5) return false;
    if (settings.textAlign == TextAlign.center) return false;
    final t = text.trim();
    if (t.isEmpty) return false;
    if (t == '* * *' || t == '***' || t == '---' || t == '• • •') return false;
    return true;
  }

  // --- Shared Dialogs for Notes & Highlight Actions ---

  void _showAddNoteDialog(BuildContext context, String rawSelectedText, ReaderProvider reader) {
    final text = HyphenationService.stripSoftHyphens(rawSelectedText).trim();
    if (text.isEmpty) return;
    final noteController = TextEditingController();
    int selectedColor = AppTheme.highlightColors.first.toARGB32();

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: const Text('Заметка к фрагменту', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Color(selectedColor).withValues(alpha: 0.3),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  text.length > 120 ? '${text.substring(0, 120)}...' : text,
                  style: const TextStyle(fontSize: 13, fontStyle: FontStyle.italic),
                ),
              ),
              const SizedBox(height: 16),
              const Text('Цвет маркера:', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
              const SizedBox(height: 8),
              Row(
                children: AppTheme.highlightColors.map((c) {
                  final isSelected = c.toARGB32() == selectedColor;
                  return InkWell(
                    onTap: () => setDialogState(() => selectedColor = c.toARGB32()),
                    child: Container(
                      margin: const EdgeInsets.only(right: 8),
                      width: 24,
                      height: 24,
                      decoration: BoxDecoration(
                        color: c,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: isSelected ? Colors.black : Colors.black12,
                          width: isSelected ? 2 : 1,
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: noteController,
                maxLines: 3,
                decoration: InputDecoration(
                  hintText: 'Введите ваши мысли или комментарий...',
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Отмена'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: AppTheme.primaryPinkDark),
              onPressed: () async {
                await reader.addHighlight(
                  selectedText: text,
                  colorValue: selectedColor,
                  note: noteController.text.trim().isEmpty ? null : noteController.text.trim(),
                );
                if (ctx.mounted) Navigator.pop(ctx);
              },
              child: const Text('Сохранить'),
            ),
          ],
        ),
      ),
    );
  }

  void _showHighlightActionSheet(
    BuildContext context,
    BookHighlight highlight,
    ReaderProvider reader,
  ) {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 14,
                    height: 14,
                    decoration: BoxDecoration(
                      color: Color(highlight.colorValue),
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 8),
                  const Text('Выделенный фрагмент', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                  const Spacer(),
                  IconButton(
                    icon: const Icon(Icons.delete_outline, color: Colors.redAccent),
                    tooltip: 'Удалить маркер',
                    onPressed: () {
                      reader.deleteHighlight(highlight.id);
                      Navigator.pop(ctx);
                    },
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Color(highlight.colorValue).withValues(alpha: 0.25),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  highlight.selectedText,
                  style: const TextStyle(fontSize: 13, height: 1.4),
                ),
              ),
              if (highlight.note != null && highlight.note!.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text('Заметка: ${highlight.note}', style: const TextStyle(fontStyle: FontStyle.italic)),
              ],
              const SizedBox(height: 16),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    icon: const Icon(Icons.g_translate_rounded, size: 16, color: AppTheme.primaryPinkDark),
                    label: const Text('Перевод'),
                    onPressed: () {
                      Navigator.pop(ctx);
                      TranslationSheet.show(
                        context,
                        text: highlight.selectedText.trim(),
                        reader: reader,
                      );
                    },
                  ),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.auto_awesome_rounded, size: 16, color: AppTheme.primaryPinkDark),
                    label: const Text('Цитата ✨'),
                    onPressed: () {
                      Navigator.pop(ctx);
                      QuoteCardDialog.show(
                        context,
                        quoteText: highlight.selectedText.trim(),
                        bookTitle: reader.book.title,
                        author: reader.book.author,
                        themeSettings: reader.themeSettings,
                      );
                    },
                  ),
                  TextButton.icon(
                    icon: const Icon(Icons.copy_rounded, size: 16),
                    label: const Text('Копировать'),
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: highlight.selectedText));
                      Navigator.pop(ctx);
                    },
                  ),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(backgroundColor: AppTheme.primaryPinkDark),
                    icon: const Icon(Icons.edit_note, size: 18),
                    label: const Text('Заметка / Цвет'),
                    onPressed: () {
                      Navigator.pop(ctx);
                      _showAddNoteDialog(context, highlight.selectedText, reader);
                    },
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  // --- Rich Paragraph Span Builder (Hyphenation + Footnotes + Highlights + Search + TTS) ---

  String _formatDisplaySegment(String rawSegment, bool enableHyphenation) {
    return enableHyphenation ? HyphenationService.hyphenateText(rawSegment) : rawSegment;
  }

  List<InlineSpan> _buildFootnoteAwareSpans(
    String rawSegment,
    Color baseTextColor,
    ReaderProvider reader,
    BuildContext context,
    int recognizerBucket,
    bool enableHyphenation,
  ) {
    if (rawSegment.isEmpty) return const [];
    final hasFootnotes = reader.parsedData != null && reader.parsedData!.footnotes.isNotEmpty;
    if (!hasFootnotes) {
      return [
        TextSpan(
          text: _formatDisplaySegment(rawSegment, enableHyphenation),
          style: TextStyle(color: baseTextColor),
        ),
      ];
    }

    final matches = _footnoteRegex.allMatches(rawSegment).toList();
    if (matches.isEmpty) {
      return [
        TextSpan(
          text: _formatDisplaySegment(rawSegment, enableHyphenation),
          style: TextStyle(color: baseTextColor),
        ),
      ];
    }

    final result = <InlineSpan>[];
    int cursor = 0;

    for (final m in matches) {
      final marker = m.group(0)!;
      final fnContent = reader.getFootnote(marker);
      if (fnContent != null) {
        if (m.start > cursor) {
          result.add(TextSpan(
            text: _formatDisplaySegment(rawSegment.substring(cursor, m.start), enableHyphenation),
            style: TextStyle(color: baseTextColor),
          ));
        }

        result.add(TextSpan(
          text: marker,
          style: const TextStyle(
            color: AppTheme.primaryPinkDark,
            fontWeight: FontWeight.bold,
          ),
          recognizer: _createRecognizerForBucket(recognizerBucket, () {
            SmartFootnoteSheet.show(
              context,
              title: 'Сноска $marker',
              content: fnContent,
              backgroundColor: reader.themeSettings.activeBackground,
              textColor: reader.themeSettings.activeText,
            );
          }),
        ));

        cursor = m.end;
      }
    }

    if (cursor < rawSegment.length) {
      result.add(TextSpan(
        text: _formatDisplaySegment(rawSegment.substring(cursor), enableHyphenation),
        style: TextStyle(color: baseTextColor),
      ));
    }

    return result;
  }

  List<InlineSpan> _buildParagraphSpans({
    required BuildContext context,
    required String paragraphRawText,
    required int paragraphIndex,
    required int paragraphCharStart,
    required List<BookHighlight> chapterHighlights,
    required Color baseTextColor,
    required ReaderProvider reader,
    required int activeTtsParagraphIndex,
    required bool withFirstLineIndent,
    required int recognizerBucket,
  }) {
    _disposeBucketRecognizers(recognizerBucket);

    final settings = reader.themeSettings;
    final enableHyphenation = settings.enableHyphenation;
    final spans = <InlineSpan>[];

    if (withFirstLineIndent && _shouldIndentParagraph(paragraphRawText, settings)) {
      spans.add(WidgetSpan(
        alignment: PlaceholderAlignment.baseline,
        baseline: TextBaseline.alphabetic,
        child: SizedBox(width: settings.firstLineIndent),
      ));
    }

    final isTtsActiveParagraph = (TtsService.instance.isPlaying || TtsService.instance.isPaused) &&
        reader.currentChapterIndex == widget.chapterIndex &&
        activeTtsParagraphIndex == paragraphIndex;

    final intervals = <_HighlightInterval>[];

    if (isTtsActiveParagraph) {
      intervals.add(_HighlightInterval(
        start: 0,
        end: paragraphRawText.length,
        highlight: BookHighlight(
          id: 'tts_active_highlight',
          bookId: reader.book.id,
          chapterIndex: widget.chapterIndex,
          selectedText: paragraphRawText,
          colorValue: 0x4DFF4081,
          createdAt: DateTime.now(),
        ),
      ));
    }

    // Active search match overlapping this paragraph
    final activeSearch = reader.currentSearchResult;
    if (activeSearch != null &&
        activeSearch.chapterIndex == widget.chapterIndex &&
        reader.searchQuery.isNotEmpty) {
      final localStart = activeSearch.matchCharOffset - paragraphCharStart;
      final localEnd = localStart + reader.searchQuery.length;
      if (localEnd > 0 && localStart < paragraphRawText.length) {
        final clampedStart = localStart.clamp(0, paragraphRawText.length);
        final clampedEnd = localEnd.clamp(0, paragraphRawText.length);
        if (clampedEnd > clampedStart) {
          intervals.add(_HighlightInterval(
            start: clampedStart,
            end: clampedEnd,
            highlight: BookHighlight(
              id: 'search_active_highlight',
              bookId: reader.book.id,
              chapterIndex: widget.chapterIndex,
              selectedText: paragraphRawText.substring(clampedStart, clampedEnd),
              colorValue: 0x88FFB300,
              createdAt: DateTime.now(),
            ),
          ));
        }
      }
    }

    // User highlights inside this paragraph
    for (final h in chapterHighlights) {
      final needle = h.selectedText.trim();
      if (needle.isEmpty) continue;
      int searchFrom = 0;
      while (true) {
        final found = paragraphRawText.indexOf(needle, searchFrom);
        if (found == -1) break;
        intervals.add(_HighlightInterval(
          start: found,
          end: found + needle.length,
          highlight: h,
        ));
        searchFrom = found + needle.length;
      }
    }

    if (intervals.isEmpty) {
      spans.addAll(_buildFootnoteAwareSpans(
        paragraphRawText,
        baseTextColor,
        reader,
        context,
        recognizerBucket,
        enableHyphenation,
      ));
      return spans;
    }

    intervals.sort((a, b) => a.start.compareTo(b.start));
    int cursor = 0;

    for (final interval in intervals) {
      if (interval.start < cursor) continue;
      if (interval.start > cursor) {
        spans.addAll(_buildFootnoteAwareSpans(
          paragraphRawText.substring(cursor, interval.start),
          baseTextColor,
          reader,
          context,
          recognizerBucket,
          enableHyphenation,
        ));
      }

      final isTts = interval.highlight.id == 'tts_active_highlight';
      final isSearch = interval.highlight.id == 'search_active_highlight';
      final isTransient = isTts || isSearch;
      final segmentRaw = paragraphRawText.substring(interval.start, interval.end);

      spans.add(TextSpan(
        text: _formatDisplaySegment(segmentRaw, enableHyphenation),
        style: TextStyle(
          color: isTts ? baseTextColor : Colors.black87,
          backgroundColor: Color(interval.highlight.colorValue),
          fontWeight: isTransient ? FontWeight.w700 : FontWeight.w500,
        ),
        recognizer: isTransient
            ? null
            : _createRecognizerForBucket(recognizerBucket, () {
                _showHighlightActionSheet(context, interval.highlight, reader);
              }),
      ));

      cursor = interval.end;
    }

    if (cursor < paragraphRawText.length) {
      spans.addAll(_buildFootnoteAwareSpans(
        paragraphRawText.substring(cursor),
        baseTextColor,
        reader,
        context,
        recognizerBucket,
        enableHyphenation,
      ));
    }

    return spans;
  }

  Widget _buildSelectionToolbar(
    BuildContext context,
    SelectableRegionState selectableRegionState,
    ReaderProvider reader,
    String sanitizedContent,
  ) {
    final selectedText = HyphenationService.stripSoftHyphens(_activeSelectedText).trim();
    if (selectedText.isEmpty) {
      return const SizedBox.shrink();
    }

    return AdaptiveTextSelectionToolbar(
      anchors: selectableRegionState.contextMenuAnchors,
      children: [
        HighlightToolbar(
          onColorSelected: (colorVal) async {
            await reader.addHighlight(
              selectedText: selectedText,
              colorValue: colorVal,
            );
            selectableRegionState.hideToolbar();
            selectableRegionState.clearSelection();
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('Фрагмент подсвечен маркером'),
                  duration: Duration(milliseconds: 900),
                ),
              );
            }
          },
          onAddNote: () {
            final captured = selectedText;
            selectableRegionState.hideToolbar();
            selectableRegionState.clearSelection();
            _showAddNoteDialog(context, captured, reader);
          },
          onCopy: () {
            Clipboard.setData(ClipboardData(text: selectedText));
            selectableRegionState.hideToolbar();
            selectableRegionState.clearSelection();
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('Скопировано в буфер обмена'),
                  duration: Duration(milliseconds: 900),
                ),
              );
            }
          },
          onShareQuote: () {
            final captured = selectedText;
            selectableRegionState.hideToolbar();
            selectableRegionState.clearSelection();
            QuoteCardDialog.show(
              context,
              quoteText: captured,
              bookTitle: reader.book.title,
              author: reader.book.author,
              themeSettings: reader.themeSettings,
            );
          },
          onTranslate: () {
            final captured = selectedText;
            selectableRegionState.hideToolbar();
            selectableRegionState.clearSelection();

            String? snippet;
            final foundIdx = sanitizedContent.indexOf(captured);
            if (foundIdx != -1) {
              final startContext = (foundIdx - 80).clamp(0, sanitizedContent.length);
              final endContext = (foundIdx + captured.length + 80).clamp(0, sanitizedContent.length);
              final rawSnippet = sanitizedContent.substring(startContext, endContext).trim();
              if (rawSnippet.isNotEmpty) snippet = '...$rawSnippet...';
            }

            TranslationSheet.show(
              context,
              text: captured,
              contextSnippet: snippet,
              reader: reader,
            );
          },
          onSpeakFromHere: () {
            final captured = selectedText;
            selectableRegionState.hideToolbar();
            selectableRegionState.clearSelection();

            int targetParaIdx = 0;
            final paragraphs = _getParagraphs();
            for (final p in paragraphs) {
              if (p.rawText.contains(captured)) {
                targetParaIdx = p.index;
                break;
              }
            }
            if (targetParaIdx == 0) {
              final charIdx = sanitizedContent.indexOf(captured);
              if (charIdx > 0) {
                for (final p in paragraphs) {
                  if (charIdx >= p.charStart && charIdx <= p.charEnd) {
                    targetParaIdx = p.index;
                    break;
                  }
                }
              }
            }
            reader.startTts(startParagraph: targetParaIdx);
          },
        ),
      ],
    );
  }

  // --- Mode 1 (Default): Fast Virtualized Vertical Scroll by Paragraphs ---

  Widget _buildVirtualizedScrollView(
    BuildContext context,
    ReaderProvider reader,
    ReaderThemeSettings settings,
    String sanitizedContent,
    List<_ChapterParagraph> paragraphs,
    List<BookHighlight> chapterHighlights,
  ) {
    final showHeader = _shouldShowChapterHeader(sanitizedContent);
    final headerOffset = showHeader ? 1 : 0;
    final totalItems = headerOffset + paragraphs.length + 1; // +1 for bottom chapter navigation card
    final baseStyle = TextStyle(
      fontFamily: settings.effectiveFontFamily,
      fontSize: settings.fontSize,
      height: settings.lineHeight,
      letterSpacing: settings.letterSpacing,
      color: settings.activeText,
    );

    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (e) {
        _pointerDownPos = e.position;
        _pointerDownTime = DateTime.now();
      },
      onPointerUp: (e) {
        final down = _pointerDownPos;
        if (down != null) {
          final dist = (e.position - down).distance;
          final elapsed = DateTime.now().difference(_pointerDownTime).inMilliseconds;
          if (dist < 12.0 && elapsed < 320) {
            // Delay slightly so span recognizer or selection clear runs first
            Future.delayed(const Duration(milliseconds: 40), () {
              if (mounted) _handleCenterMenuToggle();
            });
          }
        }
      },
      child: SelectionArea(
        onSelectionChanged: (SelectedContent? content) {
          _activeSelectedText = content?.plainText ?? '';
        },
        contextMenuBuilder: (ctx, selectableState) =>
            _buildSelectionToolbar(ctx, selectableState, reader, sanitizedContent),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 860),
            child: Scrollbar(
              controller: _scrollController,
              child: ValueListenableBuilder<int>(
                valueListenable: TtsService.instance.currentParagraphNotifier,
                builder: (context, activePIdx, _) {
                  return ListView.builder(
                    controller: _scrollController,
                    physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
                    cacheExtent: 900,
                    padding: EdgeInsets.only(
                      left: settings.horizontalPadding,
                      right: settings.horizontalPadding,
                      top: MediaQuery.paddingOf(context).top + 20,
                      bottom: 84,
                    ),
                    itemCount: totalItems,
                    itemBuilder: (ctx, itemIdx) {
                      if (showHeader && itemIdx == 0) {
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 24),
                          child: Text(
                            widget.title,
                            textAlign: settings.textAlign == TextAlign.justify ? TextAlign.left : settings.textAlign,
                            style: TextStyle(
                              fontFamily: settings.effectiveFontFamily,
                              fontSize: settings.fontSize * 1.35,
                              fontWeight: FontWeight.bold,
                              letterSpacing: settings.letterSpacing,
                              color: AppTheme.primaryPinkDark,
                            ),
                          ),
                        );
                      }

                      final pIdx = itemIdx - headerOffset;
                      if (pIdx >= paragraphs.length) {
                        return _buildBottomChapterNavCard(settings);
                      }

                      final para = paragraphs[pIdx];
                      return Padding(
                        padding: EdgeInsets.only(bottom: settings.paragraphSpacing),
                        child: Text.rich(
                          TextSpan(
                            children: _buildParagraphSpans(
                              context: ctx,
                              paragraphRawText: para.rawText,
                              paragraphIndex: para.index,
                              paragraphCharStart: para.charStart,
                              chapterHighlights: chapterHighlights,
                              baseTextColor: settings.activeText,
                              reader: reader,
                              activeTtsParagraphIndex: activePIdx,
                              withFirstLineIndent: true,
                              recognizerBucket: para.index,
                            ),
                          ),
                          textAlign: settings.textAlign,
                          style: baseStyle,
                        ),
                      );
                    },
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBottomChapterNavCard(ReaderThemeSettings settings) {
    return Padding(
      padding: const EdgeInsets.only(top: 24, bottom: 20),
      child: SelectionContainer.disabled(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
          decoration: BoxDecoration(
            color: settings.hasBackgroundImage
                ? Colors.black.withValues(alpha: 0.35)
                : (settings.activeBackground == const Color(0xFF0F0E0F) ||
                        settings.activeBackground == const Color(0xFF242023)
                    ? Colors.white.withValues(alpha: 0.05)
                    : Colors.black.withValues(alpha: 0.03)),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: settings.activeText.withValues(alpha: 0.12),
              width: 1,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              if (widget.onPreviousChapter != null)
                TextButton.icon(
                  style: TextButton.styleFrom(
                    foregroundColor: settings.activeText.withValues(alpha: 0.8),
                  ),
                  icon: const Icon(Icons.arrow_back_rounded, size: 18),
                  label: const Text('Предыдущая глава', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                  onPressed: widget.onPreviousChapter,
                )
              else
                const SizedBox.shrink(),
              if (widget.onNextChapter != null)
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: AppTheme.primaryPinkDark,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  ),
                  icon: const Icon(Icons.arrow_forward_rounded, size: 18),
                  label: const Text('Следующая глава', style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold)),
                  onPressed: widget.onNextChapter,
                )
              else
                Text(
                  'Конец книги',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                    color: settings.activeText.withValues(alpha: 0.5),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  // --- Mode 2 (Optional): Classic Book Pagination ("Стр. X из Y") ---

  List<_ComputedPage> _computePages({
    required String sanitizedContent,
    required List<_ChapterParagraph> paragraphs,
    required ReaderThemeSettings settings,
    required double maxTextWidth,
    required double maxPageHeight,
    required TextScaler textScaler,
  }) {
    final safeWidth = maxTextWidth.clamp(120.0, 860.0);
    final safeHeight = maxPageHeight.clamp(140.0, 4000.0);
    final key = '${widget.chapterIndex}|${sanitizedContent.length}|'
        '${safeWidth.toStringAsFixed(1)}|${safeHeight.toStringAsFixed(1)}|'
        '${settings.effectiveFontFamily}|${settings.fontSize}|${settings.lineHeight}|'
        '${settings.letterSpacing}|${settings.paragraphSpacing}|${settings.firstLineIndent}|'
        '${settings.enableHyphenation}|${settings.textAlign.name}';

    if (_lastPaginationKey == key && _cachedPages.isNotEmpty) {
      return _cachedPages;
    }

    final baseStyle = TextStyle(
      fontFamily: settings.effectiveFontFamily,
      fontSize: settings.fontSize,
      height: settings.lineHeight,
      letterSpacing: settings.letterSpacing,
    );
    final headingStyle = TextStyle(
      fontFamily: settings.effectiveFontFamily,
      fontSize: settings.fontSize * 1.35,
      fontWeight: FontWeight.bold,
      letterSpacing: settings.letterSpacing,
    );

    final painter = TextPainter(
      textDirection: TextDirection.ltr,
      textAlign: settings.textAlign,
      textScaler: textScaler,
    );

    final pages = <_ComputedPage>[];
    var currentSlices = <_PageSlice>[];
    double usedHeight = 0.0;
    int pageFirstChar = 0;
    int pageLastChar = 0;

    void flushPage() {
      if (currentSlices.isEmpty) return;
      pages.add(_ComputedPage(
        slices: List.unmodifiable(currentSlices),
        firstCharOffset: pageFirstChar,
        lastCharOffset: pageLastChar,
      ));
      currentSlices = <_PageSlice>[];
      usedHeight = 0.0;
    }

    if (_shouldShowChapterHeader(sanitizedContent)) {
      painter.text = TextSpan(text: widget.title, style: headingStyle);
      painter.layout(maxWidth: safeWidth);
      final h = painter.height + 20.0;
      currentSlices.add(_PageSlice(
        paragraphIndex: -1,
        rawText: widget.title,
        charStart: 0,
        isHeading: true,
      ));
      usedHeight += h;
    }

    for (final para in paragraphs) {
      String remainingRaw = para.rawText;
      int sliceCharStart = para.charStart;
      bool isCont = false;

      while (remainingRaw.isNotEmpty) {
        final displayStr = _formatDisplaySegment(remainingRaw, settings.enableHyphenation);
        final shouldIndent = !isCont && _shouldIndentParagraph(remainingRaw, settings);
        final indentPad = shouldIndent ? '    ' : '';

        painter.text = TextSpan(text: '$indentPad$displayStr', style: baseStyle);
        painter.layout(maxWidth: safeWidth);
        final fullParaHeight = painter.height;
        final available = safeHeight - usedHeight;

        if (fullParaHeight <= available || (currentSlices.isEmpty && fullParaHeight <= safeHeight * 1.05)) {
          if (currentSlices.isEmpty) pageFirstChar = sliceCharStart;
          currentSlices.add(_PageSlice(
            paragraphIndex: para.index,
            rawText: remainingRaw,
            charStart: sliceCharStart,
            isContinuation: isCont,
          ));
          pageLastChar = sliceCharStart + remainingRaw.length;
          usedHeight += fullParaHeight + settings.paragraphSpacing;
          break;
        }

        final lineHeightPx = settings.fontSize * settings.lineHeight;
        if (available < lineHeightPx * 1.7 && currentSlices.isNotEmpty) {
          flushPage();
          continue;
        }

        // Split oversized paragraph across page boundary cleanly at a whitespace boundary
        final pos = painter.getPositionForOffset(Offset(safeWidth, available - 4.0));
        int displayCut = pos.offset - indentPad.length;
        if (displayCut <= 0) {
          if (currentSlices.isNotEmpty) {
            flushPage();
            continue;
          }
          displayCut = (displayStr.length ~/ 2).clamp(1, displayStr.length);
        }

        // Map cut index back to raw string without soft hyphens
        final prefixDisplay = displayStr.substring(0, displayCut.clamp(1, displayStr.length));
        int rawCut = HyphenationService.stripSoftHyphens(prefixDisplay).length.clamp(1, remainingRaw.length);

        if (rawCut < remainingRaw.length) {
          final lastSpace = remainingRaw.lastIndexOf(RegExp(r'\s'), rawCut);
          if (lastSpace > 20) {
            rawCut = lastSpace;
          }
        }

        final headRaw = remainingRaw.substring(0, rawCut).trimRight();
        final tailRaw = remainingRaw.substring(rawCut).trimLeft();

        if (headRaw.isEmpty) {
          if (currentSlices.isNotEmpty) {
            flushPage();
            continue;
          }
          break;
        }

        if (currentSlices.isEmpty) pageFirstChar = sliceCharStart;
        currentSlices.add(_PageSlice(
          paragraphIndex: para.index,
          rawText: headRaw,
          charStart: sliceCharStart,
          isContinuation: isCont,
        ));
        pageLastChar = sliceCharStart + headRaw.length;
        flushPage();

        final consumed = remainingRaw.length - tailRaw.length;
        sliceCharStart += consumed;
        remainingRaw = tailRaw;
        isCont = true;
      }
    }

    flushPage();

    if (pages.isEmpty) {
      pages.add(_ComputedPage(
        slices: [
          _PageSlice(paragraphIndex: 0, rawText: sanitizedContent, charStart: 0),
        ],
        firstCharOffset: 0,
        lastCharOffset: sanitizedContent.length,
      ));
    }

    final wasFirstPagination = _lastPaginationKey.isEmpty;
    _lastPaginationKey = key;
    _cachedPages = pages;

    // Sync current page index with saved fractional chapter progress
    final savedFrac = _reader.getSavedChapterProgress(widget.chapterIndex);
    final normalizedFrac = savedFrac <= 1.0 ? savedFrac.clamp(0.0, 1.0) : 0.0;
    final targetIdx = ((pages.length - 1) * normalizedFrac).round().clamp(0, pages.length - 1);
    _currentPagedIndex = targetIdx;

    if (_pagedController == null) {
      _pagedController = PageController(initialPage: _currentPagedIndex);
    } else if (!wasFirstPagination && _pagedController!.hasClients) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _pagedController != null && _pagedController!.hasClients) {
          _pagedController!.jumpToPage(_currentPagedIndex.clamp(0, _cachedPages.length - 1));
        }
      });
    }

    if (_reader.currentChapterIndex == widget.chapterIndex) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _reader.currentChapterIndex == widget.chapterIndex) {
          _reader.pagedInfoNotifier.value = (_currentPagedIndex + 1, pages.length);
        }
      });
    }

    return pages;
  }

  void _goToPagedIndex(int newIndex, {bool animate = true}) {
    if (_cachedPages.isEmpty) return;
    if (newIndex < 0) {
      widget.onPreviousChapter?.call();
      return;
    }
    if (newIndex >= _cachedPages.length) {
      widget.onNextChapter?.call();
      return;
    }
    if (_pagedController != null && _pagedController!.hasClients) {
      if (animate) {
        _pagedController!.animateToPage(
          newIndex,
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
        );
      } else {
        _pagedController!.jumpToPage(newIndex);
      }
    }
  }

  Widget _buildPagedBookView(
    BuildContext context,
    ReaderProvider reader,
    ReaderThemeSettings settings,
    String sanitizedContent,
    List<_ChapterParagraph> paragraphs,
    List<BookHighlight> chapterHighlights,
  ) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final topPad = MediaQuery.paddingOf(context).top + 18.0;
        final bottomPad = MediaQuery.paddingOf(context).bottom + 34.0;
        final constrainedCardWidth = constraints.maxWidth.clamp(0.0, 860.0);
        final textWidth = constrainedCardWidth - settings.horizontalPadding * 2;
        final textHeight = constraints.maxHeight - topPad - bottomPad;

        final pages = _computePages(
          sanitizedContent: sanitizedContent,
          paragraphs: paragraphs,
          settings: settings,
          maxTextWidth: textWidth,
          maxPageHeight: textHeight,
          textScaler: MediaQuery.textScalerOf(context),
        );

        final baseStyle = TextStyle(
          fontFamily: settings.effectiveFontFamily,
          fontSize: settings.fontSize,
          height: settings.lineHeight,
          letterSpacing: settings.letterSpacing,
          color: settings.activeText,
        );

        return Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (e) {
            _pointerDownPos = e.position;
            _pointerDownTime = DateTime.now();
          },
          onPointerUp: (e) {
            final down = _pointerDownPos;
            if (down == null) return;
            final dist = (e.position - down).distance;
            final elapsed = DateTime.now().difference(_pointerDownTime).inMilliseconds;
            if (dist >= 12.0 || elapsed >= 320) return;

            final screenW = constraints.maxWidth;
            final dx = e.localPosition.dx;
            Future.delayed(const Duration(milliseconds: 40), () {
              if (!mounted) return;
              if ( DateTime.now().difference(_lastSpanActionTime).inMilliseconds < 280) return;
              if (_activeSelectedText.trim().isNotEmpty) return;

              if (dx < screenW * 0.26) {
                reader.registerUserActivity();
                _goToPagedIndex(_currentPagedIndex - 1);
              } else if (dx > screenW * 0.74) {
                reader.registerUserActivity();
                _goToPagedIndex(_currentPagedIndex + 1);
              } else {
                _handleCenterMenuToggle();
              }
            });
          },
          child: PageView.builder(
            controller: _pagedController,
            itemCount: pages.length,
            onPageChanged: (pageIdx) {
              _currentPagedIndex = pageIdx;
              if (reader.currentChapterIndex == widget.chapterIndex) {
                final frac = pages.length > 1 ? (pageIdx / (pages.length - 1)).clamp(0.0, 1.0) : 1.0;
                reader.pagedInfoNotifier.value = (pageIdx + 1, pages.length);
                reader.saveScrollProgress(frac, fractional: frac);
              }
            },
            itemBuilder: (ctx, pageIdx) {
              final page = pages[pageIdx];
              return SelectionArea(
                onSelectionChanged: (SelectedContent? content) {
                  _activeSelectedText = content?.plainText ?? '';
                },
                contextMenuBuilder: (sCtx, selectableState) =>
                    _buildSelectionToolbar(sCtx, selectableState, reader, sanitizedContent),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 860),
                    child: Padding(
                      padding: EdgeInsets.only(
                        left: settings.horizontalPadding,
                        right: settings.horizontalPadding,
                        top: topPad,
                        bottom: bottomPad,
                      ),
                      child: ValueListenableBuilder<int>(
                        valueListenable: TtsService.instance.currentParagraphNotifier,
                        builder: (context, activePIdx, _) {
                          return ClipRect(
                            child: SingleChildScrollView(
                              physics: const NeverScrollableScrollPhysics(),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  for (int sIdx = 0; sIdx < page.slices.length; sIdx++)
                                    if (page.slices[sIdx].isHeading)
                                      Padding(
                                        padding: const EdgeInsets.only(bottom: 18),
                                        child: Text(
                                          page.slices[sIdx].rawText,
                                          textAlign: settings.textAlign == TextAlign.justify
                                              ? TextAlign.left
                                              : settings.textAlign,
                                          style: TextStyle(
                                            fontFamily: settings.effectiveFontFamily,
                                            fontSize: settings.fontSize * 1.35,
                                            fontWeight: FontWeight.bold,
                                            letterSpacing: settings.letterSpacing,
                                            color: AppTheme.primaryPinkDark,
                                          ),
                                        ),
                                      )
                                    else
                                      Padding(
                                        padding: EdgeInsets.only(bottom: settings.paragraphSpacing),
                                        child: Text.rich(
                                          TextSpan(
                                            children: _buildParagraphSpans(
                                              context: ctx,
                                              paragraphRawText: page.slices[sIdx].rawText,
                                              paragraphIndex: page.slices[sIdx].paragraphIndex,
                                              paragraphCharStart: page.slices[sIdx].charStart,
                                              chapterHighlights: chapterHighlights,
                                              baseTextColor: settings.activeText,
                                              reader: reader,
                                              activeTtsParagraphIndex: activePIdx,
                                              withFirstLineIndent: !page.slices[sIdx].isContinuation,
                                              recognizerBucket: pageIdx * 1000 + sIdx,
                                            ),
                                          ),
                                          textAlign: settings.textAlign,
                                          style: baseStyle,
                                        ),
                                      ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }

  Widget _buildBackgroundLayer(ReaderThemeSettings settings) {
    if (!settings.hasBackgroundImage) {
      return Container(color: settings.activeBackground);
    }

    final path = settings.backgroundImagePath!;
    final ImageProvider rawProvider = settings.isAssetBackground
        ? AssetImage(path)
        : FileImage(File(path)) as ImageProvider;

    final ImageProvider imageProvider = ResizeImage(
      rawProvider,
      width: 1440,
      policy: ResizeImagePolicy.fit,
    );

    BoxFit fit = BoxFit.cover;
    ImageRepeat repeat = ImageRepeat.noRepeat;

    switch (settings.backgroundFit) {
      case ReaderBackgroundFit.cover:
        fit = BoxFit.cover;
        repeat = ImageRepeat.noRepeat;
        break;
      case ReaderBackgroundFit.contain:
        fit = BoxFit.contain;
        repeat = ImageRepeat.noRepeat;
        break;
      case ReaderBackgroundFit.tile:
        fit = BoxFit.none;
        repeat = ImageRepeat.repeat;
        break;
      case ReaderBackgroundFit.fill:
        fit = BoxFit.fill;
        repeat = ImageRepeat.noRepeat;
        break;
    }

    Widget imageWidget = Image(
      image: imageProvider,
      fit: fit,
      repeat: repeat,
      width: double.infinity,
      height: double.infinity,
      alignment: Alignment.center,
      errorBuilder: (context, error, stackTrace) => Container(color: settings.activeBackground),
    );

    if (settings.backgroundRotation != 0) {
      final quarterTurns = (settings.backgroundRotation ~/ 90) % 4;
      imageWidget = RotatedBox(
        quarterTurns: quarterTurns,
        child: imageWidget,
      );
    }

    if (settings.backgroundBlur > 0) {
      imageWidget = ImageFiltered(
        imageFilter: ui.ImageFilter.blur(
          sigmaX: settings.backgroundBlur,
          sigmaY: settings.backgroundBlur,
        ),
        child: imageWidget,
      );
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        Container(color: settings.activeBackground),
        imageWidget,
        if (settings.backgroundDimming > 0)
          Container(
            color: Colors.black.withValues(alpha: settings.backgroundDimming),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final reader = context.watch<ReaderProvider>();
    final settings = reader.themeSettings;

    final sanitizedContent = _getSanitizedContent();
    final paragraphs = _getParagraphs();
    final chapterHighlights = reader.highlights.where((h) => h.chapterIndex == widget.chapterIndex).toList();

    return Container(
      color: settings.activeBackground,
      width: double.infinity,
      height: double.infinity,
      child: Stack(
        fit: StackFit.expand,
        children: [
          _buildBackgroundLayer(settings),
          if (settings.layoutMode == ReaderLayoutMode.paged)
            _buildPagedBookView(
              context,
              reader,
              settings,
              sanitizedContent,
              paragraphs,
              chapterHighlights,
            )
          else
            _buildVirtualizedScrollView(
              context,
              reader,
              settings,
              sanitizedContent,
              paragraphs,
              chapterHighlights,
            ),
        ],
      ),
    );
  }
}

class _HighlightInterval {
  final int start;
  final int end;
  final BookHighlight highlight;

  _HighlightInterval({
    required this.start,
    required this.end,
    required this.highlight,
  });
}
