import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'database_helper.dart';

class WebDavConfig {
  final String url;
  final String username;
  final String password;
  final String remoteFolder;
  final bool syncBookFiles;
  final String? lastSyncAt;

  const WebDavConfig({
    this.url = '',
    this.username = '',
    this.password = '',
    this.remoteFolder = '/LiReader',
    this.syncBookFiles = false,
    this.lastSyncAt,
  });

  bool get isValid => url.trim().isNotEmpty && username.trim().isNotEmpty && password.isNotEmpty;

  String get basicAuthHeader {
    final token = base64Encode(utf8.encode('$username:$password'));
    return 'Basic $token';
  }

  String get normalizedBaseUrl => url.trim().replaceAll(RegExp(r'/+$'), '');

  String get normalizedFolder {
    final f = remoteFolder.trim().replaceAll(RegExp(r'^/+|/+$'), '');
    return f.isEmpty ? 'LiReader' : f;
  }

  String buildRemoteUrl([String relativePath = '']) {
    final rel = relativePath.trim().replaceAll(RegExp(r'^/+'), '');
    if (rel.isEmpty) return '$normalizedBaseUrl/$normalizedFolder/';
    return '$normalizedBaseUrl/$normalizedFolder/$rel';
  }

  Map<String, dynamic> toMap() => {
        'url': url,
        'username': username,
        'password': password,
        'remoteFolder': remoteFolder,
        'syncBookFiles': syncBookFiles,
        'lastSyncAt': lastSyncAt,
      };

  factory WebDavConfig.fromMap(Map<String, dynamic> map) {
    return WebDavConfig(
      url: map['url'] as String? ?? '',
      username: map['username'] as String? ?? '',
      password: map['password'] as String? ?? '',
      remoteFolder: map['remoteFolder'] as String? ?? '/LiReader',
      syncBookFiles: map['syncBookFiles'] == true,
      lastSyncAt: map['lastSyncAt'] as String?,
    );
  }

  WebDavConfig copyWith({
    String? url,
    String? username,
    String? password,
    String? remoteFolder,
    bool? syncBookFiles,
    String? lastSyncAt,
  }) {
    return WebDavConfig(
      url: url ?? this.url,
      username: username ?? this.username,
      password: password ?? this.password,
      remoteFolder: remoteFolder ?? this.remoteFolder,
      syncBookFiles: syncBookFiles ?? this.syncBookFiles,
      lastSyncAt: lastSyncAt ?? this.lastSyncAt,
    );
  }
}

class WebDavSyncResult {
  final bool success;
  final String message;
  final int booksSynced;
  final int notesSynced;
  final int filesTransferred;

  const WebDavSyncResult({
    required this.success,
    required this.message,
    this.booksSynced = 0,
    this.notesSynced = 0,
    this.filesTransferred = 0,
  });
}

class WebDavSyncService {
  static const String _configSettingKey = 'webdav_config_v1';

  static Future<WebDavConfig> loadConfig() async {
    try {
      final raw = await DatabaseHelper.instance.getSetting(_configSettingKey);
      if (raw != null && raw.isNotEmpty) {
        return WebDavConfig.fromMap(jsonDecode(raw) as Map<String, dynamic>);
      }
    } catch (_) {}
    return const WebDavConfig();
  }

  static Future<void> saveConfig(WebDavConfig config) async {
    await DatabaseHelper.instance.saveSetting(
      _configSettingKey,
      jsonEncode(config.toMap()),
    );
  }

  static Dio _buildDio(WebDavConfig config) {
    return Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 45),
        sendTimeout: const Duration(seconds: 45),
        headers: {
          'Authorization': config.basicAuthHeader,
        },
        validateStatus: (status) => status != null && status < 500,
      ),
    );
  }

  static DateTime _parseIso(dynamic raw) {
    if (raw is String) {
      return DateTime.tryParse(raw) ?? DateTime.fromMillisecondsSinceEpoch(0);
    }
    return DateTime.fromMillisecondsSinceEpoch(0);
  }

  static String _bookSemanticKey(Map<String, dynamic> book) {
    final title = (book['title'] as String? ?? '').trim().toLowerCase();
    final author = (book['author'] as String? ?? '').trim().toLowerCase();
    final format = (book['format'] as String? ?? '').trim().toLowerCase();
    return '$title|$author|$format';
  }

  static List<Map<String, dynamic>> _unionById(
    dynamic localList,
    dynamic remoteList, {
    String timeField = 'createdAt',
  }) {
    final merged = <String, Map<String, dynamic>>{};
    void ingest(dynamic list) {
      if (list is! List) return;
      for (final raw in list) {
        if (raw is! Map) continue;
        final item = Map<String, dynamic>.from(raw);
        final id = item['id'] as String?;
        if (id == null || id.isEmpty) continue;
        if (!merged.containsKey(id)) {
          merged[id] = item;
        } else {
          final existingTime = _parseIso(merged[id]![timeField]);
          final incomingTime = _parseIso(item[timeField]);
          if (incomingTime.isAfter(existingTime)) {
            merged[id] = item;
          }
        }
      }
    }

    ingest(localList);
    ingest(remoteList);
    return merged.values.toList();
  }

  /// Deterministically merges local and remote sync states:
  /// - Books: newer `lastReadAt` wins reading progress, `isFavorite` is OR-merged, local paths are preserved.
  /// - Shelves, highlights, bookmarks, vocabulary: union by `id` (newer timestamp wins on tie).
  /// - Completed chapters: union by `bookId_chapterIndex`.
  /// - Reading sessions: union by `bookId_timestamp`.
  @visibleForTesting
  static Map<String, dynamic> mergeSyncStates(
    Map<String, dynamic> local,
    Map<String, dynamic> remote,
  ) {
    final mergedBooks = <Map<String, dynamic>>[];
    final localIdBySemantic = <String, String>{};
    final booksById = <String, Map<String, dynamic>>{};

    if (local['books'] is List) {
      for (final raw in local['books']) {
        if (raw is! Map) continue;
        final b = Map<String, dynamic>.from(raw);
        final id = b['id'] as String?;
        if (id == null || id.isEmpty) continue;
        booksById[id] = b;
        localIdBySemantic[_bookSemanticKey(b)] = id;
      }
    }

    if (remote['books'] is List) {
      for (final raw in remote['books']) {
        if (raw is! Map) continue;
        final rb = Map<String, dynamic>.from(raw);
        final remoteId = rb['id'] as String?;
        if (remoteId == null || remoteId.isEmpty) continue;

        final matchId = booksById.containsKey(remoteId)
            ? remoteId
            : localIdBySemantic[_bookSemanticKey(rb)];

        if (matchId == null) {
          booksById[remoteId] = rb;
        } else {
          final lb = booksById[matchId]!;
          final localTime = _parseIso(lb['lastReadAt']);
          final remoteTime = _parseIso(rb['lastReadAt']);
          final remoteNewer = remoteTime.isAfter(localTime);

          final isFav = (lb['isFavorite'] == 1 || lb['isFavorite'] == true ||
              rb['isFavorite'] == 1 || rb['isFavorite'] == true)
              ? 1
              : 0;

          final combined = Map<String, dynamic>.from(lb);
          if (remoteNewer) {
            combined['currentChapterOrPage'] = rb['currentChapterOrPage'] ?? lb['currentChapterOrPage'];
            combined['scrollProgress'] = rb['scrollProgress'] ?? lb['scrollProgress'];
            combined['lastReadAt'] = rb['lastReadAt'] ?? lb['lastReadAt'];
            if ((rb['totalChaptersOrPages'] as int? ?? 0) > (lb['totalChaptersOrPages'] as int? ?? 0)) {
              combined['totalChaptersOrPages'] = rb['totalChaptersOrPages'];
            }
          }
          combined['isFavorite'] = isFav;
          // Preserve local filePath & coverPath when present
          combined['filePath'] = (lb['filePath'] as String?)?.isNotEmpty == true
              ? lb['filePath']
              : rb['filePath'];
          combined['coverPath'] = (lb['coverPath'] as String?)?.isNotEmpty == true
              ? lb['coverPath']
              : rb['coverPath'];
          if (rb['fileName'] != null && combined['fileName'] == null) {
            combined['fileName'] = rb['fileName'];
          }
          booksById[matchId] = combined;
        }
      }
    }
    mergedBooks.addAll(booksById.values);

    final mergedShelves = _unionById(local['shelves'], remote['shelves']);
    final mergedHighlights = _unionById(local['highlights'], remote['highlights']);
    final mergedBookmarks = _unionById(local['bookmarks'], remote['bookmarks']);
    final mergedVocab = _unionById(local['vocabulary'], remote['vocabulary'], timeField: 'addedAt');

    // Completed chapters union by bookId_chapterIndex
    final completedMap = <String, Map<String, dynamic>>{};
    void ingestCompleted(dynamic list) {
      if (list is! List) return;
      for (final raw in list) {
        if (raw is! Map) continue;
        final item = Map<String, dynamic>.from(raw)..remove('id');
        final key = '${item['bookId']}_${item['chapterIndex']}';
        completedMap.putIfAbsent(key, () => item);
      }
    }

    ingestCompleted(local['completed_chapters']);
    ingestCompleted(remote['completed_chapters']);

    // Reading sessions union by bookId_timestamp
    final sessionsMap = <String, Map<String, dynamic>>{};
    void ingestSessions(dynamic list) {
      if (list is! List) return;
      for (final raw in list) {
        if (raw is! Map) continue;
        final item = Map<String, dynamic>.from(raw)..remove('id');
        final key = '${item['bookId']}_${item['timestamp']}';
        sessionsMap.putIfAbsent(key, () => item);
      }
    }

    ingestSessions(local['reading_sessions']);
    ingestSessions(remote['reading_sessions']);

    return {
      'version': 1,
      'updatedAt': DateTime.now().toIso8601String(),
      'books': mergedBooks,
      'shelves': mergedShelves,
      'highlights': mergedHighlights,
      'bookmarks': mergedBookmarks,
      'vocabulary': mergedVocab,
      'completed_chapters': completedMap.values.toList(),
      'reading_sessions': sessionsMap.values.toList(),
    };
  }

  /// Tests WebDAV server reachability and credentials.
  static Future<({bool ok, String message})> testConnection(WebDavConfig config) async {
    if (!config.isValid) {
      return (ok: false, message: 'Укажите URL сервера, логин и пароль приложения.');
    }
    try {
      final dio = _buildDio(config);
      final res = await dio.request(
        config.normalizedBaseUrl,
        options: Options(
          method: 'PROPFIND',
          headers: {'Depth': '0'},
        ),
      );
      final code = res.statusCode ?? 0;
      if (code >= 200 && code < 400) {
        return (ok: true, message: 'Подключение успешно! (HTTP $code)');
      }
      if (code == 401 || code == 403) {
        return (ok: false, message: 'Неверный логин или пароль приложения (HTTP $code).');
      }
      return (ok: false, message: 'Сервер ответил статусом HTTP $code.');
    } catch (e) {
      return (ok: false, message: 'Ошибка подключения: $e');
    }
  }

  static Future<void> _ensureRemoteFolder(Dio dio, String folderUrl) async {
    try {
      await dio.request(
        folderUrl,
        options: Options(method: 'MKCOL'),
      );
    } catch (_) {}
  }

  /// Executes full bidirectional WebDAV sync (progress, shelves, notes, bookmarks, vocabulary, stats, and optionally book files).
  static Future<WebDavSyncResult> syncNow(WebDavConfig config) async {
    if (!config.isValid) {
      return const WebDavSyncResult(
        success: false,
        message: 'Заполните адрес WebDAV, логин и пароль приложения.',
      );
    }

    try {
      final dio = _buildDio(config);
      final rootFolderUrl = config.buildRemoteUrl();
      final stateUrl = config.buildRemoteUrl('sync_state.json');

      // 1. Ensure remote /LiReader folder exists
      await _ensureRemoteFolder(dio, rootFolderUrl);

      // 2. Download existing remote sync state (if any)
      Map<String, dynamic> remoteState = {};
      final getRes = await dio.get(
        stateUrl,
        options: Options(responseType: ResponseType.plain),
      );
      if (getRes.statusCode == 401 || getRes.statusCode == 403) {
        return WebDavSyncResult(
          success: false,
          message: 'Ошибка авторизации WebDAV (HTTP ${getRes.statusCode}). Проверьте пароль приложения.',
        );
      }
      if (getRes.statusCode != null && getRes.statusCode! >= 200 && getRes.statusCode! < 300) {
        final rawText = getRes.data?.toString() ?? '';
        if (rawText.trim().isNotEmpty) {
          remoteState = jsonDecode(rawText) as Map<String, dynamic>;
        }
      }

      // 3. Collect local state from SQLite
      final db = await DatabaseHelper.instance.database;
      final localBooks = (await db.query('books')).map((m) {
        final copy = Map<String, dynamic>.from(m);
        final fp = copy['filePath'] as String? ?? '';
        if (fp.isNotEmpty) {
          copy['fileName'] = p.basename(fp);
        }
        return copy;
      }).toList();

      final localState = {
        'books': localBooks,
        'shelves': await db.query('shelves'),
        'highlights': await db.query('highlights'),
        'bookmarks': await db.query('bookmarks'),
        'vocabulary': await db.query('vocabulary'),
        'completed_chapters': await db.query('completed_chapters'),
        'reading_sessions': await db.query('reading_sessions'),
      };

      // 4. Merge states
      final merged = mergeSyncStates(localState, remoteState);

      // 5. Optional bidirectional book file sync
      int filesTransferred = 0;
      if (config.syncBookFiles) {
        final booksFolderUrl = config.buildRemoteUrl('books/');
        await _ensureRemoteFolder(dio, booksFolderUrl);

        final appDocs = await getApplicationDocumentsDirectory();
        final localBooksDir = Directory(p.join(appDocs.path, 'LiReader', 'books'));
        if (!await localBooksDir.exists()) {
          await localBooksDir.create(recursive: true);
        }

        final mergedBooksList = (merged['books'] as List).cast<Map<String, dynamic>>();
        for (final book in mergedBooksList) {
          final filePath = book['filePath'] as String? ?? '';
          final fileName = (book['fileName'] as String?)?.isNotEmpty == true
              ? book['fileName'] as String
              : (filePath.isNotEmpty ? p.basename(filePath) : '');
          if (fileName.isEmpty) continue;

          final remoteBookUrl = config.buildRemoteUrl('books/${Uri.encodeComponent(fileName)}');
          final localFile = filePath.isNotEmpty ? File(filePath) : File(p.join(localBooksDir.path, fileName));
          final existsLocally = localFile.existsSync() && localFile.lengthSync() > 0;

          final headRes = await dio.head(remoteBookUrl);
          final existsRemotely = headRes.statusCode != null && headRes.statusCode! >= 200 && headRes.statusCode! < 300;

          if (existsLocally && !existsRemotely) {
            final bytes = await localFile.readAsBytes();
            final putRes = await dio.put(
              remoteBookUrl,
              data: Stream.fromIterable([bytes]),
              options: Options(
                headers: {
                  'Content-Length': bytes.length,
                  'Content-Type': 'application/octet-stream',
                },
              ),
            );
            if (putRes.statusCode != null && putRes.statusCode! >= 200 && putRes.statusCode! < 300) {
              filesTransferred++;
            }
          } else if (!existsLocally && existsRemotely) {
            final destPath = p.join(localBooksDir.path, fileName);
            final dlRes = await dio.download(remoteBookUrl, destPath);
            if (dlRes.statusCode != null && dlRes.statusCode! >= 200 && dlRes.statusCode! < 300) {
              book['filePath'] = destPath;
              filesTransferred++;
            }
          }
        }
      }

      // 6. Apply merged state into local SQLite inside a transaction
      final mergedBooks = (merged['books'] as List).cast<Map<String, dynamic>>();
      final mergedShelves = (merged['shelves'] as List).cast<Map<String, dynamic>>();
      final mergedHighlights = (merged['highlights'] as List).cast<Map<String, dynamic>>();
      final mergedBookmarks = (merged['bookmarks'] as List).cast<Map<String, dynamic>>();
      final mergedVocab = (merged['vocabulary'] as List).cast<Map<String, dynamic>>();
      final mergedCompleted = (merged['completed_chapters'] as List).cast<Map<String, dynamic>>();
      final mergedSessions = (merged['reading_sessions'] as List).cast<Map<String, dynamic>>();

      await db.transaction((txn) async {
        for (final s in mergedShelves) {
          await txn.insert('shelves', s, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        final validBookIds = <String>{};
        for (final b in mergedBooks) {
          final clean = Map<String, dynamic>.from(b)..remove('fileName');
          await txn.insert('books', clean, conflictAlgorithm: ConflictAlgorithm.replace);
          final id = clean['id'] as String?;
          if (id != null) validBookIds.add(id);
        }
        for (final h in mergedHighlights) {
          if (validBookIds.contains(h['bookId'])) {
            await txn.insert('highlights', h, conflictAlgorithm: ConflictAlgorithm.replace);
          }
        }
        for (final bm in mergedBookmarks) {
          if (validBookIds.contains(bm['bookId'])) {
            await txn.insert('bookmarks', bm, conflictAlgorithm: ConflictAlgorithm.replace);
          }
        }
        for (final v in mergedVocab) {
          await txn.insert('vocabulary', v, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        for (final c in mergedCompleted) {
          await txn.insert('completed_chapters', c, conflictAlgorithm: ConflictAlgorithm.ignore);
        }
        // Deduplicate sessions by checking existing timestamp keys
        final existingSessionsRows = await txn.query('reading_sessions', columns: ['bookId', 'timestamp']);
        final existingKeys = existingSessionsRows
            .map((r) => '${r['bookId']}_${r['timestamp']}')
            .toSet();
        for (final rs in mergedSessions) {
          final key = '${rs['bookId']}_${rs['timestamp']}';
          if (!existingKeys.contains(key)) {
            await txn.insert('reading_sessions', rs, conflictAlgorithm: ConflictAlgorithm.ignore);
            existingKeys.add(key);
          }
        }
      });

      // 7. Upload merged sync_state.json back to WebDAV
      final mergedJson = jsonEncode(merged);
      final putRes = await dio.put(
        stateUrl,
        data: mergedJson,
        options: Options(headers: {'Content-Type': 'application/json; charset=utf-8'}),
      );
      if (putRes.statusCode == null || putRes.statusCode! >= 300) {
        return WebDavSyncResult(
          success: false,
          message: 'Локально обновлено, но загрузка на сервер не удалась (HTTP ${putRes.statusCode}).',
        );
      }

      // 8. Persist updated lastSyncAt timestamp
      await saveConfig(config.copyWith(lastSyncAt: DateTime.now().toIso8601String()));

      final notesTotal = mergedHighlights.length + mergedBookmarks.length + mergedVocab.length;
      final fileNote = config.syncBookFiles ? ' • файлов: $filesTransferred' : '';
      return WebDavSyncResult(
        success: true,
        message: 'Синхронизация завершена! Книг: ${mergedBooks.length} • заметок/слов: $notesTotal$fileNote',
        booksSynced: mergedBooks.length,
        notesSynced: notesTotal,
        filesTransferred: filesTransferred,
      );
    } catch (e) {
      debugPrint('WebDAV sync error: $e');
      return WebDavSyncResult(
        success: false,
        message: 'Ошибка синхронизации: $e',
      );
    }
  }
}
