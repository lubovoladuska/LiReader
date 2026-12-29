import 'package:flutter/material.dart';
import '../../services/tts_service.dart';
import '../../theme/app_theme.dart';

class TtsSettingsSheet extends StatefulWidget {
  const TtsSettingsSheet({super.key});

  static Future<void> show(BuildContext context) {
    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => const TtsSettingsSheet(),
    );
  }

  @override
  State<TtsSettingsSheet> createState() => _TtsSettingsSheetState();
}

class _TtsSettingsSheetState extends State<TtsSettingsSheet> {
  final TtsService _tts = TtsService.instance;
  List<TtsVoiceOption> _voices = const [];
  bool _loadingVoices = true;
  String _langFilter = 'all'; // 'all', 'ru', 'en'

  @override
  void initState() {
    super.initState();
    _loadVoices();
  }

  Future<void> _loadVoices() async {
    final loaded = await _tts.getAvailableVoices();
    if (mounted) {
      setState(() {
        _voices = loaded;
        _loadingVoices = false;
      });
    }
  }

  List<TtsVoiceOption> get _filteredVoices {
    if (_langFilter == 'ru') {
      return _voices.where((v) => v.locale.toLowerCase().startsWith('ru')).toList();
    }
    if (_langFilter == 'en') {
      return _voices.where((v) => v.locale.toLowerCase().startsWith('en')).toList();
    }
    return _voices;
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final filtered = _filteredVoices;

    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.78,
      ),
      decoration: BoxDecoration(
        color: isDark ? AppTheme.darkSurface : Colors.white,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.grey.withValues(alpha: 0.35),
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(7),
                    decoration: BoxDecoration(
                      color: AppTheme.primaryPink.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(Icons.record_voice_over_rounded, color: AppTheme.primaryPinkDark, size: 20),
                  ),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      'Настройки озвучки (TTS 2.0)',
                      style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
              const SizedBox(height: 12),

              // Speech Rate Slider
              ValueListenableBuilder<double>(
                valueListenable: _tts.rateNotifier,
                builder: (context, rate, _) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text('Скорость речи', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
                          Text(
                            '${rate.toStringAsFixed(2)}x',
                            style: const TextStyle(fontWeight: FontWeight.bold, color: AppTheme.primaryPinkDark),
                          ),
                        ],
                      ),
                      Slider(
                        value: rate.clamp(0.75, 2.0),
                        min: 0.75,
                        max: 2.0,
                        divisions: 10,
                        activeColor: AppTheme.primaryPinkDark,
                        onChanged: (val) => _tts.setSpeechRate(val),
                      ),
                    ],
                  );
                },
              ),

              // Pitch Slider
              ValueListenableBuilder<double>(
                valueListenable: _tts.pitchNotifier,
                builder: (context, pitch, _) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text('Тембр / Высота голоса', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
                          Text(
                            pitch.toStringAsFixed(2),
                            style: const TextStyle(fontWeight: FontWeight.bold, color: AppTheme.primaryPinkDark),
                          ),
                        ],
                      ),
                      Slider(
                        value: pitch.clamp(0.75, 1.5),
                        min: 0.75,
                        max: 1.5,
                        divisions: 15,
                        activeColor: AppTheme.primaryPinkDark,
                        onChanged: (val) => _tts.setPitch(val),
                      ),
                    ],
                  );
                },
              ),

              const SizedBox(height: 6),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'ВЫБОР ГОЛОСА',
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, letterSpacing: 0.8, color: Colors.grey),
                  ),
                  ValueListenableBuilder<TtsVoiceOption?>(
                    valueListenable: _tts.selectedVoiceNotifier,
                    builder: (context, selected, _) {
                      if (selected == null) return const SizedBox.shrink();
                      return TextButton(
                        style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                        onPressed: () => _tts.setVoice(null),
                        child: const Text('Системный по умолчанию', style: TextStyle(fontSize: 11.5)),
                      );
                    },
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                children: [
                  ChoiceChip(
                    label: const Text('Все', style: TextStyle(fontSize: 12)),
                    selected: _langFilter == 'all',
                    onSelected: (_) => setState(() => _langFilter = 'all'),
                  ),
                  ChoiceChip(
                    label: const Text('Русский', style: TextStyle(fontSize: 12)),
                    selected: _langFilter == 'ru',
                    onSelected: (_) => setState(() => _langFilter = 'ru'),
                  ),
                  ChoiceChip(
                    label: const Text('English', style: TextStyle(fontSize: 12)),
                    selected: _langFilter == 'en',
                    onSelected: (_) => setState(() => _langFilter = 'en'),
                  ),
                ],
              ),
              const SizedBox(height: 8),

              Flexible(
                child: _loadingVoices
                    ? const Center(
                        child: Padding(
                          padding: EdgeInsets.all(24),
                          child: CircularProgressIndicator(),
                        ),
                      )
                    : filtered.isEmpty
                        ? const Center(
                            child: Padding(
                              padding: EdgeInsets.all(24),
                              child: Text(
                                'Системные голоса для этого языка не найдены',
                                style: TextStyle(color: Colors.grey),
                              ),
                            ),
                          )
                        : ValueListenableBuilder<TtsVoiceOption?>(
                            valueListenable: _tts.selectedVoiceNotifier,
                            builder: (context, selectedVoice, _) {
                              return ListView.separated(
                                shrinkWrap: true,
                                itemCount: filtered.length,
                                separatorBuilder: (_, _) => const Divider(height: 1),
                                itemBuilder: (ctx, idx) {
                                  final v = filtered[idx];
                                  final isSelected = selectedVoice == v;
                                  return ListTile(
                                    dense: true,
                                    contentPadding: const EdgeInsets.symmetric(horizontal: 6),
                                    leading: Icon(
                                      isSelected ? Icons.check_circle_rounded : Icons.record_voice_over_outlined,
                                      size: 20,
                                      color: isSelected ? AppTheme.primaryPinkDark : Colors.grey,
                                    ),
                                    title: Text(
                                      v.displayLabel,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                                        color: isSelected ? AppTheme.primaryPinkDark : null,
                                      ),
                                    ),
                                    subtitle: Text(
                                      v.locale,
                                      style: const TextStyle(fontSize: 11, color: Colors.grey),
                                    ),
                                    trailing: TextButton.icon(
                                      style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                                      icon: const Icon(Icons.play_arrow_rounded, size: 16),
                                      label: const Text('Тест', style: TextStyle(fontSize: 11.5)),
                                      onPressed: () => _tts.previewVoice(v),
                                    ),
                                    onTap: () => _tts.setVoice(v),
                                  );
                                },
                              );
                            },
                          ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
