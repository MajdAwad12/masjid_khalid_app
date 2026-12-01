import 'package:masjid_khalid_app/screens/system_management_page.dart';
import 'package:masjid_khalid_app/screens/delete_account_dialog.dart';
import 'package:masjid_khalid_app/widgets/admin_recovery_email_card.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:masjid_khalid_app/screens/admins_management_page.dart';
import 'package:masjid_khalid_app/screens/change_admin_password_dialog.dart';
import 'package:masjid_khalid_app/services/backend_release.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:masjid_khalid_app/services/theme_controller.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:masjid_khalid_app/main.dart';
import 'package:masjid_khalid_app/screens/account_settings_page.dart';
import 'package:masjid_khalid_app/screens/activity_editor_dialog.dart';
import 'package:masjid_khalid_app/screens/course_editor_dialog.dart';
import 'package:masjid_khalid_app/screens/homework_editor_dialog.dart';
import 'package:masjid_khalid_app/screens/announcements_page.dart';
import 'package:masjid_khalid_app/widgets/notification_title_review.dart';
import 'package:masjid_khalid_app/widgets/support_contact_card.dart';

Widget frame(Widget child, {bool dark = false, double scale = 1}) =>
    MaterialApp(
      theme: dark ? ThemeData.dark() : ThemeData.light(),
      home: Builder(
        builder: (context) => Directionality(
          textDirection: TextDirection.rtl,
          child: MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: Scaffold(body: child),
          ),
        ),
      ),
    );

void main() {
  testWidgets('Lock-screen title approval applies only to the reviewed wording',
      (tester) async {
    for (final editor in const [
      CourseEditorDialog(),
      ActivityEditorDialog(),
      HomeworkEditorDialog(),
    ]) {
      await tester.pumpWidget(frame(editor));
      final field = find.byType(TextFormField).first;
      final review = find.widgetWithText(CheckboxListTile, 'عرض العنوان في الإشعار');
      CheckboxListTile tile() => tester.widget<CheckboxListTile>(review);
      expect(tile().onChanged, isNull);
      await tester.enterText(field, 'حلقة التجويد');
      await tester.pump();
      expect(tile().value, isFalse);
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      final checkbox = find.descendant(of: review, matching: find.byType(Checkbox));
      await tester.ensureVisible(checkbox);
      await tester.tap(checkbox);
      await tester.pumpAndSettle();
      expect(tile().value, isTrue);
      await tester.enterText(field, 'عنوان مختلف');
      await tester.pump();
      expect(tile().value, isFalse);
    }
  });

  testWidgets('Activities label breaks between its two Arabic words', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1800, 800);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    Widget nav(double width) => frame(
      SizedBox(
        width: width,
        child: MosqueNavigationBar(selectedIndex: 3, onSelected: (_) {}),
      ),
    );
    await tester.pumpWidget(nav(1800));
    RenderParagraph paragraph(String label) =>
        tester.renderObject<RenderParagraph>(
          find
              .descendant(of: find.text(label), matching: find.byType(RichText))
              .first,
        );
    double widest = 48;
    for (final (label, _) in MosqueNavigationBar.destinations) {
      final rendered = paragraph(label);
      for (final word in label.split(' ')) {
        final painter = TextPainter(
          text: TextSpan(text: word, style: rendered.text.style),
          textDirection: TextDirection.rtl,
        )..layout();
        if (painter.width + 6 > widest) {
          widest = painter.width.ceilToDouble() + 6;
        }
        painter.dispose();
      }
    }
    await tester.pumpWidget(nav(widest * 6));
    const label = 'الأنشطة والرحلات';
    final rendered = paragraph(label);
    final split = label.indexOf(' ');
    final first = rendered
        .getBoxesForSelection(TextSelection(baseOffset: 0, extentOffset: split))
        .first;
    final second = rendered
        .getBoxesForSelection(
          TextSelection(baseOffset: split + 1, extentOffset: label.length),
        )
        .first;
    expect(second.top, greaterThan(first.top));
  });

  testWidgets('Settings theme icon persists with one tap', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await themeController.setDarkMode(false);
    await tester.pumpWidget(frame(const SettingsHeader(isAdmin: false)));
    await tester.tap(find.byTooltip('تفعيل الوضع الليلي'));
    await tester.pump();
    final loaded = ThemeController();
    await loaded.load();
    expect(loaded.value, ThemeMode.dark);
  });

  testWidgets(
    'Contact editor accepts any combination, validates nonempty numbers and recovers from write failure',
    (tester) async {
      final saves = <List<String>>[];
      await tester.pumpWidget(
        frame(
          SupportContactEditor(
            name: '',
            phone: '',
            save: (name, phone) async {
              saves.add([name, phone]);
              throw StateError('offline');
            },
          ),
        ),
      );
      await tester.tap(find.text('حفظ'));
      await tester.pump();
      expect(saves, [['', '']]);
      await tester.enterText(
        find.byType(TextFormField).first,
        ' مسؤول تجريبي ',
      );
      await tester.tap(find.text('حفظ'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField).last, 'invalid');
      await tester.tap(find.text('حفظ'));
      await tester.pumpAndSettle();
      expect(find.text('أدخل رقم هاتف صحيحًا'), findsOneWidget);
      await tester.enterText(find.byType(TextFormField).last, '٠٥٠ ١٢٣ ٤٥٦٧');
      await tester.tap(find.text('حفظ'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField).first, '');
      await tester.tap(find.text('حفظ'));
      await tester.pumpAndSettle();
      expect(saves, [
        ['', ''],
        ['مسؤول تجريبي', ''],
        ['مسؤول تجريبي', '0501234567'],
        ['', '0501234567'],
      ]);
      expect(find.textContaining('تعذر الحفظ'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, 'حفظ'))
            .onPressed,
        isNotNull,
      );
    },
  );
  for (final dark in [false, true]) {
    testWidgets('System management controls and dialogs in RTL (dark=$dark)', (
      tester,
    ) async {
      await tester.pumpWidget(
        frame(const SystemManagementBody(isAdmin: false), dark: dark),
      );
      expect(find.text('تغيير كلمة المرور'), findsNothing);
      expect(find.byType(AdminRecoveryEmailCard), findsNothing);
      expect(find.text('خصوصية التسجيلات'), findsNothing);
      expect(find.text('حذف حسابي نهائيًا'), findsNothing);

      await tester.pumpWidget(
        frame(const SystemManagementBody(isAdmin: true), dark: dark),
      );
      await tester.pumpAndSettle();
      expect(find.byType(AdminRecoveryEmailCard), findsOneWidget);
      expect(find.text('خصوصية التسجيلات'), findsNothing);
      await tester.tap(find.text('تغيير كلمة المرور'));
      await tester.pumpAndSettle();
      expect(find.byType(ChangeAdminPasswordDialog), findsOneWidget);
      await tester.tap(find.text('إلغاء'));
      await tester.pumpAndSettle();
      final delete = find.text('حذف حسابي نهائيًا');
      await tester.ensureVisible(delete);
      await tester.tap(delete);
      await tester.pumpAndSettle();
      expect(find.byType(DeleteAccountDialog), findsOneWidget);
    });
  }

  testWidgets(
    'Settings header keeps administrator navigation at the person icon',
    (tester) async {
      final observer = _SettingsRouteObserver();
      Widget settings(bool admin) => MaterialApp(
        navigatorObservers: [observer],
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(body: SettingsHeader(isAdmin: admin)),
        ),
      );
      await tester.pumpWidget(settings(false));
      expect(find.text('⚙️ الإعدادات'), findsOneWidget);
      expect(find.byTooltip('إدارة المسؤولين'), findsNothing);
      await tester.pumpWidget(settings(true));
      expect(find.text('إدارة النظام'), findsNothing);
      expect(find.text('تسجيل الخروج'), findsNothing);
      final account = find.byTooltip('إدارة المسؤولين');
      final context = tester.element(account);
      await tester.tap(account);
      expect(observer.lastPage!.builder(context), isA<AdminsManagementPage>());
    },
  );

  testWidgets(
    'Support editor opens with current details and reports permission denial',
    (tester) async {
      await tester.pumpWidget(
        frame(
          SupportContactEditor(
            name: 'مكتب الاختبار',
            phone: '+123456789',
            save: (_, _) async => throw FirebaseException(
              plugin: 'cloud_firestore',
              code: 'permission-denied',
            ),
          ),
        ),
      );
      final name = find.byType(TextFormField).first;
      expect(Directionality.of(tester.element(name)), TextDirection.rtl);
      expect(find.text('مكتب الاختبار'), findsOneWidget);
      expect(find.text('+123456789'), findsOneWidget);
      await tester.tap(find.text('حفظ'));
      await tester.pumpAndSettle();
      expect(find.textContaining('لا تملك صلاحية'), findsOneWidget);
      expect(find.byType(SupportContactEditor), findsOneWidget);
    },
  );

  for (final width in [320.0, 390.0, 800.0]) {
    for (final scale in [1.0, 1.5, 2.0]) {
      testWidgets(
        'Six RTL navigation targets at width $width and scale $scale',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = Size(width, 800);
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          int selected = -1;
          await tester.pumpWidget(
            frame(
              MosqueNavigationBar(
                selectedIndex: 0,
                onSelected: (index) => selected = index,
              ),
              scale: scale,
            ),
          );
          for (var i = 0; i < 6; i++) {
            final label = MosqueNavigationBar.destinations[i].$1;
            final text = find.text(label);
            expect(text, findsOneWidget);
            final button = find
                .ancestor(of: text, matching: find.byType(InkWell))
                .first;
            final size = tester.getSize(button);
            expect(size.width, greaterThanOrEqualTo(48));
            expect(size.height, greaterThanOrEqualTo(48));
            final rich = find
                .descendant(of: text, matching: find.byType(RichText))
                .first;
            final render = tester.renderObject<RenderParagraph>(rich);
            final boxes = render.getBoxesForSelection(
              TextSelection(baseOffset: 0, extentOffset: label.length),
            );
            expect(
              boxes.map((box) => box.top).toSet().length,
              lessThanOrEqualTo(2),
            );
            for (final box in boxes) {
              expect(box.right, lessThanOrEqualTo(render.size.width + 1));
              expect(box.bottom, lessThanOrEqualTo(render.size.height + 1));
            }
            await tester.tap(text);
            expect(selected, i);
          }
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
  for (final dark in [true, false]) {
    for (final admin in [true, false]) {
      testWidgets(
        'Settings physical corners and news card dark=$dark admin=$admin',
        (tester) async {
          await tester.pumpWidget(
            frame(
              Column(
                children: [
                  SettingsHeader(isAdmin: admin),
                  AnnouncementCard(
                    isAdmin: admin,
                    hidden: admin,
                    data: const {'title': 'عنوان فقط'},
                  ),
                ],
              ),
              dark: dark,
            ),
          );
          final account = find.byTooltip(
            admin ? 'إدارة المسؤولين' : 'دخول المسؤول',
          );
          final theme = find.byTooltip(
            dark ? 'تفعيل الوضع النهاري' : 'تفعيل الوضع الليلي',
          );
          expect(
            tester.getCenter(account).dx,
            lessThan(tester.getCenter(theme).dx),
          );
          expect(find.text('عنوان فقط'), findsOneWidget);
          expect(find.text('إظهار'), findsNothing);
          expect(find.text('إخفاء'), findsNothing);
          expect(
            find.text('مخفي عن المستخدمين'),
            admin ? findsOneWidget : findsNothing,
          );
          expect(find.text('تعديل'), admin ? findsOneWidget : findsNothing);
          expect(find.text('حذف'), admin ? findsOneWidget : findsNothing);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
  testWidgets('Activity scheduling dates and visibility remain independent', (
    tester,
  ) async {
    await tester.pumpWidget(frame(const ActivityEditorDialog()));
    expect(find.text('موعد الانطلاق'), findsOneWidget);
    expect(find.text('موعد العودة'), findsOneWidget);
    expect(find.text('إظهار النشاط للمستخدمين'), findsOneWidget);
    expect(find.text('إخفاء تلقائيًا في موعد'), findsNothing);
  });

  for (final dark in [false, true]) {
    testWidgets('New announcement visibility follows the description, dark=$dark', (
      tester,
    ) async {
      await tester.pumpWidget(frame(const AnnouncementEditorDialog(), dark: dark));
      final visibility = find.widgetWithText(SwitchListTile, 'إظهار الإعلان للمستخدمين');
      void expectTitleOption() {
        expect(find.text('إرسال إشعار للمستخدمين'), findsNothing);
        expect(find.byType(NotificationTitleReview), upgradedFirebaseBackend ? findsOneWidget : findsNothing);
      }

      expectTitleOption();
      if (!upgradedFirebaseBackend) {
        expect(visibility, findsNothing);
        return;
      }
      await tester.enterText(find.byType(TextFormField).first, 'إعلان عام');
      final checkbox = find.widgetWithText(CheckboxListTile, 'عرض العنوان في الإشعار');
      expect(tester.widget<CheckboxListTile>(checkbox).value, isFalse);
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      final toggle = find.descendant(of: checkbox, matching: find.byType(Checkbox));
      await tester.ensureVisible(toggle);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(tester.widget<CheckboxListTile>(checkbox).value, isTrue);
      final form = tester.widget<Form>(find.byType(Form));
      final fields = (form.child as Column).children;
      final description = find.widgetWithText(TextFormField, 'تفاصيل الإعلان (اختياري)');
      expect(fields[fields.length - 2], tester.widget(description));
      expect(fields.last, tester.widget(visibility));
      expect(tester.widget<SwitchListTile>(visibility).value, isTrue);
      expect(find.text('نشر الإعلان'), findsOneWidget);
      await tester.ensureVisible(visibility);
      await tester.tap(visibility);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(visibility).value, isFalse);
      expect(find.text('حفظ الإعلان المخفي'), findsOneWidget);
      expect(tester.widget<CheckboxListTile>(checkbox).value, isTrue);
      expectTitleOption();
    });
  }

  testWidgets('Title-only form and recording link validation', (tester) async {
    await tester.pumpWidget(frame(const AnnouncementEditorDialog()));
    expect(find.text('تاريخ الانتهاء (اختياري)'), findsNothing);
    final form = tester.state<FormState>(find.byType(Form));
    expect(form.validate(), false);
    await tester.enterText(find.byType(TextFormField).first, 'إعلان');
    expect(form.validate(), true);
    if (!upgradedFirebaseBackend) {
      expect(find.text('درس مسجّل'), findsNothing);
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('درس مسجّل'));
    await tester.tap(find.text('درس مسجّل'));
    await tester.pump();
    expect(form.validate(), false);
    await tester.enterText(
      find.byType(TextFormField).at(1),
      'https://example.invalid/recording',
    );
    expect(form.validate(), true);
  });
  test('Arabic and Persian contact digits normalize to canonical form', () {
    expect(normalizedSupportPhone('+٩٧٠ (۵۹) ١٢٣-٤٥٦٧'), '+970591234567');
  });
}

class _SettingsRouteObserver extends NavigatorObserver {
  MaterialPageRoute<dynamic>? lastPage;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is MaterialPageRoute<dynamic>) lastPage = route;
  }
}
