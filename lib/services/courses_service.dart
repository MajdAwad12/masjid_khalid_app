import 'public_installation.dart';
import 'registration_privacy.dart';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:cloud_firestore/cloud_firestore.dart';

import '../models/course.dart';

class CoursesService {
  CoursesService._();

  static final FirebaseFunctions _functions = FirebaseFunctions.instanceFor(
    region: 'us-central1',
  );

  static Future<String> saveCourse({
    Course? existing,
    String? newCourseId,
    String? imagePath,
    required String title,
    String? reviewedPushTitle,
    required String description,
    required String teacher,
    required String location,
    required DateTime? startAt,
    required int? capacity,
    required String registrationMode,
    required bool isOpen,
    required bool isVisible,
  }) async {
    if (isVisible) await PublicInstallation.confirmPublisher();
    final response = await _functions.httpsCallable('saveCourse').call({
      if (existing != null || newCourseId != null)
        'courseId': existing?.id ?? newCourseId,
      if (newCourseId != null) 'createWithImage': true,
      if (imagePath != null) ...{
        'imagePath': imagePath,
        'expectedImagePath': existing?.imagePath ?? '',
      },
      'title': title.trim(),
      'reviewedPushTitle': reviewedPushTitle,
      'description': description.trim(),
      'teacher': teacher.trim(),
      'location': location.trim(),
      'startAtMs': startAt?.millisecondsSinceEpoch,
      'capacity': capacity,
      'registrationMode': registrationMode,
      'isOpen': isOpen,
      'isVisible': isVisible,
    });
    final result = Map<String, dynamic>.from(response.data as Map);
    if (imagePath != null && result['imagePath'] != imagePath) {
      throw StateError('course-image-save-unconfirmed');
    }
    return result['courseId'] as String;
  }

  static String newCourseId() =>
      FirebaseFirestore.instance.collection('courses').doc().id;

  // Admin-only. Registration cleanup runs through a retryable server trigger.
  static Future<void> deleteCourse(String courseId) async {
    await _functions.httpsCallable('deleteCourse').call({'courseId': courseId});
  }

  // Admin-only, idempotent one-time upgrade for legacy course documents.
  static Future<int> initializeCourseVisibility() async {
    final response = await _functions
        .httpsCallable('initializeCourseVisibility')
        .call();
    final result = Map<String, dynamic>.from(response.data as Map);
    return (result['updated'] as num?)?.toInt() ?? 0;
  }

  static Future<void> register({
    required String courseId,
    required String fullName,
    required String phone,
    required String deviceKey,
    String? fcmToken,
  }) async {
    await submitRegistration('registerForCourse', {
      'courseId': courseId,
      'fullName': fullName.trim(),
      'phone': phone.trim(),
      'deviceKey': deviceKey,
      'fcmToken': fcmToken,
    });
  }

  static Future<void> addParticipant(
    String courseId,
    String fullName,
    String phone,
  ) async {
    await _functions.httpsCallable('adminAddCourseParticipant').call({
      'courseId': courseId,
      'fullName': fullName.trim(),
      'phone': phone.trim(),
    });
  }

  static Future<bool> decide({
    required String courseId,
    required String registrationId,
    required String decision,
    required String expectedStatus,
  }) async {
    final response = await _functions
        .httpsCallable('decideCourseRegistration')
        .call({
          'courseId': courseId,
          'registrationId': registrationId,
          'decision': decision,
          'expectedStatus': expectedStatus,
        });
    return Map<String, dynamic>.from(response.data as Map)['notified'] == true;
  }

  // Admin-only: rebuild counters from actual Firestore registrations.
  // Useful for courses created before rejectedCount was introduced.
  static Future<void> reconcileCounts(String courseId) async {
    await _functions.httpsCallable('reconcileCourseCounts').call({
      'courseId': courseId,
    });
  }

  static Future<void> syncToken({
    required String deviceKey,
    required String token,
  }) => syncRegistrationToken('syncCourseDeviceToken', deviceKey, token);

  static Future<RegistrationInbox> myRegistrations(String deviceKey) =>
      readRegistrationInbox('myCourseRegistrations', deviceKey);

  static String errorMessage(Object error) {
    if (error is StateError &&
        error.message == 'course-image-save-unconfirmed') {
      return 'لم يؤكد الخادم حفظ تغيير الصورة. حدّث قائمة الدورات وحاول مجددًا.';
    }
    if (error is FirebaseFunctionsException) {
      if (error.code == 'aborted' && error.message == 'Course image changed.') {
        return 'تغيّرت صورة الدورة. أعد فتح الدورة لتعديل أحدث نسخة.';
      }
      if (error.code == 'already-exists' &&
          error.message == 'Course ID already used.') {
        return 'تعذّر إنشاء الدورة. أعد فتح قائمة الدورات وتحقق من أحدث نسخة.';
      }
      switch (error.code) {
        case 'already-exists':
          return 'هذا الشخص مسجل بالفعل في الدورة';
        case 'unauthenticated':
          return 'يرجى تسجيل دخول المسؤول أولًا';
        case 'permission-denied':
          return 'ليس لديك صلاحية لإجراء هذه العملية';
        case 'invalid-argument':
          return 'تحقق من البيانات المدخلة';
        case 'failed-precondition':
          return 'تعذر إكمال العملية، تحقق من حالة التسجيل وحاول مجددًا';
        case 'resource-exhausted':
          return 'الدورة مكتملة العدد أو تجاوزت عدد المحاولات المسموح';
        case 'not-found':
          if (error.message == 'Registration not found.' ||
              error.message == 'Registration unavailable.') {
            return 'لم يعثر الخادم على التسجيل المرتبط بهذا البرنامج. حدّث القائمة.';
          }
          if (error.message == 'Course not found.') {
            return 'لم يتم العثور على الدورة. حدّث القائمة.';
          }
          return 'تعذر العثور على العملية المطلوبة في الخادم. تحقق من إصدار الخدمة.';
        case 'unavailable':
        case 'deadline-exceeded':
          return 'تعذر الاتصال بالخادم، حاول مرة أخرى';
      }
    }
    return 'حدث خطأ، يرجى المحاولة مجددًا';
  }
}
