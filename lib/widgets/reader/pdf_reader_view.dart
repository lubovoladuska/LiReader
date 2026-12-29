import 'package:flutter/material.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:provider/provider.dart';
import '../../models/book_item.dart';
import '../../models/reader_theme_settings.dart';
import '../../providers/reader_provider.dart';
import '../../theme/app_theme.dart';

class PdfReaderView extends StatefulWidget {
  final BookItem book;
  final VoidCallback onToggleMenu;

  const PdfReaderView({
    super.key,
    required this.book,
    required this.onToggleMenu,
  });

  @override
  State<PdfReaderView> createState() => PdfReaderViewState();
}

class PdfReaderViewState extends State<PdfReaderView> {
  final PdfViewerController _controller = PdfViewerController();
  late final ReaderProvider _reader;

  List<PdfOutlineNode> _outline = const [];
  int _totalPages = 1;
  int _currentPage0Based = 0;
  int _lastHandledStepToken = -1;

  Offset? _pointerDownPos;
  DateTime _pointerDownTime = DateTime.fromMillisecondsSinceEpoch(0);

  int get totalPages => _totalPages;
  int get currentPageIndex => _currentPage0Based;
  bool get hasOutline => _outline.isNotEmpty;

  // Soft warm sepia paper ColorFilter matrix
  static const ColorFilter _sepiaFilter = ColorFilter.matrix(<double>[
    0.94, 0.04, 0.00, 0, 4,
    0.02, 0.89, 0.02, 0, 2,
    0.00, 0.04, 0.78, 0, -6,
    0.00, 0.00, 0.00, 1, 0,
  ]);

  // Crisp OLED Dark-Graphite inversion matrix (maps white #FFFFFF -> #161417, black #000000 -> #EAE4E7)
  static const ColorFilter _nightInvertFilter = ColorFilter.matrix(<double>[
    -0.83, 0.00, 0.00, 0, 234,
    0.00, -0.82, 0.00, 0, 228,
    0.00, 0.00, -0.82, 0, 231,
    0.00, 0.00, 0.00, 1, 0,
  ]);

  @override
  void initState() {
    super.initState();
    _reader = context.read<ReaderProvider>();
    _currentPage0Based = widget.book.currentChapterOrPage.clamp(0, 999999);
    _totalPages = widget.book.totalChaptersOrPages > 0 ? widget.book.totalChaptersOrPages : 1;
    _reader.stepNavigationNotifier.addListener(_onStepNavigation);
  }

  @override
  void dispose() {
    _reader.stepNavigationNotifier.removeListener(_onStepNavigation);
    super.dispose();
  }

  void _onStepNavigation() {
    if (!mounted) return;
    final ev = _reader.stepNavigationNotifier.value;
    if (ev == null || ev.$2 == _lastHandledStepToken) return;
    _lastHandledStepToken = ev.$2;
    if (ev.$1 > 0) {
      nextPage();
    } else {
      previousPage();
    }
  }

  void jumpToPage(int pageIndex0Based) {
    final safeIdx = pageIndex0Based.clamp(0, _totalPages > 0 ? _totalPages - 1 : 0);
    setState(() {
      _currentPage0Based = safeIdx;
    });
    _reader.updatePdfProgress(safeIdx, _totalPages);
    if (_controller.isReady) {
      _controller.goToPage(
        pageNumber: safeIdx + 1,
        duration: const Duration(milliseconds: 180),
      );
    }
  }

  void nextPage() {
    if (_currentPage0Based + 1 < _totalPages) {
      jumpToPage(_currentPage0Based + 1);
    }
  }

  void previousPage() {
    if (_currentPage0Based > 0) {
      jumpToPage(_currentPage0Based - 1);
    }
  }

  void showOutlineOrGoToPageDialog(BuildContext context) {
    if (_outline.isEmpty) {
      _showJumpToPageNumberDialog(context);
      return;
    }

    final flattened = <({PdfOutlineNode node, int depth})>[];
    void walk(List<PdfOutlineNode> nodes, int depth) {
      for (final n in nodes) {
        if (n.title.trim().isNotEmpty) {
          flattened.add((node: n, depth: depth));
        }
        if (n.children.isNotEmpty) {
          walk(n.children, depth + 1);
        }
      }
    }

    walk(_outline, 0);
    if (flattened.isEmpty) {
      _showJumpToPageNumberDialog(context);
      return;
    }

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        return Container(
          height: MediaQuery.of(ctx).size.height * 0.68,
          decoration: BoxDecoration(
            color: theme.scaffoldBackgroundColor,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          ),
          child: SafeArea(
            child: Column(
              children: [
                const SizedBox(height: 10),
                Container(
                  width: 42,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.grey.withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 12, 8),
                  child: Row(
                    children: [
                      const Icon(Icons.list_alt_rounded, color: AppTheme.primaryPinkDark),
                      const SizedBox(width: 10),
                      const Expanded(
                        child: Text(
                          'Оглавление PDF',
                          style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                        ),
                      ),
                      TextButton.icon(
                        icon: const Icon(Icons.pin_outlined, size: 16),
                        label: const Text('К стр. №', style: TextStyle(fontSize: 12.5)),
                        onPressed: () {
                          Navigator.pop(ctx);
                          _showJumpToPageNumberDialog(context);
                        },
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: ListView.separated(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    itemCount: flattened.length,
                    separatorBuilder: (_, _) => const Divider(height: 1, indent: 16, endIndent: 16),
                    itemBuilder: (itemCtx, idx) {
                      final entry = flattened[idx];
                      final destPage = entry.node.dest?.pageNumber;
                      final isNearCurrent = destPage != null && destPage == _currentPage0Based + 1;

                      return ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.only(
                          left: 20.0 + (entry.depth * 16.0).clamp(0.0, 64.0),
                          right: 18.0,
                        ),
                        title: Text(
                          entry.node.title.trim(),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: entry.depth == 0 ? 14 : 13,
                            fontWeight: isNearCurrent || entry.depth == 0 ? FontWeight.w600 : FontWeight.normal,
                            color: isNearCurrent ? AppTheme.primaryPinkDark : null,
                          ),
                        ),
                        trailing: destPage != null
                            ? Container(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                decoration: BoxDecoration(
                                  color: AppTheme.primaryPinkDark.withValues(alpha: isNearCurrent ? 0.2 : 0.08),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  '$destPage',
                                  style: const TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.bold,
                                    color: AppTheme.primaryPinkDark,
                                  ),
                                ),
                              )
                            : null,
                        onTap: () async {
                          Navigator.pop(ctx);
                          if (entry.node.dest != null && _controller.isReady) {
                            await _controller.goToDest(entry.node.dest);
                            final pNum = entry.node.dest!.pageNumber;
                            if (pNum >= 1) {
                              _reader.updatePdfProgress(pNum - 1, _totalPages);
                            }
                          }
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _showJumpToPageNumberDialog(BuildContext context) {
    final textController = TextEditingController(text: '${_currentPage0Based + 1}');
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('Перейти к странице', style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
        content: TextField(
          controller: textController,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(
            labelText: 'Номер страницы (1 – $_totalPages)',
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
          ),
          onSubmitted: (val) {
            final parsed = int.tryParse(val.trim());
            if (parsed != null) {
              jumpToPage(parsed - 1);
              Navigator.pop(ctx);
            }
          },
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Отмена'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.primaryPinkDark),
            onPressed: () {
              final parsed = int.tryParse(textController.text.trim());
              if (parsed != null) {
                jumpToPage(parsed - 1);
                Navigator.pop(ctx);
              }
            },
            child: const Text('Перейти'),
          ),
        ],
      ),
    );
  }

  Color _getCanvasBackground(PdfColorMode mode) {
    switch (mode) {
      case PdfColorMode.normal:
        return const Color(0xFF2B292C);
      case PdfColorMode.sepia:
        return const Color(0xFFDCD3C2);
      case PdfColorMode.night:
        return const Color(0xFF0E0D0F);
    }
  }

  @override
  Widget build(BuildContext context) {
    final reader = context.watch<ReaderProvider>();
    final pdfMode = reader.themeSettings.pdfColorMode;
    final initial1Based = (widget.book.currentChapterOrPage + 1).clamp(1, 999999);

    Widget viewer = PdfViewer.file(
      widget.book.filePath,
      controller: _controller,
      initialPageNumber: initial1Based,
      params: PdfViewerParams(
        backgroundColor: _getCanvasBackground(pdfMode),
        onViewerReady: (document, controller) async {
          final count = document.pages.length;
          final clamped0 = _currentPage0Based.clamp(0, count > 0 ? count - 1 : 0);
          if (mounted) {
            setState(() {
              _totalPages = count > 0 ? count : 1;
              _currentPage0Based = clamped0;
            });
          }
          _reader.updatePdfProgress(clamped0, count);
          if (clamped0 + 1 != controller.pageNumber && clamped0 > 0) {
            await controller.goToPage(pageNumber: clamped0 + 1, duration: Duration.zero);
          }
          try {
            final loadedOutline = await document.loadOutline();
            if (mounted && loadedOutline.isNotEmpty) {
              setState(() {
                _outline = loadedOutline;
              });
            }
          } catch (_) {}
        },
        onPageChanged: (pageNumber) {
          if (pageNumber == null || !mounted) return;
          final idx0 = (pageNumber - 1).clamp(0, _totalPages > 0 ? _totalPages - 1 : 0);
          if (_currentPage0Based != idx0) {
            setState(() {
              _currentPage0Based = idx0;
            });
          }
          _reader.updatePdfProgress(idx0, _totalPages);
        },
      ),
    );

    if (pdfMode == PdfColorMode.sepia) {
      viewer = ColorFiltered(colorFilter: _sepiaFilter, child: viewer);
    } else if (pdfMode == PdfColorMode.night) {
      viewer = ColorFiltered(colorFilter: _nightInvertFilter, child: viewer);
    }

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
          if (dist < 10.0 && elapsed < 280) {
            widget.onToggleMenu();
          }
        }
      },
      child: viewer,
    );
  }
}
