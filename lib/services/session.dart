import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'discovery.dart';
import 'models.dart';
import 'native_bridge.dart';
import 'protocol.dart';
import 'store.dart';

enum SessionState {
  idle,
  connecting,
  waitingAccept,
  viewing, // I see/control the other device
  hosting, // other device sees/controls mine
  reconnecting,
}

class IncomingRequest {
  final String deviceId;
  final String name;
  final String platform;
  final Completer<bool> decision = Completer<bool>();
  IncomingRequest(this.deviceId, this.name, this.platform);
}

/// Owns the TCP server, outgoing connections, pairing rules and streaming.
///
/// Pairing rules (owner's words):
/// - Accept is asked only the first time.
/// - Trusted device on the same network connects with no Accept.
/// - QR scan connects directly, no Accept (QR token rotates, old photo fails).
class SessionManager extends ChangeNotifier {
  final AppStore store;
  final NativeBridge native;
  SessionManager(this.store, this.native);

  SessionState state = SessionState.idle;
  String? peerName;
  String? peerPlatform;
  String? peerDeviceId;
  List<DisplayInfo> remoteDisplays = [];
  final Map<String, VideoFrame> frames = {};
  int latencyMs = 0;
  double incomingFps = 0;
  bool weakNetwork = false;
  String? statusMessage;
  IncomingRequest? incomingRequest;

  ServerSocket? _server;
  WireConnection? _conn;
  StreamSubscription<WireMessage>? _connSub;
  StreamSubscription<NativeEvent>? _nativeSub;
  Timer? _pingTimer;
  Timer? _clipboardTimer;
  Timer? _qrTimer;
  String _qrToken = '';
  DateTime _qrExpiry = DateTime.fromMillisecondsSinceEpoch(0);
  String _lastClipboard = '';
  bool _userDisconnected = false;
  NearbyDevice? _lastTarget;
  String? _lastQrPayload;
  int _frameCountWindow = 0;
  DateTime _fpsWindowStart = DateTime.now();
  int _pingSentAt = 0;
  bool _audioPlaying = false;

  bool get isActive =>
      state == SessionState.viewing || state == SessionState.hosting;
  bool get isHosting => state == SessionState.hosting;
  bool get isViewing => state == SessionState.viewing;

  String get qrToken {
    if (DateTime.now().isAfter(_qrExpiry)) {
      _qrToken = randomToken();
      _qrExpiry = DateTime.now().add(const Duration(seconds: 60));
    }
    return _qrToken;
  }

  Future<String> qrPayload() async {
    final ip = await DiscoveryService(store).localIp() ?? '';
    return 'nexa://connect?ip=$ip&port=$sessionPort&token=$qrToken'
        '&id=${store.deviceId}&name=${Uri.encodeComponent(store.deviceName)}'
        '&platform=${store.platform}';
  }

  Future<void> startServer() async {
    if (_server != null) return;
    try {
      _server = await ServerSocket.bind(InternetAddress.anyIPv4, sessionPort,
          shared: true);
      _server!.listen(_onIncomingSocket);
    } catch (e) {
      debugPrint('session server failed: $e');
    }
    _nativeSub = native.events.listen(_onNativeEvent);
  }

  // ---------------------------------------------------------------- host side
  void _onIncomingSocket(Socket socket) {
    if (isActive) {
      socket.destroy();
      return;
    }
    final conn = WireConnection(socket);
    var handled = false;
    conn.messages.listen((msg) async {
      if (!handled && msg.type == Msg.hello) {
        handled = true;
        await _handleHello(conn, msg.json);
      } else if (_conn == conn) {
        _onSessionMessage(msg, hosting: true);
      }
    }, onDone: () {
      if (_conn == conn) _teardown(remoteClosed: true);
    });
  }

  Future<void> _handleHello(
      WireConnection conn, Map<String, dynamic> hello) async {
    final peerId = '${hello['deviceId']}';
    final peerName = '${hello['name']}';
    final peerPlatform = '${hello['platform']}';
    final qr = hello['qrToken'] as String?;
    final auth = hello['authToken'] as String?;

    bool authorized = false;
    String? issuedToken;
    if (qr != null && qr.isNotEmpty && qr == _qrToken &&
        DateTime.now().isBefore(_qrExpiry)) {
      authorized = true; // QR scan: direct connect, no Accept
      _qrExpiry = DateTime.fromMillisecondsSinceEpoch(0); // one-time
    } else if (auth != null && auth.isNotEmpty) {
      final t = store.trustedById(peerId);
      if (t != null && t.tokenHash == hashToken(auth)) {
        authorized = true; // trusted: no Accept from second time
      }
    }

    if (!authorized) {
      // First time: ask the owner on this device.
      conn.sendJson(Msg.pairRequest, {'name': store.deviceName});
      final req = IncomingRequest(peerId, peerName, peerPlatform);
      incomingRequest = req;
      notifyListeners();
      final accepted = await req.decision.future
          .timeout(const Duration(seconds: 60), onTimeout: () => false);
      incomingRequest = null;
      notifyListeners();
      if (!accepted) {
        conn.sendJson(Msg.pairReject, {'reason': 'declined'});
        await conn.flush();
        conn.close();
        return;
      }
      authorized = true;
    }

    // Issue/refresh a trusted token for next time.
    issuedToken = randomToken();
    await store.addTrusted(TrustedDevice(
      deviceId: peerId,
      name: peerName,
      platform: peerPlatform,
      tokenHash: hashToken(issuedToken),
    ));

    _conn = conn;
    peerDeviceId = peerId;
    this.peerName = peerName;
    this.peerPlatform = peerPlatform;
    state = SessionState.hosting;
    _userDisconnected = false;
    notifyListeners();

    final displays = await native.getDisplays();
    conn.sendJson(Msg.authOk, {
      'token': issuedToken,
      'name': store.deviceName,
      'platform': store.platform,
      'displays': displays.map((d) => d.toJson()).toList(),
    });
    await _startHostingCapture();
    _startClipboardSync();
    _startPing();
  }

  Future<void> _startHostingCapture() async {
    final ok = await native.startCapture(store.quality, audio: store.soundOn);
    if (!ok) {
      statusMessage =
          'Screen permission was not given. Allow screen recording to share.';
      notifyListeners();
    }
  }

  void answerIncoming(bool accept) {
    incomingRequest?.decision.complete(accept);
  }

  // -------------------------------------------------------------- viewer side
  Future<void> connectTo(NearbyDevice device) async {
    _lastTarget = device;
    _lastQrPayload = null;
    await _connect(device.ip, device.port, device.deviceId, device.name,
        device.platform);
  }

  Future<void> connectByQr(String payload) async {
    final uri = Uri.tryParse(payload);
    if (uri == null || uri.scheme != 'nexa') {
      statusMessage = 'This QR code is not a Nexa Screen Share code.';
      notifyListeners();
      return;
    }
    _lastQrPayload = payload;
    _lastTarget = null;
    await _connect(
      uri.queryParameters['ip'] ?? '',
      int.tryParse(uri.queryParameters['port'] ?? '') ?? sessionPort,
      uri.queryParameters['id'] ?? '',
      uri.queryParameters['name'] ?? 'Device',
      uri.queryParameters['platform'] ?? '',
      qrToken: uri.queryParameters['token'],
    );
  }

  Future<void> _connect(String ip, int port, String deviceId, String name,
      String platform,
      {String? qrToken}) async {
    if (isActive) await disconnect();
    state = SessionState.connecting;
    peerName = name;
    peerPlatform = platform;
    peerDeviceId = deviceId;
    statusMessage = null;
    _userDisconnected = false;
    notifyListeners();
    try {
      final socket =
          await Socket.connect(ip, port, timeout: const Duration(seconds: 8));
      socket.setOption(SocketOption.tcpNoDelay, true);
      final conn = WireConnection(socket);
      _conn = conn;
      _connSub = conn.messages.listen(
        (msg) => _onSessionMessage(msg, hosting: false),
        onDone: () => _onConnectionLost(),
        onError: (_) => _onConnectionLost(),
      );
      conn.sendJson(Msg.hello, {
        'deviceId': store.deviceId,
        'name': store.deviceName,
        'platform': store.platform,
        'version': appVersion,
        'mode': 'view',
        if (qrToken != null) 'qrToken': qrToken,
        if (store.myTokens[deviceId] != null)
          'authToken': store.myTokens[deviceId],
      });
    } catch (e) {
      state = SessionState.idle;
      statusMessage = 'Could not connect. Check both devices are on the '
          'same network and the app is open on the other device.';
      notifyListeners();
    }
  }

  void _onConnectionLost() {
    if (_userDisconnected || state == SessionState.idle) {
      _teardown(remoteClosed: true);
      return;
    }
    // Auto-reconnect for a while when the network hiccups.
    final wasViewing = state == SessionState.viewing ||
        state == SessionState.connecting ||
        state == SessionState.waitingAccept;
    _cleanupConnection();
    if (wasViewing && (_lastTarget != null || _lastQrPayload != null)) {
      state = SessionState.reconnecting;
      statusMessage = 'Connection lost. Reconnecting…';
      notifyListeners();
      _reconnectLoop(0);
    } else {
      _teardown(remoteClosed: true);
    }
  }

  Future<void> _reconnectLoop(int attempt) async {
    if (_userDisconnected || attempt > 15) {
      if (!_userDisconnected) {
        statusMessage = 'Could not reconnect.';
      }
      state = SessionState.idle;
      notifyListeners();
      return;
    }
    await Future.delayed(const Duration(seconds: 2));
    if (_userDisconnected) return;
    if (_lastTarget != null) {
      final t = _lastTarget!;
      await _connect(t.ip, t.port, t.deviceId, t.name, t.platform);
    } else if (_lastQrPayload != null) {
      // QR token is one-time; after first connect we hold a trusted token,
      // so reconnect by address with the trusted token instead.
      final uri = Uri.parse(_lastQrPayload!);
      await _connect(
        uri.queryParameters['ip'] ?? '',
        int.tryParse(uri.queryParameters['port'] ?? '') ?? sessionPort,
        uri.queryParameters['id'] ?? '',
        uri.queryParameters['name'] ?? 'Device',
        uri.queryParameters['platform'] ?? '',
      );
    }
    if (state == SessionState.connecting) {
      // _connect set state; if it failed it set idle -> retry
      await Future.delayed(const Duration(seconds: 3));
      if (state == SessionState.idle && !_userDisconnected) {
        state = SessionState.reconnecting;
        notifyListeners();
        _reconnectLoop(attempt + 1);
      }
    }
  }

  // ------------------------------------------------------------ message pump
  void _onSessionMessage(WireMessage msg, {required bool hosting}) {
    switch (msg.type) {
      case Msg.pairRequest:
        state = SessionState.waitingAccept;
        statusMessage = 'Waiting for $peerName to accept…';
        notifyListeners();
        break;
      case Msg.pairReject:
        statusMessage = '$peerName declined the connection.';
        _userDisconnected = true;
        _teardown(remoteClosed: true);
        break;
      case Msg.authOk:
        final j = msg.json;
        final token = j['token'] as String?;
        if (token != null && peerDeviceId != null) {
          store.setMyToken(peerDeviceId!, token);
          store.addTrusted(TrustedDevice(
            deviceId: peerDeviceId!,
            name: peerName ?? 'Device',
            platform: peerPlatform ?? '',
            tokenHash: hashToken(token),
          ));
        }
        remoteDisplays = ((j['displays'] as List?) ?? [])
            .map((e) => DisplayInfo.fromMap(
                Map<dynamic, dynamic>.from(e as Map)))
            .toList();
        state = SessionState.viewing;
        statusMessage = null;
        frames.clear();
        _startClipboardSync();
        _startPing();
        _sendQuality();
        notifyListeners();
        break;
      case Msg.displays:
        remoteDisplays = ((msg.json['displays'] as List?) ?? [])
            .map((e) => DisplayInfo.fromMap(
                Map<dynamic, dynamic>.from(e as Map)))
            .toList();
        notifyListeners();
        break;
      case Msg.video:
        if (!hosting) {
          final v = WireConnection.parseVideo(msg.payload);
          frames[v.displayId] =
              VideoFrame(v.displayId, v.width, v.height, v.jpeg);
          _frameCountWindow++;
          final now = DateTime.now();
          final elapsed = now.difference(_fpsWindowStart).inMilliseconds;
          if (elapsed >= 2000) {
            incomingFps = _frameCountWindow * 1000 / elapsed;
            _frameCountWindow = 0;
            _fpsWindowStart = now;
            // Weak network: tell the user, never silently lower quality.
            weakNetwork =
                store.quality == QualityMode.original && incomingFps < 8;
          }
          notifyListeners();
        }
        break;
      case Msg.audio:
        if (!hosting && store.soundOn) {
          if (!_audioPlaying) {
            _audioPlaying = true;
            native.playAudio(48000, 2);
          }
          native.feedAudio(msg.payload);
        }
        break;
      case Msg.control:
        if (hosting) native.injectControl(msg.json);
        break;
      case Msg.clipboard:
        if (store.clipboardSync) {
          _lastClipboard = msg.text;
          Clipboard.setData(ClipboardData(text: msg.text));
        }
        break;
      case Msg.quality:
        if (hosting) {
          final q = QualityModeX.fromName(msg.json['quality'] as String?);
          native.setCaptureQuality(q);
        }
        break;
      case Msg.ping:
        _conn?.send(Msg.pong, msg.payload);
        break;
      case Msg.pong:
        latencyMs = DateTime.now().millisecondsSinceEpoch - _pingSentAt;
        notifyListeners();
        break;
      case Msg.bye:
        _userDisconnected = true;
        _teardown(remoteClosed: true);
        break;
      case Msg.error:
        statusMessage = '${msg.json['message']}';
        notifyListeners();
        break;
    }
  }

  void _onNativeEvent(NativeEvent e) {
    if (state != SessionState.hosting || _conn == null) {
      if (e.kind == 'captureStopped' && state == SessionState.hosting) {
        statusMessage = 'Screen sharing stopped.';
        disconnect();
      }
      return;
    }
    switch (e.kind) {
      case 'video':
        final jpeg = e.data['jpeg'];
        if (jpeg is Uint8List) {
          _conn!.sendVideo(
            '${e.data['displayId']}',
            (e.data['width'] as num?)?.toInt() ?? 0,
            (e.data['height'] as num?)?.toInt() ?? 0,
            jpeg,
          );
        }
        break;
      case 'audio':
        final pcm = e.data['pcm'];
        if (pcm is Uint8List && store.soundOn) {
          _conn!.send(Msg.audio, pcm);
        }
        break;
      case 'captureStopped':
        statusMessage = 'Screen sharing stopped.';
        disconnect();
        break;
      case 'error':
        statusMessage = '${e.data['message']}';
        notifyListeners();
        break;
    }
  }

  // ------------------------------------------------------------------ actions
  void sendControl(Map<String, dynamic> control) {
    _conn?.sendJson(Msg.control, control);
  }

  void _sendQuality() {
    _conn?.sendJson(Msg.quality, {'quality': store.quality.name});
  }

  Future<void> setQuality(QualityMode q) async {
    await store.setQuality(q);
    weakNetwork = false;
    if (state == SessionState.viewing) _sendQuality();
    if (state == SessionState.hosting) native.setCaptureQuality(q);
    notifyListeners();
  }

  void _startPing() {
    _pingTimer?.cancel();
    _pingTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      _pingSentAt = DateTime.now().millisecondsSinceEpoch;
      _conn?.send(Msg.ping, utf8.encode('$_pingSentAt'));
    });
  }

  void _startClipboardSync() {
    _clipboardTimer?.cancel();
    if (!store.clipboardSync) return;
    _clipboardTimer =
        Timer.periodic(const Duration(milliseconds: 1500), (_) async {
      if (!isActive) return;
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text ?? '';
      if (text.isNotEmpty && text != _lastClipboard) {
        _lastClipboard = text;
        _conn?.send(Msg.clipboard, utf8.encode(text));
      }
    });
  }

  Future<void> disconnect() async {
    _userDisconnected = true;
    _conn?.send(Msg.bye, const []);
    await _conn?.flush();
    _teardown(remoteClosed: false);
  }

  void _cleanupConnection() {
    _connSub?.cancel();
    _connSub = null;
    _conn?.close();
    _conn = null;
    _pingTimer?.cancel();
    _clipboardTimer?.cancel();
    if (_audioPlaying) {
      _audioPlaying = false;
      native.stopAudio();
    }
  }

  void _teardown({required bool remoteClosed}) {
    final wasHosting = state == SessionState.hosting;
    _cleanupConnection();
    if (wasHosting) native.stopCapture();
    state = SessionState.idle;
    frames.clear();
    remoteDisplays = [];
    weakNetwork = false;
    incomingFps = 0;
    latencyMs = 0;
    if (remoteClosed && statusMessage == null) {
      // keep last status if any
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _qrTimer?.cancel();
    _cleanupConnection();
    _server?.close();
    _nativeSub?.cancel();
    super.dispose();
  }
}
