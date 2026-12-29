class HyphenationService {
  static const String softHyphen = '\u00AD';

  static final Map<String, String> _wordCache = {};
  static const int _maxCacheSize = 8192;

  static final RegExp _wordTokenRegex = RegExp(r'[А-Яа-яЁё]{5,}|[A-Za-z]{6,}');

  static const Set<int> _ruVowels = {
    0x0430, 0x0435, 0x0451, 0x0438, 0x043E, 0x0443, 0x044B, 0x044D, 0x044E, 0x044F, // аеёиоуыэюя
    0x0410, 0x0415, 0x0401, 0x0418, 0x041E, 0x0423, 0x042B, 0x042D, 0x042E, 0x042F, // АЕЁИОУЫЭЮЯ
  };

  static const Set<int> _ruModifiers = {
    0x044C, 0x044A, // ь, ъ
    0x042C, 0x042A, // Ь, Ъ
  };

  static const Set<int> _ruYot = {
    0x0439, 0x0419, // й, Й
  };

  static const Set<int> _enVowels = {
    0x61, 0x65, 0x69, 0x6F, 0x75, 0x79, // aeiouy
    0x41, 0x45, 0x49, 0x4F, 0x55, 0x59, // AEIOUY
  };

  static const Set<String> _enDigraphs = {
    'ch', 'sh', 'th', 'ph', 'wh', 'ck', 'qu', 'ng', 'gh',
  };

  /// Removes all invisible soft hyphens (`\u00AD`) so copied text, highlights, and dictionary lookups stay pure.
  static String stripSoftHyphens(String text) {
    if (!text.contains(softHyphen)) return text;
    return text.replaceAll(softHyphen, '');
  }

  /// Inserts typographic soft hyphens (`\u00AD`) into Russian and English words.
  static String hyphenateText(String text) {
    if (text.length < 5) return text;
    return text.replaceAllMapped(_wordTokenRegex, (match) {
      final word = match.group(0)!;
      final cached = _wordCache[word];
      if (cached != null) return cached;

      final firstUnit = word.codeUnitAt(0);
      final isCyrillic = (firstUnit >= 0x0400 && firstUnit <= 0x04FF);
      final hyphenated = isCyrillic ? _hyphenateRussianWord(word) : _hyphenateEnglishWord(word);

      if (_wordCache.length >= _maxCacheSize) {
        _wordCache.clear();
      }
      _wordCache[word] = hyphenated;
      return hyphenated;
    });
  }

  static bool _isRuVowel(int c) => _ruVowels.contains(c);
  static bool _isRuMod(int c) => _ruModifiers.contains(c);
  static bool _isRuYot(int c) => _ruYot.contains(c);
  static bool _isRuConsonant(int c) => !_isRuVowel(c) && !_isRuMod(c) && !_isRuYot(c);

  /// Russian syllable hyphenation following Khristoforov / classic Russian typographic rules:
  /// - At least 2 letters remain on each side of a break.
  /// - Every split fragment must contain at least one vowel.
  /// - `ь`, `ъ`, `й` never detach from the preceding letter.
  /// - Single consonant between vowels moves to next syllable (`кни-га`, `мо-ло-ко`).
  /// - Consonant clusters between vowels split after the first consonant (`вес-на`, `кар-ти-на`, `быст-ро`).
  static String _hyphenateRussianWord(String word) {
    final len = word.length;
    if (len < 5) return word;

    final codes = word.codeUnits;

    // Precompute prefix/suffix vowel presence so we never leave vowelless consonant stems
    int firstVowel = -1;
    int lastVowel = -1;
    for (int i = 0; i < len; i++) {
      if (_isRuVowel(codes[i])) {
        if (firstVowel == -1) firstVowel = i;
        lastVowel = i;
      }
    }
    // Words with 0 or 1 vowel cannot be hyphenated in Russian (e.g. "взгляд", "страх")
    if (firstVowel == -1 || firstVowel == lastVowel) return word;

    // breakAfter[i] == true means insert softHyphen between i and i+1
    final breaks = List<bool>.filled(len, false);

    for (int i = 1; i <= len - 3; i++) {
      // Must have at least one vowel in [0..i] and at least one vowel in [i+1..len-1]
      if (i < firstVowel || (i + 1) > lastVowel) continue;

      final curr = codes[i];
      final next = codes[i + 1];

      // Never break before ь, ъ, й
      if (_isRuMod(next) || _isRuYot(next)) continue;

      // 1. After ь or ъ (e.g. "паль-то", "подъ-езд")
      if (_isRuMod(curr)) {
        breaks[i] = true;
        continue;
      }

      // 2. After й preceded by a vowel (e.g. "тай-на", "вой-на")
      if (_isRuYot(curr) && _isRuVowel(codes[i - 1])) {
        breaks[i] = true;
        continue;
      }

      // 3. Vowel followed by Vowel (e.g. "по-эт", "на-ука")
      if (_isRuVowel(curr) && _isRuVowel(next)) {
        breaks[i] = true;
        continue;
      }

      // 4. Vowel followed by single Consonant + Vowel -> V - C V (e.g. "мо-ло-ко", "кни-га")
      if (_isRuVowel(curr) && _isRuConsonant(next) && (i + 2 < len) && _isRuVowel(codes[i + 2])) {
        breaks[i] = true;
        continue;
      }

      // 5. Vowel + Consonant followed by Consonant (V C - C ..., e.g. "вес-на", "серд-це", "сест-ра")
      if (_isRuConsonant(curr) && _isRuVowel(codes[i - 1]) && _isRuConsonant(next)) {
        // Keep modifier attached if next+1 is ь/ъ (e.g. "пись-мо" -> don't split "пи-сьмо", wait for 'ь')
        if (i + 2 < len && _isRuMod(codes[i + 2])) {
          continue;
        }
        breaks[i] = true;
        continue;
      }

      // 6. Consonant cluster between vowels where previous was also consonant (V C C - C V, e.g. "встре-ча" / "быст-ро")
      if (_isRuConsonant(curr) &&
          i >= 2 &&
          _isRuConsonant(codes[i - 1]) &&
          _isRuVowel(codes[i - 2]) &&
          _isRuConsonant(next) &&
          !breaks[i - 1]) {
        if (i + 2 < len && _isRuMod(codes[i + 2])) continue;
        breaks[i] = true;
      }
    }

    if (!breaks.contains(true)) return word;

    final sb = StringBuffer();
    for (int i = 0; i < len; i++) {
      sb.writeCharCode(codes[i]);
      if (breaks[i]) sb.write(softHyphen);
    }
    return sb.toString();
  }

  static bool _isEnVowel(int c) => _enVowels.contains(c);

  static String _hyphenateEnglishWord(String word) {
    final len = word.length;
    if (len < 6) return word;
    final codes = word.codeUnits;

    int firstVowel = -1;
    int lastVowel = -1;
    for (int i = 0; i < len; i++) {
      if (_isEnVowel(codes[i])) {
        if (firstVowel == -1) firstVowel = i;
        lastVowel = i;
      }
    }
    if (firstVowel == -1 || firstVowel == lastVowel) return word;

    final breaks = List<bool>.filled(len, false);
    final lower = word.toLowerCase();

    for (int i = 1; i <= len - 4; i++) {
      if (i < firstVowel || (i + 1) > lastVowel) continue;
      final currIsV = _isEnVowel(codes[i]);
      final nextIsV = _isEnVowel(codes[i + 1]);

      // V C - C V (split between two consonants, avoiding inseparable digraphs like 'ch', 'sh', 'th')
      if (!currIsV && !nextIsV && _isEnVowel(codes[i - 1])) {
        final pair = lower.substring(i, i + 2);
        if (_enDigraphs.contains(pair)) continue;
        breaks[i] = true;
      }
    }

    if (!breaks.contains(true)) return word;

    final sb = StringBuffer();
    for (int i = 0; i < len; i++) {
      sb.writeCharCode(codes[i]);
      if (breaks[i]) sb.write(softHyphen);
    }
    return sb.toString();
  }
}
