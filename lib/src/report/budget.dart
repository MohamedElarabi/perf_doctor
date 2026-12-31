import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../util/localized.dart';

/// The team's thresholds, stored at `.perf_doctor/budget`.
///
/// A budget turns "did anything get worse" into "did we cross the line we
/// agreed on". Every metric is optional: a project that only cares about install
/// size sets only that one, and the others are not enforced.
class Budget {
  const Budget({
    this.p95FrameMs,
    this.jankyFramePercent,
    this.memoryGrowthMbPerVisit,
    this.installSizeIncreaseBytes,
    this.startupMs,
  });

  final double? p95FrameMs;
  final double? jankyFramePercent;
  final double? memoryGrowthMbPerVisit;
  final int? installSizeIncreaseBytes;
  final int? startupMs;

  static const List<String> metricNames = [
    'p95FrameMs',
    'jankyFramePercent',
    'memoryGrowthMbPerVisit',
    'installSizeIncreaseBytes',
    'startupMs',
  ];

  Budget withMetric(String metric, num value) => Budget(
        p95FrameMs: metric == 'p95FrameMs' ? value.toDouble() : p95FrameMs,
        jankyFramePercent: metric == 'jankyFramePercent'
            ? value.toDouble()
            : jankyFramePercent,
        memoryGrowthMbPerVisit: metric == 'memoryGrowthMbPerVisit'
            ? value.toDouble()
            : memoryGrowthMbPerVisit,
        installSizeIncreaseBytes: metric == 'installSizeIncreaseBytes'
            ? value.toInt()
            : installSizeIncreaseBytes,
        startupMs: metric == 'startupMs' ? value.toInt() : startupMs,
      );

  Map<String, Object?> toJson() => {
        if (p95FrameMs != null) 'p95FrameMs': p95FrameMs,
        if (jankyFramePercent != null) 'jankyFramePercent': jankyFramePercent,
        if (memoryGrowthMbPerVisit != null)
          'memoryGrowthMbPerVisit': memoryGrowthMbPerVisit,
        if (installSizeIncreaseBytes != null)
          'installSizeIncreaseBytes': installSizeIncreaseBytes,
        if (startupMs != null) 'startupMs': startupMs,
      };

  static Budget? read(String root) {
    final file = File(p.join(root, '.perf_doctor', 'budget'));
    if (!file.existsSync()) return null;
    try {
      final data =
          (jsonDecode(file.readAsStringSync()) as Map).cast<String, Object?>();
      num? n(String k) => data[k] is num ? data[k] as num : null;
      return Budget(
        p95FrameMs: n('p95FrameMs')?.toDouble(),
        jankyFramePercent: n('jankyFramePercent')?.toDouble(),
        memoryGrowthMbPerVisit: n('memoryGrowthMbPerVisit')?.toDouble(),
        installSizeIncreaseBytes: n('installSizeIncreaseBytes')?.toInt(),
        startupMs: n('startupMs')?.toInt(),
      );
    } catch (_) {
      return null;
    }
  }

  String write(String root) {
    final file = File(p.join(root, '.perf_doctor', 'budget'));
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(
        const JsonEncoder.withIndent('  ').convert(toJson()));
    return file.path;
  }

  bool get isEmpty => toJson().isEmpty;
}

/// One metric measured against its threshold.
class BudgetCheck {
  BudgetCheck({
    required this.metric,
    required this.limit,
    required this.actual,
    required this.unit,
  });

  final String metric;
  final double limit;
  final double? actual;
  final String unit;

  bool get measured => actual != null;

  /// A metric with no measurement is not a pass: it is unknown, and the report
  /// says so rather than showing a green tick it did not earn.
  bool get ok => actual != null && actual! <= limit;
}

List<BudgetCheck> checkBudget(
  Budget budget, {
  Map<String, Object?>? measure,
  Map<String, Object?>? size,
  Map<String, Object?>? baseline,
  Map<String, Object?>? startup,
  Map<String, Object?>? sizeBefore,
}) {
  final checks = <BudgetCheck>[];

  double? p95;
  double? jankyPercent;
  if (measure != null) {
    final frames = (measure['frames'] as Map?)?.cast<String, Object?>();
    p95 = (frames?['buildP95Ms'] as num?)?.toDouble();
    final count = (frames?['count'] as num?)?.toInt() ?? 0;
    final janky = (frames?['janky'] as num?)?.toInt();
    if (count > 0 && janky != null) jankyPercent = janky * 100 / count;
  }
  if (budget.p95FrameMs != null) {
    checks.add(BudgetCheck(
        metric: 'p95FrameMs',
        limit: budget.p95FrameMs!,
        actual: p95,
        unit: 'ms'));
  }
  if (budget.jankyFramePercent != null) {
    checks.add(BudgetCheck(
        metric: 'jankyFramePercent',
        limit: budget.jankyFramePercent!,
        actual: jankyPercent,
        unit: '%'));
  }

  if (budget.memoryGrowthMbPerVisit != null) {
    double? growth;
    if (measure != null) {
      final projections =
          (measure['projections'] as List? ?? const []).whereType<Map>();
      if (projections.isNotEmpty) {
        final first = projections.first;
        final bytes = (first['growthPerVisitBytes'] as num?)?.toDouble();
        if (bytes != null) growth = bytes / 1000000;
      }
    }
    checks.add(BudgetCheck(
        metric: 'memoryGrowthMbPerVisit',
        limit: budget.memoryGrowthMbPerVisit!,
        actual: growth,
        unit: 'MB/visit'));
  }

  if (budget.installSizeIncreaseBytes != null) {
    int? after;
    int? before;
    if (size != null) after = (size['totalBytes'] as num?)?.toInt();
    if (sizeBefore != null) {
      before = (sizeBefore['totalBytes'] as num?)?.toInt();
    } else if (baseline != null) {
      before = (baseline['totalBytes'] as num?)?.toInt();
    }
    final increase =
        (after != null && before != null) ? (after - before).toDouble() : null;
    checks.add(BudgetCheck(
        metric: 'installSizeIncreaseBytes',
        limit: budget.installSizeIncreaseBytes!.toDouble(),
        actual: increase,
        unit: 'bytes'));
  }

  if (budget.startupMs != null) {
    final ms = startup == null
        ? null
        : (startup['timeToFirstFrameMs'] as num?)?.toDouble();
    checks.add(BudgetCheck(
        metric: 'startupMs',
        limit: budget.startupMs!.toDouble(),
        actual: ms,
        unit: 'ms'));
  }

  return checks;
}

Loc describeCheck(BudgetCheck c, {required bool arabic}) {
  final limit = c.limit.toStringAsFixed(c.unit == 'bytes' ? 0 : 1);
  final actual = c.actual == null
      ? (arabic ? 'مش مقاس' : 'not measured')
      : c.actual!.toStringAsFixed(c.unit == 'bytes' ? 0 : 1);
  if (arabic) {
    return Loc('${c.metric}: $actual ${c.unit} مقابل حد $limit',
        '${c.metric}: $actual ${c.unit} مقابل حد $limit');
  }
  return Loc('${c.metric}: $actual ${c.unit} against a limit of $limit',
      '${c.metric}: $actual ${c.unit} مقابل حد $limit');
}
