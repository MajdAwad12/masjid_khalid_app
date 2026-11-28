import 'backend_release.dart';
import 'public_installation.dart';
import 'registration_privacy.dart';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';

class ActivitiesService {
  ActivitiesService._();
  static final FirebaseFunctions _functions = FirebaseFunctions.instanceFor(
    region: 'us-central1',
  );

  static String newId() =>
      FirebaseFirestore.instance.collection('activities').doc().id;

  static Future<void> save({
    required String id,
    required String title,
    required String kind,
    required String description,
    required String organizer,
    required String location,
    required DateTime? departureAt,
    required DateTime? returnAt,
    required int? capacity,
    required String imagePath,
    required String registrationMode,
    required bool isOpen,
    required bool isVisible,
  }) async {
    if (isVisible) await PublicInstallation.confirmPublisher();
    await _functions.httpsCallable('saveActivity').call({
      'activityId': id,
      'title': title.trim(),
      'kind': kind,
      'description': description.trim(),
      'organizer': organizer.trim(),
      'location': location.trim(),
      'departureAtMs': departureAt?.millisecondsSinceEpoch,
      'returnAtMs': returnAt?.millisecondsSinceEpoch,
      'capacity': capacity,
      'imagePath': imagePath,
      'registrationMode': registrationMode,
      'isOpen': isOpen,
      'isVisible': isVisible,
    });
  }

  // Admin-only. The server removes registrations and the stored image.
  static Future<void> deleteActivity(String activityId) async {
    await _functions.httpsCallable('deleteActivity').call({
      'activityId': activityId,
    });
  }

  static Future<void> register({
    required String activityId,
    required String fullName,
    required String phone,
    required String deviceKey,
    String? fcmToken,
  }) async {
    await submitRegistration('registerForActivity', {
      'activityId': activityId,
      'fullName': fullName.trim(),
      'phone': phone.trim(),
      'deviceKey': deviceKey,
      'fcmToken': fcmToken,
    });
  }

  static Future<bool> addParticipant(
    String activityId,
    String fullName,
    String phone,
  ) async {
    final response = await _functions
        .httpsCallable('adminAddActivityParticipant')
        .call({
          'activityId': activityId,
          'fullName': fullName.trim(),
          'phone': phone.trim(),
        });
    return Map<String, dynamic>.from(response.data as Map)['notified'] == true;
  }

  static Future<bool> decide(
    String activityId,
    String registrationId,
    String decision,
    String expectedStatus,
  ) async {
    if (decision == 'remove' && !upgradedFirebaseBackend) {
      throw UnsupportedError(
        'Administrative removal requires the upgraded backend.',
      );
    }
    final response = await _functions
        .httpsCallable('decideActivityRegistration')
        .call({
          'activityId': activityId,
          'registrationId': registrationId,
          'decision': decision,
          if (upgradedFirebaseBackend) 'expectedStatus': expectedStatus,
        });
    return Map<String, dynamic>.from(response.data as Map)['notified'] == true;
  }

  static Future<bool> resend(String activityId, String registrationId) async {
    final response = await _functions
        .httpsCallable('resendActivityDecision')
        .call({'activityId': activityId, 'registrationId': registrationId});
    return Map<String, dynamic>.from(response.data as Map)['notified'] == true;
  }

  static Future<RegistrationInbox> myRegistrations(String deviceKey) =>
      readRegistrationInbox('myActivityRegistrations', deviceKey);

  static Future<void> syncToken(String deviceKey, String token) =>
      syncRegistrationToken('syncActivityDeviceToken', deviceKey, token);

  static String error(Object error) {
    if (error is FirebaseFunctionsException) {
      switch (error.code) {
        case 'already-exists':
          return 'هذا الشخص مسجل بالفعل في النشاط أو الرحلة';
        case 'unauthenticated':
          return 'يرجى تسجيل دخول المسؤول أولًا';
        case 'permission-denied':
          return 'ليست لديك صلاحية لإجراء هذه العملية';
        case 'invalid-argument':
          return 'تحقق من البيانات التي أدخلتها';
        case 'failed-precondition':
          return 'التسجيل مغلق أو النشاط غير متاح حاليًا';
        case 'resource-exhausted':
          return 'اكتمل العدد أو تجاوزت عدد المحاولات المسموح';
        case 'not-found':
          if (error.message == 'Registration not found.' ||
              error.message == 'Registration unavailable.') {
            return 'لم يعثر الخادم على التسجيل المرتبط بهذا البرنامج. حدّث القائمة.';
          }
          if (error.message == 'Activity not found.' ||
              error.message == 'Activity missing.') {
            return 'لم يتم العثور على النشاط. حدّث القائمة.';
          }
          return 'تعذر العثور على العملية المطلوبة في الخادم. تحقق من إصدار الخدمة.';
        case 'unavailable':
        case 'deadline-exceeded':
          return 'تعذر الاتصال بالخادم. حاول مرة أخرى';
      }
    }
    return 'حدث خطأ، يرجى المحاولة مجددًا';
  }
}
