import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:cryptography/cryptography.dart';

import 'crypto.dart';
import 'models.dart';

String randomToken() {
  final r = Random.secure();
  return List.generate(32, (_) => r.nextInt(16).toRadixString(16)).join();
}

String hashToken(String token) => sha256.convert(utf8.encode(token)).toString();

class AppStore extends ChangeNotifier {
  late SharedPreferences _prefs;

  String deviceId = '';
  String deviceName = '';

  /// Long-term Ed25519 identity. The seed never leaves this device.
  SimpleKeyPair? identity;
  String identityPublicKey = ''; // base64
  String get identityFingerprint =>
      identityPublicKey.isEmpty
          ? ''
          : NexaCrypto.fingerprint(NexaCrypto.unb64(identityPublicKey));
  ThemeMode themeMode = ThemeMode.dark; // default dark, auto when system chosen
  bool themeChosenByUser = false;
  QualityMode quality = QualityMode.original;
  bool soundOn = true;
  bool clipboardSync = true;
  bool autoStart = true;
  List<TrustedDevice> trusted = [];
  Map<String, String> myTokens = {}; // deviceId -> token I present to them
  Set<String> seenNoticeIds = {};
  String lastReportId = '';
  Map<String, dynamic> displayLayout = {}; // displayId -> {x,y,scale}

  String get platform => Platform.isAndroid
      ? 'android'
      : Platform.isWindows
          ? 'windows'
          : Platform.isMacOS
              ? 'macos'
              : 'other';
  bool get isDesktop => Platform.isWindows || Platform.isMacOS;

  Future<void> load(String fallbackName) async {
    _prefs = await SharedPreferences.getInstance();
    deviceId = _prefs.getString('deviceId') ?? '';
    if (deviceId.isEmpty) {
      deviceId = randomToken().substring(0, 16);
      await _prefs.setString('deviceId', deviceId);
    }
    deviceName = _prefs.getString('deviceName') ?? fallbackName;
    var seed = _prefs.getString('identitySeed') ?? '';
    if (seed.isEmpty) {
      seed = NexaCrypto.b64(NexaCrypto.randomBytes(32));
      await _prefs.setString('identitySeed', seed);
    }
    identity = await NexaCrypto.identityFromSeed(NexaCrypto.unb64(seed));
    identityPublicKey =
        NexaCrypto.b64(await NexaCrypto.identityPublicKey(identity!));
    final theme = _prefs.getString('themeMode');
    themeChosenByUser = theme != null;
    themeMode = switch (theme) {
      'light' => ThemeMode.light,
      'system' => ThemeMode.system,
      _ => ThemeMode.dark,
    };
    quality = QualityModeX.fromName(_prefs.getString('quality'));
    soundOn = _prefs.getBool('soundOn') ?? true;
    clipboardSync = _prefs.getBool('clipboardSync') ?? true;
    autoStart = _prefs.getBool('autoStart') ?? true;
    trusted = (_prefs.getStringList('trusted') ?? [])
        .map((s) => TrustedDevice.fromJson(jsonDecode(s)))
        .toList();
    myTokens = Map<String, String>.from(
        jsonDecode(_prefs.getString('myTokens') ?? '{}'));
    seenNoticeIds = (_prefs.getStringList('seenNoticeIds') ?? []).toSet();
    lastReportId = _prefs.getString('lastReportId') ?? '';
    displayLayout =
        Map<String, dynamic>.from(jsonDecode(_prefs.getString('layout') ?? '{}'));
    notifyListeners();
  }

  Future<void> _saveTrusted() async {
    await _prefs.setStringList(
        'trusted', trusted.map((t) => jsonEncode(t.toJson())).toList());
    await _prefs.setString('myTokens', jsonEncode(myTokens));
  }

  bool isTrusted(String id) => trusted.any((t) => t.deviceId == id);

  TrustedDevice? trustedById(String id) {
    for (final t in trusted) {
      if (t.deviceId == id) return t;
    }
    return null;
  }

  Future<void> addTrusted(TrustedDevice t) async {
    trusted.removeWhere((e) => e.deviceId == t.deviceId);
    trusted.add(t);
    await _saveTrusted();
    notifyListeners();
  }

  Future<void> removeTrusted(String id) async {
    trusted.removeWhere((e) => e.deviceId == id);
    myTokens.remove(id);
    await _saveTrusted();
    notifyListeners();
  }

  Future<void> setMyToken(String deviceId, String token) async {
    myTokens[deviceId] = token;
    await _saveTrusted();
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    themeMode = mode;
    themeChosenByUser = true;
    await _prefs.setString('themeMode', mode.name);
    notifyListeners();
  }

  Future<void> setQuality(QualityMode q) async {
    quality = q;
    await _prefs.setString('quality', q.name);
    notifyListeners();
  }

  Future<void> setSoundOn(bool v) async {
    soundOn = v;
    await _prefs.setBool('soundOn', v);
    notifyListeners();
  }

  Future<void> setClipboardSync(bool v) async {
    clipboardSync = v;
    await _prefs.setBool('clipboardSync', v);
    notifyListeners();
  }

  Future<void> setAutoStart(bool v) async {
    autoStart = v;
    await _prefs.setBool('autoStart', v);
    notifyListeners();
  }

  Future<void> setDeviceName(String name) async {
    deviceName = name;
    await _prefs.setString('deviceName', name);
    notifyListeners();
  }

  Future<void> markNoticeSeen(String id) async {
    seenNoticeIds.add(id);
    await _prefs.setStringList('seenNoticeIds', seenNoticeIds.toList());
  }

  Future<void> setLastReportId(String id) async {
    lastReportId = id;
    await _prefs.setString('lastReportId', id);
  }

  Future<void> saveLayout(Map<String, dynamic> layout) async {
    displayLayout = layout;
    await _prefs.setString('layout', jsonEncode(layout));
  }
}
