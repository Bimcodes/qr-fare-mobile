import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'package:pointycastle/export.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class KeyManager {
  static const _storage = FlutterSecureStorage();
  static const _privateKeyKey = 'ecdsa_private_key';

  static final ECDomainParameters _domainParams = ECDomainParameters('prime256v1');

  /// Generates a new P-256 ECDSA key pair
  static AsymmetricKeyPair<PublicKey, PrivateKey> generateKeyPair() {
    final secureRandom = _getSecureRandom();
    final keyParams = ECKeyGeneratorParameters(_domainParams);
    final params = ParametersWithRandom(keyParams, secureRandom);
    final keyGenerator = ECKeyGenerator()..init(params);
    return keyGenerator.generateKeyPair();
  }

  /// Saves the private key associated integer 'd' securely
  static Future<void> savePrivateKey(ECPrivateKey privateKey) async {
    final dString = privateKey.d!.toString();
    await _storage.write(key: _privateKeyKey, value: dString);
  }

  /// Loads the private key from secure storage
  static Future<ECPrivateKey?> loadPrivateKey() async {
    final dString = await _storage.read(key: _privateKeyKey);
    if (dString == null) return null;
    final d = BigInt.parse(dString);
    return ECPrivateKey(d, _domainParams);
  }

  /// Exports the public key to a simple PEM-like format for the server
  static String exportPublicKeyPem(ECPublicKey publicKey) {
    // Quick simple hex representation of Q for MVP
    // A production app would write standard X.509 SubjectPublicKeyInfo SubjectPublicKey
    final qBytes = publicKey.Q!.getEncoded(false);
    final b64 = base64Encode(qBytes);
    return '-----BEGIN PUBLIC KEY-----\n$b64\n-----END PUBLIC KEY-----';
  }

  /// Imports a public key from the custom PEM format
  static ECPublicKey importPublicKeyPem(String pem) {
    final lines = pem.split('\n');
    final b64 = lines.sublist(1, lines.length - 1).join('');
    final bytes = base64Decode(b64);
    final q = _domainParams.curve.decodePoint(bytes);
    return ECPublicKey(q, _domainParams);
  }

  static SecureRandom _getSecureRandom() {
    final secureRandom = FortunaRandom();
    final random = Random.secure();
    List<int> seeds = [];
    for (int i = 0; i < 32; i++) {
      seeds.add(random.nextInt(255));
    }
    secureRandom.seed(KeyParameter(Uint8List.fromList(seeds)));
    return secureRandom;
  }
}
