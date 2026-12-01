import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../models/prayer_timetable.dart';
import '../models/umm_al_qura.dart';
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
  static const _weekdays = [
    'الإثنين',
    'الثلاثاء',
    'الأربعاء',
    'الخميس',
    'الجمعة',
    'السبت',
    'الأحد',
  ];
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
    // All timetable entries, local midnight and DST changes fall on a minute.
    final elapsed =
        store.now().microsecondsSinceEpoch % Duration.microsecondsPerMinute;
    _boundary = Timer(
      Duration(microseconds: Duration.microsecondsPerMinute - elapsed),
      () {
        setState(() {});
        _scheduleBoundary();
      },
    );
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
    final surface = dark ? const Color(0xFF252B27) : AppColors.surface;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Align(
        alignment: Alignment.topCenter,
        child: Container(
          constraints: const BoxConstraints(maxWidth: 460),
          width: double.infinity,
          decoration: ShapeDecoration(
            shape: _RugBorder(
              Color.alphaBlend(
                accent.withValues(alpha: dark ? .48 : .54),
                surface,
              ),
            ),
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Color.alphaBlend(accent.withValues(alpha: .10), surface),
                surface,
              ],
              stops: const [0, .36],
            ),
          ),
          padding: const EdgeInsets.fromLTRB(18, 25, 18, 22),
          child: ListenableBuilder(
            listenable: store,
            builder: (context, _) {
              final clock = MosqueClock(store.now());
              final date = clock.civil;
              final monthYear = MaterialLocalizations.of(context)
                  .formatMonthYear(date);
              final hijriDate = formatUmmAlQuraDate(date);
              final dateStyle = TextStyle(
                fontSize: 19,
                fontWeight: FontWeight.w600,
                color: scheme.onSurface,
              );
              final season = store.seasonFor(clock);
              final timetable = store.timetable;
              final times = timetable?.times(clock.civil, season);
              final status = timetable?.prayerStatus(clock, season);
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Image.asset(
                      'assets/images/mosque_home.png',
                      width: 68,
                      height: 68,
                      fit: BoxFit.contain,
                      filterQuality: FilterQuality.high,
                      semanticLabel: 'شعار مسجد خالد بن الوليد',
                    ),
                  ),
                  const SizedBox(height: 9),
                  Text(
                    'مواقيت الصلاة',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.bold,
                      color: scheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _weekdays[date.weekday - 1],
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: scheme.primary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${date.day} ${_westernDigits(monthYear)}',
                    textAlign: TextAlign.center,
                    style: dateStyle,
                  ),
                  if (hijriDate != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        hijriDate,
                        textAlign: TextAlign.center,
                        style: dateStyle,
                      ),
                    ),
                  const SizedBox(height: 12),
                  _SeasonSelector(
                    season: season,
                    onSelected: (option) => unawaited(
                      store.selectSeason(MosqueClock(store.now()), option),
                    ),
                  ),
                  const SizedBox(height: 14),
                  if (times == null || status == null) ...[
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
                          onPressed: () =>
                              unawaited(store.refresh(retry: true)),
                          child: const Text('إعادة المحاولة'),
                        ),
                      ),
                  ] else ...[
                    MergeSemantics(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(8, 0, 8, 14),
                        child: OverflowBar(
                          alignment: MainAxisAlignment.spaceBetween,
                          spacing: 8,
                          overflowSpacing: 2,
                          children: [
                            Text(
                              'باقٍ على صلاة ${prayers[status.nextIndex]}',
                              style: TextStyle(
                                fontSize: 17,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                            Text(
                              _remainingTime(status.remaining),
                              style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w700,
                                color: scheme.onSurface,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    for (var i = 0; i < prayers.length; i++) ...[
                      if (i > 0 &&
                          i != status.nextIndex &&
                          i - 1 != status.nextIndex)
                        Divider(height: 1, color: scheme.outlineVariant),
                      Container(
                        decoration: BoxDecoration(
                          color: i == status.nextIndex
                              ? accent.withValues(alpha: dark ? .12 : .09)
                              : null,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        padding: const EdgeInsets.symmetric(
                          vertical: 9,
                          horizontal: 8,
                        ),
                        child: Semantics(
                          container: true,
                          excludeSemantics: true,
                          label: [
                            prayers[i],
                            times[i],
                            if (i == status.nextIndex) 'الصلاة القادمة',
                          ].join('، '),
                          child: Row(
                            children: [
                              Container(
                                width: 3,
                                height: 22,
                                decoration: BoxDecoration(
                                  color: i == status.nextIndex
                                      ? accent
                                      : null,
                                  borderRadius: BorderRadius.circular(2),
                                ),
                              ),
                              const SizedBox(width: 8),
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
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

// Keep the localized month name while using Western digits for the year.
String _westernDigits(String text) =>
    text.replaceAllMapped(RegExp(r'[٠-٩۰-۹]'), (match) {
      final digit = match[0]!.codeUnitAt(0);
      return (digit - (digit >= 0x06F0 ? 0x06F0 : 0x0660)).toString();
    });

class _RugBorder extends ShapeBorder {
  const _RugBorder(this.thread);
  final Color thread;

  @override
  EdgeInsetsGeometry get dimensions => EdgeInsets.zero;

  @override
  ShapeBorder scale(double t) => this;

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) {
    final w = rect.width;
    final h = rect.height;
    final arch = (w * .32).clamp(0.0, 118.0);
    const corner = 12.0;
    // Two mirrored curves rise from the straight selvedges to a rounded crest.
    return (Path()
          ..moveTo(0, h - corner)
          ..lineTo(0, arch)
          ..cubicTo(0, arch * .42, w * .28, arch * .40, w * .44, arch * .045)
          ..cubicTo(
            w * .485,
            -arch * .015,
            w * .515,
            -arch * .015,
            w * .56,
            arch * .045,
          )
          ..cubicTo(w * .72, arch * .40, w, arch * .42, w, arch)
          ..lineTo(w, h - corner)
          ..quadraticBezierTo(w, h, w - corner, h)
          ..lineTo(corner, h)
          ..quadraticBezierTo(0, h, 0, h - corner)
          ..close())
        .shift(rect.topLeft);
  }

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      getOuterPath(rect.deflate(1));

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {
    final stitch = Paint()..style = PaintingStyle.stroke;
    canvas.drawPath(
      getOuterPath(rect.deflate(.8)),
      stitch
        ..strokeWidth = 1.6
        ..color = thread,
    );
    canvas.drawPath(
      getOuterPath(rect.deflate(5.5)),
      stitch
        ..strokeWidth = .8
        ..color = thread.withValues(alpha: .7),
    );
  }
}

// Round up so the last minute remains visible until the prayer actually starts.
String _remainingTime(Duration remaining) {
  final minutes =
      (remaining.inMicroseconds + Duration.microsecondsPerMinute - 1) ~/
      Duration.microsecondsPerMinute;
  final hours = minutes ~/ 60;
  final rest = minutes % 60;
  return [
    if (hours > 0)
      switch (hours) {
        1 => 'ساعة واحدة',
        2 => 'ساعتان',
        <= 10 => '$hours ساعات',
        _ => '$hours ساعة',
      },
    if (rest > 0)
      switch (rest) {
        1 => 'دقيقة واحدة',
        2 => 'دقيقتان',
        <= 10 => '$rest دقائق',
        _ => '$rest دقيقة',
      },
  ].join(' و');
}

class _SeasonSelector extends StatelessWidget {
  const _SeasonSelector({required this.season, required this.onSelected});

  final PrayerSeason season;
  final ValueChanged<PrayerSeason> onSelected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    final gold = dark ? AppColors.softGold : AppColors.gold;
    final paper = Theme.of(context).cardTheme.color ?? scheme.surface;
    final trackColor = Color.alphaBlend(gold.withValues(alpha: .035), paper);
    final selectionColor = Color.alphaBlend(
      gold.withValues(alpha: dark ? .19 : .15),
      trackColor,
    );
    final scaler = MediaQuery.textScalerOf(context);
    final labelStyle = Theme.of(context).textTheme.titleMedium!
        .copyWith(fontSize: 17, fontWeight: FontWeight.w700);
    const twoLineStyle = TextStyle(fontSize: 15, height: 1.06);
    const choices = {
      PrayerSeason.summer: (icon: '☀️', season: 'الصيف', label: 'توقيت\nالصيفي'),
      PrayerSeason.winter: (icon: '🌧️', season: 'الشتاء', label: 'توقيت\nالشتوي'),
    };
    final measure = TextPainter(
      textDirection: TextDirection.rtl,
      textScaler: scaler,
    );
    var segmentWidth = 106.0;
    var contentHeight = 32.0; // The existing 36px button minus vertical padding.
    var iconWidth = 0.0;
    for (final choice in choices.values) {
      measure.text = TextSpan(text: choice.icon, style: labelStyle);
      measure.layout();
      if (measure.width > iconWidth) iconWidth = measure.width;
      // Preserve the original one-line footprint and stacking breakpoint.
      measure.text = TextSpan(
        text: '${choice.icon} ${choice.season}',
        style: labelStyle,
      );
      measure.layout();
      if (measure.height > contentHeight) contentHeight = measure.height;
      final required = (measure.width + 13 + scaler.scale(12)).ceilToDouble();
      if (required > segmentWidth) segmentWidth = required;
    }
    measure.dispose();
    // Allow for the home and card margins before placing both labels in a row.
    final stacked =
        segmentWidth * 2 >
        (MediaQuery.sizeOf(context).width - 80).clamp(0, 424);
    final summer = season == PrayerSeason.summer;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 160);
    final buttons = [
      for (final option in [PrayerSeason.summer, PrayerSeason.winter])
        TextButton(
          onPressed: () => onSelected(option),
          style: TextButton.styleFrom(
            minimumSize: const Size(48, 36),
            tapTargetSize: MaterialTapTargetSize.padded,
            visualDensity: VisualDensity.standard,
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
            foregroundColor: option == season
                ? scheme.primary
                : scheme.onSurfaceVariant,
            shape: const StadiumBorder(),
            splashFactory: NoSplash.splashFactory,
            animationDuration: Duration.zero,
            textStyle: labelStyle.copyWith(
              fontWeight: option == season ? FontWeight.w700 : FontWeight.w600,
            ),
          ),
          child: Semantics(
            selected: option == season,
            inMutuallyExclusiveGroup: true,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                SizedBox(
                  width: iconWidth,
                  child: ExcludeSemantics(
                    child: Text(
                      choices[option]!.icon,
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
                const SizedBox(width: 3),
                Flexible(
                  child: SizedBox(
                    height: contentHeight,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        choices[option]!.label,
                        textAlign: TextAlign.center,
                        style: twoLineStyle,
                        semanticsLabel: choices[option]!.label.replaceAll(
                          '\n', ' ',
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 3),
                SizedBox(
                  width: iconWidth,
                  child: option == season
                      ? const ExcludeSemantics(
                          child: Text(
                            '✓',
                            textAlign: TextAlign.center,
                            style: TextStyle(fontSize: 12),
                          ),
                        )
                      : null,
                ),
              ],
            ),
          ),
        ),
    ];
    final radius = BorderRadius.circular(stacked ? 18 : 32);
    return Center(
      child: SizedBox(
        width: stacked ? segmentWidth : segmentWidth * 2,
        child: Stack(
          alignment: Alignment.center,
          children: [
            Positioned.fill(
              top: 5,
              bottom: 5,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: trackColor,
                  border: Border.all(
                    color: gold.withValues(alpha: .32),
                    width: .8,
                  ),
                  borderRadius: radius,
                ),
                child: Padding(
                  padding: const EdgeInsets.all(2.5),
                  child: AnimatedAlign(
                    duration: duration,
                    curve: Curves.easeOutCubic,
                    alignment: stacked
                        ? (summer
                              ? Alignment.topCenter
                              : Alignment.bottomCenter)
                        : (summer
                              ? AlignmentDirectional.centerStart
                              : AlignmentDirectional.centerEnd),
                    child: FractionallySizedBox(
                      widthFactor: stacked ? 1 : .5,
                      heightFactor: stacked ? .5 : 1,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: selectionColor,
                          borderRadius: radius,
                          border: Border.all(
                            color: gold.withValues(alpha: .34),
                            width: .7,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            stacked
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: buttons,
                  )
                : Row(
                    children: [
                      for (final button in buttons) Expanded(child: button),
                    ],
                  ),
          ],
        ),
      ),
    );
  }
}
