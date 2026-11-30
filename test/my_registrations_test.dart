import 'dart:async';

// ignore: depend_on_referenced_packages
import 'package:cloud_firestore_platform_interface/cloud_firestore_platform_interface.dart' as db;
import 'package:firebase_core/firebase_core.dart';
// Use the test host API bundled with the release's locked Firebase plugin.
// ignore: depend_on_referenced_packages
import 'package:firebase_core_platform_interface/test.dart';
// ignore: depend_on_referenced_packages
import 'package:firebase_messaging_platform_interface/firebase_messaging_platform_interface.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:masjid_khalid_app/screens/activities_page.dart';
import 'package:masjid_khalid_app/screens/courses_page.dart';
import 'package:masjid_khalid_app/services/backend_release.dart';
import 'package:masjid_khalid_app/services/registration_credential.dart';
import 'package:masjid_khalid_app/services/registration_privacy.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    setupFirebaseCoreMocks();
    await Firebase.initializeApp();
  });
  setUp(() => debugRegistrationCredential = () => 'b' * 64);
  tearDown(() => debugRegistrationCredential = null);

  test('a submission persists access before any RPC and shares it with a fresh inbox lookup', () async {
    final calls = <Map>[];
    const codec = StandardMessageCodec();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel =
        'dev.flutter.pigeon.cloud_functions_platform_interface.CloudFunctionsHostApi.call';
    messenger.setMockMessageHandler(channel, (bytes) async {
      final call = (codec.decodeMessage(bytes) as List).single as Map;
      calls.add(call);
      return codec.encodeMessage([
        {'registrations': []},
      ]);
    });
    addTearDown(() => messenger.setMockMessageHandler(channel, null));
    final key = 'a' * 64;
    debugRegistrationCredential = () => throw StateError('Storage unavailable');
    await expectLater(
      submitRegistration('registerForCourse', {'deviceKey': key}),
      throwsStateError,
    );
    expect(calls, isEmpty);
    for (final kind in ['Course', 'Activity']) {
      debugRegistrationCredential = () => 'b' * 64;
      await submitRegistration('registerFor$kind', {'deviceKey': key});
      await readRegistrationInbox('my${kind}Registrations', key);
    }
    expect(calls, hasLength(4));
    for (final call in calls) {
      expect(call['parameters'], {'deviceKey': key, 'inboxKey': 'b' * 64});
    }
  });

  for (final kind in ['course', 'activity', 'trip']) {
    testWidgets('Public $kind card follows availability without counts', (tester) async {
      final course = kind == 'course';
      final messenger = tester.binding.defaultBinaryMessenger;
      const query = 'dev.flutter.pigeon.cloud_firestore_platform_interface.FirebaseFirestoreHostApi.querySnapshot';
      const channel = EventChannel('plugins.flutter.io/firebase_firestore/query/public-card',
          StandardMethodCodec(db.PigeonCodec()));
      messenger.setMockMessageHandler(query, (_) async =>
          const StandardMessageCodec().encodeMessage(['public-card']));
      late MockStreamHandlerEventSink sink;
      messenger.setMockStreamHandler(channel, MockStreamHandler.inline(
        onListen: (_, events) { sink = events; },
      ));
      addTearDown(() {
        messenger.setMockMessageHandler(query, null);
        messenger.setMockStreamHandler(channel, null);
      });
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: course
          ? const CoursesPage(isAdmin: false) : const ActivitiesPage(isAdmin: false))));
      await tester.pump();
      final metadata = db.InternalSnapshotMetadata(hasPendingWrites: false, isFromCache: false);
      final label = {'course':'الدورة مكتملة العدد','trip':'الرحلة مكتملة العدد','activity':'النشاط مكتمل العدد'}[kind]!;
      for (final (full, open) in [(false,true),(true,true),(false,false),(false,true)]) {
        sink.success(db.InternalQuerySnapshot(metadata: metadata, documentChanges: [],
          documents: [db.InternalDocumentSnapshot(metadata: metadata,
            path: '${course ? "courses" : "activities"}/program', data: {
              'title':'برنامج','capacity':1,'isOpen':open,'isFull':full,'isVisible':true,'kind':kind,
            })]));
        await tester.pumpAndSettle();
        expect(find.text(label), full ? findsOneWidget : findsNothing);
        final action = find.widgetWithText(FilledButton, course ? 'التسجيل في الدورة' : 'التسجيل للمشاركة');
        expect(tester.widget<FilledButton>(action).enabled, open && !full);
        expect(find.textContaining('الأماكن المتبقية'), findsNothing);
      }
      await tester.pumpWidget(const SizedBox());
    });
  }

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
          expect(find.byTooltip('تحديث الحالات'), findsNothing);
          void pushDecision() => FirebaseMessagingPlatform.onMessage.add(
            const RemoteMessage(data: {'type': 'registration_update'}),
          );
          Future<void> refresh({bool push = false}) async {
            final before = requests.length;
            response = Completer<List<Object?>>();
            if (push) pushDecision();
            await tester.pump(push ? Duration.zero : const Duration(seconds: 30));
            expect(requests, hasLength(before + 1));
            expect(spinner, findsNothing);
          }

          for (final (status, removed, label) in [
            ('pending', false, 'بانتظار موافقة المسؤول'),
            if (platform == TargetPlatform.iOS)
              ('accepted', false, 'تم قبول الطلب')
            else
              ('rejected', false, 'تم رفض الطلب'),
            ('rejected', false, 'تم رفض الطلب'),
            ('accepted', false, 'تم قبول الطلب'),
            ('withdrawn', false, 'تم الانسحاب'),
            ('withdrawn', true, 'تم حذفه'),
            ('cancelled', false, 'تم إلغاء التسجيل'),
          ]) {
            response.complete([
              {
                'registrations': [
                  {
                    'installationAccess': true,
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
            expect(find.textContaining('مرجع'), findsNothing);
            expect(find.text(label), findsOneWidget);
            await refresh(push: status == 'pending');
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
            {'registrations': []},
          ]);
          await tester.pumpAndSettle();
          expect(
            find.text('لا توجد تسجيلات متاحة للعرض من هذا الجهاز.'),
            findsOneWidget,
          );
          expect(requests, hasLength(9));
          tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
          pushDecision();
          await tester.pump(const Duration(minutes: 2));
          expect(requests, hasLength(9));
          response = Completer<List<Object?>>();
          tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          await tester.pump();
          expect(requests, hasLength(10));
          await tester.pump(const Duration(minutes: 1));
          expect(requests, hasLength(10));
          await tester.tap(find.text('إغلاق'));
          await tester.pumpAndSettle();
          response.complete([{'registrations': []}]);
          pushDecision();
          await tester.pump(const Duration(minutes: 2));
          expect(requests, hasLength(10));
          for (final request in requests) {
            expect(
              request['functionName'],
              course ? 'myCourseRegistrations' : 'myActivityRegistrations',
            );
            expect(request['parameters'], {
              'deviceKey': key,
              'inboxKey': 'b' * 64,
            });
          }
          await tester.pumpWidget(const SizedBox());
        }, skip: !upgradedFirebaseBackend);
      }
    }
  }
}
