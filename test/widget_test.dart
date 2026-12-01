import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:masjid_khalid_app/main.dart';
import 'package:masjid_khalid_app/privacy_notice_ar.dart';
import 'package:masjid_khalid_app/screens/legal_page.dart';
// ignore: depend_on_referenced_packages
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

class _MailClient extends UrlLauncherPlatform {
  final urls = <String>[];
  @override
  Null get linkDelegate => null;
  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    expect(options.mode, PreferredLaunchMode.externalApplication);
    urls.add(url);
    return urls.length == 1;
  }
}

void main() {
  for (final privacy in [true, false]) {
    testWidgets('Bundled legal page is readable offline (privacy=$privacy)', (
      tester,
    ) async {
      final original = UrlLauncherPlatform.instance;
      final mail = _MailClient();
      UrlLauncherPlatform.instance = mail;
      addTearDown(() => UrlLauncherPlatform.instance = original);
      await tester.pumpWidget(
        MaterialApp(
          home: LegalPage(privacy: privacy),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(privacy ? 'سياسة الخصوصية' : 'شروط الاستخدام'),
        findsOneWidget,
      );
      expect(find.textContaining('مسجد خالد بن الوليد'), findsOneWidget);
      final document = tester.widget<SelectableText>(find.byType(SelectableText));
      expect(document.data, (privacy ? privacyNoticeAr : termsNoticeAr).trim());
      final contact = find.text(publicSupportMailbox);
      await tester.scrollUntilVisible(
        contact,
        400,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(contact);
      await tester.pumpAndSettle();
      expect(mail.urls.single, 'mailto:exam_monitoirng_app@yahoo.com');
      await tester.tap(contact);
      await tester.pumpAndSettle();
      expect(find.text('نسخ البريد'), findsOneWidget);
    });
  }
  testWidgets('Course placeholder screen shows its content', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SectionPage(
            title: 'الدورات',
            description: 'الدورات المتاحة والتسجيل فيها',
            icon: Icons.school_outlined,
          ),
        ),
      ),
    );

    expect(find.text('الدورات'), findsOneWidget);
    expect(find.text('الدورات المتاحة والتسجيل فيها'), findsOneWidget);
    expect(find.byIcon(Icons.school_outlined), findsOneWidget);
  });
}
