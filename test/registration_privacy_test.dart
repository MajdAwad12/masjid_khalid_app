import 'package:masjid_khalid_app/services/registration_privacy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
// Exercise a write failure using the release's locked preference-store double.
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:masjid_khalid_app/auth/auth_gate.dart';
import 'package:masjid_khalid_app/services/course_notifications_service.dart';

class _FailFirstKeyWrite extends InMemorySharedPreferencesStore {
  _FailFirstKeyWrite() : super.withData({});
  int writes = 0;

  @override
  Future<bool> setValue(String valueType, String key, Object value) {
    if (++writes == 1) return Future.value(false);
    return super.setValue(valueType, key, value);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('staff views require a server snapshot without pending writes', () {
    for (final cached in [false, true]) {
      for (final pending in [false, true]) {
        expect(
          serverConfirmedStaffData(fromCache: cached, pendingWrites: pending),
          !cached && !pending,
        );
      }
    }
  });

  test(
    'existing installation credential survives the verification update',
    () async {
      final existing = 'a' * 64;
      SharedPreferences.setMockInitialValues({
        'course_installation_key_v1': existing,
      });
      final service = CourseNotificationsService.instance;
      expect(await service.existingDeviceKey(), existing);
      expect(await service.deviceKey(), existing);
    },
  );

  test('only credential-authorized rows render', () {
    final page = RegistrationInbox.fromPage({
      'registrations': [
        {'status': 'accepted', 'deviceVerified': true},
        {'status': 'pending', 'installationAccess': true},
      ],
    });
    expect(page.entries.single['status'], 'pending');
  });

  test(
    'a failed key write can retry and survives a fresh preferences load',
    () async {
      final store = _FailFirstKeyWrite();
      SharedPreferences.resetStatic();
      SharedPreferencesStorePlatform.instance = store;
      addTearDown(() => SharedPreferences.setMockInitialValues({}));
      final service = CourseNotificationsService.instance;
      await expectLater(service.deviceKey(), throwsStateError);
      expect(await service.existingDeviceKey(), isNull);
      final keys = await Future.wait([
        service.deviceKey(),
        service.deviceKey(),
      ]);
      expect(keys.first, matches(RegExp(r'^[a-f0-9]{64}$')));
      expect(keys.last, keys.first);
      expect(store.writes, 2);
      SharedPreferences.resetStatic();
      expect(await service.existingDeviceKey(), keys.first);
    },
  );
}
