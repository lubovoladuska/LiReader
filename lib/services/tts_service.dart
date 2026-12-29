import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'database_helper.dart';
import 'reader_hardware_service.dart';

enum TtsPlaybackState {
  stopped,
  playing,
  paused,
}

class TtsVoiceOption {
  final String name;
  final String locale;

  const TtsVoiceOption({
    required this.name,
    required this.locale,
  });

  String get displayLabel {
    final lowerLoc = locale.toLowerCase();
    final langTag = lowerLoc.startsWith('ru')
        ? 'RU'
        : lowerLoc.startsWith('en')
            ? 'EN'
            : lowerLoc.startsWith('kk')
                ? 'KK'
                : locale.split(RegExp(r'[-_]')).first.toUpperCase();
    final cleanedName = name
        .replaceAll(RegExp(r'^(ru-ru|en-us|en-gb)[-_]', caseSensitive: false), '')
        .replaceAll(RegExp(r'-local$|-network$', caseSensitive: false), '')
        .replaceAll('_', ' ')
        .trim();
    return '$langTag • ${cleanedName.isNotEmpty ? cleanedName : name}';
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TtsVoiceOption && other.name == name && other.locale == locale;

  @override
  int get hashCode => Object.hash(name, locale);
}

class TtsService {
  static final TtsService instance = TtsService._internal();
  TtsService._internal();

  static const int _mediaNotificationId = 8842;
  static const String _mediaChannelId = 'lireader_tts_channel';
  static const String _mediaChannelName = 'Озвучка книг (TTS)';

  static const String _keyRate = 'tts_rate';
  static const String _keyPitch = 'tts_pitch';
  static const String _keyVoiceName = 'tts_voice_name';
  static const String _keyVoiceLocale = 'tts_voice_locale';

  final FlutterTts _tts = FlutterTts();
  final FlutterLocalNotificationsPlugin _notifications = FlutterLocalNotificationsPlugin();
  bool _isInitialized = false;
  bool _notificationsReady = false;
  bool _isManualTransition = false;

  final ValueNotifier<TtsPlaybackState> stateNotifier = ValueNotifier(TtsPlaybackState.stopped);
  final ValueNotifier<int> currentParagraphNotifier = ValueNotifier(-1);
  final ValueNotifier<double> rateNotifier = ValueNotifier(1.0);
  final ValueNotifier<double> pitchNotifier = ValueNotifier(1.0);
  final ValueNotifier<TtsVoiceOption?> selectedVoiceNotifier = ValueNotifier(null);

  List<String> _currentParagraphs = [];
  int _currentParagraphIndex = 0;
  VoidCallback? _onChapterFinished;
  String _activeBookTitle = 'LiReader';
  String _activeChapterTitle = 'Озвучка текста';
  String _activeLang = 'ru-RU';

  bool get isPlaying => stateNotifier.value == TtsPlaybackState.playing;
  bool get isPaused => stateNotifier.value == TtsPlaybackState.paused;
  bool get isStopped => stateNotifier.value == TtsPlaybackState.stopped;
  int get currentParagraphIndex => currentParagraphNotifier.value;
  double get currentRate => rateNotifier.value;
  double get currentPitch => pitchNotifier.value;
  TtsVoiceOption? get selectedVoice => selectedVoiceNotifier.value;

  Future<void> init() async {
    if (_isInitialized) return;

    try {
      // Restore persisted user preferences
      try {
        final savedRate = double.tryParse(await DatabaseHelper.instance.getSetting(_keyRate) ?? '');
        if (savedRate != null) {
          rateNotifier.value = savedRate.clamp(0.5, 2.5);
        }
        final savedPitch = double.tryParse(await DatabaseHelper.instance.getSetting(_keyPitch) ?? '');
        if (savedPitch != null) {
          pitchNotifier.value = savedPitch.clamp(0.75, 1.5);
        }
        final savedVoiceName = await DatabaseHelper.instance.getSetting(_keyVoiceName);
        final savedVoiceLocale = await DatabaseHelper.instance.getSetting(_keyVoiceLocale);
        if (savedVoiceName != null &&
            savedVoiceName.isNotEmpty &&
            savedVoiceLocale != null &&
            savedVoiceLocale.isNotEmpty) {
          selectedVoiceNotifier.value = TtsVoiceOption(
            name: savedVoiceName,
            locale: savedVoiceLocale,
          );
        }
      } catch (_) {}

      await _tts.setVolume(1.0);
      await _tts.setPitch(pitchNotifier.value);
      await _tts.setSpeechRate((rateNotifier.value * 0.5).clamp(0.25, 1.0));

      // Default language Russian if available
      final languages = await _tts.getLanguages;
      if (languages is List && languages.any((l) => l.toString().toLowerCase().startsWith('ru'))) {
        _activeLang = 'ru-RU';
        await _tts.setLanguage('ru-RU');
      }

      if (selectedVoiceNotifier.value != null) {
        try {
          await _tts.setVoice({
            'name': selectedVoiceNotifier.value!.name,
            'locale': selectedVoiceNotifier.value!.locale,
          });
        } catch (_) {}
      }

      _tts.setStartHandler(() {
        stateNotifier.value = TtsPlaybackState.playing;
        _syncHardwareAndNotification();
      });

      _tts.setCompletionHandler(() {
        _onParagraphCompleted();
      });

      _tts.setCancelHandler(() {
        if (_isManualTransition) return;
        stateNotifier.value = TtsPlaybackState.stopped;
        _syncHardwareAndNotification();
      });

      _tts.setPauseHandler(() {
        stateNotifier.value = TtsPlaybackState.paused;
        _syncHardwareAndNotification();
      });

      _tts.setContinueHandler(() {
        stateNotifier.value = TtsPlaybackState.playing;
        _syncHardwareAndNotification();
      });

      _tts.setErrorHandler((msg) {
        debugPrint('TTS Error: $msg');
        if (_isManualTransition) return;
        stateNotifier.value = TtsPlaybackState.stopped;
        _syncHardwareAndNotification();
      });

      await _initMediaNotifications();
      _isInitialized = true;
    } catch (e) {
      debugPrint('Error initializing TTS: $e');
    }
  }

  Future<void> _initMediaNotifications() async {
    if (_notificationsReady || kIsWeb || !Platform.isAndroid) return;
    try {
      const androidSettings = AndroidInitializationSettings('@mipmap/ic_launcher');
      const initSettings = InitializationSettings(android: androidSettings);
      await _notifications.initialize(
        settings: initSettings,
        onDidReceiveNotificationResponse: (response) {
          final actionId = response.actionId;
          if (actionId != null && actionId.isNotEmpty) {
            handleNotificationAction(actionId);
          }
        },
      );

      final androidImpl = _notifications
          .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
      if (androidImpl != null) {
        await androidImpl.createNotificationChannel(
          const AndroidNotificationChannel(
            _mediaChannelId,
            _mediaChannelName,
            description: 'Управление озвучкой книг из шторки уведомлений',
            importance: Importance.low,
          ),
        );
      }
      _notificationsReady = true;
    } catch (e) {
      debugPrint('Error initializing TTS media notification: $e');
    }
  }

  /// Dispatches media notification action IDs and headset button actions.
  Future<void> handleNotificationAction(String actionId) async {
    switch (actionId) {
      case 'tts_prev':
      case 'prev':
        await previousParagraph();
        break;
      case 'tts_next':
      case 'next':
        await nextParagraph();
        break;
      case 'tts_toggle':
      case 'playPause':
        if (isPlaying) {
          await pause();
        } else if (isPaused) {
          await resume();
        }
        break;
      case 'tts_stop':
      case 'stop':
        await stop();
        break;
    }
  }

  void _syncHardwareAndNotification() {
    final active = isPlaying || isPaused;
    ReaderHardwareService.instance.configureMediaButtons(
      enable: active,
      onMediaKey: (action) {
        handleNotificationAction(action);
      },
    );
    if (!active) {
      _cancelMediaNotification();
    } else {
      _showMediaNotification();
    }
  }

  Future<void> _showMediaNotification() async {
    if (!_notificationsReady || kIsWeb || !Platform.isAndroid) return;
    try {
      final total = _currentParagraphs.length;
      final current = _currentParagraphIndex >= 0 ? _currentParagraphIndex + 1 : 1;
      final statusWord = isPlaying ? 'Озвучка' : 'Пауза';
      final androidDetails = AndroidNotificationDetails(
        _mediaChannelId,
        _mediaChannelName,
        channelDescription: 'Управление озвучкой книг из шторки уведомлений',
        importance: Importance.low,
        priority: Priority.low,
        ongoing: isPlaying,
        onlyAlertOnce: true,
        autoCancel: false,
        icon: '@mipmap/ic_launcher',
        actions: <AndroidNotificationAction>[
          const AndroidNotificationAction('tts_prev', '⏮ Назад', showsUserInterface: false),
          AndroidNotificationAction(
            'tts_toggle',
            isPlaying ? '⏸ Пауза' : '▶ Слушать',
            showsUserInterface: false,
          ),
          const AndroidNotificationAction('tts_next', '⏭ Далее', showsUserInterface: false),
          const AndroidNotificationAction('tts_stop', '✕ Стоп', showsUserInterface: false),
        ],
      );
      await _notifications.show(
        id: _mediaNotificationId,
        title: '$statusWord: $_activeBookTitle',
        body: '$_activeChapterTitle • Абзац $current из $total',
        notificationDetails: NotificationDetails(android: androidDetails),
      );
    } catch (_) {}
  }

  Future<void> _cancelMediaNotification() async {
    if (!_notificationsReady || kIsWeb || !Platform.isAndroid) return;
    try {
      await _notifications.cancel(id: _mediaNotificationId);
    } catch (_) {}
  }

  /// Returns available system TTS voices sorted with Russian and English first.
  Future<List<TtsVoiceOption>> getAvailableVoices() async {
    await init();
    try {
      final rawVoices = await _tts.getVoices;
      if (rawVoices is! List) return const [];
      final options = <TtsVoiceOption>[];
      for (final entry in rawVoices) {
        if (entry is Map) {
          final name = entry['name']?.toString().trim() ?? '';
          final locale = entry['locale']?.toString().trim() ?? '';
          if (name.isNotEmpty && locale.isNotEmpty) {
            options.add(TtsVoiceOption(name: name, locale: locale));
          }
        }
      }
      int rank(String loc) {
        final l = loc.toLowerCase();
        if (l.startsWith('ru')) return 0;
        if (l.startsWith('en')) return 1;
        if (l.startsWith('kk')) return 2;
        return 3;
      }

      options.sort((a, b) {
        final r = rank(a.locale).compareTo(rank(b.locale));
        if (r != 0) return r;
        return a.name.compareTo(b.name);
      });
      return options;
    } catch (e) {
      debugPrint('Error listing TTS voices: $e');
      return const [];
    }
  }

  Future<void> setVoice(TtsVoiceOption? voice) async {
    selectedVoiceNotifier.value = voice;
    try {
      await DatabaseHelper.instance.saveSetting(_keyVoiceName, voice?.name ?? '');
      await DatabaseHelper.instance.saveSetting(_keyVoiceLocale, voice?.locale ?? '');
    } catch (_) {}
    if (voice != null) {
      try {
        await _tts.setVoice({'name': voice.name, 'locale': voice.locale});
        _activeLang = voice.locale;
      } catch (e) {
        debugPrint('Error setting TTS voice: $e');
      }
    }
  }

  Future<void> previewVoice(TtsVoiceOption voice) async {
    await init();
    final isRu = voice.locale.toLowerCase().startsWith('ru');
    final sample = isRu
        ? 'Привет! Это пример выбранного голоса в LiReader.'
        : 'Hello! This is a preview of the selected voice in LiReader.';
    try {
      _isManualTransition = true;
      await _tts.stop();
      await _tts.setVoice({'name': voice.name, 'locale': voice.locale});
      await _tts.speak(sample);
    } catch (e) {
      debugPrint('Error previewing voice: $e');
    } finally {
      _isManualTransition = false;
    }
  }

  /// Begins reading a list of chapter paragraphs starting from [startIndex]
  Future<void> playChapter(
    List<String> paragraphs, {
    int startIndex = 0,
    String? bookTitle,
    String? chapterTitle,
    VoidCallback? onChapterFinished,
  }) async {
    await init();

    _currentParagraphs = paragraphs;
    _onChapterFinished = onChapterFinished;
    if (bookTitle != null && bookTitle.isNotEmpty) _activeBookTitle = bookTitle;
    if (chapterTitle != null && chapterTitle.isNotEmpty) _activeChapterTitle = chapterTitle;
    _currentParagraphIndex = startIndex.clamp(0, paragraphs.isNotEmpty ? paragraphs.length - 1 : 0);

    if (_currentParagraphs.isEmpty) {
      await stop();
      return;
    }

    _isManualTransition = true;
    try {
      await _tts.stop();
    } catch (_) {}
    _isManualTransition = false;

    await _speakCurrentParagraph();
  }

  Future<void> _speakCurrentParagraph() async {
    if (_currentParagraphIndex < 0 || _currentParagraphIndex >= _currentParagraphs.length) {
      await stop();
      _onChapterFinished?.call();
      return;
    }

    final rawText = _currentParagraphs[_currentParagraphIndex].trim();
    if (rawText.isEmpty) {
      _currentParagraphIndex++;
      await _speakCurrentParagraph();
      return;
    }

    // Smart language detection: keep previous language for punctuation/numbers ("* * *", "1984")
    final hasCyrillic = RegExp(r'[а-яА-ЯёЁәіңғүұқөһӘІҢҒҮҰҚӨҺ]').hasMatch(rawText);
    final hasLatin = RegExp(r'[a-zA-Z]').hasMatch(rawText);
    final desiredLang = hasCyrillic
        ? 'ru-RU'
        : hasLatin
            ? 'en-US'
            : _activeLang;

    try {
      final preferredVoice = selectedVoiceNotifier.value;
      if (preferredVoice != null &&
          preferredVoice.locale.toLowerCase().startsWith(desiredLang.substring(0, 2).toLowerCase())) {
        await _tts.setVoice({
          'name': preferredVoice.name,
          'locale': preferredVoice.locale,
        });
      } else if (_activeLang != desiredLang) {
        await _tts.setLanguage(desiredLang);
      }
      _activeLang = desiredLang;
    } catch (_) {}

    currentParagraphNotifier.value = _currentParagraphIndex;
    stateNotifier.value = TtsPlaybackState.playing;
    _syncHardwareAndNotification();

    await _tts.speak(rawText);
  }

  void _onParagraphCompleted() {
    if (_isManualTransition || stateNotifier.value != TtsPlaybackState.playing) return;

    if (_currentParagraphIndex + 1 < _currentParagraphs.length) {
      _currentParagraphIndex++;
      _speakCurrentParagraph();
    } else {
      // Reached end of chapter
      currentParagraphNotifier.value = -1;
      stateNotifier.value = TtsPlaybackState.stopped;
      _syncHardwareAndNotification();
      _onChapterFinished?.call();
    }
  }

  Future<void> pause() async {
    try {
      _isManualTransition = true;
      await _tts.pause();
    } catch (_) {
      try {
        await _tts.stop();
      } catch (_) {}
    } finally {
      _isManualTransition = false;
    }
    stateNotifier.value = TtsPlaybackState.paused;
    _syncHardwareAndNotification();
  }

  Future<void> resume() async {
    if (isPaused) {
      await _speakCurrentParagraph();
    }
  }

  Future<void> stop() async {
    _isManualTransition = true;
    try {
      await _tts.stop();
    } catch (_) {}
    _isManualTransition = false;
    currentParagraphNotifier.value = -1;
    stateNotifier.value = TtsPlaybackState.stopped;
    _syncHardwareAndNotification();
  }

  Future<void> nextParagraph() async {
    if (_currentParagraphIndex + 1 < _currentParagraphs.length) {
      _isManualTransition = true;
      try {
        await _tts.stop();
      } catch (_) {}
      _isManualTransition = false;
      _currentParagraphIndex++;
      await _speakCurrentParagraph();
    } else {
      await stop();
      _onChapterFinished?.call();
    }
  }

  Future<void> previousParagraph() async {
    _isManualTransition = true;
    try {
      await _tts.stop();
    } catch (_) {}
    _isManualTransition = false;
    if (_currentParagraphIndex > 0) {
      _currentParagraphIndex--;
    }
    await _speakCurrentParagraph();
  }

  Future<void> setSpeechRate(double rate) async {
    final clamped = rate.clamp(0.5, 2.5);
    rateNotifier.value = clamped;
    try {
      await DatabaseHelper.instance.saveSetting(_keyRate, clamped.toStringAsFixed(2));
    } catch (_) {}
    final flutterTtsRate = (clamped * 0.5).clamp(0.25, 1.0);
    try {
      await _tts.setSpeechRate(flutterTtsRate);
    } catch (_) {}
  }

  Future<void> setPitch(double pitch) async {
    final clamped = pitch.clamp(0.75, 1.5);
    pitchNotifier.value = clamped;
    try {
      await DatabaseHelper.instance.saveSetting(_keyPitch, clamped.toStringAsFixed(2));
    } catch (_) {}
    try {
      await _tts.setPitch(clamped);
    } catch (_) {}
  }

  /// Cycles through common playback speeds
  Future<void> cycleSpeechRate() async {
    const rates = [0.75, 1.0, 1.25, 1.5, 1.75, 2.0];
    final current = rateNotifier.value;
    int nextIdx = 0;
    for (int i = 0; i < rates.length; i++) {
      if ((rates[i] - current).abs() < 0.05) {
        nextIdx = (i + 1) % rates.length;
        break;
      }
    }
    await setSpeechRate(rates[nextIdx]);
  }

  /// Speaks a standalone word or phrase with optional language (e.g. for translation sheet)
  Future<void> speakWord(String text, {String? lang}) async {
    await init();
    try {
      if (lang != null && lang.isNotEmpty) {
        if (lang.toLowerCase().startsWith('ru')) {
          await _tts.setLanguage('ru-RU');
        } else if (lang.toLowerCase().startsWith('en')) {
          await _tts.setLanguage('en-US');
        } else {
          await _tts.setLanguage(lang);
        }
      }
      await _tts.speak(text);
    } catch (e) {
      debugPrint('Error speaking word: $e');
    }
  }
}
