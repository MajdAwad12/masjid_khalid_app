import 'dart:ffi';
import 'dart:math';

// Pure Dart allocation helpers pinned in the build-4 lockfile.
// ignore: depend_on_referenced_packages
import 'package:ffi/ffi.dart';

typedef _Ref = Pointer<Void>;
typedef _Item = Int32 Function(_Ref, Pointer<_Ref>);

/// A private generic password in the app's default keychain access group.
/// ThisDeviceOnly prevents migration through iCloud or a device backup.
String iosRegistrationCredential() => using((arena) {
  final security = DynamicLibrary.open(
    '/System/Library/Frameworks/Security.framework/Security',
  );
  final core = DynamicLibrary.open(
    '/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation',
  );
  final release = core.lookupFunction<Void Function(_Ref), void Function(_Ref)>(
    'CFRelease',
  );
  _Ref owned(_Ref value) {
    if (value == nullptr) throw StateError('Keychain allocation failed');
    return arena.using(value, release);
  }

  _Ref constant(DynamicLibrary library, String symbol) =>
      library.lookup<_Ref>(symbol).value;
  final createString = core
      .lookupFunction<
        _Ref Function(_Ref, Pointer<Utf8>, Uint32),
        _Ref Function(_Ref, Pointer<Utf8>, int)
      >('CFStringCreateWithCString');
  final createDictionary = core
      .lookupFunction<
        _Ref Function(_Ref, IntPtr, _Ref, _Ref),
        _Ref Function(_Ref, int, _Ref, _Ref)
      >('CFDictionaryCreateMutable');
  final setValue = core
      .lookupFunction<
        Void Function(_Ref, _Ref, _Ref),
        void Function(_Ref, _Ref, _Ref)
      >('CFDictionarySetValue');
  final service = owned(
    createString(
      nullptr,
      'masjid.registration.inbox'.toNativeUtf8(allocator: arena),
      0x08000100,
    ),
  );
  final account = owned(
    createString(nullptr, 'v1'.toNativeUtf8(allocator: arena), 0x08000100),
  );
  void set(_Ref dict, String key, _Ref value) =>
      setValue(dict, constant(security, key), value);
  _Ref identity() {
    final dict = owned(
      createDictionary(
        nullptr,
        0,
        core.lookup<Void>('kCFTypeDictionaryKeyCallBacks'),
        core.lookup<Void>('kCFTypeDictionaryValueCallBacks'),
      ),
    );
    set(dict, 'kSecClass', constant(security, 'kSecClassGenericPassword'));
    set(dict, 'kSecAttrService', service);
    set(dict, 'kSecAttrAccount', account);
    return dict;
  }

  final query = identity();
  set(query, 'kSecReturnData', constant(core, 'kCFBooleanTrue'));
  final result = arena<_Ref>();
  final read = security
      .lookupFunction<_Item, int Function(_Ref, Pointer<_Ref>)>(
        'SecItemCopyMatching',
      );
  var status = read(query, result);
  if (status == -25300) {
    // errSecItemNotFound
    final item = identity();
    final bytes = arena<Uint8>(32);
    final random = Random.secure();
    for (var i = 0; i < 32; i++) {
      bytes[i] = random.nextInt(256);
    }
    final createData = core
        .lookupFunction<
          _Ref Function(_Ref, Pointer<Uint8>, IntPtr),
          _Ref Function(_Ref, Pointer<Uint8>, int)
        >('CFDataCreate');
    set(item, 'kSecValueData', owned(createData(nullptr, bytes, 32)));
    set(
      item,
      'kSecAttrAccessible',
      constant(security, 'kSecAttrAccessibleWhenUnlockedThisDeviceOnly'),
    );
    final add = security
        .lookupFunction<_Item, int Function(_Ref, Pointer<_Ref>)>('SecItemAdd');
    status = add(item, nullptr);
    if (status != 0 && status != -25299) {
      throw StateError('Keychain add failed ($status)');
    }
    status = read(query, result);
  }
  if (status != 0) throw StateError('Keychain read failed ($status)');
  final data = owned(result.value);
  final length = core.lookupFunction<IntPtr Function(_Ref), int Function(_Ref)>(
    'CFDataGetLength',
  )(data);
  if (length != 32) throw StateError('Invalid iOS inbox credential');
  final bytes = core
      .lookupFunction<
        Pointer<Uint8> Function(_Ref),
        Pointer<Uint8> Function(_Ref)
      >('CFDataGetBytePtr')(data);
  return bytes
      .asTypedList(32)
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join();
});
