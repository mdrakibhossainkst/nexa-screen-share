import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hashes;
import 'package:cryptography/cryptography.dart';

/// Authenticated encryption for the LAN session (protocol v2).
///
/// - Every device has a long-term Ed25519 identity key. The public key is
///   remembered for trusted devices, so a device must *prove* it holds the
///   private key — claiming a device id is not enough.
/// - Each session uses a fresh X25519 key exchange; the shared secret is
///   run through HKDF and every frame (video, audio, control, clipboard)
///   is sealed with ChaCha20-Poly1305. Counters in the nonce make replay
///   of a captured frame fail.
class NexaCrypto {
  static final _ed = Ed25519();
  static final _x = X25519();
  static final _aead = ChaCha20.poly1305Aead();
  static final _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);

  static List<int> randomBytes(int n) {
    final r = Random.secure();
    return List.generate(n, (_) => r.nextInt(256));
  }

  static String b64(List<int> bytes) => base64Encode(bytes);
  static Uint8List unb64(String s) => base64Decode(s);

  static String fingerprint(List<int> publicKey) =>
      hashes.sha256.convert(publicKey).toString().substring(0, 32);

  /// Identity key pair from a stored 32-byte seed.
  static Future<SimpleKeyPair> identityFromSeed(List<int> seed) =>
      _ed.newKeyPairFromSeed(seed);

  static Future<List<int>> identityPublicKey(SimpleKeyPair pair) async =>
      (await pair.extractPublicKey()).bytes;

  static List<int> transcript({
    required String deviceId,
    required List<int> ephemeralPublicKey,
    required List<int> nonce,
  }) =>
      utf8.encode('nexa-screen-share-v2|$deviceId|'
          '${b64(ephemeralPublicKey)}|${b64(nonce)}');

  static Future<List<int>> sign(
          SimpleKeyPair identity, List<int> message) async =>
      (await _ed.sign(message, keyPair: identity)).bytes;

  static Future<bool> verify({
    required List<int> publicKey,
    required List<int> message,
    required List<int> signature,
  }) async {
    try {
      return await _ed.verify(
        message,
        signature: Signature(
          signature,
          publicKey: SimplePublicKey(publicKey, type: KeyPairType.ed25519),
        ),
      );
    } catch (_) {
      return false;
    }
  }

  static Future<SimpleKeyPair> newEphemeral() => _x.newKeyPair();

  static Future<List<int>> ephemeralPublicKey(SimpleKeyPair pair) async =>
      (await pair.extractPublicKey()).bytes;

  /// Directional session keys. [isClient] picks which key seals our frames.
  static Future<({SecretKey send, SecretKey receive})> sessionKeys({
    required SimpleKeyPair ephemeral,
    required List<int> peerEphemeralPublicKey,
    required List<int> clientNonce,
    required List<int> serverNonce,
    required bool isClient,
  }) async {
    final shared = await _x.sharedSecretKey(
      keyPair: ephemeral,
      remotePublicKey:
          SimplePublicKey(peerEphemeralPublicKey, type: KeyPairType.x25519),
    );
    Future<SecretKey> derive(String label) => _hkdf.deriveKey(
          secretKey: shared,
          nonce: [...clientNonce, ...serverNonce],
          info: utf8.encode('nexa-screen-share-v2-$label'),
        );
    final clientToServer = await derive('c2s');
    final serverToClient = await derive('s2c');
    return isClient
        ? (send: clientToServer, receive: serverToClient)
        : (send: serverToClient, receive: clientToServer);
  }

  static List<int> _nonce(int direction, int counter) {
    final n = Uint8List(12);
    n[0] = direction;
    ByteData.sublistView(n).setUint64(1, counter, Endian.big);
    return n;
  }

  /// Sealed payload: 16-byte Poly1305 tag followed by ciphertext.
  static Future<Uint8List> seal({
    required SecretKey key,
    required int direction,
    required int counter,
    required int frameType,
    required List<int> clear,
  }) async {
    final box = await _aead.encrypt(
      clear,
      secretKey: key,
      nonce: _nonce(direction, counter),
      aad: [frameType],
    );
    return Uint8List.fromList([...box.mac.bytes, ...box.cipherText]);
  }

  static Future<Uint8List> open({
    required SecretKey key,
    required int direction,
    required int counter,
    required int frameType,
    required List<int> sealed,
  }) async {
    if (sealed.length < 16) throw const FormatException('sealed too short');
    final box = SecretBox(
      sealed.sublist(16),
      nonce: _nonce(direction, counter),
      mac: Mac(sealed.sublist(0, 16)),
    );
    final clear = await _aead.decrypt(box, secretKey: key, aad: [frameType]);
    return Uint8List.fromList(clear);
  }
}
