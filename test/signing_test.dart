import 'dart:convert';

import 'package:realbird_cli/src/signing.dart';
import 'package:test/test.dart';

const identity = PatchIdentity(
  appId: '6f1c2e0a-8f1b-4c9e-9a53-2d7d1f0c4b11',
  releaseVersion: '1.4.0+12',
  platform: 'android',
  arch: 'arm64',
  patchNumber: 3,
  artifactSha256: 'c07a',
);

void main() {
  test('the signed message is the seven lines of SPEC § 4.3, without a trailing newline', () {
    expect(
      identity.signingMessage,
      'realbird-patch-v1\n6f1c2e0a-8f1b-4c9e-9a53-2d7d1f0c4b11\n1.4.0+12\nandroid\narm64\n3\nc07a',
    );
  });

  test(
    'a signature verifies with the public key written to realbird.yaml',
    () async {
      final signer = await PatchSigner.generate();
      final signature = await signer.sign(identity);

      expect(base64.decode(signature), hasLength(64));
      expect(base64.decode(signer.publicKeyBase64), hasLength(44));
      expect(signer.publicKeyBase64, startsWith('MCowBQYDK2VwAyEA'));
      expect(
        await PatchSigner.verify(identity, signature, signer.publicKeyBase64),
        isTrue,
      );
    },
  );

  test(
    'a signature does not carry over to another platform, patch number or key',
    () async {
      final signer = await PatchSigner.generate();
      final signature = await signer.sign(identity);

      PatchIdentity copy({String platform = 'android', int number = 3}) =>
          PatchIdentity(
            appId: identity.appId,
            releaseVersion: identity.releaseVersion,
            platform: platform,
            arch: identity.arch,
            patchNumber: number,
            artifactSha256: identity.artifactSha256,
          );

      expect(
        await PatchSigner.verify(
          copy(platform: 'ios'),
          signature,
          signer.publicKeyBase64,
        ),
        isFalse,
      );
      expect(
        await PatchSigner.verify(
          copy(number: 4),
          signature,
          signer.publicKeyBase64,
        ),
        isFalse,
      );
      final other = await PatchSigner.generate();
      expect(
        await PatchSigner.verify(identity, signature, other.publicKeyBase64),
        isFalse,
      );
    },
  );

  test('a key reloaded from its seed signs identically', () async {
    final signer = await PatchSigner.generate();
    final reloaded = await PatchSigner.fromSeed(await signer.seed());

    expect(reloaded.publicKeyBase64, signer.publicKeyBase64);
    expect(await reloaded.sign(identity), await signer.sign(identity));
  });
}
