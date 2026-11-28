import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';

import 'admin_directory.dart';

/// Admin-only operations run on the server with Firebase Admin SDK.
class AdminService {
  AdminService._();

  static final FirebaseFunctions _functions = FirebaseFunctions.instanceFor(
    region: 'us-central1',
  );

  // Keep live notifications, but read the rows independently of Firestore's
  // persistent cache. A query target can still contain an ID whose local
  // document is incorrectly marked missing.
  static Stream<List<AdminEntry>?> watchAdmins() {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return Stream.value(null);
    return FirebaseFirestore.instance
        .collection('users')
        .where('role', isEqualTo: 'admin')
        .snapshots(includeMetadataChanges: true)
        .asyncMap((snapshot) async {
          if (snapshot.metadata.isFromCache ||
              snapshot.metadata.hasPendingWrites ||
              FirebaseAuth.instance.currentUser?.uid != user.uid) {
            return null;
          }
          final rows = await AdminDirectory.current().list(
            await user.getIdToken(),
          );
          return FirebaseAuth.instance.currentUser?.uid == user.uid
              ? rows
              : null;
        });
  }

  static Future<void> createAdmin({
    required String username,
    required String password,
  }) async {
    await _functions.httpsCallable('createAdminAccount').call({
      'username': username.trim().toLowerCase(),
      'password': password,
    });
  }

  /// Deactivates another admin's access; their audit record is retained.
  static Future<void> deactivateAdmin({required String targetUid}) async {
    await _functions.httpsCallable('deactivateAdminAccount').call({
      'targetUid': targetUid,
    });
  }

  static String errorMessage(Object error) {
    if (error is FirebaseFunctionsException) {
      switch (error.code) {
        case 'unauthenticated':
          return 'يرجى تسجيل الدخول أولًا';
        case 'permission-denied':
          return 'ليس لديك صلاحية تنفيذ هذه العملية';
        case 'already-exists':
          return 'اسم المستخدم مستخدم بالفعل';
        case 'not-found':
          return 'لم يتم العثور على المسؤول';
        case 'invalid-argument':
          return 'تحقق من اسم المستخدم وكلمة المرور (12 حرفًا على الأقل)';
        case 'failed-precondition':
          return 'أعد تسجيل الدخول أو تحقق من حالة المسؤولين';
        case 'resource-exhausted':
          return 'عملية إدارة أخرى قيد التنفيذ. حاول بعد قليل';
        case 'unavailable':
        case 'deadline-exceeded':
          return 'تعذر الاتصال بالخادم، حاول مجددًا';
      }
    }
    return 'تعذر تنفيذ العملية، حاول مرة أخرى';
  }
}
