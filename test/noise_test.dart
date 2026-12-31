import 'package:perf_doctor/src/measure/noise.dart';
import 'package:test/test.dart';

void main() {
  group('noise floor', () {
    test('a change inside the spread is not called anything', () {
      final a =
          assessRuns('HomePage p95Ms', [16.2, 16.9, 16.4], [16.5, 17.1, 16.6]);
      expect(a.noise, closeTo(0.7, 0.001));
      expect(a.verdict, NoiseVerdict.noMeasurableChange);
      expect(a.reason, contains('inside'));
    });

    test('a change above the spread is a regression', () {
      final a =
          assessRuns('HomePage p95Ms', [16.0, 16.1, 16.05], [24.0, 24.2, 24.1]);
      expect(a.verdict, NoiseVerdict.regression);
      expect(a.delta, greaterThan(7));
    });

    test('a change above the spread in the better direction is an improvement',
        () {
      final a =
          assessRuns('HomePage p95Ms', [24.0, 24.2, 24.1], [16.0, 16.1, 16.05]);
      expect(a.verdict, NoiseVerdict.improvement);
    });

    test('one run per side claims nothing, because the spread is unknown', () {
      final a = assessRuns('HomePage p95Ms', [16.0], [24.0]);
      expect(a.verdict, NoiseVerdict.unmeasured);
      expect(a.noise, isNull);
      expect(a.reason, contains('Two runs'));
    });

    test('a wide spread on either side is the floor', () {
      // The after side is noisier, so it sets the floor even though the median
      // moved by less than the before side's tight spread.
      final a = assessRuns('p95Ms', [10.0, 10.1], [12.0, 16.0]);
      expect(a.noise, closeTo(4.0, 0.001));
      expect(a.verdict, NoiseVerdict.noMeasurableChange);
    });

    test('pulls runs out of a benchmark file by scenario', () {
      final json = <String, Object?>{
        'runs': [
          {'scenario': 'home', 'run': 0, 'p95Ms': 16.0},
          {'scenario': 'home', 'run': 1, 'p95Ms': 16.4},
          {'scenario': 'list', 'run': 0, 'p95Ms': 30.0},
        ],
      };
      expect(runsOf(json, 'p95Ms', scenario: 'home'), [16.0, 16.4]);
      expect(scenariosOf(json), ['home', 'list']);
    });
  });
}
