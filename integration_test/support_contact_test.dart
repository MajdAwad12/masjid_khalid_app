import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:masjid_khalid_app/auth/auth_gate.dart';
import 'package:masjid_khalid_app/widgets/support_contact_card.dart';
import 'package:material_ui/material_ui.dart';

// Requires a disposable demo-masjid-rules emulator, an absent support document
// and an emulator administrator supplied by the fixture. Never uses the store app.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Administrator creates and edits the contact while a guest watches',
    (tester) async {
      const project = 'demo-masjid-rules';
      const email = String.fromEnvironment('SUPPORT_TEST_EMAIL');
      const password = String.fromEnvironment('SUPPORT_TEST_PASSWORD');
      expect(email.endsWith('@example.invalid'), isTrue);
      expect(password, isNotEmpty);
      final host = Platform.isAndroid ? '10.0.2.2' : '127.0.0.1';
      Future<FirebaseApp> client({String? name}) async {
        final app = await Firebase.initializeApp(
          name: name,
          options: FirebaseOptions(
            apiKey: 'demo-emulator-only',
            appId: Platform.isIOS
                ? '1:123456789:ios:abcdef'
                : '1:123456789:android:abcdef',
            messagingSenderId: '123456789',
            projectId: project,
          ),
        );
        expect(app.options.projectId, project);
        await FirebaseAuth.instanceFor(app: app).useAuthEmulator(
          host,
          const int.fromEnvironment('SUPPORT_AUTH_PORT', defaultValue: 9099),
        );
        FirebaseFirestore.instanceFor(app: app).useFirestoreEmulator(
          host,
          const int.fromEnvironment(
            'SUPPORT_FIRESTORE_PORT',
            defaultValue: 8080,
          ),
        );
        return app;
      }

      final editor = await client();
      final reader = await client(name: 'support-reader');
      final adminDb = FirebaseFirestore.instanceFor(app: editor);
      final guestDb = FirebaseFirestore.instanceFor(app: reader);
      await FirebaseAuth.instanceFor(app: reader).signOut();
      final user = (await FirebaseAuth.instanceFor(
        app: editor,
      ).signInWithEmailAndPassword(email: email, password: password)).user!;
      expect((await user.getIdTokenResult()).claims?['admin'], true);
      const server = GetOptions(source: Source.server);
      expect(
        (await adminDb.doc('users/${user.uid}').get(server)).get('role'),
        'admin',
      );
      final guestRef = guestDb.doc('app_settings/support');
      expect((await guestRef.get(server)).exists, false);

      const guestKey = ValueKey('guest');
      await tester.pumpWidget(
        MaterialApp(
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(
              body: ListView(
                children: [
                  AuthGate(
                    appBuilder: (isAdmin) => SupportContactCard(
                      isAdmin: isAdmin,
                      fallbackName: 'الدعم',
                      fallbackPhone: '',
                    ),
                  ),
                  SupportContactCard(
                    key: guestKey,
                    isAdmin: false,
                    firestore: guestDb,
                    fallbackName: 'الدعم',
                    fallbackPhone: '',
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      Future<void> waitFor(Finder finder) async {
        final clock = Stopwatch()..start();
        while (finder.evaluate().isEmpty &&
            clock.elapsed < const Duration(seconds: 20)) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(finder, findsOneWidget);
      }

      final edit = find.widgetWithText(TextButton, 'تعديل');
      final guest = find.byKey(guestKey);
      Finder guestText(String text) =>
          find.descendant(of: guest, matching: find.textContaining(text));
      Future<void> save(String name, String input, String normalized) async {
        await waitFor(edit);
        expect(find.descendant(of: guest, matching: edit), findsNothing);
        await tester.tap(edit);
        await tester.pumpAndSettle();
        final fields = find.byType(TextFormField);
        await tester.enterText(fields.first, name);
        await tester.enterText(fields.last, input);
        await tester.tap(find.text('حفظ'));
        await waitFor(guestText(name));
        await waitFor(guestText(normalized));
        await tester.pumpAndSettle();
        expect(find.byType(SupportContactEditor), findsNothing);
        expect((await guestRef.get(server)).data(), {
          'name': name,
          'phone': normalized,
        });
      }

      await save('الدعم الأول', '٠٥٠ ١٢٣ ٤٥٦٧', '0501234567');
      await save('الدعم الثاني', '+١٢٣٤٥٦٧٨٩', '+123456789');
      await expectLater(
        guestRef.update({'name': 'تغيير غير مصرح'}),
        throwsA(
          isA<FirebaseException>().having(
            (e) => e.code,
            'code',
            'permission-denied',
          ),
        ),
      );
      expect((await guestRef.get(server)).get('name'), 'الدعم الثاني');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );
}
