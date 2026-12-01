import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:masjid_khalid_app/models/activity_item.dart';
import 'package:masjid_khalid_app/models/course.dart';
import 'package:masjid_khalid_app/screens/announcements_page.dart';
import 'package:masjid_khalid_app/services/activities_service.dart';
import 'package:masjid_khalid_app/services/backend_release.dart';
import 'package:masjid_khalid_app/services/courses_service.dart';
import 'package:masjid_khalid_app/services/course_notifications_service.dart';
import 'package:masjid_khalid_app/services/public_installation.dart';
import 'package:masjid_khalid_app/services/public_notifications_service.dart';
import 'package:masjid_khalid_app/widgets/registration_roster.dart';
import 'package:masjid_khalid_app/widgets/support_contact_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

typedef Data = Map<String, dynamic>;

class _Metadata extends Fake implements SnapshotMetadata {
  _Metadata(this.isFromCache, this.hasPendingWrites);
  @override
  final bool isFromCache;
  @override
  final bool hasPendingWrites;
}

// These SDK interfaces are implemented only by in-memory test doubles.
// ignore: subtype_of_sealed_class
class _Collection extends Fake implements CollectionReference<Data> {
  _Collection(this.id);
  @override
  final String id;
}

// ignore: subtype_of_sealed_class
class _Ref extends Fake implements DocumentReference<Data> {
  _Ref(this.collectionId);
  final String collectionId;
  @override
  CollectionReference<Data> get parent => _Collection(collectionId);
}

// ignore: subtype_of_sealed_class
class _News extends Fake implements QueryDocumentSnapshot<Data> {
  _News([Data? fields, this.collection = 'announcements'])
    : fields = fields ?? {'title': 'إعلان سابق', 'expiresAt': Timestamp(1, 0)};
  final Data fields;
  final String collection;

  @override
  String get id => 'legacy';
  @override
  DocumentReference<Data> get reference => _Ref(collection);
  @override
  Data data() => fields;
}

class _Snapshot extends Fake implements QuerySnapshot<Data> {
  _Snapshot({bool cached = false, bool pending = false, this.row})
    : metadata = _Metadata(cached, pending);
  @override
  final SnapshotMetadata metadata;
  @override
  List<QueryDocumentSnapshot<Data>> get docs => [row ?? _News()];
  final _News? row;
}

class _SupportDatabase extends Fake implements FirebaseFirestore {
  _SupportDatabase(this.reference);
  final _SupportReference reference;

  @override
  DocumentReference<Data> doc(String path) {
    expect(path, 'app_settings/support');
    return reference;
  }
}

// ignore: subtype_of_sealed_class
class _SupportReference extends Fake implements DocumentReference<Data> {
  final listeners = <StreamController<DocumentSnapshot<Data>>>[];
  StreamController<DocumentSnapshot<Data>> get events => listeners.last;

  @override
  Stream<DocumentSnapshot<Data>> snapshots({
    bool includeMetadataChanges = false,
    ListenSource source = ListenSource.defaultSource,
  }) {
    expect(includeMetadataChanges, isTrue);
    listeners.add(StreamController<DocumentSnapshot<Data>>.broadcast());
    return events.stream;
  }
}

// ignore: subtype_of_sealed_class
class _ContactSnapshot extends Fake implements DocumentSnapshot<Data> {
  _ContactSnapshot(this.contact, {bool cached = false})
    : metadata = _Metadata(cached, false);
  final Data? contact;
  @override
  final SnapshotMetadata metadata;
  @override
  Data? data() => contact;
}

void main() {
  for (final hidden in [true, false]) {
    testWidgets('News edit form reflects stored visibility hidden=$hidden', (tester) async {
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: AnnouncementEditorDialog(
        document: _News(null, hidden ? 'hidden_announcements' : 'announcements'),
      ))));
      final control = find.widgetWithText(SwitchListTile, 'إظهار الإعلان للمستخدمين');
      if (upgradedFirebaseBackend) {
        expect(tester.widget<SwitchListTile>(control).value, !hidden);
      } else {
        expect(control, findsNothing);
      }
      expect(find.text('إرسال إشعار للمستخدمين'), findsNothing);
    });
  }
  test('Private foreground delivery uses one presenter and keeps legacy text scoped', () {
    RemoteMessage message(String type) => RemoteMessage(
      data: {'type': type},
      notification: const RemoteNotification(
        title: 'رفض طلب التسجيل',
        body: 'تم رفض طلب تسجيلك في رحلة أو نشاط.',
      ),
    );
    final decision = message('registration_update');
    expect(registrationForegroundText(decision, isIOS: false),
        'رفض طلب التسجيل — تم رفض طلب تسجيلك في رحلة أو نشاط.');
    expect(registrationForegroundText(decision, isIOS: true), isNull);
    expect(registrationForegroundText(message('new_public_item'), isIOS: false), isNull);
    for (final type in ['course_decision', 'activity_decision']) {
      expect(registrationForegroundText(message(type), isIOS: false), 'رفض طلب التسجيل');
    }
  });
  test('Past dates close registration without hiding courses or trips', () {
    final past = Timestamp(1, 0);
    for (final visible in [true, false]) {
      final doc = _News({
        'isVisible': visible, 'isOpen': true, 'kind': 'trip',
        'startAt': past, 'departureAt': past, 'hideAt': past,
      });
      final course = Course.fromDocument(doc);
      final trip = ActivityItem.fromDocument(doc);
      expect(course.isVisible, visible);
      expect(trip.isVisible, visible);
      expect(course.canRegister, isFalse);
      expect(trip.canRegister, isFalse);
    }
    final open = _News({'isVisible': true, 'isOpen': true, 'hideAt': past});
    expect(ActivityItem.fromDocument(open).canRegister, isTrue);
  });
  for (final admin in [false, true]) {
    testWidgets(
      'Published news survives unavailable private feed (admin=$admin)',
      (tester) async {
        final public = StreamController<QuerySnapshot<Data>>.broadcast();
        final hidden = StreamController<QuerySnapshot<Data>>.broadcast();
        addTearDown(public.close);
        addTearDown(hidden.close);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: AnnouncementsPage(
                isAdmin: admin,
                publishedStream: public.stream,
                hiddenStream: hidden.stream,
              ),
            ),
          ),
        );
        expect(hidden.hasListener, admin && upgradedFirebaseBackend);
        public.add(_Snapshot(cached: true));
        await tester.pumpAndSettle();
        expect(find.text('إعلان سابق'), findsNothing);
        public.add(_Snapshot(pending: true));
        await tester.pumpAndSettle();
        expect(find.text('إعلان سابق'), findsNothing);
        public.add(_Snapshot());
        if (hidden.hasListener) {
          hidden.addError(
            FirebaseException(
              plugin: 'cloud_firestore',
              code: 'permission-denied',
            ),
          );
        }
        await tester.pumpAndSettle();
        expect(find.text('إعلان سابق'), findsOneWidget);
        expect(find.text('تعذر تحميل الإعلانات، حاول لاحقًا'), findsNothing);
        expect(find.text('إخفاء'), findsNothing);
        if (admin) expect(find.text('إضافة إعلان جديد'), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final dark in [false, true]) {
    testWidgets('Roster decisions and manual entry in RTL (dark=$dark)', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 800);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final events = StreamController<QuerySnapshot<Data>>.broadcast();
      addTearDown(events.close);
      final decisions = <List<String>>[];
      final additions = <List<String>>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: dark ? ThemeData.dark() : ThemeData.light(),
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: RegistrationRoster(
              title: 'برنامج تجريبي',
              stream: events.stream,
              decide: (id, decision, expected) async {
                decisions.add([id, decision, expected]);
                return false;
              },
              addParticipant: (name, phone) async {
                additions.add([name, phone]);
              },
              errorMessage: (e) => e.toString(),
            ),
          ),
        ),
      );
      Future<void> row(
        String? status, {
        bool removed = false,
        bool manual = false,
      }) async {
        events.add(
          _Snapshot(
            row: _News({
              'fullName': 'خالد علي',
              'phone': '123455567',
              'status': status,
              'removed': removed,
              if (manual) 'source': 'admin',
            }),
          ),
        );
        await tester.pumpAndSettle();
      }

      final add = find.widgetWithText(FilledButton, 'إضافة يدوية');
      for (final (status, removed, manual, label) in [
        ('pending', false, false, 'بانتظار الموافقة'),
        ('accepted', false, true, 'تم قبول الطلب'),
        ('rejected', false, false, 'تم رفض الطلب'),
        ('withdrawn', false, false, 'منسحب'),
        ('pending', true, false, 'تم حذفه'),
        ('withdrawn', true, false, 'تم حذفه'),
        (null, false, false, 'حالة غير معروفة'),
        ('unknown', false, false, 'حالة غير معروفة'),
      ]) {
        await row(status, removed: removed, manual: manual);
        expect(find.text(label), findsOneWidget);
        expect(add, findsOneWidget);
        expect(find.text('خالد علي'), findsOneWidget);
        expect(find.text('رقم الهاتف: 123455567'), findsOneWidget);
        expect(find.byType(ChoiceChip), findsNothing);
        expect(find.byIcon(Icons.more_vert), findsNothing);
        final cardButtons = find.descendant(
          of: find.byType(Card),
          matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
        );
        expect(cardButtons, findsNWidgets(3));
        final accept = find.widgetWithText(OutlinedButton, 'قبول');
        final reject = find.widgetWithText(OutlinedButton, 'رفض');
        expect(tester.getCenter(accept).dy, tester.getCenter(reject).dy);
        expect(
          tester.getCenter(accept).dx,
          greaterThan(tester.getCenter(reject).dx),
        );
        for (final (button, decision) in [
          (accept, 'accepted'),
          (reject, 'rejected'),
        ]) {
          final before = decisions.length;
          await tester.tap(button);
          await tester.pumpAndSettle();
          final canChange = upgradedFirebaseBackend && !removed &&
              ['pending', 'accepted', 'rejected'].contains(status) && status != decision;
          final confirm = find.widgetWithText(FilledButton, 'تأكيد');
          expect(confirm, canChange ? findsOneWidget : findsNothing);
          if (canChange) {
            await tester.tap(confirm);
            await tester.pumpAndSettle();
            expect(decisions.last, ['legacy', decision, status]);
          }
          expect(decisions.length, before + (canChange ? 1 : 0));
          ScaffoldMessenger.of(tester.element(button)).clearSnackBars();
          await tester.pumpAndSettle();
        }
        if (manual) {
          expect(
            find.descendant(
              of: find.byType(Card),
              matching: find.text('إضافة يدوية'),
            ),
            findsOneWidget,
          );
        }
        expect(tester.takeException(), isNull);
      }
      if (upgradedFirebaseBackend) {
        await row('pending');
        final remove = find.byTooltip('حذف');
        final before = decisions.length;
        await tester.tap(remove);
        await tester.pumpAndSettle();
        await tester.tap(find.text('إلغاء'));
        await tester.pumpAndSettle();
        expect(decisions, hasLength(before));
        await tester.tap(remove);
        await tester.pumpAndSettle();
        expect(find.text('حذف التسجيل'), findsOneWidget);
        await tester.tap(find.text('تأكيد'));
        await tester.pumpAndSettle();
        expect(decisions.last, ['legacy','remove','pending']);
        await tester.tap(add);
        await tester.pumpAndSettle();
        await tester.tap(find.text('إضافة'));
        await tester.pump();
        expect(additions, isEmpty);
        await tester.enterText(
          find.byType(TextFormField).first,
          '  خالد علي  ',
        );
        await tester.enterText(find.byType(TextFormField).last, '٠٥٠١٢٣٤٥٦٧');
        await tester.tap(find.text('إضافة'));
        await tester.pumpAndSettle();
        expect(additions, [
          ['خالد علي', '0501234567'],
        ]);
      } else {
        expect(tester.widget<FilledButton>(add).enabled, isFalse);
      }
      tester.view.physicalSize = const Size(420, 800);
      await tester.pumpAndSettle();
      final accept = find.widgetWithText(OutlinedButton, 'قبول');
      final reject = find.widgetWithText(OutlinedButton, 'رفض');
      expect(tester.getTopLeft(accept).dx - tester.getTopRight(reject).dx, 150);
      expect(tester.takeException(), isNull);
      events.add(_Snapshot(cached: true));
      await tester.pumpAndSettle();
      expect(find.text('خالد علي'), findsNothing);
      expect(add, findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
    'Support shows only published fields and allows first edit after access is granted',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final reference = _SupportReference();
      final database = _SupportDatabase(reference);
      addTearDown(() => reference.events.close());
      Widget card(bool admin) => MaterialApp(
        home: Scaffold(
          body: SupportContactCard(
            firestore: database,
            isAdmin: admin,
          ),
        ),
      );
      await tester.pumpWidget(card(false));
      reference.events.add(_ContactSnapshot({'name': 'Retired contact'}, cached: true));
      await tester.pumpAndSettle();
      expect(find.textContaining('Retired contact'), findsNothing);
      await tester.pumpWidget(card(true));
      reference.events.addError(
        FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied'),
      );
      await reference.events.close();
      await tester.pumpAndSettle();
      expect(find.textContaining('اسم المسؤول:'), findsNothing);
      expect(find.textContaining('رقم الهاتف:'), findsNothing);
      expect(find.text('تعديل'), findsNothing);
      await tester.tap(find.text('إعادة المحاولة'));
      await tester.pump();
      expect(reference.listeners, hasLength(2));
      reference.events.add(_ContactSnapshot(null, cached: true));
      await tester.pumpAndSettle();
      expect(find.text('تعديل'), findsNothing);
      reference.events.add(_ContactSnapshot(null));
      await tester.pumpAndSettle();
      expect(find.text('تعديل'), findsOneWidget);
      reference.events.add(
        _ContactSnapshot({'name': 'الدعم المحدث', 'phone': '0501234567'}),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('الدعم المحدث'), findsOneWidget);
      await tester.pumpWidget(card(false));
      expect(find.textContaining('0501234567'), findsOneWidget);
      expect(find.text('تعديل'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(card(false));
      reference.events.add(_ContactSnapshot({'phone': '0501234567'}, cached: true));
      await tester.pumpAndSettle();
      expect(find.textContaining('0501234567'), findsOneWidget);
      for (final contact in [
        {'phone': '0501234567'},
        {'name': 'الدعم'},
        {'name': '', 'phone': ''},
        <String, String>{},
      ]) {
        reference.events.add(_ContactSnapshot(contact));
        await tester.pumpAndSettle();
        expect(find.textContaining('اسم المسؤول:'), (contact['name'] ?? '').isEmpty ? findsNothing : findsOneWidget);
        expect(find.textContaining('رقم الهاتف:'), (contact['phone'] ?? '').isEmpty ? findsNothing : findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    },
  );

  test('A fresh opt-out succeeds without contacting the old FCM topic', () async {
    SharedPreferences.setMockInitialValues({});
    final notifications = PublicNotificationsService.instance;
    expect(await notifications.setEnabled(false), isTrue);
    expect(await notifications.enabled(), isFalse);
  }, skip: !upgradedFirebaseBackend);

  test('Existing installation can publish and change subscription with legacy backend', () async {
    SharedPreferences.setMockInitialValues({
      'public_notification_installation_v1': 'a' * 64,
    });
    // No initialized Firebase app: touching the new callable would throw.
    await PublicInstallation.confirmPublisher();
    await PublicInstallation.sync('synthetic-token');
    await PublicInstallation.sync(null);
  }, skip: upgradedFirebaseBackend);

  test(
    'Endpoint-level NOT_FOUND is distinct from the backend registration error',
    () {
      for (final convert in [
        CoursesService.errorMessage,
        ActivitiesService.error,
      ]) {
        final endpoint = FirebaseFunctionsException(
          code: 'not-found',
          message: 'NOT FOUND',
        );
        final row = FirebaseFunctionsException(
          code: 'not-found',
          message: 'Registration not found.',
        );
        expect(convert(endpoint), contains('العملية'));
        expect(convert(row), contains('التسجيل'));
        expect(convert(endpoint), isNot(convert(row)));
      }
    },
  );
}
