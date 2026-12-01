import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../models/prayer_timetable.dart';
import '../services/prayer_times_store.dart';
import 'app_theme.dart';

class PrayerTimesCard extends StatefulWidget {
  const PrayerTimesCard({super.key, this.store});

  final PrayerTimesStore? store;

  @override
  State<PrayerTimesCard> createState() => _PrayerTimesCardState();
}

class _PrayerTimesCardState extends State<PrayerTimesCard>
    with WidgetsBindingObserver {
  PrayerTimesStore get store => widget.store ?? PrayerTimesStore.shared;
  Timer? _boundary, _poll;
  static const prayers = [
    'الفجر',
    'الشروق',
    'الظهر',
    'العصر',
    'المغرب',
    'العشاء',
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _start();
  }

  void _start() {
    _scheduleBoundary();
    _poll?.cancel();
    _poll = Timer.periodic(
      PrayerTimesStore.retryInterval,
      (_) => unawaited(store.refresh()),
    );
    unawaited(store.refresh());
  }

  void _scheduleBoundary() {
    _boundary?.cancel();
    _boundary = Timer(MosqueClock(store.now()).untilNextChange, () {
      setState(() {});
      _scheduleBoundary();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      setState(() {});
      _start();
    } else {
      _boundary?.cancel();
      _poll?.cancel();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _boundary?.cancel();
    _poll?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final accent = dark ? AppColors.softGold : AppColors.gold;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Container(
        decoration: BoxDecoration(
          color: dark ? const Color(0xFF252B27) : AppColors.surface,
          border: Border.all(
            color: dark ? const Color(0xFF404A42) : AppColors.border,
          ),
          borderRadius: BorderRadius.circular(18),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
        child: ListenableBuilder(
          listenable: store,
          builder: (context, _) {
            final clock = MosqueClock(store.now());
            final season = store.seasonFor(clock);
            final times = store.timetable?.times(clock.civil, season);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'مواقيت الصلاة',
                  style: TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.bold,
                    color: scheme.onSurface,
                  ),
                ),
                Text(
                  MaterialLocalizations.of(context).formatFullDate(clock.civil),
                  style: TextStyle(
                    fontSize: 17,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final option in [
                      PrayerSeason.summer,
                      PrayerSeason.winter,
                    ])
                      Semantics(
                        selected: option == season,
                        child: OutlinedButton(
                          onPressed: () => unawaited(
                            store.selectSeason(
                              MosqueClock(store.now()),
                              option,
                            ),
                          ),
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(0, 48),
                            side: BorderSide(
                              color: option == season
                                  ? accent
                                  : scheme.outlineVariant,
                            ),
                            backgroundColor: option == season
                                ? accent.withValues(alpha: .12)
                                : null,
                            foregroundColor: option == season
                                ? accent
                                : scheme.onSurface,
                            textStyle: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          child: Text(
                            option == PrayerSeason.summer
                                ? '☀️ الصيف'
                                : '🌧️ الشتاء',
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                if (times == null) ...[
                  Text(
                    store.loading
                        ? 'جارٍ تحميل مواقيت الصلاة…'
                        : 'مواقيت الصلاة غير متاحة حالياً.',
                    style: const TextStyle(fontSize: 18),
                  ),
                  if (!store.loading)
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: TextButton(
                        onPressed: () => unawaited(store.refresh(retry: true)),
                        child: const Text('إعادة المحاولة'),
                      ),
                    ),
                ] else
                  for (var i = 0; i < prayers.length; i++) ...[
                    if (i > 0) Divider(height: 1, color: scheme.outlineVariant),
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: MergeSemantics(
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                prayers[i],
                                style: TextStyle(
                                  fontSize: 21,
                                  fontWeight: FontWeight.w600,
                                  color: scheme.onSurface,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              times[i],
                              textDirection: TextDirection.ltr,
                              style: TextStyle(
                                fontSize: 22,
                                fontWeight: FontWeight.w700,
                                color: scheme.onSurface,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
              ],
            );
          },
        ),
      ),
    );
  }
}
