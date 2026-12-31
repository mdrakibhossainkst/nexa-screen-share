import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nexa_screen_share/services/crypto.dart';

void main() {
  group('authenticated encryption', () {
    test('identity signature proves the trusted key, forgery fails',
        () async {
      final identity =
          await NexaCrypto.identityFromSeed(NexaCrypto.randomBytes(32));
      final pub = await NexaCrypto.identityPublicKey(identity);
      final eph = await NexaCrypto.newEphemeral();
      final ephPub = await NexaCrypto.ephemeralPublicKey(eph);
      final nonce = NexaCrypto.randomBytes(24);
      final message = NexaCrypto.transcript(
          deviceId: 'dev1', ephemeralPublicKey: ephPub, nonce: nonce);
      final sig = await NexaCrypto.sign(identity, message);
      expect(
          await NexaCrypto.verify(
              publicKey: pub, message: message, signature: sig),
          isTrue);
      // A different device claiming the same id cannot sign for this key.
      final impostor =
          await NexaCrypto.identityFromSeed(NexaCrypto.randomBytes(32));
      final forged = await NexaCrypto.sign(impostor, message);
      expect(
          await NexaCrypto.verify(
              publicKey: pub, message: message, signature: forged),
          isFalse);
    });

    test('session keys seal and open both directions', () async {
      final clientEph = await NexaCrypto.newEphemeral();
      final serverEph = await NexaCrypto.newEphemeral();
      final clientNonce = NexaCrypto.randomBytes(24);
      final serverNonce = NexaCrypto.randomBytes(24);
      final clientKeys = await NexaCrypto.sessionKeys(
        ephemeral: clientEph,
        peerEphemeralPublicKey:
            await NexaCrypto.ephemeralPublicKey(serverEph),
        clientNonce: clientNonce,
        serverNonce: serverNonce,
        isClient: true,
      );
      final serverKeys = await NexaCrypto.sessionKeys(
        ephemeral: serverEph,
        peerEphemeralPublicKey:
            await NexaCrypto.ephemeralPublicKey(clientEph),
        clientNonce: clientNonce,
        serverNonce: serverNonce,
        isClient: false,
      );
      final clear = utf8.encode('screen frame bytes');
      final sealed = await NexaCrypto.seal(
          key: serverKeys.send,
          direction: 2,
          counter: 0,
          frameType: 7,
          clear: clear);
      expect(sealed, isNot(equals(clear)));
      final opened = await NexaCrypto.open(
          key: clientKeys.receive,
          direction: 2,
          counter: 0,
          frameType: 7,
          sealed: sealed);
      expect(opened, equals(clear));
    });

    test('tampered, replayed-counter and wrong-key frames are rejected',
        () async {
      final a = await NexaCrypto.newEphemeral();
      final b = await NexaCrypto.newEphemeral();
      final n1 = NexaCrypto.randomBytes(24);
      final n2 = NexaCrypto.randomBytes(24);
      final keys = await NexaCrypto.sessionKeys(
        ephemeral: a,
        peerEphemeralPublicKey: await NexaCrypto.ephemeralPublicKey(b),
        clientNonce: n1,
        serverNonce: n2,
        isClient: true,
      );
      final sealed = await NexaCrypto.seal(
          key: keys.send,
          direction: 1,
          counter: 5,
          frameType: 9,
          clear: utf8.encode('click'));
      final tampered = [...sealed];
      tampered[tampered.length - 1] ^= 1;
      expect(
        () => NexaCrypto.open(
            key: keys.receive,
            direction: 1,
            counter: 5,
            frameType: 9,
            sealed: tampered),
        throwsA(anything),
      );
      // Same frame under the next counter (replay) must not open.
      expect(
        () => NexaCrypto.open(
            key: keys.receive,
            direction: 1,
            counter: 6,
            frameType: 9,
            sealed: sealed),
        throwsA(anything),
      );
    });
  });
}
