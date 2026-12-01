import 'package:cloud_firestore/cloud_firestore.dart';
// ignore: depend_on_referenced_packages
import 'package:cloud_firestore_platform_interface/cloud_firestore_platform_interface.dart'
    as platform;
import 'package:firebase_core/firebase_core.dart';
// ignore: depend_on_referenced_packages
import 'package:firebase_core_platform_interface/test.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:masjid_khalid_app/main.dart';
import 'package:masjid_khalid_app/screens/activities_page.dart';
import 'package:masjid_khalid_app/screens/courses_page.dart';
import 'package:masjid_khalid_app/screens/course_editor_dialog.dart';
import 'package:masjid_khalid_app/screens/announcements_page.dart';
import 'package:masjid_khalid_app/screens/homework_page.dart';
import 'package:masjid_khalid_app/widgets/masjid_media.dart';
import 'package:masjid_khalid_app/widgets/prayer_times_card.dart';
import 'package:material_ui/material_ui.dart';
// ignore: depend_on_referenced_packages
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

import 'publication_ui_test.dart' show frame;

class _TestFirebaseApp extends MockFirebaseApp {
  @override
  Future<List<CoreInitializeResponse>> initializeCore() async {
    final apps = await super.initializeCore();
    apps.single.options.storageBucket = 'test-bucket';
    return apps;
  }
}

class _Browser extends UrlLauncherPlatform {
  final urls = <String>[];
  @override
  Null get linkDelegate => null;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    expect(options.mode, PreferredLaunchMode.externalApplication);
    urls.add(url);
    return !url.endsWith('/offline');
  }
}

class _CourseGallery extends ImagePickerPlatform {
  XFile? selection;

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async {
    expect(source, ImageSource.gallery);
    return selection;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    TestFirebaseCoreHostApi.setUp(_TestFirebaseApp());
    await Firebase.initializeApp();
  });

  for (final dark in [false, true]) {
    testWidgets(
      'Announcement link targets and exact divider gold, dark=$dark',
      (tester) async {
        const title = 'الدرس https://youtu.be/abc';
        const description =
            'اقرأ (https://example.org/a_(b))،\n'
            'www.example.com. http://example.org/offline\n'
            'javascript:alert(1) file:///abc ftp://www.example.org '
            'https:///missing https://bad..host https://example.org:abc '
            'https://example.org/%xx';
        final original = UrlLauncherPlatform.instance;
        final browser = _Browser();
        UrlLauncherPlatform.instance = browser;
        addTearDown(() => UrlLauncherPlatform.instance = original);
        await tester.pumpWidget(
          frame(
            SingleChildScrollView(
              child: AnnouncementCard(
                data: {
                  'title': title,
                  'description': description,
                  'publishedAt': Timestamp(1, 0),
                },
              ),
            ),
            dark: dark,
          ),
        );

        for (final (text, labels) in [
          (title, ['https://youtu.be/abc']),
          (
            description,
            [
              'https://example.org/a_(b)',
              'www.example.com',
              'http://example.org/offline',
            ],
          ),
        ]) {
          final finder = find.byWidgetPredicate(
            (w) => w is RichText && w.text.toPlainText() == text,
          );
          final render = tester.renderObject<RenderParagraph>(finder);
          final linkedText = <String?>[];
          render.text.visitChildren((span) {
            if (span is TextSpan && span.recognizer != null) {
              linkedText.add(span.text);
            }
            return true;
          });
          expect(linkedText, labels);
          for (final label in labels) {
            final i = text.indexOf(label);
            final box = render
                .getBoxesForSelection(
                  TextSelection(baseOffset: i, extentOffset: i + 1),
                )
                .first;
            await tester.tapAt(render.localToGlobal(box.toRect().center));
            await tester.pump();
          }
        }
        expect(browser.urls, [
          'https://youtu.be/abc',
          'https://example.org/a_(b)',
          'https://www.example.com',
          'http://example.org/offline',
        ]);
        expect(find.text('تعذر فتح الرابط'), findsOneWidget);
        final divider = tester.widget<Divider>(find.byType(Divider));
        expect(divider.color, const Color(0xFFFFC107));
        final stripe = tester.widget<Container>(
          find.byWidgetPredicate(
            (w) => w is Container && w.constraints?.maxWidth == 6,
          ),
        );
        expect((stripe.decoration as BoxDecoration).color, divider.color);
      },
    );

    testWidgets(
      'Full resolution viewer pinches, pans, zooms out and closes, dark=$dark',
      (tester) async {
        const url = 'https://example.org/news.png';
        final decoded = await tester.runAsync(
          () => createTestImage(width: 200, height: 120),
        );
        imageCache.putIfAbsent(
          const NetworkImage(url),
          () => OneFrameImageStreamCompleter(
            Future.value(ImageInfo(image: decoded!)),
          ),
        );
        await tester.pumpWidget(
          frame(
            const SingleChildScrollView(
              child: AnnouncementCard(data: {'imageUrl': url}),
            ),
            dark: dark,
          ),
        );
        await tester.pumpAndSettle();
        final thumbnail = tester.widget<Image>(find.byType(Image));
        final originalSize = tester.getSize(find.byType(Image));
        expect(originalSize.aspectRatio, closeTo(200 / 120, .01));
        await tester.tap(find.byType(Image));
        await tester.pumpAndSettle();
        final viewer = find.byType(InteractiveViewer);
        final image = find.descendant(of: viewer, matching: find.byType(Image));
        expect(tester.widget<Image>(image).image, same(thumbnail.image));
        expect(tester.widget<Image>(image).fit, BoxFit.contain);
        double scale() => tester
            .renderObject<RenderBox>(image)
            .getTransformTo(null)
            .entry(0, 0);
        final center = tester.getCenter(viewer);
        final a = await tester.startGesture(center - const Offset(40, 0));
        final b = await tester.startGesture(center + const Offset(40, 0));
        Future<void> spread(double distance) async {
          await a.moveTo(center - Offset(distance, 0));
          await b.moveTo(center + Offset(distance, 0));
          await tester.pump();
        }

        await spread(60);
        await spread(110);
        final enlarged = scale();
        expect(enlarged, greaterThan(1));
        await spread(80);
        expect(scale(), lessThan(enlarged));
        await a.up();
        await b.up();
        final before = tester.getTopLeft(image);
        await tester.dragFrom(center, const Offset(36, 20));
        await tester.pump();
        expect(tester.getTopLeft(image), isNot(before));
        await tester.tap(find.byTooltip('إغلاق الصورة'));
        await tester.pumpAndSettle();
        expect(viewer, findsNothing);
        expect(tester.getSize(find.byType(Image)), originalSize);
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.iOS,
      }),
    );
  }

  testWidgets(
    'Course editor previews, replaces and removes an optional photo before saving',
    (tester) async {
      final original = ImagePickerPlatform.instance;
      final gallery = _CourseGallery();
      ImagePickerPlatform.instance = gallery;
      addTearDown(() => ImagePickerPlatform.instance = original);
      final bytes = (await rootBundle.load('assets/images/mosque_home.png'))
          .buffer
          .asUint8List();
      await tester.pumpWidget(frame(const CourseEditorDialog()));
      Future<void> tap(String label) async {
        final button = find.text(label);
        await tester.ensureVisible(button);
        await tester.tap(button);
        await tester.pumpAndSettle();
      }

      gallery.selection = XFile.fromData(bytes);
      await tap('إضافة صورة للدورة (اختياري)');
      ImageProvider preview() => tester.widget<Image>(find.byType(Image)).image;
      final first = preview();
      gallery.selection = null;
      await tap('استبدال صورة الدورة');
      expect(preview(), first);
      gallery.selection = XFile.fromData(Uint8List.fromList(bytes));
      await tap('استبدال صورة الدورة');
      expect(preview(), isNot(first));
      await tap('إزالة الصورة');
      expect(find.byType(Image), findsNothing);
      expect(find.text('إضافة صورة للدورة (اختياري)'), findsOneWidget);
    },
  );

  for (final (collection, page, height) in [
    ('courses', const CoursesPage(isAdmin: false), 210.0),
    ('activities', const ActivitiesPage(isAdmin: false), 210.0),
    ('homework', const HomeworkPage(isAdmin: false), 220.0),
  ]) {
    testWidgets('Public $collection card opens its existing image bytes', (
      tester,
    ) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      final metadata = platform.InternalSnapshotMetadata(
        hasPendingWrites: false,
        isFromCache: false,
      );
      messenger.setMockMessageHandler(
        'dev.flutter.pigeon.cloud_firestore_platform_interface.FirebaseFirestoreHostApi.querySnapshot',
        (_) async => const StandardMessageCodec().encodeMessage(['card-test']),
      );
      messenger.setMockStreamHandler(
        const EventChannel(
          'plugins.flutter.io/firebase_firestore/query/card-test',
          StandardMethodCodec(platform.PigeonCodec()),
        ),
        MockStreamHandler.inline(
          onListen: (_, events) {
            events.success(
              platform.InternalQuerySnapshot(
                documents: [
                  platform.InternalDocumentSnapshot(
                    path: '$collection/test',
                    data: {
                      'isVisible': true,
                      'imagePath': '$collection/test/images/cover.png',
                    },
                    metadata: metadata,
                  ),
                ],
                documentChanges: [],
                metadata: metadata,
              ),
            );
          },
        ),
      );
      final bytes = await rootBundle.load('assets/images/mosque_home.png');
      var reads = 0;
      messenger.setMockMessageHandler(
        'dev.flutter.pigeon.firebase_storage_platform_interface.FirebaseStorageHostApi.referenceGetData',
        (_) async {
          reads++;
          return const StandardMessageCodec().encodeMessage([
            bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
          ]);
        },
      );
      await tester.pumpWidget(frame(page));
      await tester.pumpAndSettle();
      final thumbnail = find.byType(ZoomablePublicationImage);
      await tester.ensureVisible(thumbnail);
      expect(tester.getSize(thumbnail).height, height);
      final provider = tester
          .widget<ZoomablePublicationImage>(thumbnail)
          .image
          .image;
      await tester.tap(thumbnail);
      await tester.pumpAndSettle();
      final full = find.descendant(
        of: find.byType(InteractiveViewer),
        matching: find.byType(Image),
      );
      expect(tester.widget<Image>(full).image, same(provider));
      expect(reads, 1);
      await tester.tap(find.byTooltip('إغلاق الصورة'));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('RTL home centers the emblem below the full verse', (
    tester,
  ) async {
    final body = List.filled(20, 'رسالة الصفحة الرئيسية').join(' ');
    final messenger = tester.binding.defaultBinaryMessenger;
    const channel =
        'dev.flutter.pigeon.cloud_firestore_platform_interface.FirebaseFirestoreHostApi.documentReferenceSnapshot';
    messenger.setMockMessageHandler(
      channel,
      (_) async => const StandardMessageCodec().encodeMessage(['home-test']),
    );
    messenger.setMockStreamHandler(
      const EventChannel(
        'plugins.flutter.io/firebase_firestore/document/home-test',
        StandardMethodCodec(platform.PigeonCodec()),
      ),
      MockStreamHandler.inline(
        onListen: (_, events) {
          events.success(
            platform.InternalDocumentSnapshot(
              path: 'app_settings/home',
              data: {'title': 'آية', 'content': body, 'source': 'المصدر'},
              metadata: platform.InternalSnapshotMetadata(
                hasPendingWrites: false,
                isFromCache: false,
              ),
            ),
          );
        },
      ),
    );
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    for (final (width, scale, dark) in [
      (390.0, 1.0, false),
      (320.0, 2.0, true),
    ]) {
      tester.view.physicalSize = Size(width, 640);
      await tester.pumpWidget(
        frame(const HomePage(isAdmin: false), dark: dark, scale: scale),
      );
      await tester.pumpAndSettle();
      final logo = find.byType(Image);
      final card = find.byType(PrayerTimesCard);
      expect(logo, findsOneWidget);
      expect(find.descendant(of: card, matching: logo), findsOneWidget);
      expect(tester.getCenter(logo).dx, closeTo(tester.getCenter(card).dx, .1));
      expect(
        tester.getBottomLeft(logo).dy,
        lessThan(tester.getTopLeft(find.text('مواقيت الصلاة')).dy),
      );
      expect(
        tester.getTopLeft(logo).dy,
        greaterThan(tester.getBottomLeft(find.text('المصدر')).dy),
      );
      expect(tester.getSize(logo).width, lessThanOrEqualTo(72));
      final verse = find.text(body);
      final paragraph = tester.renderObject<RenderParagraph>(verse);
      expect(paragraph.textDirection, TextDirection.rtl);
      expect(paragraph.didExceedMaxLines, isFalse);
      expect(tester.widget<Text>(verse).style!.fontSize, 25);
      await tester.ensureVisible(find.text('المصدر'));
      expect(
        tester.getBottomLeft(find.text('المصدر')).dy,
        lessThanOrEqualTo(640.1),
      );
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(logo);
    }
    await tester.pumpWidget(const SizedBox());
  });
}
