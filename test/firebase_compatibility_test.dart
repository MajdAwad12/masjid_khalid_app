import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:masjid_khalid_app/models/activity_item.dart';
import 'package:masjid_khalid_app/models/course.dart';
import 'package:masjid_khalid_app/screens/announcements_page.dart';
import 'package:masjid_khalid_app/services/activities_service.dart';
import 'package:masjid_khalid_app/services/backend_release.dart';
import 'package:masjid_khalid_app/services/courses_service.dart';
import 'package:masjid_khalid_app/services/public_installation.dart';
import 'package:masjid_khalid_app/services/public_notifications_service.dart';
import 'package:masjid_khalid_app/widgets/registration_privacy_actions.dart';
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
  @override
  String get id => 'announcements';
}

// ignore: subtype_of_sealed_class
class _Ref extends Fake implements DocumentReference<Data> {
  @override
  CollectionReference<Data> get parent => _Collection();
}

// ignore: subtype_of_sealed_class
class _News extends Fake implements QueryDocumentSnapshot<Data> {
  _News([Data? fields])
    : fields = fields ?? {'title': 'إعلان سابق', 'expiresAt': Timestamp(1, 0)};
  final Data fields;

  @override
  String get id => 'legacy';
  @override
  DocumentReference<Data> get reference => _Ref();
  @override
  Data data() => fields;
}

class _Snapshot extends Fake implements QuerySnapshot<Data> {
  _Snapshot({bool cached = false, bool pending = false})
    : metadata = _Metadata(cached, pending);
  @override
  final SnapshotMetadata metadata;
  @override
  List<QueryDocumentSnapshot<Data>> get docs => [_News()];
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

  testWidgets('Roster menu retains resend and exposes only supported actions', (
    tester,
  ) async {
    var resent = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RegistrationPrivacyActions(
            course: true,
            parentId: 'program',
            registrationId: 'row',
            needsVerification: true,
            withdrawn: false,
            name: 'مشارك',
            onResend: () => resent = true,
          ),
        ),
      ),
    );
    await tester.tap(find.byTooltip('الخصوصية وخيارات التسجيل'));
    await tester.pumpAndSettle();
    for (final label in [
      'التحقق من المشارك والجهاز',
      'تسجيل الانسحاب',
      'محو بيانات التسجيل',
    ]) {
      expect(
        find.text(label),
        upgradedFirebaseBackend ? findsOneWidget : findsNothing,
      );
    }
    await tester.tap(find.text('إعادة إرسال الإشعار'));
    await tester.pumpAndSettle();
    expect(resent, isTrue);
  });

  testWidgets(
    'Support falls back with old rules and allows first edit after access is granted',
    (tester) async {
      final reference = _SupportReference();
      final database = _SupportDatabase(reference);
      addTearDown(() => reference.events.close());
      Widget card(bool admin) => MaterialApp(
        home: Scaffold(
          body: SupportContactCard(
            firestore: database,
            isAdmin: admin,
            fallbackName: 'مسؤول الدعم',
            fallbackPhone: '000000000',
          ),
        ),
      );
      await tester.pumpWidget(card(true));
      reference.events.addError(
        FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied'),
      );
      await reference.events.close();
      await tester.pumpAndSettle();
      expect(find.textContaining('مسؤول الدعم'), findsOneWidget);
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
