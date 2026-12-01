import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Tristate;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:masjid_khalid_app/models/prayer_timetable.dart';
import 'package:masjid_khalid_app/models/umm_al_qura.dart';
import 'package:masjid_khalid_app/services/prayer_times_store.dart';
import 'package:masjid_khalid_app/widgets/app_theme.dart';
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

  test('Umm al-Qura handles published endpoints, leap day, month and year boundaries', () {
    for (final (gregorian, hijri) in [
      ('1924-07-31', null),
      ('1924-08-01', '1 محرم 1343 هـ'),
      ('2024-02-29', '19 شعبان 1445 هـ'),
      ('2026-02-17', '29 شعبان 1447 هـ'),
      ('2026-02-18', '1 رمضان 1447 هـ'),
      ('2026-03-19', '30 رمضان 1447 هـ'),
      ('2026-03-20', '1 شوال 1447 هـ'),
      ('2026-06-15', '29 ذو الحجة 1447 هـ'),
      ('2026-06-16', '1 محرم 1448 هـ'),
      ('2077-11-16', '30 ذو الحجة 1500 هـ'),
      ('2077-11-17', null),
    ]) {
      expect(
        formatUmmAlQuraDate(DateTime.parse('${gregorian}T23:59:59Z')),
        hijri,
        reason: gregorian,
      );
    }
  });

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

  test(
    'current and next prayers use exact boundaries and the next calendar row',
    () {
      final table = PrayerTimetable.parse(fixture);
      for (final (now, current, next, target) in [
        ('2026-01-01T03:11:59Z', 5, 0, '2026-01-01T03:12Z'),
        ('2026-01-01T03:12Z', 0, 2, '2026-01-01T09:42Z'),
        ('2026-01-01T04:35:59Z', 0, 2, '2026-01-01T09:42Z'),
        ('2026-01-01T04:36Z', null, 2, '2026-01-01T09:42Z'),
        ('2026-01-01T09:42Z', 2, 3, '2026-01-01T12:27Z'),
        ('2026-01-01T12:27Z', 3, 4, '2026-01-01T14:52Z'),
        ('2026-01-01T14:52Z', 4, 5, '2026-01-01T16:13Z'),
        ('2026-01-01T16:13Z', 5, 0, '2026-01-02T03:12Z'),
        ('2026-12-31T21:59Z', 5, 0, '2027-01-01T03:12Z'),
        ('2024-02-28T21:59Z', 5, 0, '2024-02-29T02:46Z'),
        ('2025-02-28T21:59Z', 5, 0, '2025-03-01T02:44Z'),
      ]) {
        final clock = MosqueClock(DateTime.parse(now));
        final status = table.prayerStatus(clock, clock.season);
        expect(
          (status.currentIndex, status.nextIndex),
          (current, next),
          reason: now,
        );
        expect(
          clock.utc.add(status.remaining),
          DateTime.parse(target),
          reason: now,
        );
      }
    },
  );

  test('countdown follows manual times and expires overrides at either DST transition', () {
    final table = PrayerTimetable.parse(fixture);
    for (final (now, selected, next, target) in [
      ('2026-01-01T03:12Z', PrayerSeason.summer, 0, '2026-01-01T04:12Z'),
      ('2026-03-27T04:00Z', PrayerSeason.winter, 2, '2026-03-27T08:44Z'),
      ('2026-03-26T23:59:59Z', PrayerSeason.winter, 0, '2026-03-27T02:10Z'),
      ('2026-03-26T23:59:59Z', PrayerSeason.summer, 0, '2026-03-27T02:10Z'),
      ('2026-03-27T00:00Z', PrayerSeason.summer, 0, '2026-03-27T02:10Z'),
      ('2026-10-24T22:59:59Z', PrayerSeason.winter, 0, '2026-10-25T02:28Z'),
      ('2026-10-24T22:59:59Z', PrayerSeason.summer, 0, '2026-10-25T02:28Z'),
      ('2026-10-24T23:00Z', PrayerSeason.winter, 0, '2026-10-25T02:28Z'),
    ]) {
      final clock = MosqueClock(DateTime.parse(now));
      final status = table.prayerStatus(clock, selected);
      expect(status.nextIndex, next, reason: now);
      expect(
        clock.utc.add(status.remaining),
        DateTime.parse(target),
        reason: now,
      );
    }
  });

  Widget app(
    PrayerTimesStore store, {
    ThemeMode mode = ThemeMode.light,
    double scale = 2,
    bool reduceMotion = false,
  }) => MaterialApp(
    theme: AppTheme.lightTheme,
    darkTheme: AppTheme.darkTheme,
    themeMode: mode,
    locale: const Locale('ar'),
    supportedLocales: const [Locale('ar')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    home: Scaffold(
      body: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(scale),
            disableAnimations: reduceMotion,
          ),
          child: SingleChildScrollView(child: PrayerTimesCard(store: store)),
        ),
      ),
    ),
  );

  testWidgets(
    'prayer header centers one weekday and two date-only lines above the selector',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 1000);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final remote = _Remote()..now = DateTime.utc(2026, 12, 1, 11);
      final store = remote.device();
      await store.refresh();
      for (final mode in [ThemeMode.light, ThemeMode.dark]) {
        for (final scale in [1.0, 2.0]) {
          await tester.pumpWidget(app(store, mode: mode, scale: scale));
          await tester.pumpAndSettle();
          final title = find.text('مواقيت الصلاة');
          final center = tester.getCenter(title).dx;
          var previousBottom = tester.getBottomLeft(title).dy;
          expect(find.textContaining('الثلاثاء'), findsOneWidget);
          expect(
            tester.widget<Text>(find.text('21 جمادى الآخرة 1448 هـ')).style,
            tester.widget<Text>(find.text('1 ديسمبر 2026')).style,
          );
          for (final line in [
            'الثلاثاء',
            '1 ديسمبر 2026',
            '21 جمادى الآخرة 1448 هـ',
          ]) {
            final text = find.text(line);
            expect(text, findsOneWidget);
            expect(tester.widget<Text>(text).textAlign, TextAlign.center);
            expect(Directionality.of(tester.element(text)), TextDirection.rtl);
            expect(tester.getCenter(text).dx, closeTo(center, .1));
            expect(
              tester.getTopLeft(text).dy,
              greaterThanOrEqualTo(previousBottom),
            );
            previousBottom = tester.getBottomLeft(text).dy;
          }
          expect(
            tester.getTopLeft(find.text('توقيت\nالصيفي')).dy,
            greaterThan(previousBottom),
          );
          expect(tester.takeException(), isNull);
        }
      }
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'offline Arabic date sits below the Gregorian date in both themes and advances at Nazareth midnight',
    (tester) async {
      for (final mode in [ThemeMode.light, ThemeMode.dark]) {
        final remote = _Remote()
          ..offline = true
          ..now = DateTime.utc(2026, 6, 15, 20, 59, 59);
        final store = remote.device();
        await store.refresh();
        await tester.pumpWidget(app(store, mode: mode));
        await tester.pumpAndSettle();
        final gregorian = find.textContaining('2026');
        final hijri = find.text('29 ذو الحجة 1447 هـ');
        expect(find.text('الإثنين'), findsOneWidget);
        expect(hijri, findsOneWidget);
        expect(
          tester.getTopLeft(hijri).dy,
          closeTo(tester.getBottomLeft(gregorian).dy + 2, .1),
        );
        expect(tester.getCenter(hijri).dx, tester.getCenter(gregorian).dx);
        expect(Directionality.of(tester.element(hijri)), TextDirection.rtl);
        expect(find.text('إعادة المحاولة'), findsOneWidget);
        remote.now = remote.now.add(const Duration(seconds: 1));
        await tester.pump(const Duration(seconds: 1));
        expect(find.text('1 محرم 1448 هـ'), findsOneWidget);
        expect(find.text('الثلاثاء'), findsOneWidget);
        expect(find.text('الإثنين'), findsNothing);
        expect(hijri, findsNothing);
        expect(find.textContaining(RegExp(r'[٠-٩۰-۹]')), findsNothing);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        remote.now = DateTime.utc(2077, 11, 16, 22); // Nov 17 in Nazareth.
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('هـ'), findsNothing);
        expect(find.textContaining('2077'), findsOneWidget);
        expect(remote.downloads, 0);
        await tester.pumpWidget(const SizedBox());
      }
    },
  );

  testWidgets(
    'both themes frame the emblem in an arch and use Western digits throughout the Arabic card',
    (tester) async {
      final remote = _Remote()..now = DateTime.utc(2026, 1, 1, 8, 12);
      final store = remote.device();
      await store.refresh();
      for (final mode in [ThemeMode.light, ThemeMode.dark]) {
        await tester.pumpWidget(app(store, mode: mode, scale: 1));
        await tester.pumpAndSettle();
        final rug = find.byWidgetPredicate(
          (w) => w is Container && w.decoration is ShapeDecoration,
        );
        final decoration =
            tester.widget<Container>(rug).decoration! as ShapeDecoration;
        final rect = tester.getRect(rug);
        final path = decoration.shape.getOuterPath(rect);
        expect(path.contains(rect.topLeft + const Offset(8, 8)), isFalse);
        expect(path.contains(rect.topRight + const Offset(-8, 8)), isFalse);
        expect(path.contains(rect.topCenter + const Offset(0, 4)), isTrue);
        expect(path.contains(rect.centerLeft + const Offset(2, 0)), isTrue);
        final emblem = tester.getRect(find.byType(Image));
        expect(emblem.center.dx, closeTo(rect.center.dx, .1));
        expect(
          path.contains(emblem.topLeft) && path.contains(emblem.topRight),
          isTrue,
        );
        expect(find.textContaining('2026'), findsOneWidget);
        expect(find.text('ساعة واحدة و30 دقيقة'), findsOneWidget);
        expect(find.text('11:42'), findsOneWidget);
        expect(find.textContaining(RegExp(r'[٠-٩۰-۹]')), findsNothing);
      }
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'season controls follow the app theme with readable contrast and a selected indicator',
    (tester) async {
      final store = _Remote().device();
      await store.refresh();
      for (final mode in [ThemeMode.light, ThemeMode.dark]) {
        await tester.pumpWidget(app(store, mode: mode, scale: 1));
        await tester.pumpAndSettle();
        for (final (label, spoken) in [
          ('توقيت\nالصيفي', 'توقيت الصيفي'),
          ('توقيت\nالشتوي', 'توقيت الشتوي'),
        ]) {
          await tester.tap(find.text(label));
          await tester.pumpAndSettle();
          final button = find.widgetWithText(TextButton, label);
          final text = find.text(label);
          expect(tester.widget<Text>(text).textAlign, TextAlign.center);
          expect(
            tester.getCenter(text).dx,
            closeTo(tester.getCenter(button).dx, .1),
          );
          expect(find.text(label.endsWith('الصيفي') ? '☀️' : '🌧️'), findsOneWidget);
          expect(tester.getSize(button).height, greaterThanOrEqualTo(48));
          expect(
            find.descendant(of: button, matching: find.text('✓')),
            findsOneWidget,
          );
          expect(find.text('✓'), findsOneWidget);
          expect(tester.getSemantics(button).label, spoken);
          expect(
            tester.getSemantics(button).flagsCollection.isSelected,
            Tristate.isTrue,
          );
          final other = find.widgetWithText(
            TextButton,
            spoken == 'توقيت الصيفي' ? 'توقيت\nالشتوي' : 'توقيت\nالصيفي',
          );
          expect(
            tester.getSemantics(other).flagsCollection.isSelected,
            Tristate.isFalse,
          );
          final theme = Theme.of(tester.element(button));
          expect(
            theme.brightness,
            mode == ThemeMode.dark ? Brightness.dark : Brightness.light,
          );
          for (final candidate in tester.widgetList<TextButton>(
            find.byType(TextButton),
          )) {
            final style = candidate.style!;
            final slide = find.byType(AnimatedAlign);
            final background = candidate == tester.widget(button)
                ? find.descendant(
                    of: slide,
                    matching: find.byType(DecoratedBox),
                  )
                : find
                      .ancestor(of: slide, matching: find.byType(DecoratedBox))
                      .first;
            final fill =
                tester.widget<DecoratedBox>(background).decoration
                    as BoxDecoration;
            final bg = fill.color!.computeLuminance();
            final fg = style.foregroundColor!.resolve({})!.computeLuminance();
            expect(
              fg > bg ? (fg + .05) / (bg + .05) : (bg + .05) / (fg + .05),
              greaterThanOrEqualTo(4.5),
            );
          }
        }
      }
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'compact RTL selector keeps padded hit targets and honors reduced motion',
    (tester) async {
      final store = _Remote().device();
      await store.refresh();
      final summer = find.widgetWithText(TextButton, 'توقيت\nالصيفي');
      final winter = find.widgetWithText(TextButton, 'توقيت\nالشتوي');
      final thumb = find.descendant(
        of: find.byType(AnimatedAlign),
        matching: find.byType(DecoratedBox),
      );
      for (final reduce in [false, true]) {
        await tester.pumpWidget(app(store, scale: 1, reduceMotion: reduce));
        await tester.tap(winter);
        await tester.pumpAndSettle();
        final start = tester.getCenter(thumb).dx;
        final hit = tester.getRect(summer);
        expect(hit.width, greaterThanOrEqualTo(48));
        expect(hit.height, greaterThanOrEqualTo(48));
        expect(tester.getSize(thumb).height, lessThan(hit.height - 10));
        expect(hit.center.dx, greaterThan(tester.getCenter(winter).dx));
        // The top edge is outside the painted track but inside the tap target.
        await tester.tapAt(hit.topCenter + const Offset(0, 1));
        await tester.pump();
        expect(
          tester.getSemantics(summer).flagsCollection.isSelected,
          Tristate.isTrue,
        );
        if (reduce) {
          expect(tester.getCenter(thumb).dx, closeTo(hit.center.dx, 2));
        } else {
          await tester.pump(const Duration(milliseconds: 65));
          expect(tester.getCenter(thumb).dx, greaterThan(start));
          expect(tester.getCenter(thumb).dx, lessThan(hit.center.dx - 2));
        }
        await tester.pumpAndSettle();
        expect(tester.getCenter(thumb).dx, closeTo(hit.center.dx, 2));
      }
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'offline countdown and next row change at the exact prayer minute',
    (tester) async {
      final remote = _Remote()..now = DateTime.utc(2026, 1, 1, 3, 10, 59);
      final store = remote.device();
      await store.refresh();
      remote.offline = true;
      await tester.pumpWidget(app(store));
      await tester.pumpAndSettle();
      expect(find.text('باقٍ على صلاة الفجر'), findsOneWidget);
      expect(find.text('دقيقتان'), findsOneWidget);
      expect(
        find.bySemanticsLabel('الفجر، 05:12، الصلاة القادمة'),
        findsOneWidget,
      );
      remote.now = remote.now.add(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('دقيقة واحدة'), findsOneWidget);
      remote.now = remote.now.add(const Duration(minutes: 1));
      await tester.pump(const Duration(minutes: 1));
      expect(find.text('باقٍ على صلاة الظهر'), findsOneWidget);
      expect(
        find.bySemanticsLabel('الظهر، 11:42، الصلاة القادمة'),
        findsOneWidget,
      );
      await tester.tap(find.text('توقيت\nالصيفي'));
      await tester.pumpAndSettle();
      expect(find.text('باقٍ على صلاة الفجر'), findsOneWidget);
      expect(find.text('ساعة واحدة'), findsOneWidget);
      expect((remote.checks, remote.downloads), (2, 1));
      await tester.ensureVisible(find.text('توقيت\nالشتوي'));
      await tester.tap(find.text('توقيت\nالشتوي'));
      await tester.pumpAndSettle();
      for (final (instant, nextPrayer) in [
        ('2026-01-01T04:36Z', 'الظهر'), // Sunrise.
        ('2026-01-01T16:12Z', 'العشاء'),
        ('2026-01-01T16:13Z', 'الفجر'), // Tomorrow's Fajr.
        ('2026-01-01T22:00Z', 'الفجر'), // Local midnight.
      ]) {
        remote.now = DateTime.parse(instant);
        await tester.pump(const Duration(minutes: 1));
        expect(find.text('باقٍ على صلاة $nextPrayer'), findsOneWidget);
        expect(find.bySemanticsLabel(RegExp('الصلاة القادمة')), findsOneWidget);
        const prayers = ['الفجر', 'الشروق', 'الظهر', 'العصر', 'المغرب', 'العشاء'];
        for (final prayer in prayers) {
          final row = tester.widget<Container>(
            find.ancestor(of: find.text(prayer), matching: find.byType(Container)).first,
          );
          expect(
            (row.decoration! as BoxDecoration).color != null,
            prayer == nextPrayer,
          );
        }
      }
      await tester.pumpWidget(const SizedBox());
    },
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
      expect(find.text('12 رجب 1447 هـ'), findsOneWidget);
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
      await tester.tap(find.text('توقيت\nالصيفي'));
      await tester.pumpAndSettle();
      expect(find.text('07:36'), findsOneWidget);
      expect(find.text('06:36'), findsNothing);
      await tester.tap(find.text('توقيت\nالشتوي'));
      await tester.pumpAndSettle();
      expect(find.text('11:42'), findsOneWidget);
      remote.now = remote.now.add(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('11:43'), findsOneWidget);
      expect(find.text('13 رجب 1447 هـ'), findsOneWidget);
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
      expect(find.text('23 رجب 1448 هـ'), findsOneWidget);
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
      await tester.ensureVisible(find.text('إعادة المحاولة'));
      await tester.tap(find.text('إعادة المحاولة'));
      await tester.pumpAndSettle();
      expect(find.text('05:12'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
