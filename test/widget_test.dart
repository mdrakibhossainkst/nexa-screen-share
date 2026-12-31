import 'package:flutter_test/flutter_test.dart';
import 'package:nexa_screen_share/services/protocol.dart';
import 'dart:convert';
import 'dart:typed_data';

void main() {
  test('video frame header round trip', () {
    final header = utf8.encode(jsonEncode({'d': 'main', 'w': 1920, 'h': 1080}));
    final payload = <int>[
      (header.length >> 8) & 0xff,
      header.length & 0xff,
      ...header,
      1, 2, 3,
    ];
    final parsed = WireConnection.parseVideo(Uint8List.fromList(payload));
    expect(parsed.displayId, 'main');
    expect(parsed.width, 1920);
  });
}
