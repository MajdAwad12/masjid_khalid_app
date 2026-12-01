import 'dart:async';
import 'dart:convert';

import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/prayer_timetable.dart';

class PrayerTimesStore extends ChangeNotifier {
  PrayerTimesStore({
    this.now = DateTime.now,
    this.readGeneration = _generation,
    this.download = _download,
  });

  static final shared = PrayerTimesStore();
  static const objectPath = 'prayer-times/timetable.csv';
  static const cacheKey = 'prayer_times.table.v1';
  static const _seasonKey = 'prayer_times.season.v1';
  static const checkInterval = Duration(hours: 24);
  static const retryInterval = Duration(minutes: 15);
  static const _limit = 64 * 1024;

  final DateTime Function() now;
  final Future<String> Function() readGeneration;
  final Future<Uint8List> Function() download;
  PrayerTimetable? timetable;
  bool loading = true;
  bool _localLoaded = false;
  String? _csv, _version, _choice;
  DateTime? _checked, _attempt;
  Future<void>? _refreshing;
  Future<void> _choiceWrite = Future.value();

  static Future<String> _generation() async {
    final metadata = await FirebaseStorage.instance
        .ref(objectPath)
        .getMetadata()
        .timeout(const Duration(seconds: 15));
    final generation = metadata.generation;
    if (generation == null || generation.isEmpty) {
      throw const FormatException('Missing timetable generation.');
    }
    return generation;
  }

  static Future<Uint8List> _download() async {
    final bytes = await FirebaseStorage.instance
        .ref(objectPath)
        .getData(_limit)
        .timeout(const Duration(seconds: 30));
    if (bytes == null) throw const FormatException('Empty timetable.');
    return bytes;
  }

  PrayerSeason seasonFor(MosqueClock clock) {
    for (final season in PrayerSeason.values) {
      if (_choice == '${clock.seasonStart}/${season.name}') return season;
    }
    return clock.season;
  }

  Future<void> selectSeason(MosqueClock clock, PrayerSeason season) {
    final choice = '${clock.seasonStart}/${season.name}';
    _choice = choice;
    notifyListeners();
    return _choiceWrite = _choiceWrite.then((_) async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_seasonKey, choice);
      } on Exception {
        // The selection remains usable in this session.
      }
    });
  }

  Future<void> refresh({bool retry = false}) =>
      _refreshing ??= _refresh(retry).whenComplete(() => _refreshing = null);

  void _loadLocal(SharedPreferences prefs) {
    final choice = prefs.get(_seasonKey);
    if (choice is String) _choice ??= choice;
    final cached = prefs.get(cacheKey);
    if (cached is! String) return;
    try {
      final value = jsonDecode(cached);
      if (value is! Map ||
          value['csv'] is! String ||
          value['generation'] is! String ||
          value['checked'] is! int) {
        return;
      }
      final table = PrayerTimetable.parse(value['csv'] as String);
      final checked = DateTime.fromMillisecondsSinceEpoch(
        value['checked'] as int,
        isUtc: true,
      );
      _csv = value['csv'] as String;
      _version = value['generation'] as String;
      _checked = checked;
      timetable = table;
    } on FormatException {
      // A corrupt local copy is never displayed.
    } on RangeError {
      // Invalid persisted timestamp.
    }
  }

  bool _recent(DateTime? since, Duration interval) {
    if (since == null) return false;
    final age = now().toUtc().difference(since);
    return !age.isNegative && age < interval;
  }

  Future<void> _refresh(bool retry) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!_localLoaded) {
        _loadLocal(prefs);
        _localLoaded = true;
        loading = timetable == null;
        notifyListeners();
      }
      if (_recent(_checked, checkInterval) ||
          (!retry && _recent(_attempt, retryInterval))) {
        return;
      }
      _attempt = now().toUtc();
      loading = timetable == null;
      notifyListeners();

      final generation = await readGeneration();
      var csv = _csv;
      var table = timetable;
      if (table == null || csv == null || generation != _version) {
        final bytes = await download();
        if (bytes.length > _limit) {
          throw const FormatException('Timetable too large.');
        }
        csv = utf8.decode(bytes);
        table = PrayerTimetable.parse(csv);
        // Storage can be updated between getMetadata and getData.
        if (await readGeneration() != generation) return;
      }
      final checked = now().toUtc();
      final saved = await prefs.setString(
        cacheKey,
        jsonEncode({
          'generation': generation,
          'csv': csv,
          'checked': checked.millisecondsSinceEpoch,
        }),
      );
      if (!saved) return;
      _csv = csv;
      _version = generation;
      _checked = checked;
      timetable = table;
    } on Exception {
      // Network, validation or persistence failure: retain the last valid table.
    } finally {
      loading = false;
      notifyListeners();
    }
  }
}
