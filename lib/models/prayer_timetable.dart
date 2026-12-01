enum PrayerSeason { winter, summer }

/// The recurring Asia/Jerusalem rules in IANA tzdb (in force since 2013).
/// UTC instants keep the mosque's date independent of the device's timezone.
class MosqueClock {
  MosqueClock(DateTime instant) : utc = instant.toUtc();
  final DateTime utc;

  static DateTime _start(int year) {
    final march23 = DateTime.utc(year, 3, 23);
    return march23.add(Duration(days: (DateTime.friday - march23.weekday) % 7));
  }

  static DateTime _end(int year) {
    final october31 = DateTime.utc(year, 10, 31);
    final sunday = october31.subtract(Duration(days: october31.weekday % 7));
    // 02:00 summer time is 23:00 UTC the preceding evening.
    return sunday.subtract(const Duration(hours: 1));
  }

  bool get summer =>
      !utc.isBefore(_start(utc.year)) && utc.isBefore(_end(utc.year));
  Duration get _offset => Duration(hours: summer ? 3 : 2);
  DateTime get civil => utc.add(_offset);
  PrayerSeason get season => summer ? PrayerSeason.summer : PrayerSeason.winter;

  // Distinguishes successive winters, including across a long offline absence.
  int get seasonStart =>
      (summer
              ? _start(utc.year)
              : (utc.isBefore(_start(utc.year))
                    ? _end(utc.year - 1)
                    : _end(utc.year)))
          .millisecondsSinceEpoch;

  Duration get untilNextChange {
    final day = civil;
    final midnight = DateTime.utc(
      day.year,
      day.month,
      day.day + 1,
    ).subtract(_offset);
    final transition = summer
        ? _end(utc.year)
        : (utc.isBefore(_start(utc.year))
              ? _start(utc.year)
              : _start(utc.year + 1));
    return (midnight.isBefore(transition) ? midnight : transition).difference(
      utc,
    );
  }
}

class PrayerTimetable {
  PrayerTimetable._(this._rows);
  final Map<String, List<int>> _rows;
  static const header = 'Date_MM_DD,Fajr,Sunrise,Dhuhr,Asr,Maghrib,Isha';
  static final _date = RegExp(r'^\d{2}-\d{2}$');
  static final _time = RegExp(r'^(?:[01]\d|2[0-3]):[0-5]\d$');
  static String _two(int value) => value.toString().padLeft(2, '0');
  static String _key(DateTime date) => '${_two(date.month)}-${_two(date.day)}';

  factory PrayerTimetable.parse(String csv) {
    final lines = csv
        .replaceFirst(RegExp(r'^\uFEFF'), '')
        .replaceAll('\r\n', '\n')
        .split('\n');
    if (lines.last.isEmpty) lines.removeLast();
    if (lines.length != 367 || lines.first != header) {
      throw const FormatException(
        'Expected the timetable header and 366 days.',
      );
    }
    final rows = <String, List<int>>{};
    for (final line in lines.skip(1)) {
      final cells = line.split(',');
      final key = cells.first;
      if (cells.length != 7 || !_date.hasMatch(key) || rows.containsKey(key)) {
        throw const FormatException('Invalid or duplicate timetable row.');
      }
      final day = DateTime.utc(
        2000,
        int.parse(key.substring(0, 2)),
        int.parse(key.substring(3)),
      );
      if (_key(day) != key || !cells.skip(1).every(_time.hasMatch)) {
        throw const FormatException('Invalid timetable date or time.');
      }
      rows[key] = [
        for (final time in cells.skip(1))
          int.parse(time.substring(0, 2)) * 60 + int.parse(time.substring(3)),
      ];
    }
    return PrayerTimetable._(rows);
  }

  List<String> times(DateTime civilDate, PrayerSeason season) =>
      _rows[_key(civilDate)]!
          .map((winter) {
            final minutes =
                (winter + (season == PrayerSeason.summer ? 60 : 0)) % 1440;
            return '${_two(minutes ~/ 60)}:${_two(minutes % 60)}';
          })
          .toList(growable: false);

  /// Sunrise ends Fajr. The next obligatory prayer after Fajr is Dhuhr.
  ({int? currentIndex, int nextIndex, Duration remaining}) prayerStatus(
    MosqueClock clock,
    PrayerSeason season,
  ) {
    final civil = clock.civil;
    final today = DateTime.utc(civil.year, civil.month, civil.day);
    DateTime instant(DateTime day, int winterMinutes) {
      // CSV minutes are on Israel standard time (UTC+2) throughout the year.
      final scheduled = day.add(Duration(minutes: winterMinutes - 120));
      if (season == clock.season ||
          MosqueClock(scheduled).seasonStart != clock.seasonStart) {
        return scheduled;
      }
      // A manual selection shifts the displayed times until the DST change.
      return scheduled.add(
        Duration(hours: season == PrayerSeason.summer ? 1 : -1),
      );
    }

    int? current = 5; // Isha continues across civil midnight.
    final row = _rows[_key(today)]!;
    for (var i = 0; i < row.length; i++) {
      final at = instant(today, row[i]);
      if (!at.isAfter(clock.utc)) {
        current = i == 1 ? null : i;
      } else if (i != 1) {
        return (
          currentIndex: current,
          nextIndex: i,
          remaining: at.difference(clock.utc),
        );
      }
    }
    final tomorrow = today.add(const Duration(days: 1));
    final fajr = instant(tomorrow, _rows[_key(tomorrow)]!.first);
    return (
      currentIndex: current,
      nextIndex: 0,
      remaining: fajr.difference(clock.utc),
    );
  }
}
