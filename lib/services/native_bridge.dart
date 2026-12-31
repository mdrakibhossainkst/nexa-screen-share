import 'dart:async';

import 'package:flutter/services.dart';

import 'models.dart';

class NativeEvent {
  final String kind;
  final Map<dynamic, dynamic> data;
  NativeEvent(this.kind, this.data);
}

/// Bridge to platform native capture / control / audio code.
/// Implemented in Kotlin (Android), C++ (Windows), Swift (macOS).
class NativeBridge {
  static const _method = MethodChannel('nexa/screen_share');
  static const _events = EventChannel('nexa/screen_share/events');

  Stream<NativeEvent>? _stream;
  Stream<NativeEvent> get events {
    _stream ??= _events.receiveBroadcastStream().map((e) {
      final map = e as Map<dynamic, dynamic>;
      return NativeEvent('${map['kind']}', map);
    });
    return _stream!;
  }

  Future<List<DisplayInfo>> getDisplays() async {
    try {
      final list = await _method.invokeListMethod<dynamic>('getDisplays');
      return (list ?? [])
          .map((e) => DisplayInfo.fromMap(e as Map<dynamic, dynamic>))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<bool> startCapture(QualityMode q, {required bool audio}) async {
    try {
      return await _method.invokeMethod<bool>('startCapture', {
            'quality': q.jpegQuality,
            'fps': q.fps,
            'scale': q.scale,
            'audio': audio,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<void> stopCapture() async {
    try {
      await _method.invokeMethod('stopCapture');
    } catch (_) {}
  }

  Future<void> setCaptureQuality(QualityMode q) async {
    try {
      await _method.invokeMethod('setCaptureQuality', {
        'quality': q.jpegQuality,
        'fps': q.fps,
        'scale': q.scale,
      });
    } catch (_) {}
  }

  Future<bool> injectControl(Map<String, dynamic> control) async {
    try {
      return await _method.invokeMethod<bool>('injectControl', control) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<void> openAccessibilitySettings() async {
    try {
      await _method.invokeMethod('openAccessibilitySettings');
    } catch (_) {}
  }

  Future<void> playAudio(int sampleRate, int channels) async {
    try {
      await _method.invokeMethod(
          'playAudio', {'sampleRate': sampleRate, 'channels': channels});
    } catch (_) {}
  }

  Future<void> feedAudio(Uint8List pcm) async {
    try {
      await _method.invokeMethod('feedAudio', {'pcm': pcm});
    } catch (_) {}
  }

  Future<void> stopAudio() async {
    try {
      await _method.invokeMethod('stopAudio');
    } catch (_) {}
  }

  Future<bool> installApk(String path) async {
    try {
      return await _method.invokeMethod<bool>('installApk', {'path': path}) ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<String> deviceName() async {
    try {
      return await _method.invokeMethod<String>('getDeviceName') ?? 'Device';
    } catch (_) {
      return 'Device';
    }
  }

  Future<({bool ok, String reason})> checkIntegrity() async {
    try {
      final r = await _method.invokeMapMethod<dynamic, dynamic>(
          'checkIntegrity');
      return (ok: r?['ok'] == true, reason: '${r?['reason'] ?? ''}');
    } catch (_) {
      // Desktop builds without the check yet: do not block the owner.
      return (ok: true, reason: '');
    }
  }

  Future<void> setAllowQuit(bool allow) async {
    try {
      await _method.invokeMethod('setAllowQuit', {'allow': allow});
    } catch (_) {}
  }
}
