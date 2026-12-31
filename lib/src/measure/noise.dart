/// Deciding whether a change is real, given that every measurement moves.
///
/// A gate that fails a pull request on a 2% difference is a gate people learn to
/// ignore. So a delta is only called a regression or an improvement when it is
/// larger than the spread measured on runs that did not change: the same app,
/// same build, measured repeatedly.
library;

/// What a set of repeated runs can and cannot support.
enum NoiseVerdict {
  /// The change is larger than the spread, in the worse direction.
  regression,

  /// The change is larger than the spread, in the better direction.
  improvement,

  /// The change is inside the spread. No claim is made either way.
  noMeasurableChange,

  /// Not enough runs to know the spread, so nothing is claimed.
  unmeasured,
}

class NoiseAssessment {
  NoiseAssessment({
    required this.metric,
    required this.beforeRuns,
    required this.afterRuns,
    required this.beforeMedian,
    required this.afterMedian,
    required this.noise,
    required this.verdict,
    this.reason,
  });

  final String metric;
  final List<double> beforeRuns;
  final List<double> afterRuns;
  final double? beforeMedian;
  final double? afterMedian;

  /// The larger of the two spreads (max - min) across the repeated runs.
  final double? noise;
  final NoiseVerdict verdict;

  /// Why the verdict is what it is, in words the report can print.
  final String? reason;

  double? get delta => (beforeMedian == null || afterMedian == null)
      ? null
      : afterMedian! - beforeMedian!;

  String get label => switch (verdict) {
        NoiseVerdict.regression => 'regression',
        NoiseVerdict.improvement => 'improvement',
        NoiseVerdict.noMeasurableChange => 'no measurable change',
        NoiseVerdict.unmeasured => 'not measured',
      };

  Map<String, Object?> toJson() => {
        'metric': metric,
        'beforeRuns': beforeRuns,
        'afterRuns': afterRuns,
        'beforeMedian': beforeMedian,
        'afterMedian': afterMedian,
        'delta': delta,
        'noise': noise,
        'verdict': verdict.name,
        if (reason != null) 'reason': reason,
      };
}

/// Compares two sets of repeated measurements of one metric.
///
/// The floor is taken from the *runs*, not from a single number: two runs of the
/// same unchanged build never agree, and that disagreement is the smallest
/// difference this method can honestly resolve.
NoiseAssessment assessRuns(
  String metric,
  List<double> before,
  List<double> after,
) {
  final b = [...before]..sort();
  final a = [...after]..sort();

  if (b.length < 2 || a.length < 2) {
    return NoiseAssessment(
      metric: metric,
      beforeRuns: before,
      afterRuns: after,
      beforeMedian: b.isEmpty ? null : _median(b),
      afterMedian: a.isEmpty ? null : _median(a),
      noise: null,
      verdict: NoiseVerdict.unmeasured,
      reason: 'Two runs on each side are needed to know the spread; this had '
          '${b.length} and ${a.length}. Nothing is claimed from one run per side.',
    );
  }

  final beforeMedian = _median(b);
  final afterMedian = _median(a);
  final noise = _max([b.last - b.first, a.last - a.first]);
  final delta = afterMedian - beforeMedian;

  final NoiseVerdict verdict;
  final String? reason;
  if (delta.abs() <= noise) {
    verdict = NoiseVerdict.noMeasurableChange;
    reason =
        'The change of ${_ms(delta)} is inside the ${_ms(noise)} spread of '
        'repeated runs, so it is not called either way.';
  } else if (delta > 0) {
    verdict = NoiseVerdict.regression;
    reason =
        '${_ms(delta)} slower, above the ${_ms(noise)} spread of repeated runs.';
  } else {
    verdict = NoiseVerdict.improvement;
    reason =
        '${_ms(-delta)} faster, above the ${_ms(noise)} spread of repeated runs.';
  }

  return NoiseAssessment(
    metric: metric,
    beforeRuns: before,
    afterRuns: after,
    beforeMedian: beforeMedian,
    afterMedian: afterMedian,
    noise: noise,
    verdict: verdict,
    reason: reason,
  );
}

/// Pulls one metric out of a `benchmark --json` file's `runs` array.
List<double> runsOf(Map<String, Object?> json, String metric,
    {String? scenario}) {
  final runs = json['runs'];
  if (runs is! List) return const [];
  final out = <double>[];
  for (final run in runs) {
    if (run is! Map) continue;
    if (scenario != null && run['scenario'] != scenario) continue;
    final value = run[metric];
    if (value is num) out.add(value.toDouble());
  }
  return out;
}

/// Scenario names present in a benchmark file, in first-seen order.
List<String> scenariosOf(Map<String, Object?> json) {
  final runs = json['runs'];
  if (runs is! List) return const [];
  final seen = <String>[];
  for (final run in runs) {
    if (run is! Map) continue;
    final name = run['scenario'];
    if (name is String && !seen.contains(name)) seen.add(name);
  }
  return seen;
}

double _median(List<double> sorted) {
  final n = sorted.length;
  if (n == 0) return 0;
  if (n.isOdd) return sorted[n ~/ 2];
  return (sorted[n ~/ 2 - 1] + sorted[n ~/ 2]) / 2;
}

double _max(List<double> values) => values.reduce((x, y) => x > y ? x : y);

String _ms(double v) => '${v.toStringAsFixed(2)} ms';
