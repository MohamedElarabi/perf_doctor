/// Projecting where an app will die, from growth that was actually measured.
///
/// This is arithmetic on measured numbers plus one stated assumption. It is not
/// a guarantee, and every string this file produces says so.
library;

import '../util/units.dart';

class MemoryProjection {
  MemoryProjection({
    required this.screen,
    required this.visits,
    required this.growthPerVisitBytes,
    required this.deviceMemoryMb,
    required this.currentBytes,
    required this.visitsUntilDeath,
  });

  final String screen;
  final int visits;
  final int growthPerVisitBytes;
  final int deviceMemoryMb;
  final int? currentBytes;
  final int? visitsUntilDeath;

  String get assumptionEn =>
      'assumes a $deviceMemoryMb MB device memory budget and that the '
      'growth stays linear; it is a projection from measured growth, not a guarantee';
  String get assumptionAr =>
      'بافتراض إن ذاكرة الجهاز $deviceMemoryMb ميجابايت وإن النمو هيفضل خطي؛ '
      'ده توقع مبني على نمو مقاس، مش ضمان';
}

/// Reads the per-screen sessions from a `measure` snapshot and projects the
/// screens that grow on every visit.
List<MemoryProjection> projectMemoryGrowth(
  Map<String, Object?> snapshot, {
  int deviceMemoryMb = 2048,
}) {
  final screens = snapshot['screens'];
  if (screens is! List) return const [];
  final memory = snapshot['memory'];
  final current = memory is Map ? (memory['rssBytes'] as num?)?.toInt() : null;

  final byScreen = <String, List<int>>{};
  for (final row in screens) {
    if (row is! Map) continue;
    final name = row['screen'];
    final delta = row['memoryDeltaBytes'];
    if (name is! String || delta is! num) continue;
    byScreen.putIfAbsent(name, () => []).add(delta.toInt());
  }

  final out = <MemoryProjection>[];
  for (final entry in byScreen.entries) {
    final deltas = entry.value;
    if (deltas.length < 2) continue;
    // Only a screen that grew on every visit is worth projecting.
    if (deltas.any((d) => d <= 0)) continue;
    final growth = (deltas.reduce((a, b) => a + b) / deltas.length).round();
    int? visits;
    if (current != null && growth > 0) {
      final budget = deviceMemoryMb * 1024 * 1024;
      final remaining = budget - current;
      if (remaining > 0) {
        visits = remaining ~/ growth;
      } else {
        visits = 0;
      }
    }
    out.add(MemoryProjection(
      screen: entry.key,
      visits: deltas.length,
      growthPerVisitBytes: growth,
      deviceMemoryMb: deviceMemoryMb,
      currentBytes: current,
      visitsUntilDeath: visits,
    ));
  }
  out.sort((a, b) =>
      (a.visitsUntilDeath ?? 1 << 30).compareTo(b.visitsUntilDeath ?? 1 << 30));
  return out;
}

String renderProjections(List<MemoryProjection> projections,
    {required bool arabic}) {
  if (projections.isEmpty) return '';
  final b = StringBuffer();
  if (arabic) {
    b.writeln('## توقع الخطر من الذاكرة (تقدير)');
    b.writeln();
    b.writeln(
        '| الشاشة | زيارات مقاسة | النمو لكل زيارة | زيارات متوقعة قبل النفاد |');
    b.writeln('|---|---|---|---|');
    for (final p in projections) {
      b.writeln(
          '| ${p.screen} | ${p.visits} | ${humanMb(p.growthPerVisitBytes)} | '
          '${p.visitsUntilDeath ?? 'غير معروف'} |');
    }
    b.writeln();
    for (final p in projections) {
      b.writeln('- ${p.screen}: ${p.assumptionAr}');
    }
    b.writeln();
  } else {
    b.writeln('## Where it will die (projected)');
    b.writeln();
    b.writeln(
        '| Screen | Visits measured | Growth per visit | Visits before it runs out |');
    b.writeln('|---|---|---|---|');
    for (final p in projections) {
      b.writeln(
          '| ${p.screen} | ${p.visits} | ${humanMb(p.growthPerVisitBytes)} | '
          '${p.visitsUntilDeath ?? 'unknown'} |');
    }
    b.writeln();
    for (final p in projections) {
      b.writeln('- ${p.screen}: ${p.assumptionEn}.');
    }
    b.writeln();
  }
  return b.toString();
}
