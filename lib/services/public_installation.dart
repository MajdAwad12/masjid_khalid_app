import 'backend_release.dart';

import 'dart:math';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Separate from participant verification so either subscription can be erased.
class PublicInstallation {
  static const _preference = 'public_notification_installation_v1';
  static Future<void> _pending = Future.value();

  static Future<void> sync(String? token) => _queue(token: token);

  /// Bind an already eligible device before publishing, even when APNs is
  /// temporarily unavailable during an account change on a shared device.
  static Future<void> confirmPublisher() => _queue(bindPublisher: true);

  static Future<void> _queue({String? token, bool bindPublisher = false}) {
    if (!upgradedFirebaseBackend) return Future<void>.value();
    final next = _pending.then((_) async {
      final prefs = await SharedPreferences.getInstance();
      var key = prefs.getString(_preference);
      if (key == null && token != null) {
        final random = Random.secure();
        key = List.generate(
          32,
          (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
        ).join();
        if (!await prefs.setString(_preference, key)) {
          throw StateError('installation-storage');
        }
      }
      if (key == null) return;
      await FirebaseFunctions.instanceFor(region: 'us-central1')
          .httpsCallable('syncPublicInstallation')
          .call({
            'deviceKey': key,
            if (bindPublisher) 'bindPublisher': true else 'token': token,
          });
    });
    _pending = next.catchError((Object _) {});
    return next;
  }
}
