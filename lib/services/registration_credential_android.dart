import 'dart:convert';
import 'dart:ffi';

// The build-4 lockfile pins the JNI bridge already bundled by shared_preferences.
// ignore: depend_on_referenced_packages
import 'package:jni/jni.dart';

/// The key stays in AndroidKeyStore. Only its HMAC for this inbox is used as
/// the bearer credential. A backup of app preferences cannot reproduce it.
String androidRegistrationCredential() => using((arena) {
  JClass platformClass(String name) => JClass.forName(name)..releasedBy(arena);
  const alias = 'masjid.registration.inbox.v1';
  const algorithm = 'HmacSHA256';
  final keyAlias = alias.toJString()..releasedBy(arena);
  final hmac = algorithm.toJString()..releasedBy(arena);
  final provider = 'AndroidKeyStore'.toJString()..releasedBy(arena);
  final storeClass = platformClass('java/security/KeyStore');
  final store = storeClass.staticMethodId(
    'getInstance',
    '(Ljava/lang/String;)Ljava/security/KeyStore;',
  )(storeClass, JObject.type, [provider])..releasedBy(arena);
  storeClass.instanceMethodId('load', '(Ljava/io/InputStream;[C)V')(
    store,
    jvoid.type,
    [nullptr, nullptr],
  );
  final getKey = storeClass.instanceMethodId(
    'getKey',
    '(Ljava/lang/String;[C)Ljava/security/Key;',
  );
  var key = getKey.callNullable(store, JObject.type, [keyAlias, nullptr]);
  if (key == null) {
    final builderClass = platformClass(
      r'android/security/keystore/KeyGenParameterSpec$Builder',
    );
    // KeyProperties.PURPOSE_SIGN
    final builder = builderClass.constructorId('(Ljava/lang/String;I)V')(
      builderClass,
      [keyAlias, JValueInt(4)],
    )..releasedBy(arena);
    final spec = builderClass.instanceMethodId(
      'build',
      '()Landroid/security/keystore/KeyGenParameterSpec;',
    )(builder, JObject.type, [])..releasedBy(arena);
    final genClass = platformClass('javax/crypto/KeyGenerator');
    final generator = genClass.staticMethodId(
      'getInstance',
      '(Ljava/lang/String;Ljava/lang/String;)Ljavax/crypto/KeyGenerator;',
    )(genClass, JObject.type, [hmac, provider])..releasedBy(arena);
    genClass.instanceMethodId(
      'init',
      '(Ljava/security/spec/AlgorithmParameterSpec;)V',
    )(generator, jvoid.type, [spec]);
    genClass
        .instanceMethodId('generateKey', '()Ljavax/crypto/SecretKey;')(
          generator,
          JObject.type,
          [],
        )
        .release();
    // Verify that the generated key is actually persisted before submitting.
    key = getKey.callNullable(store, JObject.type, [keyAlias, nullptr]);
    if (key == null) throw StateError('Android inbox key was not persisted');
  }
  key.releasedBy(arena);
  final macClass = platformClass('javax/crypto/Mac');
  final mac = macClass.staticMethodId(
    'getInstance',
    '(Ljava/lang/String;)Ljavax/crypto/Mac;',
  )(macClass, JObject.type, [hmac])..releasedBy(arena);
  macClass.instanceMethodId('init', '(Ljava/security/Key;)V')(mac, jvoid.type, [
    key,
  ]);
  final purpose = JByteArray.of(utf8.encode(alias))..releasedBy(arena);
  final bytes = macClass.instanceMethodId('doFinal', '([B)[B')(
    mac,
    JByteArray.type,
    [purpose],
  )..releasedBy(arena);
  if (bytes.length != 32) throw StateError('Invalid Android inbox credential');
  return bytes
      .getRange(0, 32)
      .map((b) => (b & 255).toRadixString(16).padLeft(2, '0'))
      .join();
});
