import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Nexa Screen Share LAN protocol v1.
/// Wire format: [4-byte big-endian length][1-byte type][payload]
/// length counts type + payload.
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
      if (len <= 0 || len > 64 * 1024 * 1024) {
        close();
        return;
      }
      if (bytes.length < 4 + len) return;
      final type = bytes[4];
      final payload = Uint8List.sublistView(bytes, 5, 4 + len);
      final rest = bytes.sublist(4 + len);
      _buffer.clear();
      if (rest.isNotEmpty) _buffer.add(rest);
      if (!_controller.isClosed) {
        _controller.add(WireMessage(type, Uint8List.fromList(payload)));
      }
    }
  }

  void send(int type, List<int> payload) {
    if (_closed) return;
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
