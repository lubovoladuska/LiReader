import 'dart:ffi' as ffi;
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

typedef _SetThreadExecutionStateNative = ffi.Uint32 Function(ffi.Uint32 esFlags);
typedef _SetThreadExecutionStateDart = int Function(int esFlags);

class ReaderHardwareService {
  static final ReaderHardwareService instance = ReaderHardwareService._();
  ReaderHardwareService._();

  static const MethodChannel _channel = MethodChannel('com.lireader.app/hardware');

  // Win32 SetThreadExecutionState flags
  static const int _esContinuous = 0x80000000;
  static const int _esSystemRequired = 0x00000001;
  static const int _esDisplayRequired = 0x00000002;

  _SetThreadExecutionStateDart? _win32SetExecutionState;
  bool _channelInitialized = false;
  VoidCallback? _onVolumeDown;
  VoidCallback? _onVolumeUp;
  void Function(String action)? _onMediaKey;

  void _ensureChannelBound() {
    if (_channelInitialized) return;
    _channelInitialized = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onVolumeKey') {
        final dir = call.arguments as String?;
        if (dir == 'down') {
          _onVolumeDown?.call();
        } else if (dir == 'up') {
          _onVolumeUp?.call();
        }
      } else if (call.method == 'onMediaKey') {
        final action = call.arguments as String?;
        if (action != null) {
          _onMediaKey?.call(action);
        }
      }
    });
  }

  /// Prevents the display from sleeping while a book is open (Android & Windows).
  Future<void> setKeepScreenOn(bool enable) async {
    if (kIsWeb) return;
    if (Platform.isAndroid) {
      try {
        await _channel.invokeMethod('setKeepScreenOn', {'enable': enable});
      } catch (_) {}
    } else if (Platform.isWindows) {
      try {
        _win32SetExecutionState ??= ffi.DynamicLibrary.open('kernel32.dll')
            .lookupFunction<_SetThreadExecutionStateNative, _SetThreadExecutionStateDart>(
              'SetThreadExecutionState',
            );
        final flags = enable
            ? (_esContinuous | _esDisplayRequired | _esSystemRequired)
            : _esContinuous;
        _win32SetExecutionState!(flags);
      } catch (_) {}
    }
  }

  /// Sets reader window brightness (`0.05..1.0`), or `< 0` / `null` to restore system brightness.
  Future<void> setWindowBrightness(double? brightness) async {
    if (kIsWeb || !Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('setWindowBrightness', {
        'brightness': (brightness == null || brightness < 0.0) ? -1.0 : brightness.clamp(0.02, 1.0),
      });
    } catch (_) {}
  }

  /// Enables or disables hardware volume-button interception for page turning on Android.
  Future<void> configureVolumeKeyPaging({
    required bool enable,
    VoidCallback? onVolumeDown,
    VoidCallback? onVolumeUp,
  }) async {
    _onVolumeDown = enable ? onVolumeDown : null;
    _onVolumeUp = enable ? onVolumeUp : null;
    if (kIsWeb || !Platform.isAndroid) return;
    _ensureChannelBound();
    try {
      await _channel.invokeMethod('setVolumeKeyIntercept', {'enable': enable});
    } catch (_) {}
  }

  /// Enables or disables headset / media button interception on Android during TTS playback.
  Future<void> configureMediaButtons({
    required bool enable,
    void Function(String action)? onMediaKey,
  }) async {
    _onMediaKey = enable ? onMediaKey : null;
    if (kIsWeb || !Platform.isAndroid) return;
    _ensureChannelBound();
    try {
      await _channel.invokeMethod('setMediaButtonIntercept', {'enable': enable});
    } catch (_) {}
  }

  /// Computes software dimming overlay opacity (`0.0..0.78`) for Windows monitors
  /// and ultra-low night brightness levels (`< 0.18`) on Android.
  static double computeSoftwareDimOverlay(double readerBrightness, {required bool isAndroid}) {
    if (readerBrightness < 0.0) return 0.0; // System auto brightness
    final b = readerBrightness.clamp(0.05, 1.0);
    if (isAndroid) {
      // Hardware backlight handles 0.18..1.0; below 0.18 add extra OLED night dimming
      if (b >= 0.18) return 0.0;
      return ((0.18 - b) / 0.18 * 0.45).clamp(0.0, 0.45);
    }
    // Desktop monitor software brightness curve (1.0 -> 0.0 dim, 0.05 -> 0.76 dim)
    return ((1.0 - b) * 0.80).clamp(0.0, 0.78);
  }
}
