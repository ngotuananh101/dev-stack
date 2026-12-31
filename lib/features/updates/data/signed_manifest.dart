import 'dart:convert';

import 'package:cryptography/cryptography.dart';

import '../domain/release.dart';

final class SignedManifest {
  // Raw Ed25519 key from the v1.4.1 signing key. Never fetch a replacement
  // alongside the manifest, even when certificate checking is enabled.
  const SignedManifest({
    this.publicKey = 'RYu5m30zloRv6BMbs/COTh9J7Wzm4rFxamH68ZjJTxU=',
  });
  final String publicKey;

  Future<Release> verify(List<int> bytes, List<int> detached) async {
    final String text;
    final List<int> signature;
    try {
      text = ascii.decode(detached).trim();
      signature = base64Decode(text);
    } on FormatException {
      throw const InvalidSignature();
    }
    if (signature.length != 64 || base64Encode(signature) != text) {
      throw const InvalidSignature();
    }
    final key = SimplePublicKey(
      base64Decode(publicKey),
      type: KeyPairType.ed25519,
    );
    final valid = await Ed25519().verify(
      bytes,
      signature: Signature(signature, publicKey: key),
    );
    if (!valid) throw const InvalidSignature();
    return Release.parse(jsonDecode(utf8.decode(bytes)));
  }
}
