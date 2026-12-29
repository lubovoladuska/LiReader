import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../providers/library_provider.dart';
import '../../services/webdav_sync_service.dart';
import '../../theme/app_theme.dart';

class WebDavSyncSheet extends StatefulWidget {
  const WebDavSyncSheet({super.key});

  static Future<void> show(BuildContext context) {
    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => const WebDavSyncSheet(),
    );
  }

  @override
  State<WebDavSyncSheet> createState() => _WebDavSyncSheetState();
}

class _WebDavSyncSheetState extends State<WebDavSyncSheet> {
  final TextEditingController _urlCtrl = TextEditingController();
  final TextEditingController _userCtrl = TextEditingController();
  final TextEditingController _passCtrl = TextEditingController();
  final TextEditingController _folderCtrl = TextEditingController(text: '/LiReader');

  bool _syncBookFiles = false;
  bool _obscurePassword = true;
  bool _loading = true;
  bool _busy = false;
  String? _lastSyncAt;
  String? _statusMessage;
  bool _statusOk = true;

  @override
  void initState() {
    super.initState();
    _loadSaved();
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _userCtrl.dispose();
    _passCtrl.dispose();
    _folderCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadSaved() async {
    final cfg = await WebDavSyncService.loadConfig();
    if (!mounted) return;
    setState(() {
      _urlCtrl.text = cfg.url;
      _userCtrl.text = cfg.username;
      _passCtrl.text = cfg.password;
      _folderCtrl.text = cfg.remoteFolder;
      _syncBookFiles = cfg.syncBookFiles;
      _lastSyncAt = cfg.lastSyncAt;
      _loading = false;
    });
  }

  WebDavConfig _buildConfig() {
    return WebDavConfig(
      url: _urlCtrl.text.trim(),
      username: _userCtrl.text.trim(),
      password: _passCtrl.text,
      remoteFolder: _folderCtrl.text.trim().isEmpty ? '/LiReader' : _folderCtrl.text.trim(),
      syncBookFiles: _syncBookFiles,
      lastSyncAt: _lastSyncAt,
    );
  }

  Future<void> _testConnection() async {
    final cfg = _buildConfig();
    setState(() {
      _busy = true;
      _statusMessage = null;
    });
    await WebDavSyncService.saveConfig(cfg);
    final res = await WebDavSyncService.testConnection(cfg);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _statusOk = res.ok;
      _statusMessage = res.message;
    });
  }

  Future<void> _syncNow() async {
    final cfg = _buildConfig();
    setState(() {
      _busy = true;
      _statusMessage = null;
    });
    await WebDavSyncService.saveConfig(cfg);
    final res = await WebDavSyncService.syncNow(cfg);
    final updatedCfg = await WebDavSyncService.loadConfig();
    if (!mounted) return;
    if (res.success) {
      await context.read<LibraryProvider>().loadLibrary();
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _statusOk = res.success;
      _statusMessage = res.message;
      _lastSyncAt = updatedCfg.lastSyncAt;
    });
  }

  String _formatLastSync(String? iso) {
    if (iso == null || iso.isEmpty) return 'Ещё не выполнялась';
    final dt = DateTime.tryParse(iso);
    if (dt == null) return iso;
    final d = dt.day.toString().padLeft(2, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    return '$d.$m.${dt.year} в $hh:$mm';
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.88,
        ),
        decoration: BoxDecoration(
          color: isDark ? AppTheme.darkSurface : Colors.white,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: SafeArea(
          child: _loading
              ? const Padding(
                  padding: EdgeInsets.all(40),
                  child: Center(child: CircularProgressIndicator()),
                )
              : SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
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
                            child: const Icon(Icons.cloud_sync_rounded, color: AppTheme.primaryPinkDark, size: 22),
                          ),
                          const SizedBox(width: 10),
                          const Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Облачная синхронизация (WebDAV)',
                                  style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.bold),
                                ),
                                Text(
                                  'Прямой обмен между Android и Windows без сторонних серверов',
                                  style: TextStyle(fontSize: 11, color: Colors.grey),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.close_rounded),
                            onPressed: () => Navigator.pop(context),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),

                      // Quick Presets
                      Wrap(
                        spacing: 8,
                        children: [
                          ActionChip(
                            label: const Text('Яндекс.Диск', style: TextStyle(fontSize: 12)),
                            onPressed: () => setState(() => _urlCtrl.text = 'https://webdav.yandex.ru'),
                          ),
                          ActionChip(
                            label: const Text('Nextcloud', style: TextStyle(fontSize: 12)),
                            onPressed: () => setState(() {
                              if (!_urlCtrl.text.contains('remote.php')) {
                                _urlCtrl.text = 'https://cloud.example.com/remote.php/dav/files/USER/';
                              }
                            }),
                          ),
                          ActionChip(
                            label: const Text('Другой WebDAV', style: TextStyle(fontSize: 12)),
                            onPressed: () => setState(() => _urlCtrl.text = 'https://'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),

                      TextField(
                        controller: _urlCtrl,
                        decoration: InputDecoration(
                          labelText: 'URL сервера WebDAV',
                          hintText: 'https://webdav.yandex.ru',
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                          isDense: true,
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _userCtrl,
                        decoration: InputDecoration(
                          labelText: 'Логин',
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                          isDense: true,
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _passCtrl,
                        obscureText: _obscurePassword,
                        decoration: InputDecoration(
                          labelText: 'Пароль приложения',
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                          isDense: true,
                          suffixIcon: IconButton(
                            icon: Icon(
                              _obscurePassword ? Icons.visibility_outlined : Icons.visibility_off_outlined,
                              size: 19,
                            ),
                            onPressed: () => setState(() => _obscurePassword = !_obscurePassword),
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: _folderCtrl,
                        decoration: InputDecoration(
                          labelText: 'Папка на диске',
                          hintText: '/LiReader',
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                          isDense: true,
                        ),
                      ),
                      const SizedBox(height: 6),
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        activeTrackColor: AppTheme.primaryPinkDark,
                        title: const Text('Синхронизировать файлы книг', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
                        subtitle: const Text(
                          'Если выключено — синхронизируются только прогресс, закладки, цитаты, словарь и статистика',
                          style: TextStyle(fontSize: 11, color: Colors.grey),
                        ),
                        value: _syncBookFiles,
                        onChanged: (v) => setState(() => _syncBookFiles = v),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Последняя синхронизация: ${_formatLastSync(_lastSyncAt)}',
                        style: const TextStyle(fontSize: 11.5, color: Colors.grey),
                      ),

                      if (_statusMessage != null) ...[
                        const SizedBox(height: 10),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: (_statusOk ? Colors.green : Colors.redAccent).withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: (_statusOk ? Colors.green : Colors.redAccent).withValues(alpha: 0.4),
                            ),
                          ),
                          child: Text(
                            _statusMessage!,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: _statusOk ? Colors.green.shade700 : Colors.redAccent,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],

                      const SizedBox(height: 16),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: _busy ? null : _testConnection,
                              icon: const Icon(Icons.wifi_tethering_rounded, size: 18),
                              label: const Text('Проверить'),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            flex: 2,
                            child: FilledButton.icon(
                              style: FilledButton.styleFrom(
                                backgroundColor: AppTheme.primaryPinkDark,
                                padding: const EdgeInsets.symmetric(vertical: 12),
                              ),
                              onPressed: _busy ? null : _syncNow,
                              icon: _busy
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                                    )
                                  : const Icon(Icons.sync_rounded, size: 19),
                              label: Text(_busy ? 'Синхронизация...' : 'Синхронизировать'),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
        ),
      ),
    );
  }
}
