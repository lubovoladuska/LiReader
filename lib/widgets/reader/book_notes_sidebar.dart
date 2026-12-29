import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../../models/book_item.dart';
import '../../providers/reader_provider.dart';
import '../../services/notes_export_service.dart';
import '../../services/tts_service.dart';
import '../../theme/app_theme.dart';
import 'translation_sheet.dart';

class BookNotesSidebar extends StatelessWidget {
  final Function(int chapterIndex) onSelectChapter;
  final Function(BookBookmark bookmark)? onSelectBookmark;
  final VoidCallback? onBeforeChapterJump;

  const BookNotesSidebar({
    super.key,
    required this.onSelectChapter,
    this.onSelectBookmark,
    this.onBeforeChapterJump,
  });

  void _showExportSheet(BuildContext context, ReaderProvider reader) {
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Row(
                children: [
                  Icon(Icons.file_download_outlined, color: AppTheme.primaryPinkDark),
                  SizedBox(width: 8),
                  Text(
                    'Экспорт конспекта книги',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                'Закладки (${reader.bookmarks.length}) • Цитаты (${reader.highlights.length}) • Словарь (${reader.vocabulary.length})',
                style: const TextStyle(fontSize: 12.5, color: Colors.grey),
              ),
              const SizedBox(height: 14),
              ListTile(
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                tileColor: AppTheme.primaryPink.withValues(alpha: 0.12),
                leading: const Icon(Icons.description_rounded, color: AppTheme.primaryPinkDark),
                title: const Text('Поделиться как Markdown (.md)', style: TextStyle(fontWeight: FontWeight.w600)),
                subtitle: const Text('Красиво оформленный файл для Obsidian, Notion и Telegram'),
                onTap: () {
                  Navigator.pop(ctx);
                  NotesExportService.shareExport(
                    context,
                    book: reader.book,
                    highlights: reader.highlights,
                    bookmarks: reader.bookmarks,
                    vocabulary: reader.vocabulary,
                    asMarkdown: true,
                  );
                },
              ),
              const SizedBox(height: 8),
              ListTile(
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                tileColor: Colors.black.withValues(alpha: 0.04),
                leading: const Icon(Icons.text_snippet_rounded, color: Colors.blueAccent),
                title: const Text('Поделиться как текст (.txt)', style: TextStyle(fontWeight: FontWeight.w600)),
                subtitle: const Text('Простой текстовый файл для заметок'),
                onTap: () {
                  Navigator.pop(ctx);
                  NotesExportService.shareExport(
                    context,
                    book: reader.book,
                    highlights: reader.highlights,
                    bookmarks: reader.bookmarks,
                    vocabulary: reader.vocabulary,
                    asMarkdown: false,
                  );
                },
              ),
              const SizedBox(height: 8),
              ListTile(
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                tileColor: Colors.black.withValues(alpha: 0.04),
                leading: const Icon(Icons.copy_rounded, color: Colors.teal),
                title: const Text('Скопировать конспект', style: TextStyle(fontWeight: FontWeight.w600)),
                subtitle: const Text('Вставить в любое приложение в формате Markdown'),
                onTap: () {
                  Navigator.pop(ctx);
                  NotesExportService.copyExportToClipboard(
                    context,
                    book: reader.book,
                    highlights: reader.highlights,
                    bookmarks: reader.bookmarks,
                    vocabulary: reader.vocabulary,
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final reader = context.watch<ReaderProvider>();
    final bookmarks = reader.bookmarks;
    final highlights = reader.highlights;
    final vocabulary = reader.vocabulary;
    final hasAnyData = bookmarks.isNotEmpty || highlights.isNotEmpty || vocabulary.isNotEmpty;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return DefaultTabController(
      length: 3,
      child: Drawer(
        width: 340,
        backgroundColor: isDark ? AppTheme.darkSurface : AppTheme.lightSurface,
        child: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // TabBar Header
              TabBar(
                labelColor: AppTheme.primaryPinkDark,
                unselectedLabelColor: isDark ? Colors.white60 : Colors.black54,
                indicatorColor: AppTheme.primaryPinkDark,
                indicatorWeight: 3,
                labelPadding: const EdgeInsets.symmetric(horizontal: 6),
                tabs: [
                  Tab(
                    child: Text(
                      'Закладки (${bookmarks.length})',
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                  Tab(
                    child: Text(
                      'Заметки (${highlights.length})',
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                  Tab(
                    child: Text(
                      'Словарь (${vocabulary.length})',
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                ],
              ),
              const Divider(height: 1),

              // TabBar Views
              Expanded(
                child: TabBarView(
                  children: [
                    // --- TAB 1: Bookmarks ---
                    _buildBookmarksTab(context, reader, bookmarks, isDark),

                    // --- TAB 2: Highlights & Notes ---
                    _buildHighlightsTab(context, reader, highlights, isDark),

                    // --- TAB 3: Book Vocabulary ---
                    _buildVocabularyTab(context, reader, vocabulary, isDark),
                  ],
                ),
              ),

              if (hasAnyData) ...[
                const Divider(height: 1),
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: AppTheme.primaryPinkDark,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      padding: const EdgeInsets.symmetric(vertical: 12),
                    ),
                    icon: const Icon(Icons.ios_share_rounded, size: 18),
                    label: const Text(
                      'Экспорт конспекта (MD / TXT)',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                    ),
                    onPressed: () => _showExportSheet(context, reader),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBookmarksTab(
    BuildContext context,
    ReaderProvider reader,
    List<BookBookmark> bookmarks,
    bool isDark,
  ) {
    if (bookmarks.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24.0),
          child: Text(
            'Пока нет закладок.\nНажмите на иконку ленточки вверху, чтобы сохранить место чтения в 1 тап 🔖',
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.grey, height: 1.4),
          ),
        ),
      );
    }

    final isPaged = reader.book.format == BookFormat.pdf || reader.book.format == BookFormat.cbz;

    return ListView.separated(
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: bookmarks.length,
      separatorBuilder: (context, index) => const Divider(height: 1, indent: 16, endIndent: 16),
      itemBuilder: (ctx, idx) {
        final b = bookmarks[idx];
        final pct = (b.scrollProgress * 100).round();
        return InkWell(
          onTap: () {
            Navigator.pop(context); // Close drawer
            if (onSelectBookmark != null) {
              onSelectBookmark!(b);
            } else {
              onBeforeChapterJump?.call();
              onSelectChapter(b.chapterIndex);
            }
          },
          child: Padding(
            padding: const EdgeInsets.all(16.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.bookmark_rounded, size: 17, color: AppTheme.primaryPinkDark),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        b.chapterTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: AppTheme.primaryPinkDark,
                        ),
                      ),
                    ),
                    if (!isPaged) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: AppTheme.primaryPinkDark.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          '$pct%',
                          style: const TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.bold,
                            color: AppTheme.primaryPinkDark,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(width: 4),
                    IconButton(
                      icon: const Icon(Icons.delete_outline, size: 16),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(),
                      tooltip: 'Удалить закладку',
                      onPressed: () => reader.deleteBookmark(b.id),
                    ),
                  ],
                ),
                if (b.excerpt != null && b.excerpt!.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    b.excerpt!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.35,
                      color: isDark ? Colors.white70 : Colors.black87,
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildHighlightsTab(
    BuildContext context,
    ReaderProvider reader,
    List<dynamic> highlights,
    bool isDark,
  ) {
    if (highlights.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24.0),
          child: Text(
            'Пока нет выделений и заметок.\nВыделите текст в книге для добавления.',
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.grey, height: 1.4),
          ),
        ),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: highlights.length,
      separatorBuilder: (context, index) => const Divider(height: 1, indent: 16, endIndent: 16),
      itemBuilder: (ctx, idx) {
        final item = highlights[idx];
        return InkWell(
          onTap: () {
            onBeforeChapterJump?.call();
            onSelectChapter(item.chapterIndex);
            Navigator.pop(context); // Close drawer
          },
          child: Padding(
            padding: const EdgeInsets.all(16.0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        color: Color(item.colorValue),
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      'Глава ${item.chapterIndex + 1}',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: AppTheme.primaryPinkDark,
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      icon: const Icon(Icons.delete_outline, size: 16),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(),
                      onPressed: () => reader.deleteHighlight(item.id),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Color(item.colorValue).withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    item.selectedText,
                    style: const TextStyle(fontSize: 13, height: 1.4),
                  ),
                ),
                if (item.note != null && item.note!.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(Icons.edit_note, size: 16, color: Colors.grey),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          item.note!,
                          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildVocabularyTab(
    BuildContext context,
    ReaderProvider reader,
    List<dynamic> vocabulary,
    bool isDark,
  ) {
    if (vocabulary.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24.0),
          child: Text(
            'В словаре этой книги пока нет сохраненных слов.\nВыделите слово при чтении и нажмите кнопку перевода ✨',
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.grey, height: 1.4),
          ),
        ),
      );
    }

    final cardBg = isDark ? const Color(0xFF242023) : const Color(0xFFF8F5F6);
    final borderCol = isDark ? const Color(0xFF3B3338) : const Color(0xFFEADBDE);

    return ListView.separated(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      itemCount: vocabulary.length,
      separatorBuilder: (context, index) => const SizedBox(height: 10),
      itemBuilder: (ctx, idx) {
        final item = vocabulary[idx];
        return Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: borderCol, width: 1),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Text(
                      item.word,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 0.2,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.volume_up_rounded, size: 18),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                    tooltip: 'Прослушать',
                    color: AppTheme.primaryPinkDark,
                    onPressed: () {
                      TtsService.instance.speakWord(item.word, lang: item.sourceLang);
                    },
                  ),
                  IconButton(
                    icon: const Icon(Icons.copy_rounded, size: 16),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                    tooltip: 'Копировать',
                    color: isDark ? Colors.white60 : Colors.black54,
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: '${item.word} — ${item.translation}'));
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Слово скопировано'), duration: Duration(milliseconds: 700)),
                      );
                    },
                  ),
                  IconButton(
                    icon: const Icon(Icons.open_in_new_rounded, size: 16),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                    tooltip: 'Открыть перевод',
                    color: isDark ? Colors.white60 : Colors.black54,
                    onPressed: () {
                      Navigator.pop(context); // Close drawer
                      TranslationSheet.show(
                        context,
                        text: item.word,
                        contextSnippet: item.contextSnippet,
                        reader: reader,
                      );
                    },
                  ),
                  IconButton(
                    icon: const Icon(Icons.delete_outline, size: 16),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                    tooltip: 'Удалить из словаря',
                    color: Colors.redAccent.withValues(alpha: 0.8),
                    onPressed: () => reader.removeVocabularyWord(item.id),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                item.translation,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.primaryPinkDark,
                ),
              ),
              if (item.definition != null && item.definition!.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  item.definition!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontStyle: FontStyle.italic,
                    color: isDark ? Colors.white60 : Colors.black54,
                  ),
                ),
              ],
              if (item.contextSnippet != null && item.contextSnippet!.isNotEmpty) ...[
                const SizedBox(height: 6),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: isDark ? Colors.white.withValues(alpha: 0.05) : Colors.black.withValues(alpha: 0.03),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    item.contextSnippet!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      fontStyle: FontStyle.italic,
                      color: isDark ? Colors.white54 : Colors.black45,
                    ),
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}
