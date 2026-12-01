import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:masjid_khalid_app/models/prayer_timetable.dart';
import 'package:masjid_khalid_app/services/prayer_times_store.dart';
import 'package:masjid_khalid_app/widgets/prayer_times_card.dart';

final fixture = File('prayer_times_from_photos_MM-DD.csv').readAsStringSync();

class _Remote {
  String csv = fixture;
  String version = 'v1';
  int downloads = 0, checks = 0;
  DateTime now = DateTime.utc(2026, 1, 1);
  bool offline = false;
  Completer<String>? metadataGate;
  void Function()? onDownload;

  PrayerTimesStore device() => PrayerTimesStore(
    now: () => now,
    readGeneration: () async {
      checks++;
      if (offline) throw const SocketException('offline');
      return metadataGate?.future ?? Future.value(version);
    },
    download: () async {
      downloads++;
      onDownload?.call();
      return Uint8List.fromList(utf8.encode(csv));
    },
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('all 366 mosque rows round-trip exactly, with a single hour added to all six columns', () {
    final table = PrayerTimetable.parse(fixture);
    final lines = const LineSplitter().convert(fixture).skip(1);
    expect(lines.length, 366);
    for (final line in lines) {
      final cells = line.split(',');
      final date = DateTime.parse('2024-${cells.first}');
      final winter = cells.skip(1).toList();
      final summer = winter
          .map(
            (s) =>
                ((int.parse(s.substring(0, 2)) + 1) % 24).toString().padLeft(
                  2,
                  '0',
                ) +
                s.substring(2),
          )
          .toList();
      expect(table.times(date, PrayerSeason.winter), winter);
      expect(table.times(date, PrayerSeason.summer), summer);
      expect(table.times(date, PrayerSeason.summer), summer);
      expect(table.times(date, PrayerSeason.winter), winter);
    }
    final midnight = PrayerTimetable.parse(
      fixture.replaceFirst('01-01,05:12', '01-01,23:50'),
    );
    expect(
      midnight.times(DateTime.utc(2026), PrayerSeason.summer).first,
      '00:50',
    );
  });

  test('invalid calendars, incomplete rows, invalid times and bad headers are rejected', () {
    final csv = fixture.replaceAll('\r\n', '\n').trimRight();
    for (final invalid in [
      '',
      csv.replaceFirst('Fajr', 'Other'),
      csv.replaceFirst('02-29', '02-28'),
      csv.replaceFirst('02-29', '02-30'),
      csv.replaceFirst('01-01', '13-01'),
      csv.replaceFirst('05:12', '24:00'),
      csv.replaceFirst('05:12', '05:60'),
      csv.replaceFirst('05:12,', ''),
      csv.replaceFirst('05:12', ''),
      csv.substring(0, csv.lastIndexOf('\n')),
      '$csv\n${csv.split('\n')[1]}',
    ]) {
      expect(() => PrayerTimetable.parse(invalid), throwsFormatException);
    }
    expect(
      PrayerTimetable.parse('\uFEFF${csv.replaceAll('\n', '\r\n')}\r\n')
          .times(DateTime.utc(2024, 2, 29), PrayerSeason.winter)
          .first,
      '04:46',
    );
  });

  test('Nazareth dates, midnight and both DST transitions are independent of the device zone', () {
    for (final (instant, civil, season) in [
      ('2026-03-26T23:59:59Z', '2026-03-27T01:59:59Z', PrayerSeason.winter),
      ('2026-03-27T00:00:00Z', '2026-03-27T03:00:00Z', PrayerSeason.summer),
      ('2026-10-24T22:59:59Z', '2026-10-25T01:59:59Z', PrayerSeason.summer),
      ('2026-10-24T23:00:00Z', '2026-10-25T01:00:00Z', PrayerSeason.winter),
      ('2025-03-28T00:00:00Z', '2025-03-28T03:00:00Z', PrayerSeason.summer),
      ('2024-02-28T22:00:00Z', '2024-02-29T00:00:00Z', PrayerSeason.winter),
      ('2025-02-28T22:00:00Z', '2025-03-01T00:00:00Z', PrayerSeason.winter),
      ('2026-12-31T22:00:00Z', '2027-01-01T00:00:00Z', PrayerSeason.winter),
      ('2026-06-20T21:00:00Z', '2026-06-21T00:00:00Z', PrayerSeason.summer),
    ]) {
      final clock = MosqueClock(DateTime.parse(instant));
      expect(clock.civil, DateTime.parse(civil));
      expect(clock.season, season);
    }
    for (final boundary in [
      '2026-03-26T23:59:59Z',
      '2026-10-24T22:59:59Z',
      '2026-12-31T21:59:59Z',
    ]) {
      expect(
        MosqueClock(DateTime.parse(boundary)).untilNextChange,
        const Duration(seconds: 1),
      );
    }
  });

  test('one download across concurrent reads and launches; daily checks fetch changed generations only', () async {
    final remote = _Remote();
    final first = remote.device();
    await Future.wait([first.refresh(), first.refresh()]);
    expect((remote.checks, remote.downloads), (2, 1));
    final restarted = remote.device();
    await restarted.refresh();
    expect((remote.checks, remote.downloads), (2, 1));
    remote.now = remote.now.add(const Duration(days: 1));
    await restarted.refresh();
    expect((remote.checks, remote.downloads), (3, 1));
    remote.version = 'v2';
    remote.csv = fixture.replaceFirst('01-01,05:12', '01-01,05:13');
    remote.now = remote.now.add(const Duration(days: 1));
    await restarted.refresh();
    expect(remote.downloads, 2);
    remote.offline = true;
    final next = remote.device();
    await next.refresh();
    expect(
      next.timetable!.times(DateTime.utc(2026), PrayerSeason.winter).first,
      '05:13',
    );
    expect(remote.downloads, 2);
  });

  test('cached timetable is available before a pending check and survives offline, malformed and racing updates', () async {
    final remote = _Remote();
    await remote.device().refresh();
    final prefs = await SharedPreferences.getInstance();
    final original = prefs.getString(PrayerTimesStore.cacheKey);
    remote.now = remote.now.add(const Duration(days: 2));
    remote.metadataGate = Completer<String>();
    final fresh = remote.device();
    final check = fresh.refresh();
    await Future<void>.delayed(Duration.zero);
    expect(fresh.timetable, isNotNull);
    expect(fresh.loading, isFalse);
    remote.metadataGate!.completeError(const SocketException('offline'));
    await check;
    remote.metadataGate = null;
    remote.csv = 'damaged';
    remote.version = 'v2';
    await fresh.refresh(retry: true);
    expect(prefs.getString(PrayerTimesStore.cacheKey), original);
    remote.csv = fixture;
    remote.onDownload = () => remote.version = 'v3';
    await fresh.refresh(retry: true);
    expect(prefs.getString(PrayerTimesStore.cacheKey), original);
    expect(fresh.timetable!.times(remote.now, PrayerSeason.winter).length, 6);
    remote.offline = true;
    await fresh.refresh(retry: true);
    expect(prefs.getString(PrayerTimesStore.cacheKey), original);
    SharedPreferences.setMockInitialValues({
      PrayerTimesStore.cacheKey: '{broken',
    });
    final empty = remote.device();
    await empty.refresh();
    expect(empty.timetable, isNull);
    expect(empty.loading, isFalse);
  });

  test('manual choice persists across New Year and expires at the actual next transition', () async {
    final remote = _Remote()..now = DateTime.utc(2026, 12, 31, 21);
    final store = remote.device();
    await store.refresh();
    await store.selectSeason(MosqueClock(remote.now), PrayerSeason.summer);
    remote.now = DateTime.utc(2027, 1, 1);
    final restarted = remote.device();
    await restarted.refresh();
    expect(restarted.seasonFor(MosqueClock(remote.now)), PrayerSeason.summer);
    // After both transitions, an old winter override must not return.
    expect(
      restarted.seasonFor(MosqueClock(DateTime.utc(2027, 11))),
      PrayerSeason.winter,
    );
    final summer = MosqueClock(DateTime.utc(2027, 6));
    await restarted.selectSeason(summer, PrayerSeason.winter);
    expect(
      restarted.seasonFor(MosqueClock(DateTime.utc(2028, 6))),
      PrayerSeason.summer,
    );
  });

  Widget app(PrayerTimesStore store) => MaterialApp(
    locale: const Locale('ar'),
    supportedLocales: const [Locale('ar')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    home: Scaffold(
      body: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(2)),
          child: SingleChildScrollView(child: PrayerTimesCard(store: store)),
        ),
      ),
    ),
  );

  testWidgets(
    'narrow RTL card shows six aligned times, instant toggles, and the next date offline',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 1200);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final remote = _Remote()..now = DateTime.utc(2026, 1, 1, 21, 59, 59);
      final store = remote.device();
      await store.refresh();
      remote.offline = true;
      await tester.pumpWidget(app(store));
      await tester.pumpAndSettle();
      final title = find.text('مواقيت الصلاة');
      expect(Directionality.of(tester.element(title)), TextDirection.rtl);
      for (final name in [
        'الفجر',
        'الشروق',
        'الظهر',
        'العصر',
        'المغرب',
        'العشاء',
      ]) {
        expect(find.text(name), findsOneWidget);
      }
      expect(
        tester.getCenter(find.text('الفجر')).dx,
        greaterThan(tester.getCenter(find.text('05:12')).dx),
      );
      final align = tester.getTopRight(find.text('05:12')).dx;
      expect(tester.getTopRight(find.text('11:42')).dx, closeTo(align, 1));
      await tester.tap(find.text('☀️ الصيف'));
      await tester.pumpAndSettle();
      expect(find.text('07:36'), findsOneWidget);
      expect(find.text('06:36'), findsNothing);
      await tester.tap(find.text('🌧️ الشتاء'));
      await tester.pumpAndSettle();
      expect(find.text('11:42'), findsOneWidget);
      remote.now = remote.now.add(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('11:43'), findsOneWidget);
      expect(find.text('11:42'), findsNothing);
      expect((remote.checks, remote.downloads), (2, 1));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'active card switches at the DST instant and catches up on resume',
    (tester) async {
      final remote = _Remote()..now = DateTime.utc(2026, 3, 26, 23, 59, 59);
      final store = remote.device();
      await store.refresh();
      final table = store.timetable!;
      final date = DateTime.utc(2026, 3, 27);
      await tester.pumpWidget(app(store));
      await tester.pumpAndSettle();
      expect(
        find.text(table.times(date, PrayerSeason.winter).first),
        findsOneWidget,
      );
      remote.now = remote.now.add(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(
        find.text(table.times(date, PrayerSeason.summer).first),
        findsOneWidget,
      );
      expect((remote.checks, remote.downloads), (2, 1));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      remote.offline = true;
      remote.now = DateTime.utc(2026, 12, 31, 22);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('05:12'), findsOneWidget);
      expect(remote.downloads, 1);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'first offline launch shows an Arabic retry action and no fabricated times',
    (tester) async {
      final remote = _Remote()..offline = true;
      final store = remote.device();
      await store.refresh();
      await tester.pumpWidget(app(store));
      await tester.pumpAndSettle();
      expect(find.text('إعادة المحاولة'), findsOneWidget);
      expect(find.textContaining(RegExp(r'\d\d:\d\d')), findsNothing);
      remote.offline = false;
      await tester.tap(find.text('إعادة المحاولة'));
      await tester.pumpAndSettle();
      expect(find.text('05:12'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
