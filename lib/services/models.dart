import 'dart:typed_data';

class DisplayInfo {
  final String id;
  final String name;
  final int width;
  final int height;
  final int x;
  final int y;
  final bool primary;
  const DisplayInfo({
    required this.id,
    required this.name,
    required this.width,
    required this.height,
    this.x = 0,
    this.y = 0,
    this.primary = false,
  });
  factory DisplayInfo.fromMap(Map<dynamic, dynamic> m) => DisplayInfo(
        id: '${m['id']}',
        name: '${m['name'] ?? m['id']}',
        width: (m['width'] as num?)?.toInt() ?? 0,
        height: (m['height'] as num?)?.toInt() ?? 0,
        x: (m['x'] as num?)?.toInt() ?? 0,
        y: (m['y'] as num?)?.toInt() ?? 0,
        primary: m['primary'] == true,
      );
  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'width': width,
        'height': height,
        'x': x,
        'y': y,
        'primary': primary,
      };
  double get aspect => height == 0 ? 16 / 9 : width / height;
}

class NearbyDevice {
  final String deviceId;
  final String name;
  final String platform; // android | windows | macos
  final String ip;
  final int port;
  final String version;
  DateTime lastSeen;
  NearbyDevice({
    required this.deviceId,
    required this.name,
    required this.platform,
    required this.ip,
    required this.port,
    required this.version,
    required this.lastSeen,
  });
  bool get isDesktop => platform == 'windows' || platform == 'macos';
  String get platformLabel => switch (platform) {
        'android' => 'Mobile',
        'windows' => 'Windows',
        'macos' => 'Mac',
        _ => platform,
      };
}

class TrustedDevice {
  final String deviceId;
  final String name;
  final String platform;
  final String tokenHash;

  /// Ed25519 identity public key (base64). A trusted device must prove it
  /// holds the matching private key; claiming the id is not enough.
  final String publicKey;
  const TrustedDevice({
    required this.deviceId,
    required this.name,
    required this.platform,
    required this.tokenHash,
    this.publicKey = '',
  });
  Map<String, dynamic> toJson() => {
        'deviceId': deviceId,
        'name': name,
        'platform': platform,
        'tokenHash': tokenHash,
        'publicKey': publicKey,
      };
  factory TrustedDevice.fromJson(Map<String, dynamic> j) => TrustedDevice(
        deviceId: '${j['deviceId']}',
        name: '${j['name']}',
        platform: '${j['platform']}',
        tokenHash: '${j['tokenHash']}',
        publicKey: '${j['publicKey'] ?? ''}',
      );
}

enum QualityMode { original, balanced, smooth }

extension QualityModeX on QualityMode {
  String get label => switch (this) {
        QualityMode.original => 'Original quality',
        QualityMode.balanced => 'Balanced',
        QualityMode.smooth => 'Smooth',
      };
  int get jpegQuality => switch (this) {
        QualityMode.original => 88,
        QualityMode.balanced => 72,
        QualityMode.smooth => 55,
      };
  int get fps => switch (this) {
        QualityMode.original => 30,
        QualityMode.balanced => 24,
        QualityMode.smooth => 30,
      };
  double get scale => switch (this) {
        QualityMode.original => 1.0,
        QualityMode.balanced => 1.0,
        QualityMode.smooth => 0.6,
      };
  static QualityMode fromName(String? n) => QualityMode.values.firstWhere(
        (q) => q.name == n,
        orElse: () => QualityMode.original,
      );
}

class VideoFrame {
  final String displayId;
  final int width;
  final int height;
  final Uint8List jpeg;
  final DateTime at;
  VideoFrame(this.displayId, this.width, this.height, this.jpeg)
      : at = DateTime.now();
}
