import 'dart:convert';

import 'package:cryptography/cryptography.dart';

/// What a patch artifact is bound to. Signing all of it stops a valid patch from being
/// replayed on another app, release, platform or patch number (SPEC § 4.3).
class PatchIdentity {
  const PatchIdentity({
    required this.appId,
    required this.releaseVersion,
    required this.platform,
    required this.arch,
    required this.patchNumber,
    required this.artifactSha256,
  });

  final String appId;
  final String releaseVersion;
  final String platform;
  final String arch;
  final int patchNumber;
  final String artifactSha256;

  /// Seven UTF-8 lines joined by "\n", with no trailing newline.
  String get signingMessage => [
    'realbird-patch-v1',
    appId,
    releaseVersion,
    platform,
    arch,
    '$patchNumber',
    artifactSha256,
  ].join('\n');
}

/// An Ed25519 key pair. The private key never leaves the developer's machine or CI.
class PatchSigner {
  PatchSigner._(this._keyPair, this.publicKeyBytes);

  // DER header of an Ed25519 SubjectPublicKeyInfo; the 32 key bytes follow.
  static const _spkiPrefix = [
    0x30,
    0x2a,
    0x30,
    0x05,
    0x06,
    0x03,
    0x2b,
    0x65,
    0x70,
    0x03,
    0x21,
    0x00,
  ];

  static final _algorithm = Ed25519();

  final SimpleKeyPair _keyPair;
  final List<int> publicKeyBytes;

  static Future<PatchSigner> generate() async =>
      _wrap(await _algorithm.newKeyPair());

  /// [seed] is the 32-byte private key.
  static Future<PatchSigner> fromSeed(List<int> seed) async {
    if (seed.length != 32) {
      throw const FormatException('An Ed25519 private key is 32 bytes.');
    }
    return _wrap(await _algorithm.newKeyPairFromSeed(seed));
  }

  static Future<PatchSigner> _wrap(SimpleKeyPair keyPair) async =>
      PatchSigner._(keyPair, (await keyPair.extractPublicKey()).bytes);

  Future<List<int>> seed() => _keyPair.extractPrivateKeyBytes();

  /// The public key as written to realbird.yaml: base64 of the DER SubjectPublicKeyInfo.
  String get publicKeyBase64 =>
      base64.encode([..._spkiPrefix, ...publicKeyBytes]);

  /// Base64 Ed25519 signature of [identity].
  Future<String> sign(PatchIdentity identity) async {
    final signature = await _algorithm.sign(
      utf8.encode(identity.signingMessage),
      keyPair: _keyPair,
    );
    return base64.encode(signature.bytes);
  }

  /// Checks [signatureBase64] against a public key in the realbird.yaml format.
  static Future<bool> verify(
    PatchIdentity identity,
    String signatureBase64,
    String publicKeyBase64,
  ) async {
    final spki = base64.decode(publicKeyBase64);
    if (spki.length != _spkiPrefix.length + 32) return false;
    final publicKey = SimplePublicKey(
      spki.sublist(_spkiPrefix.length),
      type: KeyPairType.ed25519,
    );
    return _algorithm.verify(
      utf8.encode(identity.signingMessage),
      signature: Signature(
        base64.decode(signatureBase64),
        publicKey: publicKey,
      ),
    );
  }
}
