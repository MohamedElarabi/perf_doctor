import 'package:perf_doctor/perf_doctor.dart';
import 'package:test/test.dart';

Map<String, Object?> _snapshot(List<Map<String, Object?>> screens,
        {int? rss}) =>
    {
      'screens': screens,
      'memory': {'rssBytes': rss},
    };

void main() {
  test('projects a screen that grows on every visit', () {
    final snapshot = _snapshot([
      {'screen': '/orders', 'memoryDeltaBytes': 2 * 1024 * 1024},
      {'screen': '/orders', 'memoryDeltaBytes': 4 * 1024 * 1024},
      {'screen': '/orders', 'memoryDeltaBytes': 6 * 1024 * 1024},
    ], rss: 100 * 1024 * 1024);

    final projections = projectMemoryGrowth(snapshot, deviceMemoryMb: 2048);
    expect(projections, hasLength(1));
    final p = projections.single;
    expect(p.screen, '/orders');
    expect(p.visits, 3);
    expect(p.growthPerVisitBytes, 4 * 1024 * 1024);
    // (2048 - 100) MB of headroom / 4 MB per visit.
    expect(p.visitsUntilDeath, (2048 - 100) ~/ 4);
    expect(p.assumptionEn, contains('not a guarantee'));
    expect(p.assumptionAr, contains('مش ضمان'));
  });

  test('does not project a screen that grew on only some visits', () {
    final snapshot = _snapshot([
      {'screen': '/home', 'memoryDeltaBytes': 3 * 1024 * 1024},
      {'screen': '/home', 'memoryDeltaBytes': -1024 * 1024},
    ], rss: 50 * 1024 * 1024);
    expect(projectMemoryGrowth(snapshot), isEmpty);
  });

  test('does not project from a single visit', () {
    final snapshot = _snapshot([
      {'screen': '/once', 'memoryDeltaBytes': 9 * 1024 * 1024},
    ], rss: 50 * 1024 * 1024);
    expect(projectMemoryGrowth(snapshot), isEmpty);
  });

  test('says the visit count is unknown when memory was not reported', () {
    final snapshot = _snapshot([
      {'screen': '/orders', 'memoryDeltaBytes': 2 * 1024 * 1024},
      {'screen': '/orders', 'memoryDeltaBytes': 3 * 1024 * 1024},
    ]);
    final p = projectMemoryGrowth(snapshot).single;
    expect(p.visitsUntilDeath, isNull);
    expect(renderProjections([p], arabic: false), contains('unknown'));
  });
}
