import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:masjid_khalid_app/screens/announcements_page.dart';
import 'package:masjid_khalid_app/widgets/masjid_media.dart';
import 'package:material_ui/material_ui.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Hidden cover can be previewed, edited and removed by path', (
    tester,
  ) async {
    const project = 'demo-cover-editor';
    const email = String.fromEnvironment('COVER_TEST_EMAIL');
    const password = String.fromEnvironment('COVER_TEST_PASSWORD');
    expect(email.endsWith('@example.invalid'), isTrue);
    expect(password, isNotEmpty);
    final host = Platform.isAndroid ? '10.0.2.2' : '127.0.0.1';
    final app = await Firebase.initializeApp(
      options: FirebaseOptions(
        // Synthetic key in the format the Android SDK validates locally.
        apiKey: 'AIzaSy000000000000000000000000000000000',
        appId: Platform.isIOS
            ? '1:123456789:ios:abcdef'
            : '1:123456789:android:abcdef',
        messagingSenderId: '123456789',
        projectId: project,
        storageBucket: '$project.appspot.com',
      ),
    );
    expect(app.options.projectId, project);
    await FirebaseAuth.instance.useAuthEmulator(host, 9141);
    FirebaseFirestore.instance.useFirestoreEmulator(host, 8141);
    FirebaseFunctions.instanceFor(region: 'us-central1')
        .useFunctionsEmulator(host, 5141);
    await FirebaseStorage.instance.useStorageEmulator(host, 9241);
    await FirebaseAuth.instance.signInWithEmailAndPassword(
      email: email,
      password: password,
    );
    final doc = FirebaseFirestore.instance.doc(
      'hidden_announcements/editor-fixture',
    );
    const options = GetOptions(source: Source.server);
    Future<void> open() async {
      final snap = await doc.get(options);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => Directionality(
                    textDirection: TextDirection.rtl,
                    child: AnnouncementEditorDialog(document: snap),
                  ),
                ),
                child: const Text('فتح'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('فتح'));
      await tester.pumpAndSettle();
    }

    Future<void> save() async {
      await tester.tap(find.text('حفظ التعديلات'));
      final deadline = DateTime.now().add(const Duration(seconds: 60));
      while (find.byType(AnnouncementEditorDialog).evaluate().isNotEmpty &&
          DateTime.now().isBefore(deadline)) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.byType(AnnouncementEditorDialog), findsNothing);
    }

    await open();
    final preview = find.byType(MosqueStoredImage);
    expect(
      find.descendant(of: preview, matching: find.byType(Image)),
      findsOneWidget,
    );
    await tester.enterText(find.byType(TextFormField).first, 'عنوان معدل');
    await save();
    final updated = await doc.get(options);
    expect(updated.get('title'), 'عنوان معدل');
    expect(updated.get('imageUrl'), '');
    expect(
      updated.get('imagePath'),
      'announcements/editor-fixture/images/fixture.png',
    );
    await open();
    final remove = find.text('إزالة الصورة');
    await tester.ensureVisible(remove);
    await tester.tap(remove);
    await tester.pumpAndSettle();
    expect(preview, findsNothing);
    await save();
    final cleared = await doc.get(options);
    expect(cleared.get('imageUrl'), '');
    expect(cleared.get('imagePath'), '');
    await expectLater(
      FirebaseStorage.instance
          .ref(updated.get('imagePath') as String)
          .getMetadata(),
      throwsA(
        isA<FirebaseException>().having(
          (error) => error.code,
          'code',
          'object-not-found',
        ),
      ),
    );
  });
}
