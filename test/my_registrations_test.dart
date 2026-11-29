import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
// Use the test host API bundled with the release's locked Firebase plugin.
// ignore: depend_on_referenced_packages
import 'package:firebase_core_platform_interface/test.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:masjid_khalid_app/screens/activities_page.dart';
import 'package:masjid_khalid_app/screens/courses_page.dart';
import 'package:masjid_khalid_app/services/backend_release.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    setupFirebaseCoreMocks();
    await Firebase.initializeApp();
  });

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final brightness in Brightness.values) {
      for (final course in [true, false]) {
        testWidgets('Guest inbox $platform $brightness course=$course', (
          tester,
        ) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = const Size(360, 740);
          addTearDown(tester.view.resetDevicePixelRatio);
          addTearDown(tester.view.resetPhysicalSize);
          SharedPreferences.setMockInitialValues({});
          final messenger = tester.binding.defaultBinaryMessenger;
          const codec = StandardMessageCodec();
          // A catalogue failure must not prevent an independent inbox lookup.
          messenger.setMockMessageHandler(
            'dev.flutter.pigeon.cloud_firestore_platform_interface.FirebaseFirestoreHostApi.querySnapshot',
            (_) async => codec.encodeMessage(['unavailable', 'offline', null]),
          );
          var response = Completer<List<Object?>>();
          final requests = <Map>[];
          messenger.setMockMessageHandler(
            'dev.flutter.pigeon.cloud_functions_platform_interface.CloudFunctionsHostApi.call',
            (bytes) async {
              requests.add((codec.decodeMessage(bytes) as List).single as Map);
              return codec.encodeMessage(await response.future);
            },
          );
          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData(brightness: brightness, platform: platform),
              locale: const Locale('ar'),
              supportedLocales: const [Locale('ar')],
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              home: Scaffold(
                body: course
                    ? const CoursesPage(isAdmin: false)
                    : const ActivitiesPage(isAdmin: false),
              ),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text('تسجيلاتي'));
          await tester.pumpAndSettle();
          expect(
            find.text(
              course
                  ? 'لم تسجل في أي دورة من هذا الجهاز بعد'
                  : 'لا توجد تسجيلات من هذا الجهاز',
            ),
            findsOneWidget,
          );
          expect(requests, isEmpty);
          final key = 'a' * 64;
          SharedPreferences.setMockInitialValues({
            'course_installation_key_v1': key,
          });
          await tester.tap(find.text('تسجيلاتي'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
          final dialog = find.byType(AlertDialog);
          final spinner = find.descendant(
            of: dialog,
            matching: find.byType(CircularProgressIndicator),
          );
          expect(spinner, findsOneWidget);
          expect(Directionality.of(tester.element(dialog)), TextDirection.rtl);
          Future<void> refresh() async {
            response = Completer<List<Object?>>();
            await tester.tap(find.byTooltip('تحديث الحالات'));
            await tester.pump();
            expect(spinner, findsOneWidget);
            expect(find.text('اسم المسجل: زيد'), findsNothing);
          }

          for (final (status, removed, label) in [
            ('pending', false, 'بانتظار موافقة المسؤول'),
            ('accepted', false, 'تم قبول الطلب'),
            ('rejected', false, 'تم رفض الطلب'),
            ('accepted', false, 'تم قبول الطلب'),
            ('withdrawn', false, 'تم الانسحاب'),
            ('withdrawn', true, 'تم حذفه'),
          ]) {
            response.complete([
              {
                'reference': 'abcdef012345',
                'registrations': [
                  {
                    'deviceVerified': true,
                    'fullName': 'زيد',
                    (course ? 'courseTitle' : 'activityTitle'): 'اسم البرنامج',
                    'status': status,
                    'removed': removed,
                  },
                ],
              },
            ]);
            await tester.pumpAndSettle();
            expect(find.textContaining('اسم البرنامج'), findsOneWidget);
            expect(find.text('اسم المسجل: زيد'), findsOneWidget);
            expect(find.text(label), findsOneWidget);
            await refresh();
          }
          response.complete([
            'unavailable',
            'offline',
            {'code': 'unavailable'},
          ]);
          await tester.pumpAndSettle();
          expect(find.textContaining('تعذر الاتصال بالخادم'), findsOneWidget);
          await refresh();
          response.complete([
            {'reference': 'abcdef012345', 'registrations': []},
          ]);
          await tester.pumpAndSettle();
          expect(
            find.text('لا توجد حالات متاحة للعرض بعد تحقق الإدارة.'),
            findsOneWidget,
          );
          expect(requests, hasLength(8));
          for (final request in requests) {
            expect(
              request['functionName'],
              course ? 'myCourseRegistrations' : 'myActivityRegistrations',
            );
            expect(request['parameters'], {'deviceKey': key});
          }
          await tester.pumpWidget(const SizedBox());
        }, skip: !upgradedFirebaseBackend);
      }
    }
  }
}
