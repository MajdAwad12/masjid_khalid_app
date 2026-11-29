import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import 'registration_credential_android.dart';
import 'registration_credential_ios.dart';

@visibleForTesting
String Function()? debugRegistrationCredential;

Future<String>? _pending;

// Registration is initiated by the foreground isolate. Serialize simultaneous
// first uses, and keep platform key generation off the UI thread.
Future<String> registrationCredential() =>
    _pending ??= _load().whenComplete(() => _pending = null);

Future<String> _load() async {
  if (debugRegistrationCredential case final read?) return read();
  if (Platform.isAndroid) return Isolate.run(androidRegistrationCredential);
  if (Platform.isIOS) return Isolate.run(iosRegistrationCredential);
  throw UnsupportedError('Registration credentials require iOS or Android.');
}
