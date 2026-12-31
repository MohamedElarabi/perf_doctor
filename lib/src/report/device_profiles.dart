import '../util/localized.dart';

/// A device tier, so a weak phone is not judged by a flagship's numbers.
///
/// These thresholds are heuristics, and the report says so: a 2019 mid-range
/// Android draws a frame in the same 16.7 ms a flagship does, but it has far
/// less headroom to do it in, and a budget that ignores that fails builds that
/// are fine on the phone the team actually ships to.
class DeviceProfile {
  const DeviceProfile({
    required this.name,
    required this.label,
    required this.frameBudgetMs,
    required this.jankyBudgetPercent,
    required this.startupBudgetMs,
    required this.memoryWarnMb,
    required this.why,
  });

  final String name;

  /// What this tier means, for the report.
  final Loc label;

  /// The frame budget the tier is held to. A flagship is held to one refresh
  /// period; a weak device is allowed a longer frame before it is called janky,
  /// because holding it to 16.7 ms would fail every build.
  final double frameBudgetMs;
  final double jankyBudgetPercent;
  final int startupBudgetMs;
  final double memoryWarnMb;

  /// Where the numbers come from, stated so nobody mistakes them for measured.
  final Loc why;

  static const List<DeviceProfile> all = [
    DeviceProfile(
      name: 'flagship',
      label: Loc('Flagship (2023 or newer, 120 Hz)',
          'فلاجشيب (2023 أو أحدث، 120 هرتز)'),
      frameBudgetMs: 8.3,
      jankyBudgetPercent: 1,
      startupBudgetMs: 800,
      memoryWarnMb: 120,
      why: Loc(
          'Held to one 120 Hz refresh period. The strictest tier: a flagship that drops frames '
              'has no excuse left.',
          'محسوب على فترة تحديث واحدة عند 120 هرتز. أصعب درجة: فلاجشيب بيسقط فريمات مبقاش له عذر.'),
    ),
    DeviceProfile(
      name: 'mid',
      label: Loc('Mid-range (the default)', 'متوسط (الافتراضي)'),
      frameBudgetMs: 16.7,
      jankyBudgetPercent: 3,
      startupBudgetMs: 1500,
      memoryWarnMb: 200,
      why: Loc(
          'One 60 Hz refresh period and a 3% jank allowance. This is the tier most apps ship '
              'to, so it is the default.',
          'فترة تحديث واحدة عند 60 هرتز وسماحية 3% فريمات متأخرة. دي الدرجة اللي معظم '
              'التطبيقات بتشتغل عليها، فهي الافتراضية.'),
    ),
    DeviceProfile(
      name: 'low',
      label: Loc('Low-end (older or budget hardware)',
          'ضعيف (أجهزة قديمة أو اقتصادية)'),
      frameBudgetMs: 33.3,
      jankyBudgetPercent: 8,
      startupBudgetMs: 3000,
      memoryWarnMb: 350,
      why: Loc(
          'Held to two refresh periods before a frame is called late. A low-end phone that '
              'misses one frame is not the same failure as a flagship that does.',
          'محسوب على فترتين قبل ما الفريم يتسمى متأخر. موبايل ضعيف فوّت فريم مش نفس فشل '
              'فلاجشيب فوّت فريم.'),
    ),
  ];

  static DeviceProfile? byName(String name) {
    for (final profile in all) {
      if (profile.name == name) return profile;
    }
    return null;
  }

  /// The tier a memory budget suggests, when the caller only knows the RAM.
  static DeviceProfile forMemoryMb(int mb) {
    if (mb >= 8000) return all[0];
    if (mb >= 3000) return all[1];
    return all[2];
  }

  Map<String, Object?> toJson() => {
        'name': name,
        'frameBudgetMs': frameBudgetMs,
        'jankyBudgetPercent': jankyBudgetPercent,
        'startupBudgetMs': startupBudgetMs,
        'memoryWarnMb': memoryWarnMb,
      };
}
