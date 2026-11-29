import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
// ignore: depend_on_referenced_packages
import 'package:firebase_core_platform_interface/test.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:masjid_khalid_app/screens/announcements_page.dart';
import 'package:masjid_khalid_app/services/backend_release.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    setupFirebaseCoreMocks();
    await Firebase.initializeApp();
  });

  testWidgets('Notification-only reminder validates and resumes the same send', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    const codec = StandardMessageCodec();
    const channel =
        'dev.flutter.pigeon.cloud_functions_platform_interface.CloudFunctionsHostApi.call';
    final messenger = tester.binding.defaultBinaryMessenger;
    final requests = <Map>[];
    var response = Completer<List<Object?>>();
    messenger.setMockMessageHandler(channel, (bytes) async {
      final call = (codec.decodeMessage(bytes) as List).single as Map;
      if (call['functionName'] != 'sendPublicReminder') {
        throw StateError('Unexpected callable: ${call['functionName']}');
      }
      requests.add(call['parameters'] as Map);
      return codec.encodeMessage(await response.future);
    });
    addTearDown(() => messenger.setMockMessageHandler(channel, null));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => const AnnouncementEditorDialog(),
              ),
              child: const Text('فتح'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('فتح'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byType(TextFormField).first,
      'عنوان الإعلان الأول',
    );
    await tester.tap(find.text('تذكير'));
    await tester.pumpAndSettle();
    final field = find.byType(TextFormField);
    expect(field, findsOneWidget);
    expect(find.text('وصف التذكير'), findsOneWidget);
    expect(find.byType(SwitchListTile), findsNothing);
    expect(find.byType(CheckboxListTile), findsNothing);
    expect(find.text('إضافة صورة (اختياري)'), findsNothing);
    final send = find.widgetWithText(ElevatedButton, 'إرسال');
    await tester.tap(send);
    await tester.pump();
    expect(find.text('يرجى إدخال وصف التذكير'), findsOneWidget);
    await tester.enterText(field, 'ع' * 1800);
    await tester.tap(send);
    await tester.pump();
    expect(
      find.text('نص التذكير أطول من الحد المسموح للإشعار'),
      findsOneWidget,
    );
    expect(requests, isEmpty);
    await tester.tap(find.text('إعلان'));
    await tester.pumpAndSettle();
    expect(find.text('عنوان الإعلان الأول'), findsOneWidget);
    await tester.tap(find.text('تذكير'));
    await tester.pumpAndSettle();
    const text = '  لقاء  اليوم\nبعد الصلاة  ';
    await tester.enterText(field, text);
    final press = tester.widget<ElevatedButton>(send).onPressed!;
    press();
    press();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(requests, hasLength(1));
    expect(requests.single['description'], text);
    expect(requests.single['requestId'], matches(RegExp(r'^[0-9a-f]{32}$')));
    response.complete([
      'unavailable',
      'offline',
      {'code': 'unavailable'},
    ]);
    await tester.pumpAndSettle();
    expect(field, findsOneWidget);
    const failure = 'تعذّر إرسال التذكير. يرجى المحاولة مرة أخرى.';
    expect(find.text(failure), findsOneWidget);
    response = Completer();
    await tester.tap(send);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(requests, [requests.first, requests.first]);
    response.complete([
      {'sent': 0, 'unsuccessful': 2},
    ]);
    await tester.pumpAndSettle();
    expect(find.text(failure), findsOneWidget);
    response = Completer();
    await tester.tap(send);
    await tester.pump();
    response.complete([
      {'sent': 2, 'unsuccessful': 1},
    ]);
    await tester.pumpAndSettle();
    expect(find.byType(AnnouncementEditorDialog), findsNothing);
    expect(find.text('تم إرسال التذكير بنجاح.'), findsOneWidget);
    expect(find.textContaining('جهاز'), findsNothing);
    // A processed broadcast with no eligible recipients also succeeds.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tester.tap(find.text('فتح'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('تذكير'));
    await tester.pumpAndSettle();
    await tester.enterText(field, text);
    response = Completer();
    await tester.tap(send);
    await tester.pump();
    response.complete([{'sent': 0, 'unsuccessful': 0}]);
    await tester.pumpAndSettle();
    expect(find.byType(AnnouncementEditorDialog), findsNothing);
    expect(find.text('تم إرسال التذكير بنجاح.'), findsOneWidget);
    expect(find.textContaining('جهاز'), findsNothing);
  }, skip: !upgradedFirebaseBackend);
}
