import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import '../models/book_item.dart';
import '../models/vocabulary_item.dart';

class NotesExportService {
  static String _formatDate(DateTime dt) {
    final d = dt.day.toString().padLeft(2, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final y = dt.year.toString();
    return '$d.$m.$y';
  }

  static String _sanitizeFileName(String raw) {
    final cleaned = raw.replaceAll(RegExp(r'[\\/:*?"<>|]+'), '_').trim();
    if (cleaned.isEmpty) return 'lireader_notes';
    return cleaned.length > 60 ? cleaned.substring(0, 60) : cleaned;
  }

  /// Formats bookmarks, highlights/notes, and saved vocabulary as clean Markdown.
  static String formatAsMarkdown({
    required BookItem book,
    required List<BookHighlight> highlights,
    required List<BookBookmark> bookmarks,
    required List<VocabularyItem> vocabulary,
    DateTime? exportedAt,
  }) {
    final date = _formatDate(exportedAt ?? DateTime.now());
    final isPaged = book.format == BookFormat.pdf || book.format == BookFormat.cbz;
    final unit = isPaged ? 'Стр.' : 'Глава';
    final buf = StringBuffer();

    buf.writeln('# ${book.title}');
    buf.writeln('**Автор:** ${book.author}  ');
    buf.writeln('**Экспортировано из LiReader:** $date');
    buf.writeln();

    if (bookmarks.isNotEmpty) {
      final sorted = List<BookBookmark>.from(bookmarks)
        ..sort((a, b) => a.chapterIndex.compareTo(b.chapterIndex) != 0
            ? a.chapterIndex.compareTo(b.chapterIndex)
            : a.scrollProgress.compareTo(b.scrollProgress));
      buf.writeln('## 🔖 Закладки (${sorted.length})');
      buf.writeln();
      for (final b in sorted) {
        final pct = isPaged ? '' : ' • ${(b.scrollProgress * 100).round()}%';
        buf.writeln('- **${b.chapterTitle}**$pct');
        if (b.excerpt != null && b.excerpt!.trim().isNotEmpty) {
          buf.writeln('  > ${b.excerpt!.trim()}');
        }
      }
      buf.writeln();
    }

    if (highlights.isNotEmpty) {
      final sorted = List<BookHighlight>.from(highlights)
        ..sort((a, b) => a.chapterIndex.compareTo(b.chapterIndex) != 0
            ? a.chapterIndex.compareTo(b.chapterIndex)
            : a.createdAt.compareTo(b.createdAt));
      buf.writeln('## ✍️ Цитаты и заметки (${sorted.length})');
      buf.writeln();
      for (final h in sorted) {
        buf.writeln('### $unit ${h.chapterIndex + 1}');
        buf.writeln('> ${h.selectedText.trim().replaceAll('\n', '\n> ')}');
        if (h.note != null && h.note!.trim().isNotEmpty) {
          buf.writeln();
          buf.writeln('**Заметка:** ${h.note!.trim()}');
        }
        buf.writeln();
      }
    }

    if (vocabulary.isNotEmpty) {
      buf.writeln('## 📖 Словарь книги (${vocabulary.length})');
      buf.writeln();
      for (final v in vocabulary) {
        final def = (v.definition != null && v.definition!.trim().isNotEmpty)
            ? ' — *${v.definition!.trim()}*'
            : '';
        buf.writeln('- **${v.word}** — ${v.translation}$def');
        if (v.contextSnippet != null && v.contextSnippet!.trim().isNotEmpty) {
          buf.writeln('  > ${v.contextSnippet!.trim()}');
        }
      }
      buf.writeln();
    }

    if (bookmarks.isEmpty && highlights.isEmpty && vocabulary.isEmpty) {
      buf.writeln('_Пока нет закладок, цитат или сохранённых слов._');
    }

    return '${buf.toString().trimRight()}\n';
  }

  /// Formats bookmarks, highlights/notes, and saved vocabulary as clean plain text.
  static String formatAsPlainText({
    required BookItem book,
    required List<BookHighlight> highlights,
    required List<BookBookmark> bookmarks,
    required List<VocabularyItem> vocabulary,
    DateTime? exportedAt,
  }) {
    final date = _formatDate(exportedAt ?? DateTime.now());
    final isPaged = book.format == BookFormat.pdf || book.format == BookFormat.cbz;
    final unit = isPaged ? 'Стр.' : 'Глава';
    final buf = StringBuffer();

    buf.writeln(book.title.toUpperCase());
    buf.writeln('Автор: ${book.author}');
    buf.writeln('Экспортировано из LiReader: $date');
    buf.writeln('=' * 40);
    buf.writeln();

    if (bookmarks.isNotEmpty) {
      final sorted = List<BookBookmark>.from(bookmarks)
        ..sort((a, b) => a.chapterIndex.compareTo(b.chapterIndex) != 0
            ? a.chapterIndex.compareTo(b.chapterIndex)
            : a.scrollProgress.compareTo(b.scrollProgress));
      buf.writeln('ЗАКЛАДКИ (${sorted.length})');
      buf.writeln('-' * 24);
      for (final b in sorted) {
        final pct = isPaged ? '' : ' (${(b.scrollProgress * 100).round()}%)';
        buf.writeln('• ${b.chapterTitle}$pct');
        if (b.excerpt != null && b.excerpt!.trim().isNotEmpty) {
          buf.writeln('  "${b.excerpt!.trim()}"');
        }
      }
      buf.writeln();
    }

    if (highlights.isNotEmpty) {
      final sorted = List<BookHighlight>.from(highlights)
        ..sort((a, b) => a.chapterIndex.compareTo(b.chapterIndex) != 0
            ? a.chapterIndex.compareTo(b.chapterIndex)
            : a.createdAt.compareTo(b.createdAt));
      buf.writeln('ЦИТАТЫ И ЗАМЕТКИ (${sorted.length})');
      buf.writeln('-' * 24);
      for (final h in sorted) {
        buf.writeln('[$unit ${h.chapterIndex + 1}]');
        buf.writeln('«${h.selectedText.trim()}»');
        if (h.note != null && h.note!.trim().isNotEmpty) {
          buf.writeln('Заметка: ${h.note!.trim()}');
        }
        buf.writeln();
      }
    }

    if (vocabulary.isNotEmpty) {
      buf.writeln('СЛОВАРЬ КНИГИ (${vocabulary.length})');
      buf.writeln('-' * 24);
      for (final v in vocabulary) {
        buf.writeln('• ${v.word} — ${v.translation}');
        if (v.definition != null && v.definition!.trim().isNotEmpty) {
          buf.writeln('  ${v.definition!.trim()}');
        }
      }
      buf.writeln();
    }

    return '${buf.toString().trimRight()}\n';
  }

  /// Writes formatted notes to a temp `.md` or `.txt` file and opens the system Share sheet.
  static Future<void> shareExport(
    BuildContext context, {
    required BookItem book,
    required List<BookHighlight> highlights,
    required List<BookBookmark> bookmarks,
    required List<VocabularyItem> vocabulary,
    required bool asMarkdown,
  }) async {
    try {
      final content = asMarkdown
          ? formatAsMarkdown(
              book: book,
              highlights: highlights,
              bookmarks: bookmarks,
              vocabulary: vocabulary,
            )
          : formatAsPlainText(
              book: book,
              highlights: highlights,
              bookmarks: bookmarks,
              vocabulary: vocabulary,
            );
      final ext = asMarkdown ? 'md' : 'txt';
      final tempDir = await getTemporaryDirectory();
      final fileName = '${_sanitizeFileName(book.title)}_notes.$ext';
      final file = File('${tempDir.path}/$fileName');
      await file.writeAsString(content);

      await Share.shareXFiles(
        [XFile(file.path)],
        subject: 'Конспект: ${book.title}',
      );
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Не удалось экспортировать конспект: $e'),
            backgroundColor: Colors.redAccent,
          ),
        );
      }
    }
  }

  /// Copies the formatted Markdown summary directly to clipboard.
  static Future<void> copyExportToClipboard(
    BuildContext context, {
    required BookItem book,
    required List<BookHighlight> highlights,
    required List<BookBookmark> bookmarks,
    required List<VocabularyItem> vocabulary,
  }) async {
    final md = formatAsMarkdown(
      book: book,
      highlights: highlights,
      bookmarks: bookmarks,
      vocabulary: vocabulary,
    );
    await Clipboard.setData(ClipboardData(text: md));
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Конспект скопирован в буфер обмена (Markdown)'),
          duration: Duration(milliseconds: 1400),
        ),
      );
    }
  }
}
