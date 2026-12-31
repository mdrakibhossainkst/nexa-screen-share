import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'crypto.dart';

/// Nexa Screen Share LAN protocol v2.
/// Wire format: [4-byte big-endian length][1-byte type][payload]
/// length counts type + payload. After the signed hello handshake every
/// payload is ChaCha20-Poly1305 sealed (see crypto.dart); only the two
/// hello frames travel in the clear and they carry no screen data.
class Msg {
  static const hello = 1;
  static const pairRequest = 2; // host -> viewer: waiting for accept
  static const pairAccept = 3;
  static const pairReject = 4;
  static const authOk = 6;
  static const video = 7; // [2B header len][json header][jpeg]
  static const audio = 8; // raw PCM16
  static const control = 9; // json
  static const clipboard = 10; // utf8
  static const ping = 11;
  static const pong = 12;
  static const bye = 13;
  static const quality = 14; // json
  static const displays = 15; // json list
  static const error = 16; // json
}

class WireMessage {
  final int type;
  final Uint8List payload;
  WireMessage(this.type, this.payload);
  Map<String, dynamic> get json =>
      jsonDecode(utf8.decode(payload)) as Map<String, dynamic>;
  String get text => utf8.decode(payload);
}

class WireConnection {
  final Socket socket;
  final _controller = StreamController<WireMessage>.broadcast();
  final BytesBuilder _buffer = BytesBuilder(copy: false);
  bool _closed = false;
  SecretKey? _sendKey;
  SecretKey? _receiveKey;
  int _sendDirection = 0;
  int _receiveDirection = 0;
  int _sendCounter = 0;
  int _receiveCounter = 0;
  Future<void> _sendChain = Future.value();
  Future<void> _receiveChain = Future.value();

  bool get encrypted => _sendKey != null;

  void enableEncryption({
    required SecretKey sendKey,
    required SecretKey receiveKey,
    required bool isClient,
  }) {
    _sendKey = sendKey;
    _receiveKey = receiveKey;
    _sendDirection = isClient ? 1 : 2;
    _receiveDirection = isClient ? 2 : 1;
    _sendCounter = 0;
    _receiveCounter = 0;
  }

  WireConnection(this.socket) {
    socket.listen(
      _onData,
      onDone: _close,
      onError: (_) => _close(),
      cancelOnError: true,
    );
  }

  Stream<WireMessage> get messages => _controller.stream;
  bool get closed => _closed;
  String get remoteIp => socket.remoteAddress.address;

  void _onData(Uint8List data) {
    _buffer.add(data);
    while (true) {
      final bytes = _buffer.toBytes();
      if (bytes.length < 4) return;
      final len = ByteData.sublistView(bytes, 0, 4).getUint32(0, Endian.big);
      if (len <= 0 || len > 32 * 1024 * 1024) {
        close();
        return;
      }
      if (bytes.length < 4 + len) return;
      final type = bytes[4];
      final payload = Uint8List.sublistView(bytes, 5, 4 + len);
      final rest = bytes.sublist(4 + len);
      _buffer.clear();
      if (rest.isNotEmpty) _buffer.add(rest);
      final raw = Uint8List.fromList(payload);
      if (_receiveKey == null) {
        if (!_controller.isClosed) {
          _controller.add(WireMessage(type, raw));
        }
      } else {
        // Decrypt strictly in order; a wrong key, a tampered frame or a
        // replayed counter fails authentication and drops the connection.
        final counter = _receiveCounter++;
        _receiveChain = _receiveChain.then((_) async {
          try {
            final clear = await NexaCrypto.open(
              key: _receiveKey!,
              direction: _receiveDirection,
              counter: counter,
              frameType: type,
              sealed: raw,
            );
            if (!_controller.isClosed) {
              _controller.add(WireMessage(type, clear));
            }
          } catch (_) {
            close();
          }
        });
      }
    }
  }

  void send(int type, List<int> payload) {
    if (_closed) return;
    if (_sendKey == null) {
      _writeFrame(type, payload);
      return;
    }
    final counter = _sendCounter++;
    _sendChain = _sendChain.then((_) async {
      if (_closed) return;
      try {
        final sealed = await NexaCrypto.seal(
          key: _sendKey!,
          direction: _sendDirection,
          counter: counter,
          frameType: type,
          clear: payload,
        );
        _writeFrame(type, sealed);
      } catch (_) {
        close();
      }
    });
  }

  void _writeFrame(int type, List<int> payload) {
    final header = ByteData(5)
      ..setUint32(0, payload.length + 1, Endian.big)
      ..setUint8(4, type);
    try {
      socket.add(header.buffer.asUint8List());
      socket.add(payload);
    } catch (_) {
      close();
    }
  }

  void sendJson(int type, Map<String, dynamic> map) =>
      send(type, utf8.encode(jsonEncode(map)));

  void sendVideo(String displayId, int width, int height, Uint8List jpeg) {
    final headerJson =
        utf8.encode(jsonEncode({'d': displayId, 'w': width, 'h': height}));
    final payload = BytesBuilder(copy: false)
      ..add([(headerJson.length >> 8) & 0xff, headerJson.length & 0xff])
      ..add(headerJson)
      ..add(jpeg);
    send(Msg.video, payload.toBytes());
  }

  static ({String displayId, int width, int height, Uint8List jpeg})
      parseVideo(Uint8List payload) {
    final hlen = (payload[0] << 8) | payload[1];
    final header =
        jsonDecode(utf8.decode(payload.sublist(2, 2 + hlen))) as Map;
    return (
      displayId: '${header['d']}',
      width: (header['w'] as num).toInt(),
      height: (header['h'] as num).toInt(),
      jpeg: Uint8List.sublistView(payload, 2 + hlen),
    );
  }

  Future<void> flush() async {
    try {
      await _sendChain;
      await socket.flush();
    } catch (_) {}
  }

  void _close() {
    if (_closed) return;
    _closed = true;
    if (!_controller.isClosed) _controller.close();
  }

  void close() {
    _close();
    try {
      socket.destroy();
    } catch (_) {}
  }
}
